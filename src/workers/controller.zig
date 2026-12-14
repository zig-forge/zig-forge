//! Worker controller: assignment triggers, execution turns, policy-checked
//! publication, review resume and completion. One active implementation per
//! issue; waiting states release execution capacity.

const std = @import("std");
const sync = @import("../infra/sync.zig");
const Store = @import("../kernel/store.zig").Store;
const Repository = @import("../kernel/store.zig").Repository;
const ProviderManager = @import("../kernel/providers.zig").ProviderManager;
const PrClient = @import("../kernel/pr_client.zig").Client;
const PullRequest = @import("../kernel/pullrequests.zig").PullRequest;
const WorkerStore = @import("store.zig").Store;
const Worker = @import("store.zig").Worker;
const Assignment = @import("store.zig").Assignment;
const AssignmentState = @import("store.zig").AssignmentState;
const Config = @import("../kernel/config.zig").Config;
const git = @import("../infra/git.zig");
const rpc = @import("../infra/rpc.zig");
const wi = @import("../contracts/workitems.zig");
const fake = @import("runtime_fake.zig");
const codex = @import("runtime_codex.zig");
const opencode = @import("runtime_opencode.zig");
const faults = @import("../infra/faults.zig");

const TurnMode = enum { initial, review_fix, clarification_answer };

pub const Engine = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    kernel: *Store,
    providers: *ProviderManager,
    prs: *PrClient,
    workers: *WorkerStore,
    config: *const Config,
    hook_socket: []const u8,
    exe_path: []const u8,
    mutex: sync.Mutex = .{},
    running: std.StringHashMap(void),
    shutdown: std.atomic.Value(bool) = .init(false),

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        kernel: *Store,
        providers: *ProviderManager,
        prs: *PrClient,
        workers: *WorkerStore,
        config: *const Config,
        hook_socket: []const u8,
        exe_path: []const u8,
    ) Engine {
        return .{
            .io = io,
            .allocator = allocator,
            .kernel = kernel,
            .providers = providers,
            .prs = prs,
            .workers = workers,
            .config = config,
            .hook_socket = hook_socket,
            .exe_path = exe_path,
            .running = std.StringHashMap(void).init(allocator),
        };
    }

    pub fn stop(self: *Engine) void {
        self.shutdown.store(true, .release);
    }

    fn claim(self: *Engine, id: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.running.contains(id)) return false;
        // Keys must outlive caller arenas, so the engine owns a copy.
        const owned = self.allocator.dupe(u8, id) catch return false;
        self.running.put(owned, {}) catch {
            self.allocator.free(owned);
            return false;
        };
        return true;
    }

    fn releaseClaim(self: *Engine, id: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.running.fetchRemove(id)) |kv| self.allocator.free(kv.key);
    }

    fn spawnTurn(self: *Engine, id: []const u8, mode: TurnMode) void {
        if (!self.claim(id)) return;
        const owned = self.allocator.dupe(u8, id) catch {
            self.releaseClaim(id);
            return;
        };
        const t = std.Thread.spawn(.{}, turnThread, .{ self, owned, mode }) catch {
            self.allocator.free(owned);
            self.releaseClaim(id);
            return;
        };
        t.detach();
    }

    fn turnThread(self: *Engine, id: []const u8, mode: TurnMode) void {
        defer self.allocator.free(id);
        defer self.releaseClaim(id);
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.runTurn(arena.allocator(), id, mode) catch |err| {
            std.log.err("worker turn {s} failed: {s}", .{ id, @errorName(err) });
            self.workers.setState(id, .blocked, @errorName(err)) catch {};
        };
        self.drainQueue();
    }

    /// Startup reconciliation from authoritative state. Never creates new
    /// unauthorized work: it only resumes queued work, attaches to effects that
    /// actually happened, or blocks ambiguous state for a human.
    pub fn reconcileAll(self: *Engine) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const list = self.workers.listAssignments(a) catch return;
        for (list) |asg| {
            switch (asg.state) {
                .queued => {},
                // `blocked` can be the residue of a crash after an effect was
                // accepted; attach to the effect if it actually exists.
                .blocked, .investigating, .implementing, .testing, .publishing => {
                    if (asg.pr_id) |_| {
                        self.workers.setState(asg.id, .waiting_review, "reconciled: pull request exists") catch {};
                    } else if (self.prs.findByBranch(a, asg.repo_id, asg.branch_ref) catch null) |pr| {
                        self.workers.setPublished(asg.id, pr.head_sha, pr.id, pr.number, asg.session_ref) catch {};
                        self.workers.setState(asg.id, .waiting_review, "reconciled: attached to existing pull request") catch {};
                    } else if (asg.turn_count == 0) {
                        self.workers.setState(asg.id, .queued, "reconciled: interrupted before publication") catch {};
                    } else {
                        self.workers.setState(asg.id, .blocked, "interrupted during publication; manual retry required") catch {};
                    }
                },
                .waiting_review => {
                    if (asg.pr_id) |pr_id| {
                        const pr = self.prs.getById(a, pr_id) catch null;
                        if (pr) |p| {
                            if (p.state == .merged) {
                                self.workers.setState(asg.id, .completed, "reconciled: pull request merged") catch {};
                            } else if (p.state == .closed) {
                                self.workers.setState(asg.id, .cancelled, "reconciled: pull request closed unmerged") catch {};
                            }
                        }
                    }
                },
                else => {},
            }
        }
        self.drainQueue();
    }

    pub fn cancelAssignment(self: *Engine, id: []const u8) !void {
        try self.workers.setState(id, .cancelled, "cancelled by operator");
    }

    pub fn retryAssignment(self: *Engine, id: []const u8) !void {
        try self.workers.setState(id, .queued, "retry requested by operator");
        self.drainQueue();
    }

    fn drainQueue(self: *Engine) void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const list = self.workers.listAssignments(a) catch return;
        for (list) |asg| {
            if (asg.state != .queued) continue;
            const worker = (self.workers.getWorkerByPrincipal(a, asg.principal_id) catch continue) orelse continue;
            const active = self.workers.countActiveForWorker(worker.id) catch continue;
            if (active >= worker.max_concurrent) continue;
            self.spawnTurn(asg.id, .initial);
        }
    }

    /// Called after a native issue assignment. Human-only assignments do
    /// nothing here. Multiple eligible workers produce a conflict comment,
    /// never parallel implementations.
    pub fn onAssignment(self: *Engine, repo: Repository, issue: wi.Issue) !void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        var worker_count: usize = 0;
        for (issue.assignee_ids) |aid| {
            const worker = (try self.workers.getWorkerByPrincipal(a, aid)) orelse continue;
            if (!worker.enabled) continue;
            worker_count += 1;
            if (worker_count > 1) {
                try self.commentIssue(a, repo, issue, null, "Assignment conflict: more than one virtual implementation worker is assigned. No worker was started.");
                return;
            }
            if (try self.workers.activeForIssue(a, issue.id)) |existing| {
                if (std.mem.eql(u8, existing.worker_id, worker.id)) continue;
                try self.commentIssue(a, repo, issue, null, "Assignment conflict: another worker already owns an active assignment for this issue.");
                return;
            }
            const base = git.revParse(self.io, a, repo.storage_path, "refs/heads/main") catch {
                try self.commentIssue(a, repo, issue, null, "Worker could not start: repository has no main branch.");
                return;
            };
            var branch_buf: [256]u8 = undefined;
            const branch = try std.fmt.bufPrint(&branch_buf, "workers/{s}/issue-{d}-a1", .{ worker.name, issue.number });
            const asg = try self.workers.createAssignment(a, repo.id, issue.id, issue.number, worker, branch, base);
            const active = try self.workers.countActiveForWorker(worker.id);
            if (active >= worker.max_concurrent) {
                try self.workers.setState(asg.id, .queued, "worker at capacity");
            } else {
                self.spawnTurn(asg.id, .initial);
            }
        }
    }

    pub fn onChangesRequested(self: *Engine, pr: PullRequest) !void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const asg = (try self.workers.activeForPr(a, pr.id)) orelse return;
        if (asg.state != .waiting_review) return;
        self.spawnTurn(asg.id, .review_fix);
    }

    pub fn onClarificationReply(self: *Engine, issue_id: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const asg = (try self.workers.activeForIssue(a, issue_id)) orelse return;
        if (asg.state != .waiting_clarification) return;
        self.spawnTurn(asg.id, .clarification_answer);
    }

    pub fn onPrMerged(self: *Engine, pr: PullRequest) !void {
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        if (try self.workers.activeForPr(a, pr.id)) |asg| {
            try self.workers.setState(asg.id, .completed, "pull request merged");
        }
        const links = try self.prs.linkedIssues(a, pr.id);
        for (links) |link| {
            const repo = (try self.kernel.findRepositoryById(a, pr.repo_id)) orelse continue;
            const issue_val = self.providers.call(a, repo.id, "workitems", "workitems.get", wi.GetInput{
                .context = try self.ctx(a, repo.id, pr.author_id, "merge-close-get"),
                .issue_id = link.issue_id,
            }) catch continue;
            const issue = try rpc.fromValue(a, wi.Issue, issue_val);
            const closed = self.providers.call(a, repo.id, "workitems", "workitems.close", wi.StateInput{
                .context = try self.ctx(a, repo.id, pr.author_id, "merge-close"),
                .issue_id = link.issue_id,
                .expected_revision = issue.revision,
            }) catch continue;
            const c = try rpc.fromValue(a, wi.Issue, closed);
            _ = try self.kernel.appendEvent("work_item.closed.v1", repo.id, "work_item", c.id, c.number, pr.author_id, "{}");
            try self.commentIssue(a, repo, c, null, "Issue closed after the linked pull request was merged by a human.");
        }
        self.drainQueue();
    }

    fn ctx(self: *Engine, a: std.mem.Allocator, repo_id: []const u8, actor: []const u8, key: []const u8) !wi.Context {
        const unique = try std.fmt.allocPrint(a, "{s}-{s}-{d}", .{ key, actor, std.Io.Timestamp.now(self.io, .awake).nanoseconds });
        return .{
            .actor_id = actor,
            .repository_id = repo_id,
            .correlation_id = unique,
            .idempotency_key = unique,
        };
    }

    fn commentIssue(self: *Engine, a: std.mem.Allocator, repo: Repository, issue: wi.Issue, actor: ?[]const u8, body: []const u8) !void {
        const who = actor orelse issue.author_id;
        _ = try self.providers.call(a, repo.id, "workitems", "workitems.comment.create", wi.CommentCreateInput{
            .context = try self.ctx(a, repo.id, who, "worker-comment"),
            .issue_id = issue.id,
            .author_id = who,
            .body = body,
        });
        _ = try self.kernel.appendEvent("work_item.comment_created.v1", repo.id, "work_item", issue.id, issue.number, who, "{}");
    }

    fn runTurn(self: *Engine, a: std.mem.Allocator, id: []const u8, mode: TurnMode) !void {
        if (self.shutdown.load(.acquire)) return;
        const asg = (try self.workers.getAssignment(a, id)) orelse return;
        if (asg.state == .completed or asg.state == .cancelled or asg.state == .failed) return;
        const worker = (try self.workers.getWorkerByPrincipal(a, asg.principal_id)) orelse return error.WorkerMissing;
        const repo = (try self.kernel.findRepositoryById(a, asg.repo_id)) orelse return error.RepositoryMissing;
        const issue_val = try self.providers.call(a, repo.id, "workitems", "workitems.get", wi.GetInput{
            .context = try self.ctx(a, repo.id, worker.principal_id, "turn-get"),
            .issue_id = asg.issue_id,
        });
        const issue = try rpc.fromValue(a, wi.Issue, issue_val);

        try self.workers.setState(id, .investigating, null);

        // Prepare isolated workspace.
        const ws_root = try std.fmt.allocPrint(a, "{s}/worker/workspaces/{s}", .{ self.config.data_dir, id });
        const workspace = try std.fmt.allocPrint(a, "{s}/repo", .{ws_root});
        if (mode == .initial) {
            std.Io.Dir.cwd().deleteTree(self.io, ws_root) catch {};
            try std.Io.Dir.cwd().createDirPath(self.io, ws_root);
            try git.cloneAll(self.io, a, repo.storage_path, workspace);
            const co = try git.runChecked(self.io, a, &.{ "git", "checkout", "-b", asg.branch_ref }, workspace, null);
            a.free(co);
        } else {
            _ = std.Io.Dir.cwd().openDir(self.io, workspace, .{}) catch {
                try self.workers.setState(id, .blocked, "workspace missing");
                return;
            };
        }

        if (mode == .initial) {
            const current_main = try git.revParse(self.io, a, repo.storage_path, "refs/heads/main");
            if (!std.mem.eql(u8, current_main, asg.base_sha)) {
                try self.workers.setState(id, .blocked, "base branch moved before first publication");
                try self.commentIssue(a, repo, issue, worker.principal_id, "Worker blocked: the base branch moved after assignment creation. A human must reconcile before retry.");
                return;
            }
        } else {
            const co = try git.runChecked(self.io, a, &.{ "git", "checkout", asg.branch_ref }, workspace, null);
            a.free(co);
            if (asg.last_published_sha) |published| {
                const head = try git.revParse(self.io, a, workspace, "HEAD");
                if (!std.mem.eql(u8, head, published)) {
                    try self.workers.setState(id, .blocked, "worker branch modified by someone else");
                    try self.commentIssue(a, repo, issue, worker.principal_id, "Worker blocked: the worker branch was modified outside the worker. No forced overwrite was attempted.");
                    return;
                }
            }
        }

        try self.workers.setState(id, .implementing, null);
        const feedback = if (mode == .review_fix) try self.reviewFeedbackText(a, asg) else "";
        const task = fake.Task{
            .assignment_id = id,
            .issue_number = issue.number,
            .title = issue.title,
            .body = issue.body,
            .review_round = if (mode == .review_fix) asg.review_round + 1 else 0,
            .feedback = feedback,
            .clarified = mode == .clarification_answer,
        };

        if (std.mem.eql(u8, self.config.worker_executor, "podman") and self.config.worker_image.len == 0) {
            try self.workers.setState(id, .blocked, "podman executor requires a configured worker image");
            return;
        }
        const runtime_result = if (std.mem.eql(u8, self.config.worker_runtime, "opencode"))
            try opencode.run(self.io, a, workspace, .{
                .assignment_id = id,
                .issue_number = issue.number,
                .title = issue.title,
                .body = issue.body,
                .review_round = task.review_round,
                .feedback = feedback,
                .model = worker.model,
                .reasoning = worker.reasoning,
                .session_ref = asg.session_ref,
                .timeout_seconds = self.config.worker_timeout_seconds,
                .executor = if (std.mem.eql(u8, self.config.worker_executor, "podman")) .{
                    .image = self.config.worker_image,
                    .network = @import("executor.zig").NetworkPolicy.parse(self.config.worker_network) catch .none,
                    .limits = .{
                        .cpus = self.config.worker_cpus,
                        .memory_mib = self.config.worker_memory_mib,
                        .pids = self.config.worker_pids,
                        .timeout_seconds = self.config.worker_timeout_seconds,
                    },
                } else null,
            })
        else if (std.mem.eql(u8, self.config.worker_runtime, "codex"))
            try codex.run(self.io, a, workspace, .{
                .assignment_id = id,
                .issue_number = issue.number,
                .title = issue.title,
                .body = issue.body,
                .review_round = task.review_round,
                .feedback = feedback,
                .model = worker.model,
                .reasoning = worker.reasoning,
                .session_ref = asg.session_ref,
                .timeout_seconds = self.config.worker_timeout_seconds,
                .executor = if (std.mem.eql(u8, self.config.worker_executor, "podman")) codex.ExecutorConfig{
                    .image = self.config.worker_image,
                    .network = @import("executor.zig").NetworkPolicy.parse(self.config.worker_network) catch .none,
                    .limits = .{
                        .cpus = self.config.worker_cpus,
                        .memory_mib = self.config.worker_memory_mib,
                        .pids = self.config.worker_pids,
                        .timeout_seconds = self.config.worker_timeout_seconds,
                    },
                } else null,
            })
        else
            try fake.run(self.io, a, workspace, task);

        if (runtime_result.outcome == .clarification_required) {
            try self.commentIssue(a, repo, issue, worker.principal_id, try std.fmt.allocPrint(a, "Worker question: {s}", .{runtime_result.question orelse "Please clarify."}));
            try self.workers.setState(id, .waiting_clarification, "awaiting human answer");
            try self.workers.addTurn(a, id, "clarification_required", runtime_result.summary, "{}");
            return;
        }
        if (runtime_result.outcome == .blocked or runtime_result.outcome == .failed) {
            try self.commentIssue(a, repo, issue, worker.principal_id, try std.fmt.allocPrint(a, "Worker blocked: {s}", .{runtime_result.summary}));
            try self.workers.setState(id, .blocked, runtime_result.summary);
            try self.workers.addTurn(a, id, "blocked", runtime_result.summary, "{}");
            return;
        }

        try self.workers.setState(id, .testing, null);
        const evidence = try self.runTests(a, workspace);

        if (!evidence.passed) {
            const body = try std.fmt.allocPrint(a, "Worker tests failed (`{s}`, exit {d}).\\n\\n```\\n{s}\\n```", .{
                evidence.command, evidence.exit_code, evidence.output,
            });
            try self.commentIssue(a, repo, issue, worker.principal_id, body);
            try self.workers.setState(id, .blocked, "verification failed");
            try self.workers.addTurn(a, id, "testing_failed", evidence.output, "{}");
            return;
        }

        // Fence stale work: re-read canonical state immediately before publication.
        const fresh = (try self.workers.getAssignment(a, id)) orelse return error.AssignmentMissing;
        const fresh_worker = (try self.workers.getWorkerByPrincipal(a, fresh.principal_id)) orelse return error.WorkerMissing;
        if (fresh.state == .cancelled or fresh.state == .failed or !fresh_worker.enabled) {
            try self.workers.setState(id, .cancelled, "fenced before publication");
            return;
        }
        try self.workers.setState(id, .publishing, null);
        const commit_msg = try std.fmt.allocPrint(a, "{s}\\n\\nIssue: #{d}\\nWorker: {s}", .{ runtime_result.summary, issue.number, worker.name });
        const sha = try git.commitAll(self.io, a, workspace, commit_msg, worker.name, try std.fmt.allocPrint(a, "{s}@zigforge.local", .{worker.name}));

        // Publication policy (controller side; the receive hook is the final authority).
        if (std.mem.eql(u8, asg.branch_ref, repo.default_branch)) return error.WorkerCannotPushProtected;
        const prefix = try std.fmt.allocPrint(a, "workers/{s}/", .{worker.name});
        if (!std.mem.startsWith(u8, asg.branch_ref, prefix)) return error.WorkerBranchInvalid;

        var env = std.process.Environ.Map.init(a);
        defer env.deinit();
        try env.put("ZIGFORGE_ACTOR", worker.name);
        try env.put("ZIGFORGE_REPO_ID", repo.id);
        try env.put("ZIGFORGE_POLICY_SOCKET", self.hook_socket);
        try env.put("ZIGFORGE_BIN", self.exe_path);
        try env.put("PATH", init_path);

        const push_out = try git.run(self.io, a, &.{ "git", "push", repo.storage_path, try std.fmt.allocPrint(a, "HEAD:refs/heads/{s}", .{asg.branch_ref}) }, workspace, &env);
        defer a.free(push_out.stdout);
        defer a.free(push_out.stderr);
        if (!push_out.term.success()) {
            try self.workers.setState(id, .blocked, "receive policy rejected publication");
            try self.commentIssue(a, repo, issue, worker.principal_id, try std.fmt.allocPrint(a, "Worker publication was rejected by policy:\\n\\n```\\n{s}\\n```", .{push_out.stderr[0..@min(push_out.stderr.len, 2000)]}));
            return;
        }

        if (asg.pr_id) |pr_id| {
            _ = try self.prs.updateHead(a, pr_id, sha);
            try self.prs.markOutdated(pr_id, sha);
            try self.workers.recordReviewPublication(id, sha, pr_id, asg.pr_number orelse 0, runtime_result.session_ref);
            try self.commentIssue(a, repo, issue, worker.principal_id, try std.fmt.allocPrint(a, "Worker updated pull request after review. New head: `{s}`. Tests: `{s}` exit {d}.", .{ sha[0..@min(sha.len, 12)], evidence.command, evidence.exit_code }));
            try self.workers.setState(id, .waiting_review, "updated after review");
            return;
        }

        if (try self.prs.findByBranch(a, repo.id, asg.branch_ref)) |existing| {
            // A previous attempt created the PR but crashed before recording it.
            try self.workers.setPublished(id, sha, existing.id, existing.number, runtime_result.session_ref);
            try self.workers.setState(id, .waiting_review, "recovered existing pull request");
            return;
        }
        const pr_number = try self.kernel.reserveNumber(repo.id);
        const pr_body = try std.fmt.allocPrint(a,
            "## Summary\\n{s}\\n\\n## Related issue\\nRefs #{d}\\n\\n## Verification\\n`{s}` exit {d}\\n\\n## Worker\\n{s}; assignment {s}; deterministic runtime: {s}\\n",
            .{ runtime_result.summary, issue.number, evidence.command, evidence.exit_code, worker.name, id, self.config.worker_runtime });
        const pr = try self.prs.create(a, repo.id, pr_number, worker.principal_id, issue.title, pr_body, asg.branch_ref, sha, repo.default_branch, asg.base_sha);
        if (faults.hit(.after_pr_create)) return error.InjectedFaultAfterPrCreate;
        try self.prs.linkIssue(pr.id, issue.id, issue.number);
        try self.kernel.insertLocator(repo.id, pr_number, .pull_request, pr.id, "builtin.pullrequests");
        _ = try self.kernel.appendEvent("pull_request.created.v1", repo.id, "pull_request", pr.id, pr_number, worker.principal_id, "{}");
        try self.workers.setPublished(id, sha, pr.id, pr_number, runtime_result.session_ref);
        try self.commentIssue(a, repo, issue, worker.principal_id, try std.fmt.allocPrint(a, "Worker opened pull request #{d} for review.\n\nHead `{s}` · tests `{s}` exit {d}", .{ pr_number, sha[0..@min(sha.len, 12)], evidence.command, evidence.exit_code }));
        try self.workers.setState(id, .waiting_review, "pull request ready for human review");
    }

    fn reviewFeedbackText(self: *Engine, a: std.mem.Allocator, asg: Assignment) ![]const u8 {
        const reviews = try self.prs.listReviews(a, asg.pr_id orelse return "");
        var out = std.ArrayList(u8).empty;
        for (reviews) |r| {
            if (r.state == .changes_requested) {
                try out.appendSlice(a, r.body);
                try out.append(a, '\n');
            }
        }
        const comments = try self.prs.listReviewComments(a, asg.pr_id orelse return "");
        for (comments) |c| {
            if (!c.outdated) try out.appendSlice(a, try std.fmt.allocPrint(a, "{s}:{d}: {s}\n", .{ c.path, c.line, c.body }));
        }
        return out.toOwnedSlice(a);
    }

    const Evidence = struct {
        passed: bool,
        command: []const u8,
        exit_code: i64,
        output: []const u8,
    };

    fn runTests(self: *Engine, a: std.mem.Allocator, workspace: []const u8) !Evidence {
        const test_path = try std.fmt.allocPrint(a, "{s}/test.sh", .{workspace});
        const f = std.Io.Dir.cwd().openFile(self.io, test_path, .{}) catch {
            return .{ .passed = true, .command = "no test.sh present", .exit_code = 0, .output = "no test command configured" };
        };
        f.close(self.io);
        const out = try std.process.run(a, self.io, .{
            .argv = &.{ "sh", "test.sh" },
            .cwd = .{ .path = workspace },
            .stdout_limit = .limited(1024 * 1024),
            .stderr_limit = .limited(1024 * 1024),
        });
        const code: i64 = switch (out.term) {
            .exited => |c| c,
            else => -1,
        };
        const combined = try std.mem.concat(a, u8, &.{ out.stdout, out.stderr });
        return .{
            .passed = out.term.success(),
            .command = "sh test.sh",
            .exit_code = code,
            .output = combined[0..@min(combined.len, 8000)],
        };
    }
};

const init_path = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
