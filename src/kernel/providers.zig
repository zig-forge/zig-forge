//! Provider registry, supervision, capability negotiation and RPC dispatch.
//!
//! Installed components are recorded in the kernel database (manifest,
//! executable, socket, data path, approved capability). Adding a component is
//! an operator action through the CLI/API, never a kernel source change.

const std = @import("std");
const Store = @import("store.zig").Store;
const ProviderInstance = @import("store.zig").ProviderInstance;
const rpc = @import("../infra/rpc.zig");
const wi = @import("../contracts/workitems.zig");

pub const ProviderEntry = struct {
    id: []const u8,
    exe: []const u8,
    socket: []const u8,
    db: []const u8,
    capability: []const u8,
    approved: bool,
    negotiated: bool = false,
    child: ?std.process.Child = null,
    healthy: bool = false,
};

pub const ProviderManager = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    store: *Store,
    data_dir: []const u8,
    entries: std.ArrayList(ProviderEntry),
    mutex: @import("../infra/sync.zig").Mutex = .{},

    /// Seeds the bundled default providers if absent and loads every approved
    /// provider from the registry.
    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        data_dir: []const u8,
        store: *Store,
        default_provider: []const u8,
        issues_exe: []const u8,
        issues_alt_exe: []const u8,
        pullrequests_exe: []const u8,
    ) !ProviderManager {
        const run_dir = try std.fmt.allocPrint(allocator, "{s}/run", .{data_dir});
        try std.Io.Dir.cwd().createDirPath(io, run_dir);
        try seedBundled(allocator, store, data_dir, "builtin.issues", issues_exe, "workitems",
            \\{"manifest_version":1,"id":"builtin.issues","version":"0.1.0","protocol":{"major":1,"minor":0},"provides":[{"capability":"workitems","major":1,"minor":0}],"entrypoint":"zigforge-issues","transport":"unix-jsonrpc","permissions":["repo.metadata.read","workitems.own.read","workitems.own.write"],"data_schema":1}
        );
        try seedBundled(allocator, store, data_dir, "example.issues-alt", issues_alt_exe, "workitems",
            \\{"manifest_version":1,"id":"example.issues-alt","version":"0.1.0","protocol":{"major":1,"minor":0},"provides":[{"capability":"workitems","major":1,"minor":0}],"entrypoint":"zigforge-issues-alt","transport":"unix-jsonrpc","permissions":["repo.metadata.read","workitems.own.read","workitems.own.write"],"data_schema":1}
        );
        try seedBundled(allocator, store, data_dir, "builtin.pullrequests", pullrequests_exe, "pullrequests",
            \\{"manifest_version":1,"id":"builtin.pullrequests","version":"0.1.0","protocol":{"major":1,"minor":0},"provides":[{"capability":"pullrequests","major":1,"minor":0},{"capability":"reviews","major":1,"minor":0}],"entrypoint":"zigforge-pullrequests","transport":"unix-jsonrpc","permissions":["repo.metadata.read","pullrequests.own.read","pullrequests.own.write"],"data_schema":1}
        );
        try store.setBinding("instance", "workitems", default_provider);
        try store.setBinding("instance", "pullrequests", "builtin.pullrequests");
        try store.setBinding("instance", "workers", "builtin.workers");

        var self = ProviderManager{
            .io = io,
            .allocator = allocator,
            .store = store,
            .data_dir = data_dir,
            .entries = std.ArrayList(ProviderEntry).empty,
        };
        try self.reload();
        return self;
    }

    /// (Re)loads approved provider instances from the registry.
    pub fn reload(self: *ProviderManager) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const installed = try self.store.listProviderInstances(self.allocator);
        // Resolve bare executable names next to the running kernel binary.
        // PATH lookup is not reliable in minimal containers, and an explicit
        // path is also what an installed layout provides.
        var bin_dir: []const u8 = "";
        if (std.process.executablePathAlloc(self.io, self.allocator)) |exe| {
            if (std.fs.path.dirname(exe)) |d| bin_dir = try self.allocator.dupe(u8, d);
        } else |_| {}
        self.entries.clearRetainingCapacity();
        for (installed) |p| {
            if (!p.approved) continue;
            var exe: []const u8 = p.exe_path;
            if (std.mem.indexOfScalar(u8, exe, '/') == null and bin_dir.len > 0) {
                const candidate = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ bin_dir, exe });
                if (std.Io.Dir.cwd().openFile(self.io, candidate, .{})) |f| {
                    f.close(self.io);
                    exe = candidate;
                } else |_| {}
            }
            // Runtime paths are derived from the *current* data root, never
            // from stored absolute paths: the same data directory may be
            // mounted at a different path (native vs container).
            try self.entries.append(self.allocator, .{
                .id = p.id,
                .exe = exe,
                .socket = try std.fmt.allocPrint(self.allocator, "{s}/run/{s}.sock", .{ self.data_dir, p.id }),
                .db = try std.fmt.allocPrint(self.allocator, "{s}/providers/{s}/{s}.sqlite", .{ self.data_dir, p.id, p.id }),
                .capability = p.capability,
                .approved = true,
            });
        }
    }

    fn find(self: *ProviderManager, id: []const u8) ?*ProviderEntry {
        for (self.entries.items) |*e| if (std.mem.eql(u8, e.id, id)) return e;
        return null;
    }

    pub fn startAll(self: *ProviderManager) !void {
        for (self.entries.items) |*e| self.start(e) catch |err| {
            std.log.warn("provider {s} failed to start: {s}", .{ e.id, @errorName(err) });
        };
    }

    pub fn stopAll(self: *ProviderManager) void {
        for (self.entries.items) |*e| self.stop(e);
    }

    fn start(self: *ProviderManager, entry: *ProviderEntry) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (entry.child != null and entry.healthy) return;
        if (entry.child) |*c| {
            // kill() terminates and reaps the child; calling wait() after it
            // would assert because the handle is already released.
            c.kill(self.io);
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
        entry.negotiated = false;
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
            // kill() terminates and reaps the child; calling wait() after it
            // would assert because the handle is already released.
            c.kill(self.io);
            entry.child = null;
        }
        entry.healthy = false;
        entry.negotiated = false;
    }

    /// Verifies protocol compatibility and the declared capability through the
    /// provider's own handshake before routing any domain call.
    fn negotiate(self: *ProviderManager, entry: *ProviderEntry, client: *rpc.Client) !void {
        if (entry.negotiated) return;
        const hello_val = try client.call("provider.hello", .{});
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const hello = try rpc.fromValue(arena.allocator(), wi.HelloResult, hello_val);
        if (hello.protocol.major != 1) return error.IncompatibleProtocol;
        if (!std.mem.eql(u8, hello.name, entry.id)) return error.ProviderIdentityMismatch;
        var has_capability = false;
        for (hello.capabilities) |cap| {
            if (std.mem.startsWith(u8, cap, entry.capability)) has_capability = true;
        }
        if (!has_capability) return error.CapabilityNotProvided;
        entry.negotiated = true;
    }

    pub fn callOn(self: *ProviderManager, allocator: std.mem.Allocator, provider_id: []const u8, method: []const u8, params: anytype) !std.json.Value {
        const entry = self.find(provider_id) orelse return error.ProviderNotInstalled;
        try self.start(entry);
        var client = rpc.Client.init(self.io, allocator, entry.socket);
        self.negotiate(entry, &client) catch |err| {
            entry.healthy = false;
            entry.negotiated = false;
            return err;
        };
        const result = client.call(method, params) catch |err| {
            entry.healthy = false;
            entry.negotiated = false;
            if (client.last_error) |le| {
                if (le.code == rpc.code.not_found) return error.NotFound;
                if (le.code == rpc.code.conflict) return error.Conflict;
                if (le.code == rpc.code.unsupported) return error.Unsupported;
            }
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

    pub fn listInstances(self: *ProviderManager, a: std.mem.Allocator) ![]ProviderInstance {
        return self.store.listProviderInstances(a);
    }
};

fn seedBundled(
    a: std.mem.Allocator,
    store: *Store,
    data_dir: []const u8,
    id: []const u8,
    exe: []const u8,
    capability: []const u8,
    manifest: []const u8,
) !void {
    if (try store.getProviderInstance(a, id) != null) return;
    try store.upsertProviderInstance(
        a,
        id,
        "0.1.0",
        exe,
        try std.fmt.allocPrint(a, "{s}/run/{s}.sock", .{ data_dir, id }),
        try std.fmt.allocPrint(a, "{s}/providers/{s}/{s}.sqlite", .{ data_dir, id, id }),
        capability,
        manifest,
        true,
    );
}
