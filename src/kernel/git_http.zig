//! Git smart HTTP bridge to `git http-backend` (CGI), with kernel
//! authentication/authorization before the backend is spawned and a policy
//! hook on receive-pack.

const std = @import("std");
const App = @import("app.zig").App;
const httpd = @import("httpd.zig");
const hu = @import("../infra/http_util.zig");
const Store = @import("store.zig");
const Principal = Store.Principal;
const Repository = Store.Repository;

const Request = std.http.Server.Request;

fn authenticate(app: *App, a: std.mem.Allocator, req: *Request) !?Principal {
    if (hu.headerValue(req.head_buffer, "authorization")) |hv| {
        if (std.mem.startsWith(u8, hv, "Bearer ")) return app.store.authenticateToken(a, hv[7..]);
        if (std.mem.startsWith(u8, hv, "Basic ")) {
            const encoded = hv[6..];
            const size = std.base64.standard.Decoder.calcSizeForSlice(encoded) catch return null;
            const decoded = try a.alloc(u8, size);
            std.base64.standard.Decoder.decode(decoded, encoded) catch return null;
            const colon = std.mem.indexOfScalar(u8, decoded, ':') orelse return null;
            return app.store.authenticateToken(a, decoded[colon + 1 ..]);
        }
    }
    return null;
}

const FeederArgs = struct {
    io: std.Io,
    body: []const u8,
    child_stdin: std.Io.File,
};

fn feedMemory(args: FeederArgs) void {
    var buf: [16 * 1024]u8 = undefined;
    var writer = args.child_stdin.writer(args.io, &buf);
    writer.interface.writeAll(args.body) catch {};
    writer.interface.flush() catch {};
    args.child_stdin.close(args.io);
}

pub fn handle(app: *App, req: *Request, a: std.mem.Allocator, path: []const u8, query: []const u8) !void {
    const marker = std.mem.indexOf(u8, path, ".git/") orelse return httpd.respondText(req, .not_found, "not a git path");
    const prefix = path[1..marker]; // owner/repo
    const rest = path[marker + ".git/".len ..];
    const slash = std.mem.indexOfScalar(u8, prefix, '/') orelse return httpd.respondText(req, .not_found, "bad repository path");
    const owner = try hu.percentDecode(a, prefix[0..slash], false);
    const name = try hu.percentDecode(a, prefix[slash + 1 ..], false);
    const repo = (try app.store.findRepository(a, owner, name)) orelse return httpd.respondText(req, .not_found, "repository not found");
    const principal = try authenticate(app, a, req);

    const is_receive = std.mem.startsWith(u8, rest, "git-receive-pack");
    const visible = repo.visibility == .public or (principal != null and (principal.?.is_admin or std.mem.eql(u8, principal.?.id, repo.owner_id) or principal.?.kind == .worker));
    if (!visible) return httpd.respondText(req, .not_found, "repository not found");
    if (is_receive) {
        const p = principal orelse return httpd.respondText(req, .unauthorized, "authentication required for push");
        if (!(p.is_admin or std.mem.eql(u8, p.id, repo.owner_id) or p.kind == .worker))
            return httpd.respondText(req, .forbidden, "write permission required");
    }

    try runBackend(app, req, a, repo, rest, query, principal);
}

fn runBackend(
    app: *App,
    req: *Request,
    a: std.mem.Allocator,
    repo: Repository,
    rest: []const u8,
    query: []const u8,
    principal: ?Principal,
) !void {
    const io = app.io;
    const path_info = try std.fmt.allocPrint(a, "/{s}.git/{s}", .{ repo.id, rest });

    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put("GIT_PROJECT_ROOT", try std.fmt.allocPrint(a, "{s}/repos", .{app.config.data_dir}));
    try env.put("GIT_HTTP_EXPORT_ALL", "1");
    try env.put("PATH_INFO", path_info);
    try env.put("REQUEST_METHOD", @tagName(req.head.method));
    try env.put("QUERY_STRING", query);
    try env.put("REMOTE_USER", if (principal) |p| p.login else "anonymous");
    try env.put("REMOTE_ADDR", "127.0.0.1");
    try env.put("ZIGFORGE_REPO_ID", repo.id);
    try env.put("ZIGFORGE_POLICY_SOCKET", app.policy.socketPath());
    try env.put("ZIGFORGE_BIN", app.exe_path);
    try env.put("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    if (req.head.content_type) |ct| try env.put("CONTENT_TYPE", ct);
    if (hu.headerValue(req.head_buffer, "git-protocol")) |gp| try env.put("GIT_PROTOCOL", gp);

    // The request body is read completely before the backend starts. Reading
    // it concurrently with streaming the response deadlocked under concurrent
    // pushes. Bounded in memory for this prototype (documented limit).
    const max_body: usize = 512 * 1024 * 1024;
    var body_mem: ?[]u8 = null;
    if (req.head.method == .POST) {
        if (req.head.content_length) |len| if (len > max_body) return error.BodyTooLarge;
        var body_buf: [16 * 1024]u8 = undefined;
        const body_reader = if (req.head.expect != null)
            try req.readerExpectContinue(&body_buf)
        else
            req.readerExpectNone(&body_buf);
        body_mem = try body_reader.allocRemaining(a, .limited(max_body));
    }

    var child = try std.process.spawn(io, .{
        .argv = &.{ "git", "http-backend" },
        .environ_map = &env,
        .stdin = if (body_mem != null) .pipe else .ignore,
        .stdout = .pipe,
        .stderr = .inherit,
    });
    defer child.kill(io);

    var feeder: ?std.Thread = null;
    if (body_mem) |body| {
        feeder = try std.Thread.spawn(.{}, feedMemory, .{ FeederArgs{
            .io = io,
            .body = body,
            .child_stdin = child.stdin.?,
        } });
    } else {
        child.stdin = null;
    }

    var out_buf: [32 * 1024]u8 = undefined;
    var out_reader = child.stdout.?.reader(io, &out_buf);
    const r = &out_reader.interface;

    // Parse bounded CGI headers.
    var status: std.http.Status = .ok;
    var content_type: []const u8 = "application/octet-stream";
    var header_bytes: usize = 0;
    while (true) {
        const line = try r.takeDelimiterInclusive('\n');
        header_bytes += line.len;
        if (header_bytes > 64 * 1024) return error.CgiHeadersTooLarge;
        const trimmed = std.mem.trimEnd(u8, line, "\r\n");
        if (trimmed.len == 0) break;
        if (std.mem.indexOfScalar(u8, trimmed, ':')) |colon| {
            const hname = trimmed[0..colon];
            const hvalue = std.mem.trim(u8, trimmed[colon + 1 ..], " \t");
            if (std.ascii.eqlIgnoreCase(hname, "status")) {
                const code_s = hvalue[0..@min(3, hvalue.len)];
                const code = std.fmt.parseInt(u16, code_s, 10) catch 200;
                status = @enumFromInt(code);
            } else if (std.ascii.eqlIgnoreCase(hname, "content-type")) {
                content_type = hvalue;
            }
        }
    }

    var resp_buf: [16 * 1024]u8 = undefined;
    var bw = try req.respondStreaming(&resp_buf, .{
        .respond_options = .{
            .status = status,
            .keep_alive = false,
            .extra_headers = &.{.{ .name = "content-type", .value = content_type }},
        },
    });
    _ = r.streamRemaining(&bw.writer) catch 0;
    try bw.end();

    if (feeder) |t| {
        t.join();
        // The feeder closed the write end; prevent child cleanup double-close.
        child.stdin = null;
    }
    const term = try child.wait(io);
    if (!term.success()) std.log.warn("git http-backend exited unsuccessfully: {s}", .{@tagName(term)});
}
