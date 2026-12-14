//! Minimal HTTP/1.1 server: one thread per connection, bounded request bodies.

const std = @import("std");
const App = @import("app.zig").App;
const routes = @import("routes.zig");

var stop_requested = std.atomic.Value(bool).init(false);

fn handleSignal(_: std.posix.SIG) callconv(.c) void {
    stop_requested.store(true, .release);
    // accept() may be restarted by the Io implementation, so a flag alone does
    // not guarantee shutdown. exit_group is async-signal-safe; durable SQLite
    // WAL state and the receive policy are crash-safe. A full graceful drain
    // (stop admission, fence jobs, flush events) remains a gap.
    std.os.linux.exit_group(0);
}

pub fn serve(app: *App) !void {
    const address = try std.Io.net.IpAddress.parse(app.config.listen_host, app.config.port);
    var server = try address.listen(app.io, .{ .reuse_address = true });
    defer server.deinit(app.io);
    const act = std.posix.Sigaction{
        .handler = .{ .handler = handleSignal },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.TERM, &act, null);
    std.posix.sigaction(std.posix.SIG.INT, &act, null);
    std.log.info("zigforge listening on http://{s}:{d}", .{ app.config.listen_host, app.config.port });
    while (!stop_requested.load(.acquire)) {
        const stream = server.accept(app.io) catch |err| {
            if (stop_requested.load(.acquire)) break;
            std.log.warn("accept failed: {s}", .{@errorName(err)});
            continue;
        };
        const t = std.Thread.spawn(.{}, handleConnection, .{ app, stream }) catch {
            stream.close(app.io);
            continue;
        };
        t.detach();
    }
}

fn handleConnection(app: *App, stream: std.Io.net.Stream) void {
    defer stream.close(app.io);
    var read_buf: [32 * 1024]u8 = undefined;
    var write_buf: [32 * 1024]u8 = undefined;
    var reader = stream.reader(app.io, &read_buf);
    var writer = stream.writer(app.io, &write_buf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);

    while (true) {
        var req = server.receiveHead() catch return;
        var arena = std.heap.ArenaAllocator.init(app.allocator);
        defer arena.deinit();
        routes.handle(app, &req, arena.allocator()) catch |err| {
            if (routes.isUnavailable(err)) {
                std.log.warn("component unavailable: {s}", .{@errorName(err)});
                req.respond("component unavailable", .{ .status = .service_unavailable }) catch {};
            } else {
                std.log.warn("request failed: {s}", .{@errorName(err)});
                req.respond("internal error", .{ .status = .internal_server_error }) catch {};
            }
            return;
        };
        if (!req.head.keep_alive) return;
    }
}

pub fn readBody(req: *std.http.Server.Request, a: std.mem.Allocator, max: usize) ![]u8 {
    var buf: [16 * 1024]u8 = undefined;
    const reader = if (req.head.expect != null)
        try req.readerExpectContinue(&buf)
    else
        req.readerExpectNone(&buf);
    return reader.allocRemaining(a, .limited(max));
}

pub fn respondJson(req: *std.http.Server.Request, a: std.mem.Allocator, status: std.http.Status, value: anytype) !void {
    const text = try std.json.Stringify.valueAlloc(a, value, .{});
    try req.respond(text, .{
        .status = status,
        .extra_headers = &.{.{ .name = "content-type", .value = "application/json" }},
    });
}

pub fn respondText(req: *std.http.Server.Request, status: std.http.Status, text: []const u8) !void {
    try req.respond(text, .{
        .status = status,
        .extra_headers = &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }},
    });
}

pub fn respondHtml(req: *std.http.Server.Request, html: []const u8) !void {
    try req.respond(html, .{
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
            .{ .name = "content-security-policy", .value = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; form-action 'self'; base-uri 'none'" },
            .{ .name = "x-content-type-options", .value = "nosniff" },
            .{ .name = "x-frame-options", .value = "DENY" },
        },
    });
}

pub fn redirect(req: *std.http.Server.Request, location: []const u8) !void {
    try req.respond("", .{
        .status = .see_other,
        .extra_headers = &.{.{ .name = "location", .value = location }},
    });
}

pub fn formValue(body: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, body, '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) {
            const raw = pair[eq + 1 ..];
            // Decoded in place is not possible without allocation; callers use
            // formValueAlloc when decoding is needed.
            return raw;
        }
    }
    return null;
}

pub fn formValueAlloc(a: std.mem.Allocator, body: []const u8, name: []const u8) !?[]u8 {
    var it = std.mem.splitScalar(u8, body, '&');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) {
            const raw = pair[eq + 1 ..];
            return try @import("../infra/http_util.zig").percentDecode(a, raw, true);
        }
    }
    return null;
}
