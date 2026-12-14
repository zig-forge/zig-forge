//! Minimal SQLite binding loaded at runtime with dlopen.
//!
//! The host image has libsqlite3.so.0 but no development header, so the small
//! C API subset used by Zig Forge is declared here. A connection is NOT
//! thread-safe by default: callers own one connection per thread or guard it
//! with a mutex (see kernel/db.zig).

const std = @import("std");

const c = struct {
    const int = c_int;
    const int64 = i64;
};

const sqlite3 = opaque {};
const sqlite3_stmt = opaque {};
const destructor = ?*const fn (?*anyopaque) callconv(.c) void;
const transient: destructor = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));

pub const Error = error{
    SqliteLibraryUnavailable,
    SqliteOpenFailed,
    SqliteExecFailed,
    SqlitePrepareFailed,
    SqliteBindFailed,
    SqliteStepFailed,
    OutOfMemory,
};

const Lib = struct {
    handle: std.DynLib,
    open_v2: *const fn ([*:0]const u8, *?*anyopaque, c.int, ?[*:0]const u8) callconv(.c) c.int,
    close_v2: *const fn (?*anyopaque) callconv(.c) c.int,
    errmsg: *const fn (?*anyopaque) callconv(.c) [*:0]const u8,
    exec: *const fn (?*anyopaque, [*:0]const u8, ?*const anyopaque, ?*anyopaque, ?*?[*:0]u8) callconv(.c) c.int,
    prepare_v2: *const fn (?*anyopaque, [*:0]const u8, c.int, *?*anyopaque, ?*?[*:0]const u8) callconv(.c) c.int,
    step: *const fn(?*anyopaque) callconv(.c) c.int,
    finalize: *const fn(?*anyopaque) callconv(.c) c.int,
    reset: *const fn(?*anyopaque) callconv(.c) c.int,
    bind_text: *const fn (?*anyopaque, c.int, [*]const u8, c.int, destructor) callconv(.c) c.int,
    bind_int64: *const fn (?*anyopaque, c.int, c.int64) callconv(.c) c.int,
    bind_null: *const fn (?*anyopaque, c.int) callconv(.c) c.int,
    column_text: *const fn (?*anyopaque, c.int) callconv(.c) ?[*]const u8,
    column_bytes: *const fn (?*anyopaque, c.int) callconv(.c) c.int,
    column_int64: *const fn (?*anyopaque, c.int) callconv(.c) c.int64,
    column_type: *const fn (?*anyopaque, c.int) callconv(.c) c.int,
    changes: *const fn (?*anyopaque) callconv(.c) c.int,
    last_insert_rowid: *const fn (?*anyopaque) callconv(.c) c.int64,
    busy_timeout: *const fn (?*anyopaque, c.int) callconv(.c) c.int,

    fn load() Error!Lib {
        var lib = std.DynLib.open("libsqlite3.so.0") catch return error.SqliteLibraryUnavailable;
        errdefer lib.close();
        return .{
            .open_v2 = lib.lookup(@TypeOf(@as(Lib, undefined).open_v2), "sqlite3_open_v2") orelse return error.SqliteLibraryUnavailable,
            .close_v2 = lib.lookup(@TypeOf(@as(Lib, undefined).close_v2), "sqlite3_close_v2") orelse return error.SqliteLibraryUnavailable,
            .errmsg = lib.lookup(@TypeOf(@as(Lib, undefined).errmsg), "sqlite3_errmsg") orelse return error.SqliteLibraryUnavailable,
            .exec = lib.lookup(@TypeOf(@as(Lib, undefined).exec), "sqlite3_exec") orelse return error.SqliteLibraryUnavailable,
            .prepare_v2 = lib.lookup(@TypeOf(@as(Lib, undefined).prepare_v2), "sqlite3_prepare_v2") orelse return error.SqliteLibraryUnavailable,
            .step = lib.lookup(@TypeOf(@as(Lib, undefined).step), "sqlite3_step") orelse return error.SqliteLibraryUnavailable,
            .finalize = lib.lookup(@TypeOf(@as(Lib, undefined).finalize), "sqlite3_finalize") orelse return error.SqliteLibraryUnavailable,
            .reset = lib.lookup(@TypeOf(@as(Lib, undefined).reset), "sqlite3_reset") orelse return error.SqliteLibraryUnavailable,
            .bind_text = lib.lookup(@TypeOf(@as(Lib, undefined).bind_text), "sqlite3_bind_text") orelse return error.SqliteLibraryUnavailable,
            .bind_int64 = lib.lookup(@TypeOf(@as(Lib, undefined).bind_int64), "sqlite3_bind_int64") orelse return error.SqliteLibraryUnavailable,
            .bind_null = lib.lookup(@TypeOf(@as(Lib, undefined).bind_null), "sqlite3_bind_null") orelse return error.SqliteLibraryUnavailable,
            .column_text = lib.lookup(@TypeOf(@as(Lib, undefined).column_text), "sqlite3_column_text") orelse return error.SqliteLibraryUnavailable,
            .column_bytes = lib.lookup(@TypeOf(@as(Lib, undefined).column_bytes), "sqlite3_column_bytes") orelse return error.SqliteLibraryUnavailable,
            .column_int64 = lib.lookup(@TypeOf(@as(Lib, undefined).column_int64), "sqlite3_column_int64") orelse return error.SqliteLibraryUnavailable,
            .column_type = lib.lookup(@TypeOf(@as(Lib, undefined).column_type), "sqlite3_column_type") orelse return error.SqliteLibraryUnavailable,
            .changes = lib.lookup(@TypeOf(@as(Lib, undefined).changes), "sqlite3_changes") orelse return error.SqliteLibraryUnavailable,
            .last_insert_rowid = lib.lookup(@TypeOf(@as(Lib, undefined).last_insert_rowid), "sqlite3_last_insert_rowid") orelse return error.SqliteLibraryUnavailable,
            .busy_timeout = lib.lookup(@TypeOf(@as(Lib, undefined).busy_timeout), "sqlite3_busy_timeout") orelse return error.SqliteLibraryUnavailable,
            .handle = lib,
        };
    }
};

const SQLITE_OK = 0;
const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const SQLITE_OPEN_READWRITE = 0x00000002;
const SQLITE_OPEN_CREATE = 0x00000004;
const SQLITE_OPEN_FULLMUTEX = 0x00010000;
const SQLITE_NULL = 5;

pub const Db = struct {
    lib: Lib,
    handle: ?*anyopaque,

    pub fn open(path: []const u8) Error!Db {
        const lib = try Lib.load();
        const c_path = try std.heap.page_allocator.dupeSentinel(u8, path, 0);
        defer std.heap.page_allocator.free(c_path);
        var handle: ?*anyopaque = null;
        const rc = lib.open_v2(c_path.ptr, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, null);
        if (rc != SQLITE_OK) {
            if (handle) |h| _ = lib.close_v2(h);
            return error.SqliteOpenFailed;
        }
        _ = lib.busy_timeout(handle, 5000);
        return .{ .lib = lib, .handle = handle };
    }

    pub fn close(self: *Db) void {
        if (self.handle) |h| _ = self.lib.close_v2(h);
        self.handle = null;
        self.lib.handle.close();
    }

    pub fn errmsg(self: *Db) []const u8 {
        return std.mem.span(self.lib.errmsg(self.handle));
    }

    pub fn exec(self: *Db, sql: []const u8) Error!void {
        const c_sql = try std.heap.page_allocator.dupeSentinel(u8, sql, 0);
        defer std.heap.page_allocator.free(c_sql);
        var err_out: ?[*:0]u8 = null;
        const rc = self.lib.exec(self.handle, c_sql.ptr, null, null, &err_out);
        if (err_out) |e| {
            // libsqlite manages this allocation; free via sqlite3_free is not
            // bound, so leak the tiny diagnostic rather than freeing wrongly.
            _ = e;
        }
        if (rc != SQLITE_OK) return error.SqliteExecFailed;
    }

    pub fn prepare(self: *Db, sql: []const u8) Error!Stmt {
        const c_sql = try std.heap.page_allocator.dupeSentinel(u8, sql, 0);
        defer std.heap.page_allocator.free(c_sql);
        var handle: ?*anyopaque = null;
        const rc = self.lib.prepare_v2(self.handle, c_sql.ptr, -1, &handle, null);
        if (rc != SQLITE_OK) return error.SqlitePrepareFailed;
        return .{ .db = self, .handle = handle };
    }

    pub fn changes(self: *Db) i64 {
        return self.lib.changes(self.handle);
    }

    pub fn lastInsertRowId(self: *Db) i64 {
        return self.lib.last_insert_rowid(self.handle);
    }
};

pub const Stmt = struct {
    db: *Db,
    handle: ?*anyopaque,

    pub fn bindText(self: *Stmt, index: c_int, text: []const u8) Error!void {
        const rc = self.db.lib.bind_text(self.handle, index, text.ptr, @intCast(text.len), transient);
        if (rc != SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindInt(self: *Stmt, index: c_int, value: i64) Error!void {
        const rc = self.db.lib.bind_int64(self.handle, index, value);
        if (rc != SQLITE_OK) return error.SqliteBindFailed;
    }

    pub fn bindNull(self: *Stmt, index: c_int) Error!void {
        const rc = self.db.lib.bind_null(self.handle, index);
        if (rc != SQLITE_OK) return error.SqliteBindFailed;
    }

    /// Returns true when a row is available, false when the statement is done.
    pub fn step(self: *Stmt) Error!bool {
        const rc = self.db.lib.step(self.handle);
        return switch (rc) {
            SQLITE_ROW => true,
            SQLITE_DONE => false,
            else => error.SqliteStepFailed,
        };
    }

    pub fn reset(self: *Stmt) void {
        _ = self.db.lib.reset(self.handle);
    }

    pub fn finalize(self: *Stmt) void {
        if (self.handle) |h| _ = self.db.lib.finalize(h);
        self.handle = null;
    }

    pub fn columnText(self: *Stmt, index: c_int) []const u8 {
        if (self.db.lib.column_type(self.handle, index) == SQLITE_NULL) return "";
        const ptr = self.db.lib.column_text(self.handle, index) orelse return "";
        const len: usize = @intCast(self.db.lib.column_bytes(self.handle, index));
        return ptr[0..len];
    }

    pub fn columnInt(self: *Stmt, index: c_int) i64 {
        return self.db.lib.column_int64(self.handle, index);
    }

    pub fn columnIsNull(self: *Stmt, index: c_int) bool {
        return self.db.lib.column_type(self.handle, index) == SQLITE_NULL;
    }
};

test "sqlite: create, insert, select, transaction" {
    var db = try Db.open(":memory:");
    defer db.close();

    try db.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT NOT NULL, n INTEGER)");
    try db.exec("BEGIN");
    {
        var st = try db.prepare("INSERT INTO t (name, n) VALUES (?1, ?2)");
        defer st.finalize();
        try st.bindText(1, "alpha");
        try st.bindInt(2, 41);
        _ = try st.step();
    }
    try db.exec("COMMIT");

    var st = try db.prepare("SELECT id, name, n FROM t WHERE name = ?1");
    defer st.finalize();
    try st.bindText(1, "alpha");
    try std.testing.expect(try st.step());
    try std.testing.expectEqualStrings("alpha", st.columnText(1));
    try std.testing.expectEqual(@as(i64, 41), st.columnInt(2));
    try std.testing.expect(!try st.step());
}
