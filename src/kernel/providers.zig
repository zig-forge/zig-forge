//! Provider registry, supervision and RPC dispatch.

const std = @import("std");
const sync = @import("../infra/sync.zig");
const Store = @import("store.zig").Store;
const rpc = @import("../infra/rpc.zig");

pub const ProviderEntry = struct {
    id: []const u8,
    exe: []const u8,
    socket: []const u8,
    db: []const u8,
    child: ?std.process.Child = null,
    healthy: bool = false,
};

pub const ProviderManager = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    store: *Store,
    entries: []ProviderEntry,
    mutex: sync.Mutex = .{},

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        data_dir: []const u8,
        store: *Store,
        default_provider: []const u8,
        issues_exe: []const u8,
        issues_alt_exe: []const u8,
    ) !ProviderManager {
        const run_dir = try std.fmt.allocPrint(allocator, "{s}/run", .{data_dir});
        try std.Io.Dir.cwd().createDirPath(io, run_dir);
        var entries = try allocator.alloc(ProviderEntry, 2);
        entries[0] = .{
            .id = "builtin.issues",
            .exe = issues_exe,
            .socket = try std.fmt.allocPrint(allocator, "{s}/issues.sock", .{run_dir}),
            .db = try std.fmt.allocPrint(allocator, "{s}/providers/issues/issues.sqlite", .{data_dir}),
        };
        entries[1] = .{
            .id = "example.issues-alt",
            .exe = issues_alt_exe,
            .socket = try std.fmt.allocPrint(allocator, "{s}/issues-alt.sock", .{run_dir}),
            .db = try std.fmt.allocPrint(allocator, "{s}/providers/issues-alt/issues-alt.sqlite", .{data_dir}),
        };
        try store.setBinding("instance", "workitems", default_provider);
        try store.setBinding("instance", "pullrequests", "builtin.pullrequests");
        try store.setBinding("instance", "workers", "builtin.workers");
        return .{ .io = io, .allocator = allocator, .store = store, .entries = entries };
    }

    fn find(self: *ProviderManager, id: []const u8) ?*ProviderEntry {
        for (self.entries) |*e| if (std.mem.eql(u8, e.id, id)) return e;
        return null;
    }

    pub fn startAll(self: *ProviderManager) !void {
        for (self.entries) |*e| self.start(e) catch |err| {
            std.log.warn("provider {s} failed to start: {s}", .{ e.id, @errorName(err) });
        };
    }

    pub fn stopAll(self: *ProviderManager) void {
        for (self.entries) |*e| self.stop(e);
    }

    fn start(self: *ProviderManager, entry: *ProviderEntry) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (entry.child != null and entry.healthy) return;
        if (entry.child) |*c| {
            c.kill(self.io);
            _ = c.wait(self.io) catch {};
            entry.child = null;
        }
        if (std.mem.lastIndexOfScalar(u8, entry.db, '/')) |idx| {
            try std.Io.Dir.cwd().createDirPath(self.io, entry.db[0..idx]);
        }
        std.Io.Dir.cwd().deleteFile(self.io, entry.socket) catch {};
        const child = try std.process.spawn(self.io, .{
            .argv = &.{ entry.exe, "--socket", entry.socket, "--db", entry.db, "--name", entry.id },
            .stdin = .ignore,
            .stdout = .inherit,
            .stderr = .inherit,
        });
        entry.child = child;
        entry.healthy = false;
        // Wait for the socket to accept connections.
        var attempts: usize = 0;
        while (attempts < 100) : (attempts += 1) {
            const address = std.Io.net.UnixAddress.init(entry.socket) catch return error.SocketPathTooLong;
            var stream = address.connect(self.io) catch {
                std.Io.sleep(self.io, std.Io.Duration.fromMilliseconds(20), .awake) catch {};
                continue;
            };
            stream.close(self.io);
            entry.healthy = true;
            return;
        }
        return error.ProviderStartTimeout;
    }

    fn stop(self: *ProviderManager, entry: *ProviderEntry) void {
        if (entry.child) |*c| {
            c.kill(self.io);
            _ = c.wait(self.io) catch {};
            entry.child = null;
        }
        entry.healthy = false;
    }

    pub fn callOn(self: *ProviderManager, allocator: std.mem.Allocator, provider_id: []const u8, method: []const u8, params: anytype) !std.json.Value {
        const entry = self.find(provider_id) orelse return error.ProviderNotInstalled;
        try self.start(entry);
        var client = rpc.Client.init(self.io, allocator, entry.socket);
        const result = client.call(method, params) catch |err| {
            entry.healthy = false;
            return err;
        };
        return result;
    }

    pub fn call(self: *ProviderManager, allocator: std.mem.Allocator, repo_id: ?[]const u8, capability: []const u8, method: []const u8, params: anytype) !std.json.Value {
        const binding = (try self.store.getBinding(allocator, repo_id, capability)) orelse return error.ProviderNotBound;
        return self.callOn(allocator, binding.provider_id, method, params);
    }

    pub fn bindingId(self: *ProviderManager, allocator: std.mem.Allocator, repo_id: ?[]const u8, capability: []const u8) ![]const u8 {
        const binding = (try self.store.getBinding(allocator, repo_id, capability)) orelse return error.ProviderNotBound;
        return binding.provider_id;
    }
};
