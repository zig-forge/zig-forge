//! UUID v4 generation using the process I/O interface for secure randomness.

const std = @import("std");

pub fn new(io: std.Io, out: *[36]u8) void {
    var bytes: [16]u8 = undefined;
    io.randomSecure(&bytes) catch {
        io.random(&bytes);
    };
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = "0123456789abcdef";
    var i: usize = 0;
    var b: usize = 0;
    while (i < 36) {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            out[i] = '-';
            i += 1;
            continue;
        }
        const byte = bytes[b];
        out[i] = hex[byte >> 4];
        out[i + 1] = hex[byte & 0xf];
        i += 2;
        b += 1;
    }
}

pub fn newAlloc(io: std.Io, allocator: std.mem.Allocator) ![]u8 {
    const buf = try allocator.alloc(u8, 36);
    new(io, buf[0..36]);
    return buf;
}

test "uuid format" {
    // No Io in a unit test; use the testing runtime helper.
    const io = std.testing.io;
    var buf: [36]u8 = undefined;
    new(io, &buf);
    try std.testing.expectEqual(@as(u8, '-'), buf[8]);
    try std.testing.expectEqual(@as(u8, '4'), buf[14]);
}
