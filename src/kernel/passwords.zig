//! Password hashing with Argon2id.
//!
//! The parameters are stored in the hash string so imports and future cost
//! changes remain verifiable. The investigation defaults are deliberately
//! moderate so Debug-mode demos stay usable; production must raise them and
//! benchmark on target hardware.

const std = @import("std");
const argon2 = std.crypto.pwhash.argon2;

pub const HashError = error{BadPasswordHash};

const default_m: u32 = 8192; // KiB
const default_t: u32 = 2;
const default_p: u24 = 1;
const salt_len = 16;
const key_len = 32;

pub fn hash(allocator: std.mem.Allocator, io: std.Io, password: []const u8) ![]u8 {
    var salt: [salt_len]u8 = undefined;
    try io.randomSecure(&salt);
    var key: [key_len]u8 = undefined;
    try argon2.kdf(allocator, &key, password, &salt, .{ .m = default_m, .t = default_t, .p = default_p }, .argon2id, io);
    const salt_hex = std.fmt.bytesToHex(&salt, .lower);
    const key_hex = std.fmt.bytesToHex(&key, .lower);
    return std.fmt.allocPrint(allocator, "argon2id${d}${d}${d}${s}${s}", .{
        default_m,
        default_t,
        default_p,
        salt_hex[0..],
        key_hex[0..],
    });
}

pub fn verify(allocator: std.mem.Allocator, io: std.Io, password: []const u8, encoded: []const u8) !bool {
    var it = std.mem.splitScalar(u8, encoded, '$');
    const algo = it.next() orelse return HashError.BadPasswordHash;
    if (!std.mem.eql(u8, algo, "argon2id")) return HashError.BadPasswordHash;
    const m_s = it.next() orelse return HashError.BadPasswordHash;
    const t_s = it.next() orelse return HashError.BadPasswordHash;
    const p_s = it.next() orelse return HashError.BadPasswordHash;
    const salt_hex = it.next() orelse return HashError.BadPasswordHash;
    const key_hex = it.next() orelse return HashError.BadPasswordHash;

    const m = std.fmt.parseInt(u32, m_s, 10) catch return HashError.BadPasswordHash;
    const t = std.fmt.parseInt(u32, t_s, 10) catch return HashError.BadPasswordHash;
    const p = std.fmt.parseInt(u24, p_s, 10) catch return HashError.BadPasswordHash;

    var salt: [salt_len]u8 = undefined;
    var expected: [key_len]u8 = undefined;
    if (salt_hex.len != salt_len * 2 or key_hex.len != key_len * 2) return HashError.BadPasswordHash;
    _ = std.fmt.hexToBytes(&salt, salt_hex) catch return HashError.BadPasswordHash;
    _ = std.fmt.hexToBytes(&expected, key_hex) catch return HashError.BadPasswordHash;

    var actual: [key_len]u8 = undefined;
    try argon2.kdf(allocator, &actual, password, &salt, .{ .m = m, .t = t, .p = p }, .argon2id, io);

    var diff: u8 = 0;
    for (expected, actual) |e, a| diff |= e ^ a;
    return diff == 0;
}

test "password hash and verify" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    const encoded = try hash(a, io, "correct horse");
    defer a.free(encoded);
    try std.testing.expect(try verify(a, io, "correct horse", encoded));
    try std.testing.expect(!try verify(a, io, "wrong horse", encoded));
}
