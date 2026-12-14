//! MCP Streamable HTTP gateway (JSON-RPC 2.0 over POST /mcp).
//!
//! This gateway contains no domain logic: each tool is a thin call into the
//! same kernel functions used by the REST API and UI, under the authenticated
//! forge identity. Tool registration is dynamic: kernel tools plus tools
//! declared by installed component manifests.
//!
//! Authentication is a scoped forge bearer token. OAuth 2.1 delegated user
//! authorization is a future adapter: the gateway only consumes an
//! authenticated Principal, so an OAuth verifier can be added at this
//! boundary without changing tool implementations.

const std = @import("std");
const App = @import("app.zig").App;
const Store = @import("store.zig");
const Principal = Store.Principal;
const routes = @import("routes.zig");
const prc = @import("../contracts/pullrequests.zig");
const merge_mod = @import("merge.zig");
const Manifest = @import("manifest.zig").Manifest;
const git = @import("../infra/git.zig");
const rpc = @import("../infra/rpc.zig");

pub const protocol_version = "2025-06-18";

const Tool = struct {
    name: []const u8,
    description: []const u8,
    schema: []const u8,
    kind: enum { kernel, component },
    component_id: []const u8 = "",
};

const kernel_tools = [_]Tool{
    .{ .name = "repo_list", .description = "List repositories visible to the caller.", .schema = "{\"type\":\"object\",\"properties\":{}}", .kind = .kernel },
    .{ .name = "repo_get", .description = "Get one repository by owner and name.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"name\":{\"type\":\"string\"}},\"required\":[\"owner\",\"name\"]}", .kind = .kernel },
    .{ .name = "issue_list", .description = "List issues in a repository.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"state\":{\"type\":\"string\",\"enum\":[\"open\",\"closed\"]}},\"required\":[\"owner\",\"repo\"]}", .kind = .kernel },
    .{ .name = "issue_get", .description = "Get an issue by repository and number.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "issue_create", .description = "Create an issue.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"title\":{\"type\":\"string\"},\"body\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\",\"title\"]}", .kind = .kernel },
    .{ .name = "issue_comment", .description = "Comment on an issue.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"},\"body\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\",\"number\",\"body\"]}", .kind = .kernel },
    .{ .name = "issue_assign", .description = "Assign an issue to logins (humans or virtual workers).", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"},\"assignees\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}}},\"required\":[\"owner\",\"repo\",\"number\",\"assignees\"]}", .kind = .kernel },
    .{ .name = "issue_close", .description = "Close an issue.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "pull_list", .description = "List pull requests in a repository.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\"]}", .kind = .kernel },
    .{ .name = "pull_get", .description = "Get a pull request by number.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "pull_merge", .description = "Merge a pull request as the authenticated human (policy enforced).", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "worker_list", .description = "List virtual workers.", .schema = "{\"type\":\"object\",\"properties\":{}}", .kind = .kernel },
    .{ .name = "worker_create", .description = "Provision a virtual worker (admin only).", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"role\":{\"type\":\"string\"},\"model\":{\"type\":\"string\"},\"reasoning\":{\"type\":\"string\"},\"max_concurrent\":{\"type\":\"integer\"}},\"required\":[\"name\"]}", .kind = .kernel },
    .{ .name = "assignment_list", .description = "List worker assignments and states.", .schema = "{\"type\":\"object\",\"properties\":{}}", .kind = .kernel },
    .{ .name = "repo_branches", .description = "List branches of a repository.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\"]}", .kind = .kernel },
    .{ .name = "repo_tree", .description = "List files at a ref.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"ref\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\"]}", .kind = .kernel },
    .{ .name = "repo_file", .description = "Read a file at a ref (text, bounded).", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"ref\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\",\"path\"]}", .kind = .kernel },
    .{ .name = "issue_edit", .description = "Edit an issue title or body.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"},\"title\":{\"type\":\"string\"},\"body\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "pull_diff", .description = "Get the unified diff of a pull request.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "pull_reviews", .description = "List reviews of a pull request.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\"]}", .kind = .kernel },
    .{ .name = "pull_review_submit", .description = "Submit a PR review (approved, changes_requested, commented) with optional inline comment.", .schema = "{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"number\":{\"type\":\"integer\"},\"state\":{\"type\":\"string\"},\"body\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"line\":{\"type\":\"integer\"}},\"required\":[\"owner\",\"repo\",\"number\",\"state\"]}", .kind = .kernel },
    .{ .name = "worker_update", .description = "Enable or disable a worker (admin only).", .schema = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"enabled\":{\"type\":\"boolean\"}},\"required\":[\"name\",\"enabled\"]}", .kind = .kernel },
    .{ .name = "assignment_turns", .description = "Execution history (turns) for an assignment.", .schema = "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"}},\"required\":[\"id\"]}", .kind = .kernel },
    .{ .name = "assignment_cancel", .description = "Cancel an assignment (fences publication).", .schema = "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"}},\"required\":[\"id\"]}", .kind = .kernel },
    .{ .name = "assignment_retry", .description = "Requeue a blocked or cancelled assignment.", .schema = "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"}},\"required\":[\"id\"]}", .kind = .kernel },

};

const Request = std.http.Server.Request;

pub fn handle(app: *App, req: *Request, a: std.mem.Allocator, principal: Principal) !void {
    if (req.head.method != .POST) {
        // Streamable HTTP: no server-initiated stream in this implementation.
        if (req.head.method == .DELETE) return req.respond("", .{ .status = .no_content });
        return req.respond("method not allowed", .{ .status = .method_not_allowed, .extra_headers = &.{.{ .name = "allow", .value = "POST, DELETE" }} });
    }
    const body = try @import("httpd.zig").readBody(req, a, 4 * 1024 * 1024);
    const value = std.json.parseFromSliceLeaky(std.json.Value, a, body, .{ .allocate = .alloc_always }) catch {
        return respondError(req, a, null, -32700, "parse error");
    };
    if (value != .object) return respondError(req, a, null, -32600, "invalid request");
    const obj = value.object;
    const id: ?std.json.Value = obj.get("id");
    const method = if (obj.get("method")) |m| (if (m == .string) m.string else "") else "";
    const params = obj.get("params");

    if (std.mem.eql(u8, method, "initialize")) {
        const client_name = clientName(a, params);
        try app.store.audit(principal.id, "mcp.initialize", null, null, "allow", client_name);
        return respondResult(req, a, id, .{ .object = try initResult(a) });
    }
    if (std.mem.eql(u8, method, "notifications/initialized") or std.mem.startsWith(u8, method, "notifications/")) {
        return req.respond("", .{ .status = .accepted });
    }
    if (std.mem.eql(u8, method, "ping")) return respondResult(req, a, id, .{ .object = emptyObject() });
    if (std.mem.eql(u8, method, "tools/list")) {
        return respondResult(req, a, id, .{ .object = try toolsList(a, app) });
    }
    if (std.mem.eql(u8, method, "tools/call")) {
        const p = params orelse return respondError(req, a, id, -32602, "missing params");
        if (p != .object) return respondError(req, a, id, -32602, "params must be an object");
        const tool_name = if (p.object.get("name")) |n| (if (n == .string) n.string else "") else "";
        const arguments = p.object.get("arguments") orelse std.json.Value{ .object = emptyObject() };
        return callTool(app, req, a, principal, id, tool_name, arguments);
    }
    return respondError(req, a, id, -32601, "method not found");
}

fn clientName(a: std.mem.Allocator, params: ?std.json.Value) []const u8 {
    _ = a;
    if (params) |p| if (p == .object) {
        if (p.object.get("clientInfo")) |ci| if (ci == .object) {
            if (ci.object.get("name")) |n| if (n == .string) return n.string;
        };
    };
    return "unknown-mcp-client";
}

fn emptyObject() std.json.ObjectMap {
    return std.json.ObjectMap.empty;
}

fn initResult(a: std.mem.Allocator) !std.json.ObjectMap {
    var result = std.json.ObjectMap.empty;
    try result.put(a, "protocolVersion", .{ .string = protocol_version });
    var caps = std.json.ObjectMap.empty;
    var tools = std.json.ObjectMap.empty;
    try tools.put(a, "listChanged", .{ .bool = false });
    try caps.put(a, "tools", .{ .object = tools });
    try result.put(a, "capabilities", .{ .object = caps });
    var server = std.json.ObjectMap.empty;
    try server.put(a, "name", .{ .string = "zigforge-mcp" });
    try server.put(a, "version", .{ .string = "0.1.0" });
    try result.put(a, "serverInfo", .{ .object = server });
    try result.put(a, "instructions", .{ .string = "ZigForge MCP gateway. All operations run as the authenticated forge user and are subject to kernel authorization." });
    return result;
}

fn toolsList(a: std.mem.Allocator, app: *App) !std.json.ObjectMap {
    var tools = std.json.Array.init(a);
    for (kernel_tools) |tool| try tools.append(try toolJson(a, tool));
    // Dynamically registered tools from installed component manifests.
    const installed = try app.store.listProviderInstances(a);
    for (installed) |instance| {
        if (!instance.approved) continue;
        const manifest = Manifest.parse(a, instance.manifest) catch continue;
        for (manifest.mcp_tools) |decl| {
            try tools.append(try toolJson(a, .{
                .name = try std.fmt.allocPrint(a, "{s}.{s}", .{ manifest.id, decl.name }),
                .description = decl.description,
                .schema = if (decl.input_schema.len > 0) decl.input_schema else "{\"type\":\"object\"}",
                .kind = .component,
                .component_id = manifest.id,
            }));
        }
    }
    var result = std.json.ObjectMap.empty;
    try result.put(a, "tools", .{ .array = tools });
    return result;
}

fn toolJson(a: std.mem.Allocator, tool: Tool) !std.json.Value {
    var obj = std.json.ObjectMap.empty;
    try obj.put(a, "name", .{ .string = tool.name });
    try obj.put(a, "description", .{ .string = tool.description });
    const schema = std.json.parseFromSliceLeaky(std.json.Value, a, tool.schema, .{ .allocate = .alloc_always }) catch std.json.Value{ .object = std.json.ObjectMap.empty };
    try obj.put(a, "inputSchema", schema);
    return .{ .object = obj };
}

fn argString(args: std.json.Value, key: []const u8) ?[]const u8 {
    if (args != .object) return null;
    const v = args.object.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn argInt(args: std.json.Value, key: []const u8) ?i64 {
    if (args != .object) return null;
    const v = args.object.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

fn callTool(app: *App, req: *Request, a: std.mem.Allocator, principal: Principal, id: ?std.json.Value, tool_name: []const u8, args: std.json.Value) !void {
    const user_agent = @import("../infra/http_util.zig").headerValue(req.head_buffer, "user-agent") orelse "unknown";
    var repo_id: ?[]const u8 = null;
    const result = runTool(app, a, principal, tool_name, args, &repo_id) catch |err| {
        try app.store.audit(principal.id, "mcp.tools_call", repo_id, tool_name, "deny", user_agent);
        return respondToolResult(req, a, id, @errorName(err), true);
    };
    try app.store.audit(principal.id, "mcp.tools_call", repo_id, tool_name, "allow", user_agent);
    return respondToolResult(req, a, id, result, false);
}

fn runTool(app: *App, a: std.mem.Allocator, principal: Principal, tool_name: []const u8, args: std.json.Value, repo_id_out: *?[]const u8) ![]const u8 {
    if (std.mem.eql(u8, tool_name, "repo_list")) {
        const repos = try app.store.listRepositories(a);
        var arr = std.json.Array.init(a);
        for (repos) |repo| {
            if (!routes.canSee(principal, repo)) continue;
            try arr.append(try repoJson(a, repo));
        }
        return try stringify(a, std.json.Value{ .array = arr });
    }
    if (std.mem.eql(u8, tool_name, "worker_list")) {
        return try stringify(a, try app.workers.listWorkers(a));
    }
    if (std.mem.eql(u8, tool_name, "worker_create")) {
        if (!principal.is_admin) return error.Forbidden;
        const w = try routes.provisionWorker(app, a, argString(args, "name") orelse return error.MissingField, argString(args, "role") orelse "Developer", argString(args, "model") orelse "unverified", argString(args, "reasoning") orelse "unverified", argInt(args, "max_concurrent") orelse 1, "fake");
        return try stringify(a, w);
    }
    if (std.mem.eql(u8, tool_name, "assignment_list")) {
        return try stringify(a, try app.workers.listAssignments(a));
    }

    const owner = argString(args, "owner") orelse return error.MissingField;
    const name = argString(args, "repo") orelse argString(args, "name") orelse return error.MissingField;
    const repo = (try app.store.findRepository(a, owner, name)) orelse return error.NotFound;
    repo_id_out.* = repo.id;
    if (!routes.canSee(principal, repo)) return error.NotFound;

    if (std.mem.eql(u8, tool_name, "repo_get")) return try stringify(a, try repoJson(a, repo));

    const number_arg = argInt(args, "number");
    if (std.mem.eql(u8, tool_name, "repo_branches")) {
        const refs = try git.runChecked(app.io, a, &.{ "git", "for-each-ref", "--format=%(refname:short) %(objectname:short)", "refs/heads" }, repo.storage_path, null);
        return refs;
    }
    if (std.mem.eql(u8, tool_name, "repo_tree")) {
        const ref = argString(args, "ref") orelse repo.default_branch;
        return try git.lsTree(app.io, a, repo.storage_path, ref);
    }
    if (std.mem.eql(u8, tool_name, "repo_file")) {
        const rel = argString(args, "path") orelse return error.MissingField;
        if (std.mem.indexOf(u8, rel, "..") != null or rel.len == 0 or rel[0] == '/') return error.InvalidArgument;
        const ref = argString(args, "ref") orelse repo.default_branch;
        const spec = try std.fmt.allocPrint(a, "{s}:{s}", .{ ref, rel });
        return try git.showFile(app.io, a, repo.storage_path, spec, 1024 * 1024);
    }
    if (std.mem.eql(u8, tool_name, "pull_diff")) {
        const pr_number = number_arg orelse return error.MissingField;
        const pr = (try app.prs.getByNumber(a, repo.id, pr_number)) orelse return error.NotFound;
        const out = try git.run(app.io, a, &.{ "git", "diff", "--no-color", try std.fmt.allocPrint(a, "{s}...{s}", .{ pr.base_sha, pr.head_sha }) }, repo.storage_path, null);
        return out.stdout;
    }
    if (std.mem.eql(u8, tool_name, "pull_reviews")) {
        const pr_number = number_arg orelse return error.MissingField;
        const pr = (try app.prs.getByNumber(a, repo.id, pr_number)) orelse return error.NotFound;
        return try stringify(a, try app.prs.listReviews(a, pr.id));
    }
    if (std.mem.eql(u8, tool_name, "pull_review_submit")) {
        const pr_number = number_arg orelse return error.MissingField;
        const pr = (try app.prs.getByNumber(a, repo.id, pr_number)) orelse return error.NotFound;
        const state_s = argString(args, "state") orelse return error.MissingField;
        const state: prc.ReviewState = if (std.mem.eql(u8, state_s, "approved")) .approved else if (std.mem.eql(u8, state_s, "changes_requested")) .changes_requested else .commented;
        const review = try app.prs.addReview(a, pr.id, principal.id, state, argString(args, "body") orelse "", pr.head_sha);
        if (argString(args, "path")) |path| {
            _ = try app.prs.addReviewComment(a, pr.id, principal.id, path, argInt(args, "line") orelse 0, "new", argString(args, "body") orelse "", pr.head_sha);
        }
        if (state == .changes_requested) try app.engine.onChangesRequested(pr);
        return try stringify(a, review);
    }
    if (std.mem.eql(u8, tool_name, "worker_update")) {
        if (!principal.is_admin) return error.Forbidden;
        const enabled = if (args == .object) if (args.object.get("enabled")) |v| (v == .bool and v.bool) else return error.MissingField else return error.MissingField;
        try app.workers.setWorkerEnabled(argString(args, "name") orelse return error.MissingField, enabled);
        return try stringify(a, .{ .updated = true });
    }
    if (std.mem.eql(u8, tool_name, "assignment_turns")) {
        return try stringify(a, try app.workers.listTurns(a, argString(args, "id") orelse return error.MissingField));
    }
    if (std.mem.eql(u8, tool_name, "assignment_cancel")) {
        try app.engine.cancelAssignment(argString(args, "id") orelse return error.MissingField);
        return try stringify(a, .{ .cancelled = true });
    }
    if (std.mem.eql(u8, tool_name, "assignment_retry")) {
        try app.engine.retryAssignment(argString(args, "id") orelse return error.MissingField);
        return try stringify(a, .{ .queued = true });
    }
    if (std.mem.eql(u8, tool_name, "issue_edit")) {
        const pr_number = number_arg orelse return error.MissingField;
        const issue = (try routes.getIssueByNumber(app, a, repo, pr_number)) orelse return error.NotFound;
        const ctx = try routes.issueContextPublic(app, a, repo, principal, "mcp-issue-edit");
        const value = try app.providers.call(a, repo.id, "workitems", "workitems.update", wi.UpdateInput{
            .context = ctx,
            .issue_id = issue.id,
            .expected_revision = issue.revision,
            .title = argString(args, "title"),
            .body = argString(args, "body"),
        });
        return try stringify(a, try issueJson(a, try rpc.fromValue(a, wi.Issue, value)));
    }

    if (std.mem.eql(u8, tool_name, "issue_list")) {
        const state: ?wi.IssueState = if (argString(args, "state")) |s| std.meta.stringToEnum(wi.IssueState, s) else null;
        return try issueListJson(a, try routes.listIssues(app, a, repo, principal, state));
    }
    if (std.mem.eql(u8, tool_name, "issue_create")) {
        const created = try routes.createIssue(app, a, repo, principal, argString(args, "title") orelse return error.MissingField, argString(args, "body") orelse "");
        return try stringify(a, try issueJson(a, created.issue));
    }
    if (std.mem.eql(u8, tool_name, "pull_list")) return try stringify(a, try app.prs.list(a, repo.id));

    const number = argInt(args, "number") orelse return error.MissingField;
    if (std.mem.eql(u8, tool_name, "issue_get")) {
        const issue = (try routes.getIssueByNumber(app, a, repo, number)) orelse return error.NotFound;
        return try stringify(a, try issueJson(a, issue));
    }
    if (std.mem.eql(u8, tool_name, "issue_comment")) {
        const issue = (try routes.getIssueByNumber(app, a, repo, number)) orelse return error.NotFound;
        return try stringify(a, try routes.commentIssue(app, a, repo, principal, issue, argString(args, "body") orelse return error.MissingField));
    }
    if (std.mem.eql(u8, tool_name, "issue_assign")) {
        const issue = (try routes.getIssueByNumber(app, a, repo, number)) orelse return error.NotFound;
        var ids = std.ArrayList([]const u8).empty;
        if (args == .object) if (args.object.get("assignees")) |as| if (as == .array) {
            for (as.array.items) |item| if (item == .string) {
                const p = (try app.store.findPrincipalByLogin(a, item.string)) orelse return error.NotFound;
                try ids.append(a, p.id);
            };
        };
        return try stringify(a, try issueJson(a, try routes.assignIssue(app, a, repo, principal, issue, ids.items)));
    }
    if (std.mem.eql(u8, tool_name, "issue_close")) {
        const issue = (try routes.getIssueByNumber(app, a, repo, number)) orelse return error.NotFound;
        return try stringify(a, try issueJson(a, try routes.setIssueState(app, a, repo, principal, issue, true)));
    }
    if (std.mem.eql(u8, tool_name, "pull_get")) {
        return try stringify(a, (try app.prs.getByNumber(a, repo.id, number)) orelse return error.NotFound);
    }
    if (std.mem.eql(u8, tool_name, "pull_merge")) {
        const pr = (try app.prs.getByNumber(a, repo.id, number)) orelse return error.NotFound;
        const merged = try merge_mod.merge(app, a, repo, pr, principal);
        try app.engine.onPrMerged(merged);
        return try stringify(a, merged);
    }
    // Component-declared tools are routed to their provider, which must
    // implement `mcp.tool.call`; unsupported is reported, never faked.
    if (std.mem.indexOfScalar(u8, tool_name, '.')) |dot| {
        const component = tool_name[0..dot];
        const tool = tool_name[dot + 1 ..];
        const binding = (try app.store.getProviderInstance(a, component)) orelse return error.ProviderNotInstalled;
        const value = try app.providers.callOn(a, binding.id, "mcp.tool.call", .{ .tool = tool, .arguments = args, .actor_id = principal.id, .repository_id = repo_id_out.* });
        return try stringify(a, value);
    }
    return error.Unsupported;
}

const wi = @import("../contracts/workitems.zig");

/// `wi.Issue.extensions` is a std.json.Value, which the generic JSON
/// stringifier cannot render as a nested field. MCP returns the canonical
/// core fields and drops provider extensions (available through the REST API).
fn issueJson(a: std.mem.Allocator, issue: wi.Issue) !std.json.Value {
    var obj = std.json.ObjectMap.empty;
    try obj.put(a, "id", .{ .string = issue.id });
    try obj.put(a, "repository_id", .{ .string = issue.repository_id });
    try obj.put(a, "number", .{ .integer = issue.number });
    try obj.put(a, "author_id", .{ .string = issue.author_id });
    try obj.put(a, "title", .{ .string = issue.title });
    try obj.put(a, "body", .{ .string = issue.body });
    try obj.put(a, "state", .{ .string = @tagName(issue.state) });
    var assignees = std.json.Array.init(a);
    for (issue.assignee_ids) |aid| try assignees.append(.{ .string = aid });
    try obj.put(a, "assignee_ids", .{ .array = assignees });
    try obj.put(a, "revision", .{ .integer = issue.revision });
    try obj.put(a, "created_at", .{ .string = issue.created_at });
    try obj.put(a, "updated_at", .{ .string = issue.updated_at });
    if (issue.closed_at) |v| try obj.put(a, "closed_at", .{ .string = v }) else try obj.put(a, "closed_at", .null);
    try obj.put(a, "comment_count", .{ .integer = issue.comment_count });
    return .{ .object = obj };
}

fn issueListJson(a: std.mem.Allocator, issues: []const wi.Issue) ![]const u8 {
    var arr = std.json.Array.init(a);
    for (issues) |issue| try arr.append(try issueJson(a, issue));
    return stringify(a, std.json.Value{ .array = arr });
}

fn repoJson(a: std.mem.Allocator, repo: Store.Repository) !std.json.Value {
    var obj = std.json.ObjectMap.empty;
    try obj.put(a, "id", .{ .string = repo.id });
    try obj.put(a, "owner", .{ .string = repo.owner_login });
    try obj.put(a, "name", .{ .string = repo.name });
    try obj.put(a, "private", .{ .bool = repo.visibility == .private });
    try obj.put(a, "default_branch", .{ .string = repo.default_branch });
    return .{ .object = obj };
}

fn stringify(a: std.mem.Allocator, value: anytype) ![]const u8 {
    const text = try std.json.Stringify.valueAlloc(a, value, .{});
    return text;
}

fn respondResult(req: *Request, a: std.mem.Allocator, id: ?std.json.Value, result: std.json.Value) !void {
    var obj = std.json.ObjectMap.empty;
    try obj.put(a, "jsonrpc", .{ .string = "2.0" });
    try obj.put(a, "id", id orelse .null);
    try obj.put(a, "result", result);
    const text = try stringify(a, std.json.Value{ .object = obj });
    try req.respond(text, .{ .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }} });
}

fn respondError(req: *Request, a: std.mem.Allocator, id: ?std.json.Value, code: i64, message: []const u8) !void {
    var err_obj = std.json.ObjectMap.empty;
    try err_obj.put(a, "code", .{ .integer = code });
    try err_obj.put(a, "message", .{ .string = message });
    var obj = std.json.ObjectMap.empty;
    try obj.put(a, "jsonrpc", .{ .string = "2.0" });
    try obj.put(a, "id", id orelse .null);
    try obj.put(a, "error", .{ .object = err_obj });
    const text = try stringify(a, std.json.Value{ .object = obj });
    try req.respond(text, .{ .status = .ok, .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }} });
}

fn respondToolResult(req: *Request, a: std.mem.Allocator, id: ?std.json.Value, text: []const u8, is_error: bool) !void {
    var content_item = std.json.ObjectMap.empty;
    try content_item.put(a, "type", .{ .string = "text" });
    try content_item.put(a, "text", .{ .string = text });
    var content = std.json.Array.init(a);
    try content.append(.{ .object = content_item });
    var result = std.json.ObjectMap.empty;
    try result.put(a, "content", .{ .array = content });
    try result.put(a, "isError", .{ .bool = is_error });
    return respondResult(req, a, id, .{ .object = result });
}
