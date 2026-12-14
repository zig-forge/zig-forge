//! Constrained Git adapter. Git remains the source of truth for objects and
//! refs; all invocation uses argv arrays, never a shell.

const std = @import("std");

pub const Output = std.process.RunResult;

pub const GitError = error{GitFailed};

pub fn run(
    io: std.Io,
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    cwd: ?[]const u8,
    env: ?*const std.process.Environ.Map,
) !Output {
    return std.process.run(allocator, io, .{
        .argv = argv,
        .cwd = if (cwd) |p| .{ .path = p } else .inherit,
        .environ_map = env,
        .stdout_limit = .limited(64 * 1024 * 1024),
        .stderr_limit = .limited(4 * 1024 * 1024),
    });
}

/// Runs Git and returns stdout. On failure returns `error.GitFailed`; the
/// caller may inspect the last error through the log.
pub fn runChecked(
    io: std.Io,
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    cwd: ?[]const u8,
    env: ?*const std.process.Environ.Map,
) ![]u8 {
    const out = try run(io, allocator, argv, cwd, env);
    if (!out.term.success()) {
        std.log.err("git command failed: {s}\n{s}", .{ argv[0], out.stderr });
        allocator.free(out.stderr);
        allocator.free(out.stdout);
        return GitError.GitFailed;
    }
    allocator.free(out.stderr);
    return out.stdout;
}

pub fn initBare(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !void {
    const out = try runChecked(io, allocator, &.{ "git", "init", "--bare", "--initial-branch=main", path }, null, null);
    allocator.free(out);
    const out2 = try runChecked(io, allocator, &.{ "git", "config", "http.receivepack", "true" }, path, null);
    allocator.free(out2);
    const out3 = try runChecked(io, allocator, &.{ "git", "config", "core.hooksPath", ".forge-hooks" }, path, null);
    allocator.free(out3);
}

pub fn revParse(io: std.Io, allocator: std.mem.Allocator, repo: []const u8, ref: []const u8) ![]u8 {
    const out = try runChecked(io, allocator, &.{ "git", "rev-parse", "--verify", ref }, repo, null);
    defer allocator.free(out);
    return try allocator.dupe(u8, std.mem.trim(u8, out, " \r\n\t"));
}

pub fn updateRef(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo: []const u8,
    ref: []const u8,
    new_sha: []const u8,
    old_sha: ?[]const u8,
) !void {
    const old = old_sha orelse "0000000000000000000000000000000000000000";
    const out = try runChecked(io, allocator, &.{ "git", "update-ref", ref, new_sha, old }, repo, null);
    allocator.free(out);
}

pub fn lsTree(io: std.Io, allocator: std.mem.Allocator, repo: []const u8, treeish: []const u8) ![]u8 {
    return runChecked(io, allocator, &.{ "git", "ls-tree", "--long", treeish }, repo, null);
}

pub fn showFile(
    io: std.Io,
    allocator: std.mem.Allocator,
    repo: []const u8,
    spec: []const u8,
    max: usize,
) ![]u8 {
    const argv = [_][]const u8{ "git", "show", spec };
    const out = try run(io, allocator, &argv, repo, null);
    allocator.free(out.stderr);
    if (!out.term.success()) {
        allocator.free(out.stdout);
        return GitError.GitFailed;
    }
    if (out.stdout.len > max) {
        allocator.free(out.stdout);
        return error.FileTooLarge;
    }
    return out.stdout;
}

pub fn log(io: std.Io, allocator: std.mem.Allocator, repo: []const u8, ref: []const u8, limit: usize) ![]u8 {
    const limit_s = try std.fmt.allocPrint(allocator, "-{d}", .{limit});
    defer allocator.free(limit_s);
    return runChecked(io, allocator, &.{
        "git", "log", "--format=%H%x09%an <%ae>%x09%ad%x09%s", "--date=short", limit_s, ref,
    }, repo, null);
}

pub fn checkoutBranch(io: std.Io, allocator: std.mem.Allocator, bare: []const u8, dest: []const u8, branch: []const u8) !void {
    const out = try runChecked(io, allocator, &.{ "git", "clone", "--branch", branch, "--single-branch", bare, dest }, null, null);
    allocator.free(out);
}

pub fn cloneAll(io: std.Io, allocator: std.mem.Allocator, bare: []const u8, dest: []const u8) !void {
    const out = try runChecked(io, allocator, &.{ "git", "clone", bare, dest }, null, null);
    allocator.free(out);
}

pub fn commitAll(
    io: std.Io,
    allocator: std.mem.Allocator,
    worktree: []const u8,
    message: []const u8,
    author_name: []const u8,
    author_email: []const u8,
) ![]u8 {
    const add = try runChecked(io, allocator, &.{ "git", "add", "-A" }, worktree, null);
    allocator.free(add);
    const name_opt = try std.fmt.allocPrint(allocator, "user.name={s}", .{author_name});
    defer allocator.free(name_opt);
    const email_opt = try std.fmt.allocPrint(allocator, "user.email={s}", .{author_email});
    defer allocator.free(email_opt);
    const out = try runChecked(io, allocator, &.{
        "git", "-c", name_opt, "-c", email_opt, "commit", "-m", message,
    }, worktree, null);
    allocator.free(out);
    return revParse(io, allocator, worktree, "HEAD");
}

pub fn push(
    io: std.Io,
    allocator: std.mem.Allocator,
    worktree: []const u8,
    remote_ref: []const u8,
    local_ref: []const u8,
) !void {
    const out = try runChecked(io, allocator, &.{ "git", "push", remote_ref, local_ref }, worktree, null);
    allocator.free(out);
}

pub fn mergeCommit(
    io: std.Io,
    allocator: std.mem.Allocator,
    worktree: []const u8,
    base_branch: []const u8,
    head_ref: []const u8,
    message: []const u8,
) ![]u8 {
    const co = try runChecked(io, allocator, &.{ "git", "checkout", base_branch }, worktree, null);
    allocator.free(co);
    const out = try runChecked(io, allocator, &.{ "git", "merge", "--no-ff", "-m", message, head_ref }, worktree, null);
    allocator.free(out);
    return revParse(io, allocator, worktree, "HEAD");
}
