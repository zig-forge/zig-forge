//! Human-authorized pull request merge with compare-and-swap ref update.
//! Workers can never merge or approve their own work.

const std = @import("std");
const App = @import("app.zig").App;
const Repository = @import("store.zig").Repository;
const Principal = @import("store.zig").Principal;
const PullRequest = @import("pullrequests.zig").PullRequest;
const git = @import("../infra/git.zig");

pub fn merge(app: *App, a: std.mem.Allocator, repo: Repository, pr: PullRequest, actor: Principal) !PullRequest {
    if (actor.kind != .human) return error.WorkerMayNotMerge;
    if (!(actor.is_admin or std.mem.eql(u8, actor.id, repo.owner_id))) return error.Forbidden;
    if (pr.state != .open) return error.PullRequestNotOpen;

    const head_ref = try std.fmt.allocPrint(a, "refs/heads/{s}", .{pr.head_ref});
    const base_ref = try std.fmt.allocPrint(a, "refs/heads/{s}", .{pr.base_ref});
    const head_now = try git.revParse(app.io, a, repo.storage_path, head_ref);
    if (!std.mem.eql(u8, head_now, pr.head_sha)) return error.HeadMoved;
    const base_now = try git.revParse(app.io, a, repo.storage_path, base_ref);
    if (!std.mem.eql(u8, base_now, pr.base_sha)) return error.BaseMoved;

    const reviews = try app.prs.listReviews(a, pr.id);
    var approved = false;
    var changes_requested = false;
    for (reviews) |r| {
        if (!std.mem.eql(u8, r.head_sha, pr.head_sha)) continue;
        const reviewer = (try app.store.getPrincipal(a, r.reviewer_id)) orelse continue;
        if (reviewer.kind != .human) continue;
        if (std.mem.eql(u8, reviewer.id, pr.author_id)) continue;
        switch (r.state) {
            .approved => approved = true,
            .changes_requested => changes_requested = true,
            .commented => {},
        }
    }
    if (changes_requested) return error.ChangesRequested;
    if (!approved) return error.ApprovalRequired;

    const tmp = try std.fmt.allocPrint(a, "{s}/staging/merge-{s}", .{ app.config.data_dir, pr.id });
    std.Io.Dir.cwd().deleteTree(app.io, tmp) catch {};
    defer std.Io.Dir.cwd().deleteTree(app.io, tmp) catch {};
    try std.Io.Dir.cwd().createDirPath(app.io, try std.fmt.allocPrint(a, "{s}/staging", .{app.config.data_dir}));
    try git.cloneAll(app.io, a, repo.storage_path, tmp);

    const message = try std.fmt.allocPrint(a, "Merge pull request #{d}: {s}", .{ pr.number, pr.title });
    const merge_sha = try git.mergeCommit(app.io, a, tmp, pr.base_ref, pr.head_sha, message);

    // Compare-and-swap push: transfers the merge commit into the bare repo and
    // rejects if the base moved while merging. The receive hook remains the
    // final authority and sees the human owner identity.
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put("ZIGFORGE_ACTOR", actor.login);
    try env.put("ZIGFORGE_REPO_ID", repo.id);
    try env.put("ZIGFORGE_POLICY_SOCKET", app.policy.socketPath());
    try env.put("ZIGFORGE_BIN", app.exe_path);
    try env.put("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    const lease = try std.fmt.allocPrint(a, "--force-with-lease=refs/heads/{s}:{s}", .{ pr.base_ref, base_now });
    const refspec = try std.fmt.allocPrint(a, "HEAD:refs/heads/{s}", .{pr.base_ref});
    const push = try git.run(app.io, a, &.{ "git", "push", lease, repo.storage_path, refspec }, tmp, &env);
    defer a.free(push.stdout);
    defer a.free(push.stderr);
    if (!push.term.success()) return error.BaseMoved;

    const updated = try app.prs.markMerged(a, pr.id, merge_sha);
    _ = try app.recordEvent("pull_request.merged.v1", repo.id, "pull_request", pr.id, pr.number, actor.id, "{}");
    try app.store.audit(actor.id, "pull_request.merge", repo.id, pr.id, "allow", merge_sha);
    return updated;
}
