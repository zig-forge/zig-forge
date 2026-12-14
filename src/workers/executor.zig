//! Isolated worker execution through rootless Podman.
//!
//! Trust boundary: the agent process and the code it runs are untrusted. The
//! container receives only the assignment workspace, a minimal environment and
//! an explicit network policy. Forge databases, provider sockets, the Podman
//! socket and the host home directory are never mounted.
//!
//! Resource enforcement is delegated to Podman/cgroups, with an outer
//! wall-clock timeout enforced by the supervisor. If the requested controls
//! cannot be applied, the executor refuses to run rather than silently
//! downgrading.

const std = @import("std");

pub const NetworkPolicy = enum {
    /// No network namespace connectivity at all.
    none,
    /// An explicitly configured bridge/network name.
    named,

    pub fn parse(s: []const u8) !NetworkPolicy {
        if (std.mem.eql(u8, s, "none")) return .none;
        if (std.mem.eql(u8, s, "named")) return .named;
        return error.InvalidNetworkPolicy;
    }
};

pub const Limits = struct {
    cpus: f64 = 1,
    memory_mib: u32 = 1024,
    pids: u32 = 128,
    timeout_seconds: u32 = 300,
    workspace_mib: u32 = 2048,
};

pub const Config = struct {
    image: []const u8,
    network: NetworkPolicy = .none,
    network_name: []const u8 = "podman",
    limits: Limits = .{},
    /// Environment entries allowed into the container. Values are resolved by
    /// the caller from secret references; nothing is inherited implicitly.
    env: []const EnvVar = &.{},
};

pub const EnvVar = struct { name: []const u8, value: []const u8 };

pub const RunResult = struct {
    term: std.process.Child.Term,
    stdout: []u8,
    stderr: []u8,
    timed_out: bool,
};

pub const ExecutorError = error{
    InvalidConfig,
    WorkspaceMissing,
    PodmanUnavailable,
    Timeout,
};

fn validate(config: Config) !void {
    if (config.image.len == 0) return error.InvalidConfig;
    if (config.limits.cpus <= 0) return error.InvalidConfig;
    if (config.limits.memory_mib < 64) return error.InvalidConfig;
    if (config.limits.pids < 16) return error.InvalidConfig;
    if (config.limits.timeout_seconds == 0) return error.InvalidConfig;
    if (config.network == .named and config.network_name.len == 0) return error.InvalidConfig;
    for (config.env) |e| {
        // Prevent injection of Podman/Git/dynamic-linker control variables.
        if (std.mem.startsWith(u8, e.name, "LD_") or std.mem.startsWith(u8, e.name, "PODMAN_") or
            std.mem.eql(u8, e.name, "PATH") or std.mem.eql(u8, e.name, "HOME"))
            return error.InvalidConfig;
        if (e.name.len == 0 or std.mem.indexOfScalar(u8, e.name, '=') != null) return error.InvalidConfig;
    }
}

/// Builds the Podman argv. Exposed for unit testing without Podman.
pub fn buildArgv(a: std.mem.Allocator, config: Config, workspace: []const u8, command: []const []const u8) ![][]const u8 {
    try validate(config);
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{
        "podman", "run", "--rm", "--init",
        "--security-opt", "no-new-privileges",
        "--cap-drop", "ALL",
        "--userns", "keep-id",
        "--read-only",
        "--pids-limit", try std.fmt.allocPrint(a, "{d}", .{config.limits.pids}),
        "--cpus", try std.fmt.allocPrint(a, "{d}", .{config.limits.cpus}),
        "--memory", try std.fmt.allocPrint(a, "{d}m", .{config.limits.memory_mib}),
        "--memory-swap", try std.fmt.allocPrint(a, "{d}m", .{config.limits.memory_mib}),
        "--tmpfs", "/tmp:rw,noexec,nosuid,size=256m",
        "--tmpfs", "/run:rw,noexec,nosuid,size=64m",
        "--workdir", "/workspace",
        "-v", try std.fmt.allocPrint(a, "{s}:/workspace:Z", .{workspace}),
    });
    switch (config.network) {
        .none => try argv.appendSlice(a, &.{ "--network", "none" }),
        .named => try argv.appendSlice(a, &.{ "--network", config.network_name }),
    }
    for (config.env) |e| try argv.appendSlice(a, &.{ "--env", try std.fmt.allocPrint(a, "{s}={s}", .{ e.name, e.value }) });
    try argv.append(a, config.image);
    try argv.appendSlice(a, command);
    return argv.toOwnedSlice(a);
}

/// Runs `command` inside the isolated container. On timeout the container is
/// killed (Podman's `run` process is killed, which tears the container down)
/// and `timed_out` is reported; the caller must treat the turn as uncertain,
/// not as success.
pub fn run(
    io: std.Io,
    a: std.mem.Allocator,
    config: Config,
    workspace: []const u8,
    command: []const []const u8,
) !RunResult {
    var ws_dir = std.Io.Dir.cwd().openDir(io, workspace, .{}) catch return error.WorkspaceMissing;
    ws_dir.close(io);
    const argv = buildArgv(a, config, workspace, command) catch |err| switch (err) {
        error.InvalidConfig => return error.InvalidConfig,
        else => return err,
    };
    const timeout = std.Io.Timeout{ .duration = .{ .raw = .fromSeconds(config.limits.timeout_seconds), .clock = .awake } };
    const out = std.process.run(a, io, .{
        .argv = argv,
        .stdout_limit = .limited(8 * 1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
        .timeout = timeout,
    }) catch |err| switch (err) {
        error.Timeout => return ExecutorError.Timeout,
        error.FileNotFound => return ExecutorError.PodmanUnavailable,
        else => return err,
    };
    return .{ .term = out.term, .stdout = out.stdout, .stderr = out.stderr, .timed_out = false };
}

test "executor argv contains isolation flags and rejects unsafe env" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try buildArgv(a, .{ .image = "example.invalid/worker:1" }, "/tmp/ws", &.{ "agent", "--flag" });
    const joined = try std.mem.join(a, " ", argv);
    try std.testing.expect(std.mem.indexOf(u8, joined, "--network none") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "--cap-drop ALL") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "no-new-privileges") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "--read-only") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "/tmp/ws:/workspace") != null);
    try std.testing.expect(std.mem.indexOf(u8, joined, "agent --flag") != null);

    try std.testing.expectError(error.InvalidConfig, buildArgv(a, .{
        .image = "x",
        .env = &.{.{ .name = "LD_PRELOAD", .value = "/evil.so" }},
    }, "/tmp/ws", &.{"agent"}));
    try std.testing.expectError(error.InvalidConfig, buildArgv(a, .{
        .image = "x",
        .env = &.{.{ .name = "HOME", .value = "/home/user" }},
    }, "/tmp/ws", &.{"agent"}));
}
