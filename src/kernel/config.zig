//! Kernel configuration. CLI flags are authoritative for the investigation;
//! a TOML file loader is a documented P4/P5 gap.

const std = @import("std");

pub const Config = struct {
    data_dir: []const u8 = "./var/dev",
    listen_host: []const u8 = "127.0.0.1",
    port: u16 = 8080,
    public_base_url: []const u8 = "http://127.0.0.1:8080",
    issues_provider_exe: []const u8 = "zigforge-issues",
    issues_alt_provider_exe: []const u8 = "zigforge-issues-alt",
    pullrequests_provider_exe: []const u8 = "zigforge-pullrequests",
    default_workitems_provider: []const u8 = "builtin.issues",
    assets_dir: []const u8 = "web/dist",
    worker_runtime: []const u8 = "opencode",
    worker_executor: []const u8 = "local",
    worker_image: []const u8 = "",
    worker_network: []const u8 = "none",
    worker_timeout_seconds: u32 = 1800,
    worker_cpus: f64 = 1,
    worker_memory_mib: u32 = 1024,
    worker_pids: u32 = 128,
    require_worker_isolation: bool = false,

    pub fn parse(init: std.process.Init) !Config {
        var cfg = Config{};
        var it = std.process.Args.iterate(init.minimal.args);
        _ = it.next();
        var port_buf: [6]u8 = undefined;
        _ = &port_buf;
        while (it.next()) |arg| {
            if (std.mem.eql(u8, arg, "serve")) continue;
            if (std.mem.eql(u8, arg, "--data-dir")) {
                cfg.data_dir = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--host")) {
                cfg.listen_host = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--port")) {
                const v = it.next() orelse return error.InvalidArgument;
                cfg.port = try std.fmt.parseInt(u16, v, 10);
            } else if (std.mem.eql(u8, arg, "--base-url")) {
                cfg.public_base_url = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--issues-provider")) {
                cfg.issues_provider_exe = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--issues-alt-provider")) {
                cfg.issues_alt_provider_exe = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--workitems-provider")) {
                cfg.default_workitems_provider = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--assets-dir")) {
                cfg.assets_dir = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--worker-runtime")) {
                cfg.worker_runtime = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--worker-executor")) {
                cfg.worker_executor = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--worker-image")) {
                cfg.worker_image = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--worker-network")) {
                cfg.worker_network = it.next() orelse return error.InvalidArgument;
            } else if (std.mem.eql(u8, arg, "--worker-timeout")) {
                cfg.worker_timeout_seconds = try std.fmt.parseInt(u32, it.next() orelse return error.InvalidArgument, 10);
            } else if (std.mem.eql(u8, arg, "--require-worker-isolation")) {
                cfg.require_worker_isolation = true;
            } else {
                return error.InvalidArgument;
            }
        }
        return cfg;
    }

    pub fn kernelDbPath(self: Config, allocator: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(allocator, "{s}/kernel.sqlite", .{self.data_dir});
    }
};
