//! Worker provider storage: profiles, assignments, turns and budgets.
//! Separate SQLite database from issues and pull requests.

const std = @import("std");
const sync = @import("../infra/sync.zig");
const sqlite = @import("../infra/sqlite.zig");
const uuid = @import("../infra/uuid.zig");
const time = @import("../infra/time.zig");

pub const AssignmentState = enum {
    queued,
    investigating,
    implementing,
    testing,
    publishing,
    waiting_clarification,
    waiting_review,
    blocked,
    completed,
    cancelled,
    failed,
};

pub const Worker = struct {
    id: []const u8,
    principal_id: []const u8,
    name: []const u8,
    role: []const u8,
    model: []const u8,
    reasoning: []const u8,
    capabilities: []const u8,
    enabled: bool,
    max_concurrent: i64,
    runtime: []const u8,
    created_at: []const u8,
};

pub const Assignment = struct {
    id: []const u8,
    repo_id: []const u8,
    issue_id: []const u8,
    issue_number: i64,
    worker_id: []const u8,
    principal_id: []const u8,
    generation: i64,
    state: AssignmentState,
    branch_ref: []const u8,
    base_sha: []const u8,
    last_published_sha: ?[]const u8,
    pr_id: ?[]const u8,
    pr_number: ?i64,
    session_ref: ?[]const u8,
    feedback_cursor: i64,
    turn_count: i64,
    review_round: i64,
    reason: ?[]const u8,
    created_at: []const u8,
    updated_at: []const u8,
    completed_at: ?[]const u8,
};

pub const Turn = struct {
    id: []const u8,
    assignment_id: []const u8,
    state: []const u8,
    summary: []const u8,
    result_json: []const u8,
    created_at: []const u8,
};

pub const Store = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mutex: sync.Mutex = .{},
    db: sqlite.Db,

    pub fn open(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Store {
        var self = Store{ .io = io, .allocator = allocator, .db = try sqlite.Db.open(path) };
        try self.db.exec(
            \\PRAGMA journal_mode=WAL;
            \\PRAGMA foreign_keys=ON;
            \\CREATE TABLE IF NOT EXISTS workers (
            \\  id TEXT PRIMARY KEY, principal_id TEXT NOT NULL UNIQUE, name TEXT NOT NULL UNIQUE,
            \\  role TEXT NOT NULL, model TEXT NOT NULL, reasoning TEXT NOT NULL,
            \\  capabilities TEXT NOT NULL, enabled INTEGER NOT NULL, max_concurrent INTEGER NOT NULL,
            \\  runtime TEXT NOT NULL, created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS assignments (
            \\  id TEXT PRIMARY KEY, repo_id TEXT NOT NULL, issue_id TEXT NOT NULL,
            \\  issue_number INTEGER NOT NULL, worker_id TEXT NOT NULL, principal_id TEXT NOT NULL,
            \\  generation INTEGER NOT NULL, state TEXT NOT NULL, branch_ref TEXT NOT NULL,
            \\  base_sha TEXT NOT NULL, last_published_sha TEXT, pr_id TEXT, pr_number INTEGER,
            \\  session_ref TEXT, feedback_cursor INTEGER NOT NULL DEFAULT 0,
            \\  turn_count INTEGER NOT NULL DEFAULT 0, review_round INTEGER NOT NULL DEFAULT 0,
            \\  reason TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, completed_at TEXT
            \\);
            \\CREATE UNIQUE INDEX IF NOT EXISTS one_active_assignment ON assignments(issue_id)
            \\  WHERE state NOT IN ('completed','cancelled','failed');
            \\CREATE TABLE IF NOT EXISTS turns (
            \\  id TEXT PRIMARY KEY, assignment_id TEXT NOT NULL REFERENCES assignments(id),
            \\  state TEXT NOT NULL, summary TEXT NOT NULL, result_json TEXT NOT NULL,
            \\  created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS budget_ledger (
            \\  assignment_id TEXT PRIMARY KEY, input_tokens INTEGER, output_tokens INTEGER,
            \\  cost_eur REAL, updated_at TEXT NOT NULL
            \\);
        );
        return self;
    }

    pub fn close(self: *Store) void {
        self.db.close();
    }

    const worker_cols = "id, principal_id, name, role, model, reasoning, capabilities, enabled, max_concurrent, runtime, created_at";

    fn workerFromRow(st: *sqlite.Stmt, a: std.mem.Allocator) !Worker {
        return .{
            .id = try a.dupe(u8, st.columnText(0)),
            .principal_id = try a.dupe(u8, st.columnText(1)),
            .name = try a.dupe(u8, st.columnText(2)),
            .role = try a.dupe(u8, st.columnText(3)),
            .model = try a.dupe(u8, st.columnText(4)),
            .reasoning = try a.dupe(u8, st.columnText(5)),
            .capabilities = try a.dupe(u8, st.columnText(6)),
            .enabled = st.columnInt(7) == 1,
            .max_concurrent = st.columnInt(8),
            .runtime = try a.dupe(u8, st.columnText(9)),
            .created_at = try a.dupe(u8, st.columnText(10)),
        };
    }

    pub fn createWorker(
        self: *Store,
        a: std.mem.Allocator,
        principal_id: []const u8,
        name: []const u8,
        role: []const u8,
        model: []const u8,
        reasoning: []const u8,
        capabilities: []const u8,
        max_concurrent: i64,
        runtime: []const u8,
    ) !Worker {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO workers (id, principal_id, name, role, model, reasoning, capabilities, enabled, max_concurrent, runtime, created_at) VALUES (?1,?2,?3,?4,?5,?6,?7,1,?8,?9,?10)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, principal_id);
        try st.bindText(3, name);
        try st.bindText(4, role);
        try st.bindText(5, model);
        try st.bindText(6, reasoning);
        try st.bindText(7, capabilities);
        try st.bindInt(8, max_concurrent);
        try st.bindText(9, runtime);
        try st.bindText(10, &now);
        _ = try st.step();
        return .{
            .id = id,
            .principal_id = try a.dupe(u8, principal_id),
            .name = try a.dupe(u8, name),
            .role = try a.dupe(u8, role),
            .model = try a.dupe(u8, model),
            .reasoning = try a.dupe(u8, reasoning),
            .capabilities = try a.dupe(u8, capabilities),
            .enabled = true,
            .max_concurrent = max_concurrent,
            .runtime = try a.dupe(u8, runtime),
            .created_at = try a.dupe(u8, &now),
        };
    }

    pub fn getWorkerByName(self: *Store, a: std.mem.Allocator, name: []const u8) !?Worker {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ worker_cols ++ " FROM workers WHERE name = ?1");
        defer st.finalize();
        try st.bindText(1, name);
        if (!try st.step()) return null;
        return workerFromRow(&st, a);
    }

    pub fn getWorkerByPrincipal(self: *Store, a: std.mem.Allocator, principal_id: []const u8) !?Worker {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ worker_cols ++ " FROM workers WHERE principal_id = ?1");
        defer st.finalize();
        try st.bindText(1, principal_id);
        if (!try st.step()) return null;
        return try workerFromRow(&st, a);
    }

    pub fn listWorkers(self: *Store, a: std.mem.Allocator) ![]Worker {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ worker_cols ++ " FROM workers ORDER BY name");
        defer st.finalize();
        var out = std.ArrayList(Worker).empty;
        while (try st.step()) try out.append(a, try workerFromRow(&st, a));
        return out.toOwnedSlice(a);
    }

    /// Updates only the profile fields given; identity, role and history stay.
    pub fn updateProfile(self: *Store, name: []const u8, model: ?[]const u8, reasoning: ?[]const u8, runtime: ?[]const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("UPDATE workers SET model = COALESCE(?1, model), reasoning = COALESCE(?2, reasoning), runtime = COALESCE(?3, runtime) WHERE name = ?4");
        defer st.finalize();
        if (model) |v| try st.bindText(1, v) else try st.bindNull(1);
        if (reasoning) |v| try st.bindText(2, v) else try st.bindNull(2);
        if (runtime) |v| try st.bindText(3, v) else try st.bindNull(3);
        try st.bindText(4, name);
        _ = try st.step();
        if (self.db.changes() == 0) return error.NotFound;
    }

    pub fn setWorkerEnabled(self: *Store, name: []const u8, enabled: bool) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("UPDATE workers SET enabled = ?1 WHERE name = ?2");
        defer st.finalize();
        try st.bindInt(1, if (enabled) 1 else 0);
        try st.bindText(2, name);
        _ = try st.step();
    }

    const asg_cols = "id, repo_id, issue_id, issue_number, worker_id, principal_id, generation, state, branch_ref, base_sha, last_published_sha, pr_id, pr_number, session_ref, feedback_cursor, turn_count, review_round, reason, created_at, updated_at, completed_at";

    fn assignmentFromRow(st: *sqlite.Stmt, a: std.mem.Allocator) !Assignment {
        return .{
            .id = try a.dupe(u8, st.columnText(0)),
            .repo_id = try a.dupe(u8, st.columnText(1)),
            .issue_id = try a.dupe(u8, st.columnText(2)),
            .issue_number = st.columnInt(3),
            .worker_id = try a.dupe(u8, st.columnText(4)),
            .principal_id = try a.dupe(u8, st.columnText(5)),
            .generation = st.columnInt(6),
            .state = std.meta.stringToEnum(AssignmentState, st.columnText(7)) orelse .blocked,
            .branch_ref = try a.dupe(u8, st.columnText(8)),
            .base_sha = try a.dupe(u8, st.columnText(9)),
            .last_published_sha = if (st.columnIsNull(10)) null else try a.dupe(u8, st.columnText(10)),
            .pr_id = if (st.columnIsNull(11)) null else try a.dupe(u8, st.columnText(11)),
            .pr_number = if (st.columnIsNull(12)) null else st.columnInt(12),
            .session_ref = if (st.columnIsNull(13)) null else try a.dupe(u8, st.columnText(13)),
            .feedback_cursor = st.columnInt(14),
            .turn_count = st.columnInt(15),
            .review_round = st.columnInt(16),
            .reason = if (st.columnIsNull(17)) null else try a.dupe(u8, st.columnText(17)),
            .created_at = try a.dupe(u8, st.columnText(18)),
            .updated_at = try a.dupe(u8, st.columnText(19)),
            .completed_at = if (st.columnIsNull(20)) null else try a.dupe(u8, st.columnText(20)),
        };
    }

    pub fn createAssignment(
        self: *Store,
        a: std.mem.Allocator,
        repo_id: []const u8,
        issue_id: []const u8,
        issue_number: i64,
        worker: Worker,
        branch_ref: []const u8,
        base_sha: []const u8,
    ) !Assignment {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO assignments (id, repo_id, issue_id, issue_number, worker_id, principal_id, generation, state, branch_ref, base_sha, created_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,1,'queued',?7,?8,?9,?9)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, repo_id);
        try st.bindText(3, issue_id);
        try st.bindInt(4, issue_number);
        try st.bindText(5, worker.id);
        try st.bindText(6, worker.principal_id);
        try st.bindText(7, branch_ref);
        try st.bindText(8, base_sha);
        try st.bindText(9, &now);
        _ = try st.step();
        return (try self.getByIdLocked(a, id)).?;
    }

    pub fn getAssignment(self: *Store, a: std.mem.Allocator, id: []const u8) !?Assignment {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.getByIdLocked(a, id);
    }

    fn getByIdLocked(self: *Store, a: std.mem.Allocator, id: []const u8) !?Assignment {
        var st = try self.db.prepare("SELECT " ++ asg_cols ++ " FROM assignments WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        return try assignmentFromRow(&st, a);
    }

    pub fn activeForIssue(self: *Store, a: std.mem.Allocator, issue_id: []const u8) !?Assignment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ asg_cols ++ " FROM assignments WHERE issue_id = ?1 AND state NOT IN ('completed','cancelled','failed')");
        defer st.finalize();
        try st.bindText(1, issue_id);
        if (!try st.step()) return null;
        return try assignmentFromRow(&st, a);
    }

    pub fn activeForPr(self: *Store, a: std.mem.Allocator, pr_id: []const u8) !?Assignment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ asg_cols ++ " FROM assignments WHERE pr_id = ?1 AND state NOT IN ('completed','cancelled','failed')");
        defer st.finalize();
        try st.bindText(1, pr_id);
        if (!try st.step()) return null;
        return try assignmentFromRow(&st, a);
    }

    pub fn listAssignments(self: *Store, a: std.mem.Allocator) ![]Assignment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ asg_cols ++ " FROM assignments ORDER BY created_at");
        defer st.finalize();
        var out = std.ArrayList(Assignment).empty;
        while (try st.step()) try out.append(a, try assignmentFromRow(&st, a));
        return out.toOwnedSlice(a);
    }

    pub fn countActiveForWorker(self: *Store, worker_id: []const u8) !i64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT COUNT(*) FROM assignments WHERE worker_id = ?1 AND state NOT IN ('completed','cancelled','failed','waiting_review','waiting_clarification','queued')");
        defer st.finalize();
        try st.bindText(1, worker_id);
        if (try st.step()) return st.columnInt(0);
        return 0;
    }

    pub fn setState(self: *Store, id: []const u8, state: AssignmentState, reason: ?[]const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE assignments SET state = ?1, reason = ?2, updated_at = ?3, completed_at = CASE WHEN ?1 IN ('completed','cancelled','failed') THEN ?3 ELSE completed_at END WHERE id = ?4");
        defer st.finalize();
        try st.bindText(1, @tagName(state));
        if (reason) |r| try st.bindText(2, r) else try st.bindNull(2);
        try st.bindText(3, &now);
        try st.bindText(4, id);
        _ = try st.step();
    }

    pub fn setPublished(
        self: *Store,
        id: []const u8,
        sha: []const u8,
        pr_id: []const u8,
        pr_number: i64,
        session_ref: ?[]const u8,
    ) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE assignments SET last_published_sha = ?1, pr_id = ?2, pr_number = ?3, session_ref = COALESCE(?4, session_ref), turn_count = turn_count + 1, updated_at = ?5 WHERE id = ?6");
        defer st.finalize();
        try st.bindText(1, sha);
        try st.bindText(2, pr_id);
        try st.bindInt(3, pr_number);
        if (session_ref) |s| try st.bindText(4, s) else try st.bindNull(4);
        try st.bindText(5, &now);
        try st.bindText(6, id);
        _ = try st.step();
    }

    pub fn recordReviewPublication(self: *Store, id: []const u8, sha: []const u8, pr_id: []const u8, pr_number: i64, session_ref: ?[]const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE assignments SET last_published_sha = ?1, pr_id = ?2, pr_number = ?3, session_ref = COALESCE(?4, session_ref), turn_count = turn_count + 1, review_round = review_round + 1, updated_at = ?5 WHERE id = ?6");
        defer st.finalize();
        try st.bindText(1, sha);
        try st.bindText(2, pr_id);
        try st.bindInt(3, pr_number);
        if (session_ref) |v| try st.bindText(4, v) else try st.bindNull(4);
        try st.bindText(5, &now);
        try st.bindText(6, id);
        _ = try st.step();
    }

    pub fn bumpReviewRound(self: *Store, id: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE assignments SET review_round = review_round + 1, turn_count = turn_count + 1, updated_at = ?1 WHERE id = ?2");
        defer st.finalize();
        try st.bindText(1, &now);
        try st.bindText(2, id);
        _ = try st.step();
    }

    pub fn addTurn(self: *Store, a: std.mem.Allocator, assignment_id: []const u8, state: []const u8, summary: []const u8, result_json: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO turns (id, assignment_id, state, summary, result_json, created_at) VALUES (?1,?2,?3,?4,?5,?6)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, assignment_id);
        try st.bindText(3, state);
        try st.bindText(4, summary);
        try st.bindText(5, result_json);
        try st.bindText(6, &now);
        _ = try st.step();
    }

    pub fn listTurns(self: *Store, a: std.mem.Allocator, assignment_id: []const u8) ![]Turn {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, assignment_id, state, summary, result_json, created_at FROM turns WHERE assignment_id = ?1 ORDER BY created_at");
        defer st.finalize();
        try st.bindText(1, assignment_id);
        var out = std.ArrayList(Turn).empty;
        while (try st.step()) {
            try out.append(a, .{
                .id = try a.dupe(u8, st.columnText(0)),
                .assignment_id = try a.dupe(u8, st.columnText(1)),
                .state = try a.dupe(u8, st.columnText(2)),
                .summary = try a.dupe(u8, st.columnText(3)),
                .result_json = try a.dupe(u8, st.columnText(4)),
                .created_at = try a.dupe(u8, st.columnText(5)),
            });
        }
        return out.toOwnedSlice(a);
    }
};
