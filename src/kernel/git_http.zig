//! Git smart HTTP without `git http-backend`.
//!
//! The runtime image's Git does not ship git-http-backend, so the kernel drives
//! the plumbing directly: `git upload-pack|receive-pack --stateless-rpc`
//! (`--advertise-refs` for discovery). Authentication and authorization happen
//! before any Git process is spawned; receive-pack runs the same pre-receive
//! policy hook as a normal push.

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

const Service = enum {
    upload_pack,
    receive_pack,

    fn name(self: Service) []const u8 {
        return switch (self) {
            .upload_pack => "git-upload-pack",
            .receive_pack => "git-receive-pack",
        };
    }

    /// Subcommand form: `git upload-pack`, not `git git-upload-pack`.
    fn command(self: Service) []const u8 {
        return switch (self) {
            .upload_pack => "upload-pack",
            .receive_pack => "receive-pack",
        };
    }
};

pub fn handle(app: *App, req: *Request, a: std.mem.Allocator, path: []const u8, query: []const u8) !void {
    const marker = std.mem.indexOf(u8, path, ".git/") orelse return httpd.respondText(req, .not_found, "not a git path");
    const prefix = path[1..marker];
    const rest = path[marker + ".git/".len ..];
    const slash = std.mem.indexOfScalar(u8, prefix, '/') orelse return httpd.respondText(req, .not_found, "bad repository path");
    const owner = try hu.percentDecode(a, prefix[0..slash], false);
    const name = try hu.percentDecode(a, prefix[slash + 1 ..], false);
    const repo = (try app.store.findRepository(a, owner, name)) orelse return httpd.respondText(req, .not_found, "repository not found");
    const principal = try authenticate(app, a, req);

    var service: Service = undefined;
    var advertise = false;
    if (std.mem.eql(u8, rest, "info/refs")) {
        advertise = true;
        const svc = try queryValue(a, query, "service") orelse return httpd.respondText(req, .bad_request, "missing service");
        if (std.mem.eql(u8, svc, "git-upload-pack")) service = .upload_pack
        else if (std.mem.eql(u8, svc, "git-receive-pack")) service = .receive_pack
        else return httpd.respondText(req, .forbidden, "unsupported service");
    } else if (std.mem.startsWith(u8, rest, "git-upload-pack")) {
        service = .upload_pack;
    } else if (std.mem.startsWith(u8, rest, "git-receive-pack")) {
        service = .receive_pack;
    } else {
        return httpd.respondText(req, .not_found, "not found");
    }

    const is_receive = service == .receive_pack;
    const visible = repo.visibility == .public or (principal != null and (principal.?.is_admin or std.mem.eql(u8, principal.?.id, repo.owner_id) or principal.?.kind == .worker));
    if (!visible) return httpd.respondText(req, .not_found, "repository not found");
    if (is_receive) {
        const p = principal orelse return httpd.respondText(req, .unauthorized, "authentication required for push");
        if (!(p.is_admin or std.mem.eql(u8, p.id, repo.owner_id) or p.kind == .worker))
            return httpd.respondText(req, .forbidden, "write permission required");
    }

    // Body (POST) is read fully before the child starts to avoid a
    // read/write deadlock; bounded in memory for the prototype.
    const max_body: usize = 512 * 1024 * 1024;
    var body_mem: ?[]u8 = null;
    if (!advertise) {
        if (req.head.method != .POST) return httpd.respondText(req, .method_not_allowed, "POST required");
        if (req.head.content_length) |len| if (len > max_body) return error.BodyTooLarge;
        var body_buf: [16 * 1024]u8 = undefined;
        const body_reader = if (req.head.expect != null)
            try req.readerExpectContinue(&body_buf)
        else
            req.readerExpectNone(&body_buf);
        body_mem = try body_reader.allocRemaining(a, .limited(max_body));
    }

    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    if (is_receive) {
        try env.put("ZIGFORGE_REPO_ID", repo.id);
        try env.put("ZIGFORGE_POLICY_SOCKET", app.policy.socketPath());
        try env.put("ZIGFORGE_BIN", app.exe_path);
        try env.put("REMOTE_USER", if (principal) |p| p.login else "anonymous");
        try env.put("ZIGFORGE_ACTOR", if (principal) |p| p.login else "anonymous");
    }

    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ "git", service.command(), "--stateless-rpc" });
    if (advertise) try argv.append(a, "--advertise-refs");
    try argv.append(a, repo.storage_path);

    var child = try std.process.spawn(app.io, .{
        .argv = argv.items,
        .environ_map = &env,
        .stdin = if (body_mem != null) .pipe else .ignore,
        .stdout = .pipe,
        .stderr = .inherit,
    });
    defer child.kill(app.io);

    var feeder: ?std.Thread = null;
    if (body_mem) |body| {
        feeder = try std.Thread.spawn(.{}, feedMemory, .{FeederArgs{ .io = app.io, .body = body, .child_stdin = child.stdin.? }});
    } else {
        child.stdin = null;
    }

    var out_buf: [32 * 1024]u8 = undefined;
    var out_reader = child.stdout.?.reader(app.io, &out_buf);
    const r = &out_reader.interface;

    const content_type = if (advertise)
        try std.fmt.allocPrint(a, "application/x-{s}-advertisement", .{service.name()})
    else
        try std.fmt.allocPrint(a, "application/x-{s}-result", .{service.name()});

    var resp_buf: [16 * 1024]u8 = undefined;
    var bw = try req.respondStreaming(&resp_buf, .{
        .respond_options = .{
            .keep_alive = false,
            .extra_headers = &.{
                .{ .name = "content-type", .value = content_type },
                .{ .name = "cache-control", .value = "no-cache" },
            },
        },
    });
    if (advertise) {
        var header_buf: [64]u8 = undefined;
        const svc_line = try std.fmt.bufPrint(&header_buf, "# service={s}\n", .{service.name()});
        try bw.writer.print("{x:0>4}{s}0000", .{ svc_line.len + 4, svc_line });
    }
    _ = r.streamRemaining(&bw.writer) catch 0;
    try bw.end();

    if (feeder) |t| {
        t.join();
        child.stdin = null;
    }
    const term = try child.wait(app.io);
    if (!term.success()) std.log.warn("git {s} exited unsuccessfully: {s}", .{ service.name(), @tagName(term) });
}

const FeederArgs = struct { io: std.Io, body: []const u8, child_stdin: std.Io.File };

fn feedMemory(args: FeederArgs) void {
    var buf: [16 * 1024]u8 = undefined;
    var writer = args.child_stdin.writer(args.io, &buf);
    writer.interface.writeAll(args.body) catch {};
    writer.interface.flush() catch {};
    args.child_stdin.close(args.io);
}

fn queryValue(a: std.mem.Allocator, query: []const u8, name: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) return try hu.percentDecode(a, pair[eq + 1 ..], true);
    }
    return null;
}
