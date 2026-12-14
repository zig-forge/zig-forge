//! Small HTTP/URL helpers shared by the kernel and providers.

const std = @import("std");

pub fn readBodyAlloc(reader: *std.Io.Reader, allocator: std.mem.Allocator, max: usize) ![]u8 {
    return reader.allocRemaining(allocator, .limited(max));
}

pub fn percentDecode(allocator: std.mem.Allocator, input: []const u8, plus_as_space: bool) ![]u8 {
    var out = try std.ArrayList(u8).initCapacity(allocator, input.len);
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        const ch = input[i];
        if (ch == '%' and i + 2 < input.len) {
            const hi = std.fmt.charToDigit(input[i + 1], 16) catch {
                try out.append(allocator, ch);
                i += 1;
                continue;
            };
            const lo = std.fmt.charToDigit(input[i + 2], 16) catch {
                try out.append(allocator, ch);
                i += 1;
                continue;
            };
            try out.append(allocator, hi * 16 + lo);
            i += 3;
        } else if (ch == '+' and plus_as_space) {
            try out.append(allocator, ' ');
            i += 1;
        } else {
            try out.append(allocator, ch);
            i += 1;
        }
    }
    return out.toOwnedSlice(allocator);
}

pub fn percentEncode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out = try std.ArrayList(u8).initCapacity(allocator, input.len);
    errdefer out.deinit(allocator);
    for (input) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~') {
            try out.append(allocator, ch);
        } else {
            try out.append(allocator, '%');
            try out.append(allocator, hex[ch >> 4]);
            try out.append(allocator, hex[ch & 0xf]);
        }
    }
    return out.toOwnedSlice(allocator);
}

pub fn htmlEscape(writer: *std.Io.Writer, input: []const u8) !void {
    for (input) |ch| switch (ch) {
        '&' => try writer.writeAll("&amp;"),
        '<' => try writer.writeAll("&lt;"),
        '>' => try writer.writeAll("&gt;"),
        '"' => try writer.writeAll("&quot;"),
        '\'' => try writer.writeAll("&#39;"),
        else => try writer.writeByte(ch),
    };
}

pub fn getCookie(headers_buffer: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitSequence(u8, headers_buffer, "\r\n");
    _ = it.next(); // request line
    while (it.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const hname = std.mem.trim(u8, line[0..colon], " \t");
        if (!std.ascii.eqlIgnoreCase(hname, "cookie")) continue;
        var cookies = std.mem.splitScalar(u8, line[colon + 1 ..], ';');
        while (cookies.next()) |cookie| {
            const trimmed = std.mem.trim(u8, cookie, " \t");
            const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse continue;
            if (std.mem.eql(u8, trimmed[0..eq], name)) return trimmed[eq + 1 ..];
        }
    }
    return null;
}

pub fn headerValue(headers_buffer: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitSequence(u8, headers_buffer, "\r\n");
    _ = it.next();
    while (it.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const hname = std.mem.trim(u8, line[0..colon], " \t");
        if (std.ascii.eqlIgnoreCase(hname, name)) return std.mem.trim(u8, line[colon + 1 ..], " \t");
    }
    return null;
}

test "percent decode/encode" {
    const a = std.testing.allocator;
    const decoded = try percentDecode(a, "a%20b+c", true);
    defer a.free(decoded);
    try std.testing.expectEqualStrings("a b c", decoded);
    const encoded = try percentEncode(a, "a b/c");
    defer a.free(encoded);
    try std.testing.expectEqualStrings("a%20b%2Fc", encoded);
}
