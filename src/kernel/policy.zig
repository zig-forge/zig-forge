//! Receive-pack policy service.
//!
//! Git hooks are a notification/containment mechanism; this kernel service is
//! the authority. The generated pre-receive hook forwards every ref update to
//! the kernel over a private Unix socket and fails closed if the service is
//! unavailable.

const std = @import("std");
const rpc = @import("../infra/rpc.zig");
const git = @import("../infra/git.zig");
const Store = @import("store.zig").Store;
const PullRequests = @import("pullrequests.zig").Store;
const WorkerStore = @import("../workers/store.zig").Store;
const Config = @import("config.zig").Config;

pub const RefUpdate = struct { old: []const u8, new: []const u8, ref: []const u8 };
pub const PolicyRequest = struct {
    repo_id: []const u8,
    actor: []const u8,
    refs: []const RefUpdate,
    /// Git's quarantine object directory/alternates from the receive hook, so
    /// ancestry checks can see objects that are not yet in the repository.
    object_directory: ?[]const u8 = null,
    alternate_object_directories: ?[]const u8 = null,
};
pub const RefDecision = struct { ref: []const u8, allow: bool, reason: []const u8 };
pub const PolicyResponse = struct { allow: bool, refs: []const RefDecision };

pub const PolicyServer = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    store: *Store,
    prs: *PullRequests,
    workers: *WorkerStore,
    config: *const Config,
    listener: std.Io.net.Server,
    socket: []const u8,
    thread: ?std.Thread = null,
    shutdown: std.atomic.Value(bool) = .init(false),

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        store: *Store,
        prs: *PullRequests,
        workers: *WorkerStore,
        config: *const Config,
        run_dir: []const u8,
    ) !PolicyServer {
        try std.Io.Dir.cwd().createDirPath(io, run_dir);
        const socket = try std.fmt.allocPrint(allocator, "{s}/hook.sock", .{run_dir});
        std.Io.Dir.cwd().deleteFile(io, socket) catch {};
        const address = try std.Io.net.UnixAddress.init(socket);
        return .{
            .io = io,
            .allocator = allocator,
            .store = store,
            .prs = prs,
            .workers = workers,
            .config = config,
            .listener = try address.listen(io, .{}),
            .socket = socket,
        };
    }

    pub fn startThread(self: *PolicyServer) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    pub fn socketPath(self: *PolicyServer) []const u8 {
        return self.socket;
    }

    pub fn stop(self: *PolicyServer) void {
        self.shutdown.store(true, .release);
        self.listener.deinit(self.io);
        if (self.thread) |t| {
            t.join();
            self.thread = null;
        }
    }

    fn run(self: *PolicyServer) void {
        while (!self.shutdown.load(.acquire)) {
            const stream = self.listener.accept(self.io) catch return;
            self.handle(stream) catch |err| {
                std.log.warn("policy request failed: {s}", .{@errorName(err)});
            };
        }
    }

    fn handle(self: *PolicyServer, stream: std.Io.net.Stream) !void {
        defer stream.close(self.io);
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var conn = rpc.ServerConnection{ .io = self.io, .stream = stream, .allocator = a };
        const req = (try conn.readRequest()) orelse return;
        const method = req.method orelse return;
        if (!std.mem.eql(u8, method, "hook.check")) return;
        const params = req.params orelse return;
        const input = try rpc.fromValue(a, PolicyRequest, params);
        const response = try self.evaluate(a, input);
        try conn.respond(req.id, try rpc.toValue(a, response), null);
    }

    pub fn evaluate(self: *PolicyServer, a: std.mem.Allocator, input: PolicyRequest) !PolicyResponse {
        const repo = (try self.store.findRepositoryById(a, input.repo_id)) orelse {
            return .{ .allow = false, .refs = try a.dupe(RefDecision, &.{}) };
        };
        const actor = try self.store.findPrincipalByLogin(a, input.actor);
        const worker = if (actor) |p| try self.workers.getWorkerByPrincipal(a, p.id) else null;

        var decisions = std.ArrayList(RefDecision).empty;
        var all_allow = true;
        for (input.refs) |upd| {
            const zero = std.mem.allEqual(u8, upd.new, '0');
            var allow = false;
            var reason: []const u8 = "denied by policy";

            if (std.mem.startsWith(u8, upd.ref, "refs/heads/")) {
                const branch = upd.ref["refs/heads/".len..];
                const is_protected = repo.protected_main and std.mem.eql(u8, branch, repo.default_branch);
                const is_owner = if (actor) |p| std.mem.eql(u8, p.id, repo.owner_id) else false;
                const is_admin = if (actor) |p| p.is_admin else false;
                if (is_protected) {
                    if (zero) {
                        reason = "protected branch deletion denied";
                    } else if (worker != null) {
                        reason = "workers may not write protected branches";
                    } else if (is_owner or is_admin) {
                        // A fast-forward (or creation) is required even for owners.
                        if (std.mem.allEqual(u8, upd.old, '0')) {
                            allow = true;
                            reason = "protected branch created by owner";
                        } else {
                            const anc = try isAncestor(self.io, self.allocator, repo.storage_path, upd.old, upd.new, input.object_directory, input.alternate_object_directories);
                            if (anc) {
                                allow = true;
                                reason = "fast-forward by owner";
                            } else {
                                reason = "non-fast-forward update to protected branch denied";
                            }
                        }
                    } else {
                        reason = "protected branch requires owner/admin or reviewed merge";
                    }
                } else if (worker) |w| {
                    const prefix = try std.fmt.allocPrint(a, "workers/{s}/", .{w.name});
                    if (std.mem.startsWith(u8, branch, prefix)) {
                        allow = true;
                        reason = "worker branch";
                    } else {
                        reason = "worker may only push its own worker branch";
                    }
                } else if (is_owner or is_admin) {
                    allow = true;
                    reason = "feature branch by owner";
                } else {
                    reason = "insufficient repository permission";
                }
            } else if (std.mem.startsWith(u8, upd.ref, "refs/tags/")) {
                if (actor != null and (actor.?.is_admin or std.mem.eql(u8, actor.?.id, repo.owner_id))) {
                    allow = true;
                    reason = "tag by owner";
                }
            } else {
                reason = "unsupported ref namespace";
            }

            if (!allow) all_allow = false;
            try decisions.append(a, .{ .ref = try a.dupe(u8, upd.ref), .allow = allow, .reason = reason });
            try self.store.audit(if (actor) |p| p.id else null, "git.receive", repo.id, upd.ref, if (allow) "allow" else "deny", reason);
        }
        return .{ .allow = all_allow, .refs = try decisions.toOwnedSlice(a) };
    }
};

fn isAncestor(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo: []const u8,
    old: []const u8,
    new: []const u8,
    object_directory: ?[]const u8,
    alternate_object_directories: ?[]const u8,
) !bool {
    var env = std.process.Environ.Map.init(allocator);
    defer env.deinit();
    try env.put("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    if (object_directory) |v| try env.put("GIT_OBJECT_DIRECTORY", v);
    if (alternate_object_directories) |v| try env.put("GIT_ALTERNATE_OBJECT_DIRECTORIES", v);
    const out = try git.run(io, allocator, &.{ "git", "merge-base", "--is-ancestor", old, new }, repo, &env);
    defer allocator.free(out.stdout);
    defer allocator.free(out.stderr);
    return out.term.success();
}

/// Writes the policy-forwarding pre-receive hook into a bare repository.
pub fn installHook(io: std.Io, allocator: std.mem.Allocator, repo_path: []const u8) !void {
    const hooks_dir = try std.fmt.allocPrint(allocator, "{s}/.forge-hooks", .{repo_path});
    defer allocator.free(hooks_dir);
    try std.Io.Dir.cwd().createDirPath(io, hooks_dir);
    const hook_path = try std.fmt.allocPrint(allocator, "{s}/pre-receive", .{hooks_dir});
    defer allocator.free(hook_path);
    const script =
        \\#!/bin/sh
        \\# Installed by Zig Forge. Policy is evaluated by the kernel, never here.
        \\exec "${ZIGFORGE_BIN:-zigforge}" hook-check \
        \\  --repo-id "${ZIGFORGE_REPO_ID}" \
        \\  --actor "${REMOTE_USER:-${ZIGFORGE_ACTOR:-anonymous}}" \
        \\  --socket "${ZIGFORGE_POLICY_SOCKET}"
        \\
    ;
    const file = try std.Io.Dir.cwd().createFile(io, hook_path, .{ .permissions = @enumFromInt(0o755) });
    defer file.close(io);
    var buf: [1024]u8 = undefined;
    var writer = file.writer(io, &buf);
    try writer.interface.writeAll(script);
    try writer.interface.flush();
}

/// Client side of the pre-receive hook.
pub fn hookCheck(init: std.process.Init, repo_id: []const u8, actor: []const u8, socket: []const u8) !u8 {
    const io = init.io;
    const gpa = init.gpa;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var refs = std.ArrayList(RefUpdate).empty;
    var stdin_buf: [16 * 1024]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &stdin_buf);
    while (true) {
        const maybe_line = try stdin.interface.takeDelimiter('\n');
        const line = maybe_line orelse break;
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0) continue;
        var parts = std.mem.splitScalar(u8, trimmed, ' ');
        const old = parts.next() orelse continue;
        const new = parts.next() orelse continue;
        const ref = parts.next() orelse continue;
        try refs.append(a, .{ .old = try a.dupe(u8, old), .new = try a.dupe(u8, new), .ref = try a.dupe(u8, ref) });
    }

    var client = rpc.Client.init(io, a, socket);
    const result = client.call("hook.check", PolicyRequest{
        .repo_id = repo_id,
        .actor = actor,
        .refs = try refs.toOwnedSlice(a),
        .object_directory = init.environ_map.get("GIT_OBJECT_DIRECTORY"),
        .alternate_object_directories = init.environ_map.get("GIT_ALTERNATE_OBJECT_DIRECTORIES"),
    }) catch {
        const err = std.Io.File.stderr().writer(io, &.{});
        var e = err;
        try e.interface.writeAll("zigforge: policy service unavailable; rejecting push\n");
        try e.interface.flush();
        return 1;
    };
    const response = try rpc.fromValue(a, PolicyResponse, result);
    if (!response.allow) {
        var e = std.Io.File.stderr().writer(io, &.{});
        for (response.refs) |d| {
            if (!d.allow) try e.interface.print("zigforge: {s}: {s}\n", .{ d.ref, d.reason });
        }
        try e.interface.flush();
        return 1;
    }
    return 0;
}
