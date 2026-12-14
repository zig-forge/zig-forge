//! Kernel application composition root.

const std = @import("std");
const Config = @import("config.zig").Config;
const store_mod = @import("store.zig");
const Store = store_mod.Store;
const ProviderManager = @import("providers.zig").ProviderManager;
const PullRequests = @import("pullrequests.zig").Store;
const WorkerStore = @import("../workers/store.zig").Store;
const WorkerEngine = @import("../workers/controller.zig").Engine;
const policy_mod = @import("policy.zig");
const PolicyServer = policy_mod.PolicyServer;
const git = @import("../infra/git.zig");
const Principal = store_mod.Principal;
const Visibility = store_mod.Visibility;
const uuid = @import("../infra/uuid.zig");
const time = @import("../infra/time.zig");
const wi = @import("../contracts/workitems.zig");

pub const App = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    config: Config,
    store: Store,
    providers: ProviderManager,
    prs: PullRequests,
    workers: WorkerStore,
    engine: WorkerEngine,
    policy: PolicyServer,
    exe_path: []const u8,

    pub fn init(proc_init: std.process.Init, config: Config) !*App {
        const io = proc_init.io;
        // Long-lived, shared across HTTP and worker threads. The debug
        // SafeAllocator is not safe for this access pattern; the SMP
        // allocator is designed for it.
        const gpa = std.heap.smp_allocator;
        try std.Io.Dir.cwd().createDirPath(io, config.data_dir);
        const db_path = try std.fmt.allocPrint(gpa, "{s}/kernel.sqlite", .{config.data_dir});

        const app = try gpa.create(App);
        errdefer gpa.destroy(app);
        app.* = .{
            .io = io,
            .allocator = gpa,
            .config = config,
            .store = try Store.open(io, gpa, db_path),
            .providers = undefined,
            .prs = undefined,
            .workers = undefined,
            .engine = undefined,
            .policy = undefined,
            .exe_path = try std.process.executablePathAlloc(io, gpa),
        };
        errdefer app.store.close();

        const pr_path = try std.fmt.allocPrint(gpa, "{s}/providers/pullrequests/pullrequests.sqlite", .{config.data_dir});
        const wk_path = try std.fmt.allocPrint(gpa, "{s}/providers/workers/workers.sqlite", .{config.data_dir});
        if (std.mem.lastIndexOfScalar(u8, pr_path, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, pr_path[0..i]);
        if (std.mem.lastIndexOfScalar(u8, wk_path, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, wk_path[0..i]);
        app.prs = try PullRequests.open(io, gpa, pr_path);
        errdefer app.prs.closeDb();
        app.workers = try WorkerStore.open(io, gpa, wk_path);
        errdefer app.workers.close();

        app.providers = try ProviderManager.init(io, gpa, config.data_dir, &app.store, config.default_workitems_provider, config.issues_provider_exe, config.issues_alt_provider_exe);

        const run_dir = try std.fmt.allocPrint(gpa, "{s}/run", .{config.data_dir});
        app.policy = try PolicyServer.init(io, gpa, &app.store, &app.prs, &app.workers, &app.config, run_dir);
        errdefer app.policy.stop();
        try app.policy.startThread();

        app.engine = WorkerEngine.init(io, gpa, &app.store, &app.providers, &app.prs, &app.workers, &app.config, app.policy.socketPath(), app.exe_path);
        // Recover interrupted work from durable state before serving requests.
        app.engine.reconcileAll();
        return app;
    }

    pub fn deinit(self: *App) void {
        self.engine.stop();
        self.policy.stop();
        self.providers.stopAll();
        self.workers.close();
        self.prs.closeDb();
        self.store.close();
        self.allocator.destroy(self);
    }

    pub fn gitRoot(self: *App) []const u8 {
        return self.config.data_dir;
    }

    pub fn repoPath(self: *App, allocator: std.mem.Allocator, repo_id: []const u8) ![]const u8 {
        return std.fmt.allocPrint(allocator, "{s}/repos/{s}.git", .{ self.config.data_dir, repo_id });
    }

    /// Creates bare repo atomically in staging, then records kernel metadata.
    pub fn createRepository(self: *App, allocator: std.mem.Allocator, owner: Principal, name: []const u8, visibility: Visibility) !store_mod.Repository {
        const id = try uuid.newAlloc(self.io, allocator);
        const staging = try std.fmt.allocPrint(allocator, "{s}/staging/{s}.git", .{ self.config.data_dir, id });
        const final_path = try std.fmt.allocPrint(allocator, "{s}/repos/{s}.git", .{ self.config.data_dir, id });
        try std.Io.Dir.cwd().createDirPath(self.io, staging);
        try git.initBare(self.io, allocator, staging);
        try self.installHook(staging);
        try std.Io.Dir.cwd().createDirPath(self.io, try std.fmt.allocPrint(allocator, "{s}/repos", .{self.config.data_dir}));
        try std.Io.Dir.renameAbsolute(staging, final_path, self.io);
        return self.store.createRepository(allocator, id, owner, name, visibility, final_path);
    }

    pub fn installHook(self: *App, repo_path: []const u8) !void {
        try policy_mod.installHook(self.io, self.allocator, repo_path);
    }

    pub fn callIssueProvider(self: *App, allocator: std.mem.Allocator, repo_id: []const u8, method: []const u8, params: anytype) !std.json.Value {
        return self.providers.call(allocator, repo_id, "workitems", method, params);
    }

    pub fn recordEvent(self: *App, type_name: []const u8, repo_id: ?[]const u8, subject_kind: ?[]const u8, subject_id: ?[]const u8, subject_number: ?i64, actor_id: ?[]const u8, payload: []const u8) !i64 {
        return self.store.appendEvent(type_name, repo_id, subject_kind, subject_id, subject_number, actor_id, payload);
    }

    pub fn newId(self: *App, allocator: std.mem.Allocator) ![]u8 {
        return uuid.newAlloc(self.io, allocator);
    }

    pub fn now(self: *App) [20]u8 {
        return time.nowRfc3339(self.io);
    }
};
