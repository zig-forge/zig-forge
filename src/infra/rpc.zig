//! Framed JSON control-plane protocol (ADR-0002).
//!
//! Wire format: 4-byte unsigned big-endian payload length followed by one
//! UTF-8 JSON object. One request per connection keeps framing simple and
//! avoids buffered-reader lifetime hazards.

const std = @import("std");

pub const max_frame: usize = 1024 * 1024;

pub const ProtocolError = error{
    TruncatedFrame,
    FrameTooLarge,
    EmptyFrame,
    InvalidJson,
    UnexpectedResponse,
    RpcError,
};

pub fn writeFrame(writer: *std.Io.Writer, payload: []const u8) !void {
    if (payload.len == 0) return ProtocolError.EmptyFrame;
    if (payload.len > max_frame) return ProtocolError.FrameTooLarge;
    var header: [4]u8 = undefined;
    std.mem.writeInt(u32, &header, @intCast(payload.len), .big);
    try writer.writeAll(&header);
    try writer.writeAll(payload);
    try writer.flush();
}

pub fn readFrame(reader: *std.Io.Reader, allocator: std.mem.Allocator) !?[]u8 {
    var header: [4]u8 = undefined;
    const got = try reader.readSliceShort(&header);
    if (got == 0) return null;
    if (got != 4) return ProtocolError.TruncatedFrame;
    const len = std.mem.readInt(u32, &header, .big);
    if (len == 0) return ProtocolError.EmptyFrame;
    if (len > max_frame) return ProtocolError.FrameTooLarge;
    return try reader.readAllocAll(allocator, len);
}

pub const ErrorObject = struct {
    code: i64,
    message: []const u8,
    data: ?std.json.Value = null,
};

/// Generic envelope used by both requests and responses.
pub const Envelope = struct {
    jsonrpc: []const u8 = "2.0",
    id: ?u64 = null,
    method: ?[]const u8 = null,
    params: ?std.json.Value = null,
    result: ?std.json.Value = null,
    @"error": ?ErrorObject = null,
};

pub fn parseEnvelope(allocator: std.mem.Allocator, bytes: []const u8) !Envelope {
    return std.json.parseFromSliceLeaky(Envelope, allocator, bytes, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

pub fn toValue(allocator: std.mem.Allocator, value: anytype) !std.json.Value {
    const text = try std.json.Stringify.valueAlloc(allocator, value, .{});
    defer allocator.free(text);
    return std.json.parseFromSliceLeaky(std.json.Value, allocator, text, .{ .allocate = .alloc_always });
}

pub fn fromValue(allocator: std.mem.Allocator, comptime T: type, value: std.json.Value) !T {
    return std.json.parseFromValueLeaky(T, allocator, value, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

pub fn rpcErrorCode(err_code: i64, message: []const u8) ErrorObject {
    return .{ .code = err_code, .message = message };
}

/// Standard error codes used by providers.
pub const code = struct {
    pub const invalid_argument: i64 = -32602;
    pub const method_not_found: i64 = -32601;
    pub const invalid_request: i64 = -32600;
    pub const internal: i64 = -32603;
    pub const parse_error: i64 = -32700;
    pub const unauthenticated: i64 = 1001;
    pub const forbidden: i64 = 1002;
    pub const not_found: i64 = 1003;
    pub const conflict: i64 = 1004;
    pub const unsupported: i64 = 1005;
    pub const unavailable: i64 = 1006;
    pub const resource_exhausted: i64 = 1007;
    pub const deadline_exceeded: i64 = 1008;
};

/// Kernel-side client. One connection and one request per call.
pub const Client = struct {
    io: std.Io,
    path: []const u8,
    allocator: std.mem.Allocator,
    next_id: u64 = 1,
    /// Populated when the provider returned a JSON-RPC error, so callers can
    /// map stable provider codes to domain errors.
    last_error: ?ErrorObject = null,

    pub fn init(io: std.Io, allocator: std.mem.Allocator, path: []const u8) Client {
        return .{ .io = io, .allocator = allocator, .path = path };
    }

    pub fn call(self: *Client, method: []const u8, params: anytype) !std.json.Value {
        const address = std.Io.net.UnixAddress.init(self.path) catch return error.InvalidSocketPath;
        var stream = try address.connect(self.io);
        defer stream.close(self.io);

        var read_buf: [8192]u8 = undefined;
        var write_buf: [8192]u8 = undefined;
        var reader = stream.reader(self.io, &read_buf);
        var writer = stream.writer(self.io, &write_buf);
        const reader_i = &reader.interface;
        const writer_i = &writer.interface;

        const id = self.next_id;
        self.next_id += 1;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        const request = Envelope{
            .id = id,
            .method = method,
            .params = try toValue(a, params),
        };
        const payload = try std.json.Stringify.valueAlloc(a, request, .{});
        try writeFrame(writer_i, payload);

        const response_bytes = (try readFrame(reader_i, a)) orelse return ProtocolError.UnexpectedResponse;
        // The response Value escapes this call, so it must live in the
        // caller's allocator, not the temporary request arena.
        const response = try parseEnvelope(self.allocator, response_bytes);
        if (response.id == null or response.id.? != id) return ProtocolError.UnexpectedResponse;
        if (response.@"error") |e| {
            self.last_error = e;
            std.log.warn("provider rpc error {d}: {s}", .{ e.code, e.message });
            return ProtocolError.RpcError;
        }
        return response.result orelse return ProtocolError.UnexpectedResponse;
    }
};

/// Provider-side single-request connection helper.
pub const ServerConnection = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    allocator: std.mem.Allocator,
    read_buf: [8192]u8 = undefined,
    write_buf: [8192]u8 = undefined,

    pub fn readRequest(self: *ServerConnection) !?Envelope {
        var reader = self.stream.reader(self.io, &self.read_buf);
        const bytes = (try readFrame(&reader.interface, self.allocator)) orelse return null;
        return try parseEnvelope(self.allocator, bytes);
    }

    pub fn respond(self: *ServerConnection, id: ?u64, result: ?std.json.Value, err: ?ErrorObject) !void {
        var writer = self.stream.writer(self.io, &self.write_buf);
        const envelope = Envelope{ .id = id, .result = result, .@"error" = err };
        const payload = try std.json.Stringify.valueAlloc(self.allocator, envelope, .{});
        try writeFrame(&writer.interface, payload);
    }

    pub fn close(self: *ServerConnection) void {
        self.stream.close(self.io);
    }
};
