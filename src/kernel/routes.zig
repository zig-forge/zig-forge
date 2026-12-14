//! HTTP routing: Git smart HTTP, Forgejo-shaped API subset, native worker API
//! and server-rendered HTML UI.

const std = @import("std");
const App = @import("app.zig").App;
const httpd = @import("httpd.zig");
const hu = @import("../infra/http_util.zig");
const git = @import("../infra/git.zig");
const rpc = @import("../infra/rpc.zig");
const wi = @import("../contracts/workitems.zig");
const Store = @import("store.zig");
const Principal = Store.Principal;
const Repository = Store.Repository;
const PullRequest = @import("pullrequests.zig").PullRequest;
const ReviewState = @import("pullrequests.zig").ReviewState;
const Assignment = @import("../workers/store.zig").Assignment;
const merge_mod = @import("merge.zig");
const git_http = @import("git_http.zig");

const Request = std.http.Server.Request;

/// Errors that mean a replaceable component is down, not that the kernel is
/// broken. They map to 503 so clients can distinguish the two.
pub fn isUnavailable(err: anyerror) bool {
    return switch (err) {
        error.ProviderNotInstalled, error.ProviderNotBound, error.ConnectionRefused,
        error.FileNotFound, error.RpcError, error.ProtocolError, error.ProviderStartTimeout,
        error.IncompatibleProtocol, error.CapabilityNotProvided, error.ProviderIdentityMismatch,
        error.Unavailable,
        => true,
        else => false,
    };
}

pub fn handle(app: *App, req: *Request, a: std.mem.Allocator) !void {
    const target = req.head.target;
    const path_end = std.mem.indexOfScalar(u8, target, '?') orelse target.len;
    const path = target[0..path_end];
    const query = if (path_end < target.len) target[path_end + 1 ..] else "";

    if (std.mem.indexOf(u8, path, ".git/") != null) {
        return git_http.handle(app, req, a, path, query);
    }
    if (std.mem.startsWith(u8, path, "/assets/")) {
        return serveAsset(app, req, a, path["/assets/".len..]);
    }
    if (std.mem.eql(u8, path, "/mcp")) {
        const principal = (try bearerToken(app, a, req)) orelse {
            return req.respond("authentication required", .{
                .status = .unauthorized,
                .extra_headers = &.{.{ .name = "www-authenticate", .value = "Bearer realm=\"zigforge-mcp\"" }},
            });
        };
        return @import("mcp.zig").handle(app, req, a, principal);
    }
    var segs = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        try segs.append(a, try hu.percentDecode(a, seg, false));
    }
    const segments = segs.items;

    if (segments.len >= 1 and std.mem.eql(u8, segments[0], "api")) {
        return handleApi(app, req, a, segments, query);
    }
    return handleWeb(app, req, a, segments, query);
}

// ---------------------------------------------------------------------------
// Static frontend assets
// ---------------------------------------------------------------------------

/// Serves the built frontend bundle. Only single path segments with a known
/// content type are served; traversal, hidden files and directories are 404.
fn serveAsset(app: *App, req: *Request, a: std.mem.Allocator, name: []const u8) !void {
    _ = a;
    if (name.len == 0 or name[0] == '.' or std.mem.indexOfScalar(u8, name, '/') != null or
        std.mem.indexOfScalar(u8, name, '\\') != null)
        return httpd.respondText(req, .not_found, "not found");
    const content_type: []const u8 = if (std.mem.endsWith(u8, name, ".js"))
        "text/javascript; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".css"))
        "text/css; charset=utf-8"
    else if (std.mem.endsWith(u8, name, ".svg"))
        "image/svg+xml"
    else
        return httpd.respondText(req, .not_found, "not found");
    const path = try std.fmt.allocPrint(app.allocator, "{s}/{s}", .{ app.config.assets_dir, name });
    defer app.allocator.free(path);
    const data = std.Io.Dir.cwd().readFileAlloc(app.io, path, app.allocator, .limited(2 * 1024 * 1024)) catch
        return httpd.respondText(req, .not_found, "not found");
    defer app.allocator.free(data);
    try req.respond(data, .{ .extra_headers = &.{.{ .name = "content-type", .value = content_type }} });
}

// ---------------------------------------------------------------------------
// Authentication and authorization helpers
// ---------------------------------------------------------------------------

fn bearerToken(app: *App, a: std.mem.Allocator, req: *Request) !?Principal {
    if (hu.headerValue(req.head_buffer, "authorization")) |hv| {
        if (std.mem.startsWith(u8, hv, "Bearer ")) {
            return app.store.authenticateToken(a, hv[7..]);
        }
        if (std.mem.startsWith(u8, hv, "Basic ")) {
            const encoded = hv[6..];
            const size = std.base64.standard.Decoder.calcSizeForSlice(encoded) catch return null;
            const decoded = try a.alloc(u8, size);
            std.base64.standard.Decoder.decode(decoded, encoded) catch return null;
            const colon = std.mem.indexOfScalar(u8, decoded, ':') orelse return null;
            // Git clients send the personal access token as the password.
            return app.store.authenticateToken(a, decoded[colon + 1 ..]);
        }
    }
    if (hu.getCookie(req.head_buffer, "zf_session")) |session| {
        return app.store.authenticateSession(a, session);
    }
    return null;
}

fn requireUser(app: *App, a: std.mem.Allocator, req: *Request) !Principal {
    return (try bearerToken(app, a, req)) orelse error.Unauthorized;
}

pub fn canSee(principal: ?Principal, repo: Repository) bool {
    if (repo.visibility == .public) return true;
    const p = principal orelse return false;
    return p.is_admin or std.mem.eql(u8, p.id, repo.owner_id) or p.kind == .worker;
}

fn findRepo(app: *App, a: std.mem.Allocator, owner: []const u8, name: []const u8) !?Repository {
    return app.store.findRepository(a, owner, name);
}

fn repoOr404(app: *App, a: std.mem.Allocator, req: *Request, owner: []const u8, name: []const u8) !Repository {
    const principal = try bearerToken(app, a, req);
    const repo = (try findRepo(app, a, owner, name)) orelse {
        try httpd.respondText(req, .not_found, "repository not found");
        return error.Responded;
    };
    if (!canSee(principal, repo)) {
        try httpd.respondText(req, .not_found, "repository not found");
        return error.Responded;
    }
    return repo;
}

fn queryValue(a: std.mem.Allocator, query: []const u8, name: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) {
            return try hu.percentDecode(a, pair[eq + 1 ..], true);
        }
    }
    return null;
}

// ---------------------------------------------------------------------------
// Issue operations shared by UI and API
// ---------------------------------------------------------------------------

const IssueResult = struct {
    issue: wi.Issue,
    provider_id: []const u8,
};

pub fn issueContextPublic(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, key: []const u8) !wi.Context {
    return issueContext(app, a, repo, actor, key);
}

fn issueContext(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, key: []const u8) !wi.Context {
    const idem = try std.fmt.allocPrint(a, "{s}-{s}-{d}", .{ key, actor.id, std.Io.Timestamp.now(app.io, .awake).nanoseconds });
    return .{
        .actor_id = actor.id,
        .repository_id = repo.id,
        .correlation_id = idem,
        .idempotency_key = idem,
    };
}

pub fn createIssue(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, title: []const u8, body: []const u8) !IssueResult {
    const number = try app.store.reserveNumber(repo.id);
    const ctx = try issueContext(app, a, repo, actor, "issue-create");
    const binding = try app.providers.bindingId(a, repo.id, "workitems");
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.create", wi.CreateInput{
        .context = ctx,
        .number = number,
        .title = title,
        .body = body,
        .author_id = actor.id,
    });
    const issue = try rpc.fromValue(a, wi.Issue, value);
    try app.store.insertLocator(repo.id, number, .work_item, issue.id, binding);
    _ = try app.recordEvent("work_item.created.v1", repo.id, "work_item", issue.id, number, actor.id, "{}");
    return .{ .issue = issue, .provider_id = binding };
}

pub fn getIssueByNumber(app: *App, a: std.mem.Allocator, repo: Repository, number: i64) !?wi.Issue {
    const loc = (try app.store.lookupLocator(a, repo.id, number)) orelse return null;
    if (loc.kind != .work_item) return null;
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.get", wi.GetInput{
        .context = .{
            .actor_id = "kernel",
            .repository_id = repo.id,
            .correlation_id = "lookup",
            .idempotency_key = "lookup",
        },
        .issue_id = loc.object_id,
    });
    return try rpc.fromValue(a, wi.Issue, value);
}

pub fn assignIssue(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, issue: wi.Issue, assignee_ids: []const []const u8) !wi.Issue {
    const ctx = try issueContext(app, a, repo, actor, "issue-assign");
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.assign", wi.AssignInput{
        .context = ctx,
        .issue_id = issue.id,
        .expected_revision = issue.revision,
        .assignee_ids = assignee_ids,
    });
    const updated = try rpc.fromValue(a, wi.Issue, value);
    _ = try app.recordEvent("work_item.assignment_changed.v1", repo.id, "work_item", issue.id, issue.number, actor.id, "{}");
    try app.engine.onAssignment(repo, updated);
    return updated;
}

pub fn commentIssue(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, issue: wi.Issue, body: []const u8) !wi.Comment {
    const ctx = try issueContext(app, a, repo, actor, "issue-comment");
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.comment.create", wi.CommentCreateInput{
        .context = ctx,
        .issue_id = issue.id,
        .author_id = actor.id,
        .body = body,
    });
    const comment = try rpc.fromValue(a, wi.Comment, value);
    _ = try app.recordEvent("work_item.comment_created.v1", repo.id, "work_item", issue.id, issue.number, actor.id, "{}");
    if (actor.kind == .human) app.engine.onClarificationReply(issue.id) catch {};
    return comment;
}

pub fn setIssueState(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, issue: wi.Issue, close_it: bool) !wi.Issue {
    const ctx = try issueContext(app, a, repo, actor, if (close_it) "issue-close" else "issue-reopen");
    const method = if (close_it) "workitems.close" else "workitems.reopen";
    const value = try app.providers.call(a, repo.id, "workitems", method, wi.StateInput{
        .context = ctx,
        .issue_id = issue.id,
        .expected_revision = issue.revision,
    });
    const updated = try rpc.fromValue(a, wi.Issue, value);
    _ = try app.recordEvent(if (close_it) "work_item.closed.v1" else "work_item.reopened.v1", repo.id, "work_item", issue.id, issue.number, actor.id, "{}");
    return updated;
}

pub fn listIssues(app: *App, a: std.mem.Allocator, repo: Repository, actor: Principal, state: ?wi.IssueState) ![]wi.Issue {
    const ctx = try issueContext(app, a, repo, actor, "issue-list");
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.list", wi.ListInput{
        .context = ctx,
        .state = state,
        .limit = 100,
    });
    const list = try rpc.fromValue(a, wi.ListResult, value);
    return list.items;
}

fn listComments(app: *App, a: std.mem.Allocator, repo: Repository, issue: wi.Issue) ![]wi.Comment {
    const value = try app.providers.call(a, repo.id, "workitems", "workitems.comment.list", wi.CommentListInput{
        .context = .{
            .actor_id = "kernel",
            .repository_id = repo.id,
            .correlation_id = "comments",
            .idempotency_key = "comments",
        },
        .issue_id = issue.id,
    });
    const list = try rpc.fromValue(a, wi.CommentListResult, value);
    return list.items;
}

// ---------------------------------------------------------------------------
// Web UI
// ---------------------------------------------------------------------------

fn handleWeb(app: *App, req: *Request, a: std.mem.Allocator, segs: []const []const u8, query: []const u8) !void {
    _ = query;
    const method = req.head.method;
    if (segs.len == 0) return httpd.redirect(req, "/repos");
    if (segs.len == 1 and std.mem.eql(u8, segs[0], "login")) {
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 64 * 1024);
            const login = (try httpd.formValueAlloc(a, body, "login")) orelse "";
            const password = (try httpd.formValueAlloc(a, body, "password")) orelse "";
            const principal = (try app.store.checkPassword(a, login, password)) orelse {
                return httpd.respondHtml(req, try page(a, "Login", "<p>Invalid credentials.</p><a href=\"/login\">Try again</a>", null));
            };
            const session = try app.store.createSession(a, principal.id, 8 * 3600);
            const cookie = try std.fmt.allocPrint(a, "zf_session={s}; Path=/; HttpOnly; SameSite=Lax; Max-Age=28800", .{session});
            try req.respond("", .{ .status = .see_other, .extra_headers = &.{
                .{ .name = "location", .value = "/repos" },
                .{ .name = "set-cookie", .value = cookie },
            } });
            return;
        }
        return httpd.respondHtml(req, try page(a, "Login",
            \\<h1>Sign in</h1>
            \\<form method="post" action="/login">
            \\<label>Login <input name="login" autocomplete="username"></label>
            \\<label>Password <input name="password" type="password" autocomplete="current-password"></label>
            \\<button type="submit">Sign in</button>
            \\</form>
        , null));
    }
    if (segs.len == 1 and std.mem.eql(u8, segs[0], "logout") and method == .POST) {
        return httpd.redirect(req, "/login");
    }

    const principal = try bearerToken(app, a, req);

    if (segs.len == 1 and std.mem.eql(u8, segs[0], "repos")) {
        if (method == .POST) {
            const user = principal orelse return httpd.redirect(req, "/login");
            const body = try httpd.readBody(req, a, 64 * 1024);
            const name = (try httpd.formValueAlloc(a, body, "name")) orelse "";
            const private = (try httpd.formValueAlloc(a, body, "visibility")) orelse "private";
            if (name.len == 0) return httpd.respondText(req, .bad_request, "name required");
            _ = app.createRepository(a, user, name, if (std.mem.eql(u8, private, "public")) .public else .private) catch |err| {
                return httpd.respondHtml(req, try page(a, "Error", try std.fmt.allocPrint(a, "<p>Could not create repository: {s}</p>", .{@errorName(err)}), user));
            };
            return httpd.redirect(req, "/repos");
        }
        var list_html = std.Io.Writer.Allocating.init(a);
        try list_html.writer.writeAll("<h1>Repositories</h1><ul>");
        const repos = try app.store.listRepositories(a);
        for (repos) |repo| {
            if (!canSee(principal, repo)) continue;
            try list_html.writer.print("<li><a href=\"/{s}/{s}\">{s}/{s}</a> <small>{s}</small></li>", .{ repo.owner_login, repo.name, repo.owner_login, repo.name, @tagName(repo.visibility) });
        }
        try list_html.writer.writeAll("</ul>");
        if (principal != null) {
            try list_html.writer.writeAll(
                \\<h2>Create repository</h2>
                \\<form method="post" action="/repos">
                \\<label>Name <input name="name"></label>
                \\<label>Visibility <select name="visibility"><option value="private">private</option><option value="public">public</option></select></label>
                \\<button type="submit">Create</button></form>
            );
        }
        const content = try finishCollecting(a, &list_html);
        return httpd.respondHtml(req, try page(a, "Repositories", content, principal));
    }

    if (segs.len == 2 and std.mem.eql(u8, segs[0], "admin") and std.mem.eql(u8, segs[1], "workers")) {
        const user = principal orelse return httpd.redirect(req, "/login");
        if (!user.is_admin) return httpd.respondText(req, .forbidden, "admin only");
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 64 * 1024);
            const name = (try httpd.formValueAlloc(a, body, "name")) orelse "";
            const role = (try httpd.formValueAlloc(a, body, "role")) orelse "Developer";
            const model = (try httpd.formValueAlloc(a, body, "model")) orelse "unverified";
            const reasoning = (try httpd.formValueAlloc(a, body, "reasoning")) orelse "unverified";
            if (name.len > 0) {
                _ = provisionWorker(app, a, name, role, model, reasoning, 1, "fake") catch |err| {
                    return httpd.respondText(req, .bad_request, @errorName(err));
                };
            }
            return httpd.redirect(req, "/admin/workers");
        }
        var w = std.Io.Writer.Allocating.init(a);
        try w.writer.writeAll("<h1>Virtual workers</h1><table><tr><th>Name</th><th>Role</th><th>Model</th><th>Reasoning</th><th>Enabled</th></tr>");
        const workers = try app.workers.listWorkers(a);
        for (workers) |worker| {
            try w.writer.print("<tr><td>{s}</td><td>{s}</td><td>{s}</td><td>{s}</td><td>{s}</td></tr>", .{ worker.name, worker.role, worker.model, worker.reasoning, if (worker.enabled) "yes" else "no" });
        }
        try w.writer.writeAll(
            \\</table><h2>Provision worker</h2>
            \\<form method="post" action="/admin/workers">
            \\<label>Name <input name="name"></label>
            \\<label>Role <input name="role" value="Developer"></label>
            \\<label>Model <input name="model" value="fake-deterministic"></label>
            \\<label>Reasoning <input name="reasoning" value="none"></label>
            \\<button type="submit">Create</button></form>
        );
        const content = try finishCollecting(a, &w);
        return httpd.respondHtml(req, try page(a, "Workers", content, user));
    }

    if (segs.len < 2) return httpd.respondText(req, .not_found, "not found");
    const repo = repoOr404(app, a, req, segs[0], segs[1]) catch |err| switch (err) {
        error.Responded => return,
        else => return err,
    };

    if (segs.len == 2) {
        // Repository overview / code browser.
        var w = std.Io.Writer.Allocating.init(a);
        try w.writer.print("<h1>{s}/{s}</h1><p>Default branch: <code>{s}</code></p>", .{ repo.owner_login, repo.name, repo.default_branch });
        const log = git.log(app.io, a, repo.storage_path, "HEAD", 20) catch "";
        try w.writer.writeAll("<h2>Recent commits</h2><pre>");
        try hu.htmlEscape(&w.writer, log);
        try w.writer.writeAll("</pre><h2>Tree</h2><pre>");
        const tree = git.lsTree(app.io, a, repo.storage_path, "HEAD") catch "";
        try hu.htmlEscape(&w.writer, tree);
        try w.writer.print("</pre><p><a href=\"/{s}/{s}/issues\">Issues</a> · <a href=\"/{s}/{s}/pulls\">Pull requests</a></p>", .{ repo.owner_login, repo.name, repo.owner_login, repo.name });
        const content = try finishCollecting(a, &w);
        return httpd.respondHtml(req, try page(a, repo.name, content, principal));
    }

    if (std.mem.eql(u8, segs[2], "issues")) {
        return handleWebIssues(app, req, a, repo, principal, segs[3..]);
    }
    if (std.mem.eql(u8, segs[2], "pulls")) {
        return handleWebPulls(app, req, a, repo, principal, segs[3..]);
    }
    return httpd.respondText(req, .not_found, "not found");
}

fn handleWebIssues(app: *App, req: *Request, a: std.mem.Allocator, repo: Repository, principal: ?Principal, rest: []const []const u8) !void {
    const method = req.head.method;
    const user = principal orelse return httpd.redirect(req, "/login");
    if (rest.len == 0) {
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 256 * 1024);
            const title = (try httpd.formValueAlloc(a, body, "title")) orelse "";
            const text = (try httpd.formValueAlloc(a, body, "body")) orelse "";
            if (title.len == 0) return httpd.respondText(req, .bad_request, "title required");
            const created = try createIssue(app, a, repo, user, title, text);
            const assignee = try httpd.formValueAlloc(a, body, "assignee");
            if (assignee) |login| {
                if (login.len > 0) {
                    if (try app.store.findPrincipalByLogin(a, login)) |assignee_principal| {
                        const ids = [_][]const u8{assignee_principal.id};
                        _ = try assignIssue(app, a, repo, user, created.issue, &ids);
                    }
                }
            }
            return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/issues/{d}", .{ repo.owner_login, repo.name, created.issue.number }));
        }
        const issues = try listIssues(app, a, repo, user, null);
        var w = std.Io.Writer.Allocating.init(a);
        try w.writer.writeAll("<h1>Issues</h1><ul>");
        for (issues) |issue| {
            try w.writer.print("<li><a href=\"/{s}/{s}/issues/{d}\">#{d} {s}</a> <small>{s}</small></li>", .{ repo.owner_login, repo.name, issue.number, issue.number, issue.title, @tagName(issue.state) });
        }
        try w.writer.writeAll(
            \\</ul><h2>New issue</h2>
            \\<form method="post">
            \\<label>Title <input name="title"></label>
            \\<label>Assignee (login, optional) <input name="assignee"></label>
            \\<label>Body <textarea name="body" rows="8" cols="60"></textarea></label>
            \\<button type="submit">Create issue</button></form>
        );
        const content = try finishCollecting(a, &w);
        return httpd.respondHtml(req, try page(a, "Issues", content, principal));
    }
    const number = std.fmt.parseInt(i64, rest[0], 10) catch return httpd.respondText(req, .not_found, "not found");
    const issue = (getIssueByNumber(app, a, repo, number) catch {
        return httpd.respondText(req, .service_unavailable, "issue provider unavailable");
    }) orelse return httpd.respondText(req, .not_found, "issue not found");

    if (rest.len >= 2 and std.mem.eql(u8, rest[1], "comments") and method == .POST) {
        const body = try httpd.readBody(req, a, 256 * 1024);
        const text = (try httpd.formValueAlloc(a, body, "body")) orelse "";
        _ = try commentIssue(app, a, repo, user, issue, text);
        return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/issues/{d}", .{ repo.owner_login, repo.name, number }));
    }
    if (rest.len >= 2 and std.mem.eql(u8, rest[1], "assign") and method == .POST) {
        const body = try httpd.readBody(req, a, 64 * 1024);
        const login = (try httpd.formValueAlloc(a, body, "assignee")) orelse "";
        if (try app.store.findPrincipalByLogin(a, login)) |target| {
            const ids = [_][]const u8{target.id};
            _ = try assignIssue(app, a, repo, user, issue, &ids);
        }
        return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/issues/{d}", .{ repo.owner_login, repo.name, number }));
    }
    if (rest.len >= 2 and std.mem.eql(u8, rest[1], "close") and method == .POST) {
        _ = try setIssueState(app, a, repo, user, issue, true);
        return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/issues/{d}", .{ repo.owner_login, repo.name, number }));
    }

    const comments = try listComments(app, a, repo, issue);
    var w = std.Io.Writer.Allocating.init(a);
    try w.writer.print("<h1>#{d} {s}</h1><p>State: <b>{s}</b> · revision {d}</p><pre>", .{ issue.number, issue.title, @tagName(issue.state), issue.revision });
    try hu.htmlEscape(&w.writer, issue.body);
    try w.writer.writeAll("</pre><p>Assignees: ");
    for (issue.assignee_ids) |aid| {
        const p = try app.store.getPrincipal(a, aid);
        try w.writer.print("<code>{s}</code> ", .{if (p) |x| x.login else aid});
    }
    try w.writer.writeAll("</p><h2>Comments</h2>");
    for (comments) |c| {
        const p = try app.store.getPrincipal(a, c.author_id);
        try w.writer.print("<article><b>{s}</b> <small>{s}</small><pre>", .{ if (p) |x| x.login else c.author_id, c.created_at });
        try hu.htmlEscape(&w.writer, c.body);
        try w.writer.writeAll("</pre></article>");
    }
    try w.writer.print(
        \\<h2>Comment</h2><form method="post" action="/{s}/{s}/issues/{d}/comments"><textarea name="body" rows="4" cols="60"></textarea><button>Post</button></form>
        \\<h2>Assign</h2><form method="post" action="/{s}/{s}/issues/{d}/assign"><input name="assignee" placeholder="atlas"><button>Assign</button></form>
        \\<form method="post" action="/{s}/{s}/issues/{d}/close"><button>Close issue</button></form>
    , .{ repo.owner_login, repo.name, number, repo.owner_login, repo.name, number, repo.owner_login, repo.name, number });
    const content = try finishCollecting(a, &w);
    return httpd.respondHtml(req, try page(a, issue.title, content, principal));
}

fn handleWebPulls(app: *App, req: *Request, a: std.mem.Allocator, repo: Repository, principal: ?Principal, rest: []const []const u8) !void {
    const method = req.head.method;
    const user = principal orelse return httpd.redirect(req, "/login");
    if (rest.len == 0) {
        const prs = try app.prs.list(a, repo.id);
        var w = std.Io.Writer.Allocating.init(a);
        try w.writer.writeAll("<h1>Pull requests</h1><ul>");
        for (prs) |pr| {
            try w.writer.print("<li><a href=\"/{s}/{s}/pulls/{d}\">#{d} {s}</a> <small>{s}</small></li>", .{ repo.owner_login, repo.name, pr.number, pr.number, pr.title, @tagName(pr.state) });
        }
        try w.writer.writeAll("</ul>");
        const content = try finishCollecting(a, &w);
        return httpd.respondHtml(req, try page(a, "Pull requests", content, principal));
    }
    const number = std.fmt.parseInt(i64, rest[0], 10) catch return httpd.respondText(req, .not_found, "not found");
    const pr = (try app.prs.getByNumber(a, repo.id, number)) orelse return httpd.respondText(req, .not_found, "pull request not found");

    if (rest.len >= 2 and std.mem.eql(u8, rest[1], "review") and method == .POST) {
        const body = try httpd.readBody(req, a, 256 * 1024);
        const state_s = (try httpd.formValueAlloc(a, body, "state")) orelse "commented";
        const text = (try httpd.formValueAlloc(a, body, "body")) orelse "";
        const path = (try httpd.formValueAlloc(a, body, "path")) orelse "";
        const line_s = (try httpd.formValueAlloc(a, body, "line")) orelse "0";
        const state: ReviewState = if (std.mem.eql(u8, state_s, "approved")) .approved else if (std.mem.eql(u8, state_s, "changes_requested")) .changes_requested else .commented;
        _ = try app.prs.addReview(a, pr.id, user.id, state, text, pr.head_sha);
        if (path.len > 0) {
            _ = try app.prs.addReviewComment(a, pr.id, user.id, path, std.fmt.parseInt(i64, line_s, 10) catch 0, "new", text, pr.head_sha);
        }
        _ = try app.recordEvent("pull_request.review_submitted.v1", repo.id, "pull_request", pr.id, pr.number, user.id, "{}");
        if (state == .changes_requested) try app.engine.onChangesRequested(pr);
        return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/pulls/{d}", .{ repo.owner_login, repo.name, number }));
    }
    if (rest.len >= 2 and std.mem.eql(u8, rest[1], "merge") and method == .POST) {
        const merged = merge_mod.merge(app, a, repo, pr, user) catch |err| {
            return httpd.respondText(req, .conflict, try std.fmt.allocPrint(a, "merge refused: {s}", .{@errorName(err)}));
        };
        try app.engine.onPrMerged(merged);
        return httpd.redirect(req, try std.fmt.allocPrint(a, "/{s}/{s}/pulls/{d}", .{ repo.owner_login, repo.name, number }));
    }

    const reviews = try app.prs.listReviews(a, pr.id);
    const rcomments = try app.prs.listReviewComments(a, pr.id);
    const diff = git.run(app.io, a, &.{ "git", "diff", "--no-color", try std.fmt.allocPrint(a, "{s}...{s}", .{ pr.base_sha, pr.head_sha }) }, repo.storage_path, null) catch null;
    var w = std.Io.Writer.Allocating.init(a);
    try w.writer.print("<h1>#{d} {s}</h1><p>State <b>{s}</b> · <code>{s}</code> → <code>{s}</code></p><pre>", .{ pr.number, pr.title, @tagName(pr.state), pr.base_ref, pr.head_ref });
    try hu.htmlEscape(&w.writer, pr.body);
    try w.writer.writeAll("</pre><h2>Diff</h2><pre>");
    if (diff) |d| {
        defer a.free(d.stdout);
        defer a.free(d.stderr);
        try hu.htmlEscape(&w.writer, d.stdout);
    }
    try w.writer.writeAll("</pre><h2>Reviews</h2>");
    for (reviews) |r| {
        const p = try app.store.getPrincipal(a, r.reviewer_id);
        try w.writer.print("<article><b>{s}</b> <i>{s}</i> <small>{s}</small><pre>", .{ if (p) |x| x.login else r.reviewer_id, @tagName(r.state), r.head_sha[0..@min(r.head_sha.len, 12)] });
        try hu.htmlEscape(&w.writer, r.body);
        try w.writer.writeAll("</pre></article>");
    }
    try w.writer.writeAll("<h2>Inline comments</h2>");
    for (rcomments) |c| {
        try w.writer.print("<div>{s}:{d} {s}{s}</div>", .{ c.path, c.line, if (c.outdated) "[outdated] " else "", c.body });
    }
    try w.writer.print(
        \\<h2>Review</h2><form method="post" action="/{s}/{s}/pulls/{d}/review">
        \\<select name="state"><option value="approved">approved</option><option value="changes_requested">changes requested</option><option value="commented">commented</option></select>
        \\<input name="path" placeholder="inline path (optional)"><input name="line" placeholder="line">
        \\<textarea name="body" rows="4" cols="60"></textarea><button>Submit review</button></form>
        \\<h2>Merge</h2><form method="post" action="/{s}/{s}/pulls/{d}/merge"><button>Merge (human authority)</button></form>
    , .{ repo.owner_login, repo.name, number, repo.owner_login, repo.name, number });
    const content = try finishCollecting(a, &w);
    return httpd.respondHtml(req, try page(a, pr.title, content, principal));
}

fn finishCollecting(a: std.mem.Allocator, w: *std.Io.Writer.Allocating) ![]u8 {
    var list = w.toArrayList();
    return list.toOwnedSlice(a);
}

fn page(a: std.mem.Allocator, title: []const u8, body_html: []const u8, principal: ?Principal) ![]u8 {
    var w = std.Io.Writer.Allocating.init(a);
    try w.writer.writeAll("<!doctype html><html><head><meta charset=\"utf-8\"><title>");
    try hu.htmlEscape(&w.writer, title);
    try w.writer.writeAll(
        \\</title><link rel="stylesheet" href="/assets/zigforge-web.css"><style>
        \\/* Shared --zf-* tokens (canonical source: web/src/tokens.css). Applied
        \\   incrementally to server-rendered pages per docs/UI_STYLE_GUIDE.md. */
        \\:root{--zf-color-canvas:#f6f7f9;--zf-color-surface:#fff;--zf-color-border:#d0d7de;--zf-color-text:#1f2328;--zf-color-text-muted:#59636e;--zf-color-accent:#0969da;--zf-color-success:#1a7f37;--zf-color-warning:#9a6700;--zf-color-danger:#cf222e;--zf-space-1:.25rem;--zf-space-2:.5rem;--zf-space-3:.75rem;--zf-space-4:1rem;--zf-font-sans:system-ui,-apple-system,"Segoe UI",sans-serif;--zf-font-mono:ui-monospace,Menlo,monospace;--zf-font-size-base:.875rem;--zf-radius-sm:3px;--zf-radius-md:6px}
        \\@media (prefers-color-scheme:dark){:root{--zf-color-canvas:#161a1f;--zf-color-surface:#1f242b;--zf-color-border:#3b424b;--zf-color-text:#e6edf3;--zf-color-text-muted:#9aa4ae;--zf-color-accent:#4b9bff;--zf-color-success:#3fb950;--zf-color-warning:#d29922;--zf-color-danger:#ff7b72}}
        \\body{font-family:var(--zf-font-sans);font-size:var(--zf-font-size-base);background:var(--zf-color-canvas);color:var(--zf-color-text);max-width:70rem;margin:var(--zf-space-4) auto;padding:0 var(--zf-space-4)}
        \\a{color:var(--zf-color-accent)}
        \\nav{border-bottom:1px solid var(--zf-color-border);padding-bottom:var(--zf-space-2);margin-bottom:var(--zf-space-4)}
        \\pre{background:var(--zf-color-surface);border:1px solid var(--zf-color-border);border-radius:var(--zf-radius-sm);padding:var(--zf-space-3);overflow:auto;font-family:var(--zf-font-mono)}
        \\code{background:var(--zf-color-surface);border-radius:var(--zf-radius-sm);padding:0 var(--zf-space-1);font-family:var(--zf-font-mono)}
        \\input,textarea,select{display:block;margin:var(--zf-space-1) 0 var(--zf-space-3);font:inherit;padding:var(--zf-space-1) var(--zf-space-2);border:1px solid var(--zf-color-border);border-radius:var(--zf-radius-sm);background:var(--zf-color-surface);color:inherit}
        \\button{font:inherit;padding:var(--zf-space-1) var(--zf-space-3);border:1px solid var(--zf-color-border);border-radius:var(--zf-radius-sm);background:var(--zf-color-surface);color:inherit;cursor:pointer}
        \\button:hover{border-color:var(--zf-color-accent)}
        \\label{font-weight:600}
        \\article{border-left:3px solid var(--zf-color-border);padding-left:var(--zf-space-3);margin:var(--zf-space-3) 0}
        \\table{border-collapse:collapse}td,th{border:1px solid var(--zf-color-border);padding:var(--zf-space-1) var(--zf-space-2)}
        \\</style></head><body><nav><a href="/repos">Repositories</a>
    );
    if (principal) |p| {
        try w.writer.print(" · <b>", .{});
        try hu.htmlEscape(&w.writer, p.login);
        try w.writer.writeAll("</b>");
        if (p.is_admin) try w.writer.writeAll(" · <a href=\"/admin/workers\">Workers</a>");
    } else {
        try w.writer.writeAll(" · <a href=\"/login\">Sign in</a>");
    }
    try w.writer.writeAll("</nav>");
    try w.writer.writeAll(body_html);
    try w.writer.writeAll("<script type=\"module\" src=\"/assets/zigforge-ui.js\"></script></body></html>");
    return finishCollecting(a, &w);
}

// ---------------------------------------------------------------------------
// REST API
// ---------------------------------------------------------------------------

fn handleApi(app: *App, req: *Request, a: std.mem.Allocator, segs: []const []const u8, query: []const u8) !void {
    const method = req.head.method;
    // /api/v1/...
    if (segs.len >= 3 and std.mem.eql(u8, segs[1], "v1")) {
        if (segs.len == 3 and std.mem.eql(u8, segs[2], "version")) {
            return httpd.respondJson(req, a, .ok, .{ .version = "0.0.1", .name = "Zig Forge", .compatibility = "no Forgejo parity claim" });
        }
        if (segs.len == 3 and std.mem.eql(u8, segs[2], "user")) {
            const user = requireUser(app, a, req) catch return httpd.respondText(req, .unauthorized, "authentication required");
            return httpd.respondJson(req, a, .ok, user);
        }
        if (segs.len == 4 and std.mem.eql(u8, segs[2], "user") and std.mem.eql(u8, segs[3], "repos")) {
            const user = requireUser(app, a, req) catch return httpd.respondText(req, .unauthorized, "authentication required");
            if (method == .POST) {
                const body = try httpd.readBody(req, a, 1024 * 1024);
                const input = std.json.parseFromSliceLeaky(struct { name: []const u8, private: bool = true }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
                const repo = app.createRepository(a, user, input.name, if (input.private) .private else .public) catch |err| {
                    return httpd.respondJson(req, a, .conflict, .{ .message = @errorName(err) });
                };
                return httpd.respondJson(req, a, .created, .{ .id = repo.id, .name = repo.name, .owner = repo.owner_login, .private = repo.visibility == .private, .default_branch = repo.default_branch });
            }
            const repos = try app.store.listRepositories(a);
            var visible = std.ArrayList(Repository).empty;
            for (repos) |r| if (canSee(user, r)) try visible.append(a, r);
            return httpd.respondJson(req, a, .ok, visible.items);
        }
        if (segs.len >= 5 and std.mem.eql(u8, segs[2], "repos")) {
            const repo = repoOr404(app, a, req, segs[3], segs[4]) catch |err| switch (err) {
                error.Responded => return,
                else => return err,
            };
            if (segs.len == 5) {
                return httpd.respondJson(req, a, .ok, .{ .id = repo.id, .name = repo.name, .owner = repo.owner_login, .private = repo.visibility == .private, .default_branch = repo.default_branch, .protected_main = repo.protected_main });
            }
            if (std.mem.eql(u8, segs[5], "issues")) {
                return handleApiIssues(app, req, a, repo, segs[6..], query);
            }
            if (std.mem.eql(u8, segs[5], "pulls")) {
                return handleApiPulls(app, req, a, repo, segs[6..]);
            }
            return httpd.respondText(req, .not_found, "not found");
        }
        return httpd.respondText(req, .not_found, "not found");
    }

    // /api/zigforge/v1/...
    if (segs.len >= 4 and std.mem.eql(u8, segs[1], "zigforge") and std.mem.eql(u8, segs[2], "v1")) {
        const user = requireUser(app, a, req) catch return httpd.respondText(req, .unauthorized, "authentication required");
        if (std.mem.eql(u8, segs[3], "workers")) {
            if (method == .POST) {
                if (!user.is_admin) return httpd.respondText(req, .forbidden, "admin only");
                const body = try httpd.readBody(req, a, 1024 * 1024);
                const input = std.json.parseFromSliceLeaky(struct {
                    name: []const u8,
                    role: []const u8 = "Developer",
                    model: []const u8 = "unverified",
                    reasoning: []const u8 = "unverified",
                    max_concurrent: i64 = 1,
                    runtime: []const u8 = "fake",
                }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
                const w = provisionWorker(app, a, input.name, input.role, input.model, input.reasoning, input.max_concurrent, input.runtime) catch |err| {
                    return httpd.respondJson(req, a, .conflict, .{ .message = @errorName(err) });
                };
                return httpd.respondJson(req, a, .created, w);
            }
            return httpd.respondJson(req, a, .ok, try app.workers.listWorkers(a));
        }
        if (std.mem.eql(u8, segs[3], "assignments")) {
            return httpd.respondJson(req, a, .ok, try app.workers.listAssignments(a));
        }
        if (std.mem.eql(u8, segs[3], "repos") and segs.len >= 9 and std.mem.eql(u8, segs[6], "providers")) {
            const repo = repoOr404(app, a, req, segs[4], segs[5]) catch |err| switch (err) {
                error.Responded => return,
                else => return err,
            };
            return handleProviderAdmin(app, req, a, repo, user, segs[7], segs[8]);
        }
    }
    return httpd.respondText(req, .not_found, "not found");
}

pub fn provisionWorker(app: *App, a: std.mem.Allocator, name: []const u8, role: []const u8, model: []const u8, reasoning: []const u8, max_concurrent: i64, runtime: []const u8) !@import("../workers/store.zig").Worker {
    if (try app.store.findPrincipalByLogin(a, name)) |_| return error.NameExists;
    const principal = try app.store.createPrincipal(a, .worker, name, name, false, null);
    const w = try app.workers.createWorker(a, principal.id, name, role, model, reasoning, "implementation,testing", max_concurrent, runtime);
    _ = try app.store.appendEvent("worker.provisioned.v1", null, "worker", w.id, null, principal.id, "{}");
    return w;
}

fn handleApiIssues(app: *App, req: *Request, a: std.mem.Allocator, repo: Repository, rest: []const []const u8, query: []const u8) !void {
    const user = requireUser(app, a, req) catch return httpd.respondText(req, .unauthorized, "authentication required");
    const method = req.head.method;
    if (rest.len == 0) {
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 1024 * 1024);
            const input = std.json.parseFromSliceLeaky(struct {
                title: []const u8,
                body: []const u8 = "",
                assignees: []const []const u8 = &.{},
            }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
            const created = try createIssue(app, a, repo, user, input.title, input.body);
            var issue = created.issue;
            if (input.assignees.len > 0) {
                var ids = std.ArrayList([]const u8).empty;
                for (input.assignees) |login| {
                    if (try app.store.findPrincipalByLogin(a, login)) |p| try ids.append(a, p.id);
                }
                if (ids.items.len > 0) issue = try assignIssue(app, a, repo, user, issue, ids.items);
            }
            return httpd.respondJson(req, a, .created, issue);
        }
        const state: ?wi.IssueState = if (try queryValue(a, query, "state")) |s| std.meta.stringToEnum(wi.IssueState, s) else null;
        return httpd.respondJson(req, a, .ok, try listIssues(app, a, repo, user, state));
    }
    const number = std.fmt.parseInt(i64, rest[0], 10) catch return httpd.respondText(req, .not_found, "not found");
    const issue = (getIssueByNumber(app, a, repo, number) catch {
        return httpd.respondText(req, .service_unavailable, "issue provider unavailable");
    }) orelse return httpd.respondText(req, .not_found, "issue not found");
    if (rest.len == 1) {
        if (method == .PATCH) {
            const body = try httpd.readBody(req, a, 1024 * 1024);
            const input = std.json.parseFromSliceLeaky(struct { title: ?[]const u8 = null, body: ?[]const u8 = null }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
            const ctx = try issueContext(app, a, repo, user, "issue-update");
            const value = try app.providers.call(a, repo.id, "workitems", "workitems.update", wi.UpdateInput{
                .context = ctx,
                .issue_id = issue.id,
                .expected_revision = issue.revision,
                .title = input.title,
                .body = input.body,
            });
            const updated = try rpc.fromValue(a, wi.Issue, value);
            _ = try app.recordEvent("work_item.updated.v1", repo.id, "work_item", issue.id, issue.number, user.id, "{}");
            return httpd.respondJson(req, a, .ok, updated);
        }
        return httpd.respondJson(req, a, .ok, issue);
    }
    if (std.mem.eql(u8, rest[1], "comments")) {
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 1024 * 1024);
            const input = std.json.parseFromSliceLeaky(struct { body: []const u8 }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
            return httpd.respondJson(req, a, .created, try commentIssue(app, a, repo, user, issue, input.body));
        }
        return httpd.respondJson(req, a, .ok, try listComments(app, a, repo, issue));
    }
    if (std.mem.eql(u8, rest[1], "assignees") and method == .POST) {
        const body = try httpd.readBody(req, a, 1024 * 1024);
        const input = std.json.parseFromSliceLeaky(struct { assignees: []const []const u8 }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
        var ids = std.ArrayList([]const u8).empty;
        for (input.assignees) |login| {
            if (try app.store.findPrincipalByLogin(a, login)) |p| try ids.append(a, p.id);
        }
        return httpd.respondJson(req, a, .ok, try assignIssue(app, a, repo, user, issue, ids.items));
    }
    if (std.mem.eql(u8, rest[1], "close") and method == .POST) {
        return httpd.respondJson(req, a, .ok, try setIssueState(app, a, repo, user, issue, true));
    }
    return httpd.respondText(req, .not_found, "not found");
}

fn handleApiPulls(app: *App, req: *Request, a: std.mem.Allocator, repo: Repository, rest: []const []const u8) !void {
    const user = requireUser(app, a, req) catch return httpd.respondText(req, .unauthorized, "authentication required");
    const method = req.head.method;
    if (rest.len == 0) {
        return httpd.respondJson(req, a, .ok, try app.prs.list(a, repo.id));
    }
    const number = std.fmt.parseInt(i64, rest[0], 10) catch return httpd.respondText(req, .not_found, "not found");
    const pr = (try app.prs.getByNumber(a, repo.id, number)) orelse return httpd.respondText(req, .not_found, "pull request not found");
    if (rest.len == 1) return httpd.respondJson(req, a, .ok, pr);
    if (std.mem.eql(u8, rest[1], "diff")) {
        const out = try git.run(app.io, a, &.{ "git", "diff", "--no-color", try std.fmt.allocPrint(a, "{s}...{s}", .{ pr.base_sha, pr.head_sha }) }, repo.storage_path, null);
        defer a.free(out.stdout);
        defer a.free(out.stderr);
        return httpd.respondText(req, .ok, out.stdout);
    }
    if (std.mem.eql(u8, rest[1], "reviews")) {
        if (method == .POST) {
            const body = try httpd.readBody(req, a, 1024 * 1024);
            const input = std.json.parseFromSliceLeaky(struct { state: []const u8, body: []const u8 = "", path: ?[]const u8 = null, line: i64 = 0 }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
            const state: ReviewState = if (std.mem.eql(u8, input.state, "approved")) .approved else if (std.mem.eql(u8, input.state, "changes_requested")) .changes_requested else .commented;
            const review = try app.prs.addReview(a, pr.id, user.id, state, input.body, pr.head_sha);
            if (input.path) |path| _ = try app.prs.addReviewComment(a, pr.id, user.id, path, input.line, "new", input.body, pr.head_sha);
            if (state == .changes_requested) try app.engine.onChangesRequested(pr);
            return httpd.respondJson(req, a, .created, review);
        }
        return httpd.respondJson(req, a, .ok, try app.prs.listReviews(a, pr.id));
    }
    if (std.mem.eql(u8, rest[1], "merge") and method == .POST) {
        const merged = merge_mod.merge(app, a, repo, pr, user) catch |err| {
            return httpd.respondJson(req, a, .conflict, .{ .message = @errorName(err) });
        };
        try app.engine.onPrMerged(merged);
        return httpd.respondJson(req, a, .ok, merged);
    }
    return httpd.respondText(req, .not_found, "not found");
}

fn handleProviderAdmin(app: *App, req: *Request, a: std.mem.Allocator, repo: Repository, actor: Principal, capability: []const u8, operation: []const u8) !void {
    const ctx = try issueContext(app, a, repo, actor, "provider-admin");
    if (std.mem.eql(u8, operation, "export")) {
        const value = try app.providers.call(a, repo.id, capability, "workitems.export", .{ .context = ctx });
        return httpd.respondJson(req, a, .ok, value);
    }
    if (std.mem.eql(u8, operation, "import")) {
        if (req.head.method != .POST) return httpd.respondText(req, .method_not_allowed, "POST required");
        const body = try httpd.readBody(req, a, 64 * 1024 * 1024);
        const input = std.json.parseFromSliceLeaky(struct { document: std.json.Value }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
        const doc = try rpc.fromValue(a, wi.ExportDocument, input.document);
        const value = try app.providers.call(a, repo.id, capability, "workitems.import", .{ .context = ctx, .document = doc });
        for (doc.issues) |issue| {
            try app.store.seedNumber(repo.id, issue.number);
            if ((try app.store.lookupLocator(a, repo.id, issue.number)) == null) {
                const binding = try app.providers.bindingId(a, repo.id, capability);
                try app.store.insertLocator(repo.id, issue.number, .work_item, issue.id, binding);
            }
        }
        return httpd.respondJson(req, a, .ok, value);
    }
    if (std.mem.eql(u8, operation, "bind")) {
        if (req.head.method != .POST) return httpd.respondText(req, .method_not_allowed, "POST required");
        if (!actor.is_admin) return httpd.respondText(req, .forbidden, "admin only");
        const body = try httpd.readBody(req, a, 1024 * 1024);
        const input = std.json.parseFromSliceLeaky(struct { provider: []const u8 }, a, body, .{ .ignore_unknown_fields = true }) catch return httpd.respondText(req, .bad_request, "invalid json");
        const scope = try std.fmt.allocPrint(a, "repo:{s}", .{repo.id});
        try app.store.setBinding(scope, capability, input.provider);
        return httpd.respondJson(req, a, .ok, .{ .scope = scope, .capability = capability, .provider = input.provider });
    }
    return httpd.respondText(req, .not_found, "unknown provider operation");
}
