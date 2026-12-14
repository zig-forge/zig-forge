const std = @import("std");
const Config = @import("kernel/config.zig").Config;
const App = @import("kernel/app.zig").App;
const httpd = @import("kernel/httpd.zig");
const Store = @import("kernel/store.zig").Store;
const WorkerStore = @import("workers/store.zig").Store;
const git = @import("infra/git.zig");
const uuid = @import("infra/uuid.zig");
const policy = @import("kernel/policy.zig");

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
        if (!std.mem.eql(u8, sub, "bind")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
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
        var arena = std.heap.ArenaAllocator.init(cli_a);
        defer arena.deinit();
        const a = arena.allocator();
        var scope: []const u8 = "instance";
        if (repo_spec) |spec| {
            const slash = std.mem.indexOfScalar(u8, spec, '/') orelse return error.BadRepoSpec;
            const repo = (try store.findRepository(a, spec[0..slash], spec[slash + 1 ..])) orelse return error.RepoNotFound;
            scope = try std.fmt.allocPrint(a, "repo:{s}", .{repo.id});
        }
        try store.setBinding(scope, capability, provider_id);
        try stdout.interface.print("bound {s}/{s} = {s}\n", .{ scope, capability, provider_id });
        try stdout.interface.flush();
        return;
    }

    if (std.mem.eql(u8, command, "worker")) {
        const sub = view.next() orelse return error.MissingCommand;
        if (!std.mem.eql(u8, sub, "create")) return error.UnknownCommand;
        var data_dir: []const u8 = "./var/dev";
        var name: ?[]const u8 = null;
        var model: []const u8 = "fake-deterministic";
        var reasoning: []const u8 = "none";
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
