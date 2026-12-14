const std = @import("std");
const Config = @import("kernel/config.zig").Config;
const App = @import("kernel/app.zig").App;
const httpd = @import("kernel/httpd.zig");
const Store = @import("kernel/store.zig").Store;
const WorkerStore = @import("workers/store.zig").Store;
const git = @import("infra/git.zig");
const uuid = @import("infra/uuid.zig");
const policy = @import("kernel/policy.zig");
const Manifest = @import("kernel/manifest.zig").Manifest;
const executor = @import("workers/executor.zig");

const ArgsView = struct {
    args: []const [:0]const u8,
    i: usize = 1,

    fn next(self: *ArgsView) ?[]const u8 {
        if (self.i >= self.args.len) return null;
        defer self.i += 1;
        return self.args[self.i];
    }

    fn value(self: *ArgsView) ![]const u8 {
        return self.next() orelse error.MissingValue;
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const cli_a = init.arena.allocator();
    const argv = try std.process.Args.toSlice(init.minimal.args, init.arena.allocator());
    var view = ArgsView{ .args = argv };
    const command = view.next() orelse "serve";

    var stdout = std.Io.File.stdout().writer(io, &.{});

    if (std.mem.eql(u8, command, "version")) {
        try stdout.interface.writeAll("zigforge 0.0.1 (feasibility prototype)\n");
        return;
    }

    if (std.mem.eql(u8, command, "serve")) {
        const cfg = try Config.parse(init);
        const app = try App.init(init, cfg);
        defer app.deinit();
        try app.providers.startAll();
        // Recover interrupted work from durable state once components are up.
        app.engine.reconcileAll();
        try httpd.serve(app);
        return;
    }

    if (std.mem.eql(u8, command, "init")) {
        var data_dir: []const u8 = "./var/dev";
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value() else return error.UnknownFlag;
        }
        try std.Io.Dir.cwd().createDirPath(io, data_dir);
        const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, path);
        store.close();
        try stdout.interface.print("initialized {s}\n", .{data_dir});
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "user")) {
        const sub = view.next() orelse return error.MissingCommand;
        if (!std.mem.eql(u8, sub, "create")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
        var login: ?[]const u8 = null;
        var admin = false;
        var password: ?[]const u8 = null;
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
            else if (std.mem.eql(u8, arg, "--login")) login = try view.value()
            else if (std.mem.eql(u8, arg, "--admin")) admin = true
            else if (std.mem.eql(u8, arg, "--password")) password = try view.value()
            else return error.UnknownFlag;
        }
        const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, path);
        defer store.close();
        var arena = std.heap.ArenaAllocator.init(cli_a);
        defer arena.deinit();
        const a = arena.allocator();
        var generated: [64]u8 = undefined;
        var pw: []const u8 = undefined;
        if (password) |p| {
            pw = p;
        } else {
            var raw: [16]u8 = undefined;
            try io.randomSecure(&raw);
            pw = try std.fmt.bufPrint(&generated, "{s}", .{std.fmt.bytesToHex(&raw, .lower)[0..]});
        }
        const p = try store.createPrincipal(a, .human, login orelse return error.MissingLogin, login.?, admin, pw);
        try stdout.interface.print("created user {s} ({s})\n", .{ p.login, p.id });
        if (password == null) try stdout.interface.print("one-time password: {s}\n", .{pw});
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "token")) {
        const sub = view.next() orelse return error.MissingCommand;
        if (!std.mem.eql(u8, sub, "create")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
        var login: ?[]const u8 = null;
        var name: []const u8 = "cli";
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
            else if (std.mem.eql(u8, arg, "--login")) login = try view.value()
            else if (std.mem.eql(u8, arg, "--name")) name = try view.value()
            else return error.UnknownFlag;
        }
        const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, path);
        defer store.close();
        var arena = std.heap.ArenaAllocator.init(cli_a);
        defer arena.deinit();
        const a = arena.allocator();
        const p = (try store.findPrincipalByLogin(a, login orelse return error.MissingLogin)) orelse return error.UserNotFound;
        const token = try store.createToken(a, p.id, name, "read,write");
        try stdout.interface.print("{s}\n", .{token});
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "repo")) {
        const sub = view.next() orelse return error.MissingCommand;
        if (!std.mem.eql(u8, sub, "create")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
        var owner_login: ?[]const u8 = null;
        var name: ?[]const u8 = null;
        var public = false;
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
            else if (std.mem.eql(u8, arg, "--owner")) owner_login = try view.value()
            else if (std.mem.eql(u8, arg, "--name")) name = try view.value()
            else if (std.mem.eql(u8, arg, "--public")) public = true
            else return error.UnknownFlag;
        }
        const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, path);
        defer store.close();
        var arena = std.heap.ArenaAllocator.init(cli_a);
        defer arena.deinit();
        const a = arena.allocator();
        const owner = (try store.findPrincipalByLogin(a, owner_login orelse return error.MissingOwner)) orelse return error.UserNotFound;
        const id = try uuid.newAlloc(io, a);
        const staging = try std.fmt.allocPrint(a, "{s}/staging/{s}.git", .{ data_dir, id });
        const final_path = try std.fmt.allocPrint(a, "{s}/repos/{s}.git", .{ data_dir, id });
        try std.Io.Dir.cwd().createDirPath(io, staging);
        try git.initBare(io, a, staging);
        try policy.installHook(io, a, staging);
        try std.Io.Dir.cwd().createDirPath(io, try std.fmt.allocPrint(a, "{s}/repos", .{data_dir}));
        try std.Io.Dir.renameAbsolute(staging, final_path, io);
        const repo = try store.createRepository(a, id, owner, name orelse return error.MissingName, if (public) .public else .private, final_path);
        try stdout.interface.print("created {s}/{s} ({s})\n", .{ repo.owner_login, repo.name, repo.id });
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "provider")) {
        const sub = view.next() orelse return error.MissingCommand;
        var data_dir: []const u8 = "./var/dev";
        if (std.mem.eql(u8, sub, "install")) {
            var manifest_path: ?[]const u8 = null;
            var exe_path: ?[]const u8 = null;
            var approve = true;
            while (view.next()) |arg| {
                if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
                else if (std.mem.eql(u8, arg, "--manifest")) manifest_path = try view.value()
                else if (std.mem.eql(u8, arg, "--exe")) exe_path = try view.value()
                else if (std.mem.eql(u8, arg, "--no-approve")) approve = false
                else return error.UnknownFlag;
            }
            const manifest = try Manifest.load(cli_a, manifest_path orelse return error.MissingManifest, io);
            const exe = exe_path orelse manifest.entrypoint;
            const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path.?, cli_a, .limited(1024 * 1024));
            const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
            var store = try Store.open(io, cli_a, path);
            defer store.close();
            try store.upsertProviderInstance(
                cli_a,
                manifest.id,
                manifest.version,
                exe,
                try std.fmt.allocPrint(cli_a, "{s}/run/{s}.sock", .{ data_dir, manifest.id }),
                try std.fmt.allocPrint(cli_a, "{s}/providers/{s}/{s}.sqlite", .{ data_dir, manifest.id, manifest.id }),
                manifest.provides[0].capability,
                manifest_bytes,
                approve,
            );
            try stdout.interface.print("installed {s} {s} ({s}){s}\n", .{ manifest.id, manifest.version, exe, if (approve) "" else " [not approved]" });
            try stdout.interface.flush();
            return;
        }
        if (std.mem.eql(u8, sub, "list")) {
            while (view.next()) |arg| {
                if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value() else return error.UnknownFlag;
            }
            const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
            var store = try Store.open(io, cli_a, path);
            defer store.close();
            const list = try store.listProviderInstances(cli_a);
            for (list) |p| {
                try stdout.interface.print("{s}\t{s}\t{s}\t{s}\n", .{ p.id, p.version, p.capability, if (p.approved) "approved" else "pending" });
            }
            try stdout.interface.flush();
            return;
        }
        if (!std.mem.eql(u8, sub, "bind")) return error.UnknownCommand;
        var repo_spec: ?[]const u8 = null;
        var capability: []const u8 = "workitems";
        var provider_id: []const u8 = "builtin.issues";
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
            else if (std.mem.eql(u8, arg, "--repo")) repo_spec = try view.value()
            else if (std.mem.eql(u8, arg, "--capability")) capability = try view.value()
            else if (std.mem.eql(u8, arg, "--provider")) provider_id = try view.value()
            else return error.UnknownFlag;
        }
        const path = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, path);
        defer store.close();
        var scope: []const u8 = "instance";
        if (repo_spec) |spec| {
            const slash = std.mem.indexOfScalar(u8, spec, '/') orelse return error.BadRepoSpec;
            const repo = (try store.findRepository(cli_a, spec[0..slash], spec[slash + 1 ..])) orelse return error.RepoNotFound;
            scope = try std.fmt.allocPrint(cli_a, "repo:{s}", .{repo.id});
        }
        try store.setBinding(scope, capability, provider_id);
        try stdout.interface.print("bound {s}/{s} = {s}\n", .{ scope, capability, provider_id });
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "worker")) {
        const sub = view.next() orelse return error.MissingCommand;
        if (std.mem.eql(u8, sub, "update")) {
            var data_dir: []const u8 = "./var/dev";
            var name: ?[]const u8 = null;
            var model: ?[]const u8 = null;
            var reasoning: ?[]const u8 = null;
            var runtime: ?[]const u8 = null;
            while (view.next()) |arg| {
                if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
                else if (std.mem.eql(u8, arg, "--name")) name = try view.value()
                else if (std.mem.eql(u8, arg, "--model")) model = try view.value()
                else if (std.mem.eql(u8, arg, "--reasoning")) reasoning = try view.value()
                else if (std.mem.eql(u8, arg, "--runtime")) runtime = try view.value()
                else return error.UnknownFlag;
            }
            const wpath = try std.fmt.allocPrint(cli_a, "{s}/providers/workers/workers.sqlite", .{data_dir});
            var wstore = try WorkerStore.open(io, cli_a, wpath);
            defer wstore.close();
            try wstore.updateProfile(name orelse return error.MissingName, model, reasoning, runtime);
            try stdout.interface.print("updated worker {s}\n", .{name.?});
            try stdout.interface.flush();
            return;
        }
        if (!std.mem.eql(u8, sub, "create")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
        var name: ?[]const u8 = null;
        var model: []const u8 = "opencode/subq-savant-1.4-free";
        var reasoning: []const u8 = "high";
        var role: []const u8 = "Developer";
        var max_concurrent: i64 = 1;
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--data-dir")) data_dir = try view.value()
            else if (std.mem.eql(u8, arg, "--name")) name = try view.value()
            else if (std.mem.eql(u8, arg, "--model")) model = try view.value()
            else if (std.mem.eql(u8, arg, "--reasoning")) reasoning = try view.value()
            else if (std.mem.eql(u8, arg, "--role")) role = try view.value()
            else if (std.mem.eql(u8, arg, "--max-concurrent")) max_concurrent = try std.fmt.parseInt(i64, try view.value(), 10)
            else return error.UnknownFlag;
        }
        const login = name orelse return error.MissingName;
        const kpath = try std.fmt.allocPrint(cli_a, "{s}/kernel.sqlite", .{data_dir});
        var store = try Store.open(io, cli_a, kpath);
        defer store.close();
        const wpath = try std.fmt.allocPrint(cli_a, "{s}/providers/workers/workers.sqlite", .{data_dir});
        if (std.mem.lastIndexOfScalar(u8, wpath, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, wpath[0..i]);
        var wstore = try WorkerStore.open(io, cli_a, wpath);
        defer wstore.close();
        var arena = std.heap.ArenaAllocator.init(cli_a);
        defer arena.deinit();
        const a = arena.allocator();
        const principal = (try store.findPrincipalByLogin(a, login)) orelse try store.createPrincipal(a, .worker, login, login, false, null);
        const w = try wstore.createWorker(a, principal.id, login, role, model, reasoning, "implementation,testing", max_concurrent, "fake");
        try stdout.interface.print("created worker {s} ({s})\n", .{ w.name, w.id });
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "sandbox-run")) {
        var image: []const u8 = "";
        var workspace: []const u8 = ".";
        var network: []const u8 = "none";
        var timeout_s: u32 = 300;
        var cpus: f64 = 1;
        var memory: u32 = 1024;
        var pids: u32 = 128;
        var command_args = std.ArrayList([]const u8).empty;
        var after_separator = false;
        while (view.next()) |arg| {
            if (after_separator) {
                try command_args.append(cli_a, arg);
                continue;
            }
            if (std.mem.eql(u8, arg, "--")) {
                after_separator = true;
            } else if (std.mem.eql(u8, arg, "--image")) image = try view.value()
            else if (std.mem.eql(u8, arg, "--workspace")) workspace = try view.value()
            else if (std.mem.eql(u8, arg, "--network")) network = try view.value()
            else if (std.mem.eql(u8, arg, "--timeout")) timeout_s = try std.fmt.parseInt(u32, try view.value(), 10)
            else if (std.mem.eql(u8, arg, "--cpus")) cpus = try std.fmt.parseFloat(f64, try view.value())
            else if (std.mem.eql(u8, arg, "--memory-mib")) memory = try std.fmt.parseInt(u32, try view.value(), 10)
            else if (std.mem.eql(u8, arg, "--pids")) pids = try std.fmt.parseInt(u32, try view.value(), 10)
            else return error.UnknownFlag;
        }
        if (command_args.items.len == 0) return error.MissingCommand;
        const net_policy = try executor.NetworkPolicy.parse(network);
        const result = executor.run(io, cli_a, .{
            .image = image,
            .network = net_policy,
            .limits = .{ .cpus = cpus, .memory_mib = memory, .pids = pids, .timeout_seconds = timeout_s },
        }, workspace, command_args.items) catch |err| switch (err) {
            executor.ExecutorError.Timeout => {
                try stdout.interface.writeAll("TIMEOUT\n");
                try stdout.interface.flush();
                std.process.exit(124);
            },
            else => return err,
        };
        try stdout.interface.writeAll(result.stdout);
        try stdout.interface.flush();
        var errw = std.Io.File.stderr().writer(io, &.{});
        try errw.interface.writeAll(result.stderr);
        try errw.interface.flush();
        const code: u8 = switch (result.term) {
            .exited => |c| c,
            else => 125,
        };
        std.process.exit(code);
    }

    if (std.mem.eql(u8, command, "hook-check")) {
        var repo_id: ?[]const u8 = null;
        var actor: []const u8 = "anonymous";
        var socket: ?[]const u8 = null;
        while (view.next()) |arg| {
            if (std.mem.eql(u8, arg, "--repo-id")) repo_id = try view.value()
            else if (std.mem.eql(u8, arg, "--actor")) actor = try view.value()
            else if (std.mem.eql(u8, arg, "--socket")) socket = try view.value()
            else return error.UnknownFlag;
        }
        const code = try policy.hookCheck(init, repo_id orelse return error.MissingRepo, actor, socket orelse return error.MissingSocket);
        std.process.exit(code);
    }

    try stdout.interface.print("unknown command: {s}\n", .{command});
    try stdout.interface.flush();
    return error.UnknownCommand;
}
