//! Shared provider process plumbing.

const std = @import("std");
const rpc = @import("../infra/rpc.zig");

pub const ProviderArgs = struct {
    socket: []const u8,
    db: []const u8,
    name: []const u8,
};

pub fn parseArgs(init: std.process.Init, default_name: []const u8) !ProviderArgs {
    var socket: ?[]const u8 = null;
    var db: ?[]const u8 = null;
    var name: []const u8 = default_name;
    var it = std.process.Args.iterate(init.minimal.args);
    _ = it.next(); // argv[0]
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--socket")) {
            socket = it.next() orelse return error.InvalidArgument;
        } else if (std.mem.eql(u8, arg, "--db")) {
            db = it.next() orelse return error.InvalidArgument;
        } else if (std.mem.eql(u8, arg, "--name")) {
            name = it.next() orelse return error.InvalidArgument;
        } else if (std.mem.eql(u8, arg, "--help")) {
            var w = std.Io.File.stdout().writer(init.io, &.{});
            try w.interface.writeAll("usage: provider --socket PATH --db PATH [--name ID]\n");
            try w.interface.flush();
            std.process.exit(0);
        } else {
            return error.InvalidArgument;
        }
    }
    return .{
        .socket = socket orelse return error.InvalidArgument,
        .db = db orelse return error.InvalidArgument,
        .name = name,
    };
}

pub fn prepareSocket(io: std.Io, path: []const u8) !std.Io.net.Server {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| {
        try std.Io.Dir.cwd().createDirPath(io, path[0..idx]);
    }
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    const address = try std.Io.net.UnixAddress.init(path);
    return try address.listen(io, .{});
}

pub fn errorObject(err: anyerror) rpc.ErrorObject {
    return switch (err) {
        error.NotFound => .{ .code = rpc.code.not_found, .message = "not found" },
        error.Conflict => .{ .code = rpc.code.conflict, .message = "conflict: revision mismatch" },
        error.InvalidArgument, error.MissingField, error.UnexpectedToken, error.UnknownField => .{
            .code = rpc.code.invalid_argument,
            .message = @errorName(err),
        },
        error.Forbidden => .{ .code = rpc.code.forbidden, .message = "forbidden" },
        error.Unsupported => .{ .code = rpc.code.unsupported, .message = "unsupported" },
        error.OutOfMemory => .{ .code = rpc.code.resource_exhausted, .message = "out of memory" },
        else => .{ .code = rpc.code.internal, .message = @errorName(err) },
    };
}

pub fn requireParams(params: ?std.json.Value) !std.json.Value {
    return params orelse error.InvalidArgument;
}
