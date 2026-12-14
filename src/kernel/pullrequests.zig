//! Pull requests provider (in-process trusted provider for the first slice;
//! transport-neutral domain boundary, own SQLite database).

const std = @import("std");
const sync = @import("../infra/sync.zig");
const sqlite = @import("../infra/sqlite.zig");
const uuid = @import("../infra/uuid.zig");
const time = @import("../infra/time.zig");

pub const PrState = enum { open, merged, closed };
pub const ReviewState = enum { approved, changes_requested, commented };

pub const PullRequest = struct {
    id: []const u8,
    repo_id: []const u8,
    number: i64,
    author_id: []const u8,
    title: []const u8,
    body: []const u8,
    head_ref: []const u8,
    head_sha: []const u8,
    base_ref: []const u8,
    base_sha: []const u8,
    state: PrState,
    merge_sha: ?[]const u8,
    revision: i64,
    created_at: []const u8,
    updated_at: []const u8,
    merged_at: ?[]const u8,
};

pub const Review = struct {
    id: []const u8,
    pr_id: []const u8,
    reviewer_id: []const u8,
    state: ReviewState,
    body: []const u8,
    head_sha: []const u8,
    created_at: []const u8,
};

pub const ReviewComment = struct {
    id: []const u8,
    pr_id: []const u8,
    author_id: []const u8,
    path: []const u8,
    line: i64,
    side: []const u8,
    body: []const u8,
    head_sha: []const u8,
    outdated: bool,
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
            \\CREATE TABLE IF NOT EXISTS pull_requests (
            \\  id TEXT PRIMARY KEY, repo_id TEXT NOT NULL, number INTEGER NOT NULL,
            \\  author_id TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
            \\  head_ref TEXT NOT NULL, head_sha TEXT NOT NULL, base_ref TEXT NOT NULL,
            \\  base_sha TEXT NOT NULL, state TEXT NOT NULL, merge_sha TEXT,
            \\  revision INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
            \\  merged_at TEXT, UNIQUE(repo_id, number)
            \\);
            \\CREATE TABLE IF NOT EXISTS pr_reviews (
            \\  id TEXT PRIMARY KEY, pr_id TEXT NOT NULL REFERENCES pull_requests(id),
            \\  reviewer_id TEXT NOT NULL, state TEXT NOT NULL, body TEXT NOT NULL,
            \\  head_sha TEXT NOT NULL, created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS pr_review_comments (
            \\  id TEXT PRIMARY KEY, pr_id TEXT NOT NULL REFERENCES pull_requests(id),
            \\  author_id TEXT NOT NULL, path TEXT NOT NULL, line INTEGER NOT NULL,
            \\  side TEXT NOT NULL, body TEXT NOT NULL, head_sha TEXT NOT NULL,
            \\  outdated INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS pr_links (
            \\  pr_id TEXT NOT NULL REFERENCES pull_requests(id),
            \\  issue_id TEXT NOT NULL, issue_number INTEGER NOT NULL,
            \\  PRIMARY KEY(pr_id, issue_id)
            \\);
        );
        return self;
    }

    pub fn closeDb(self: *Store) void {
        self.db.close();
    }

    const cols = "id, repo_id, number, author_id, title, body, head_ref, head_sha, base_ref, base_sha, state, merge_sha, revision, created_at, updated_at, merged_at";

    fn fromRow(st: *sqlite.Stmt, a: std.mem.Allocator) !PullRequest {
        return .{
            .id = try a.dupe(u8, st.columnText(0)),
            .repo_id = try a.dupe(u8, st.columnText(1)),
            .number = st.columnInt(2),
            .author_id = try a.dupe(u8, st.columnText(3)),
            .title = try a.dupe(u8, st.columnText(4)),
            .body = try a.dupe(u8, st.columnText(5)),
            .head_ref = try a.dupe(u8, st.columnText(6)),
            .head_sha = try a.dupe(u8, st.columnText(7)),
            .base_ref = try a.dupe(u8, st.columnText(8)),
            .base_sha = try a.dupe(u8, st.columnText(9)),
            .state = std.meta.stringToEnum(PrState, st.columnText(10)) orelse .open,
            .merge_sha = if (st.columnIsNull(11)) null else try a.dupe(u8, st.columnText(11)),
            .revision = st.columnInt(12),
            .created_at = try a.dupe(u8, st.columnText(13)),
            .updated_at = try a.dupe(u8, st.columnText(14)),
            .merged_at = if (st.columnIsNull(15)) null else try a.dupe(u8, st.columnText(15)),
        };
    }

    pub fn create(
        self: *Store,
        a: std.mem.Allocator,
        repo_id: []const u8,
        number: i64,
        author_id: []const u8,
        title: []const u8,
        body: []const u8,
        head_ref: []const u8,
        head_sha: []const u8,
        base_ref: []const u8,
        base_sha: []const u8,
    ) !PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO pull_requests (id, repo_id, number, author_id, title, body, head_ref, head_sha, base_ref, base_sha, state, revision, created_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,'open',1,?11,?11)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, repo_id);
        try st.bindInt(3, number);
        try st.bindText(4, author_id);
        try st.bindText(5, title);
        try st.bindText(6, body);
        try st.bindText(7, head_ref);
        try st.bindText(8, head_sha);
        try st.bindText(9, base_ref);
        try st.bindText(10, base_sha);
        try st.bindText(11, &now);
        _ = try st.step();
        return (try self.getByIdLocked(a, id)).?;
    }

    pub fn getById(self: *Store, a: std.mem.Allocator, id: []const u8) !?PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.getByIdLocked(a, id);
    }

    fn getByIdLocked(self: *Store, a: std.mem.Allocator, id: []const u8) !?PullRequest {
        var st = try self.db.prepare("SELECT " ++ cols ++ " FROM pull_requests WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        return try fromRow(&st, a);
    }

    pub fn getByNumber(self: *Store, a: std.mem.Allocator, repo_id: []const u8, number: i64) !?PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ cols ++ " FROM pull_requests WHERE repo_id = ?1 AND number = ?2");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindInt(2, number);
        if (!try st.step()) return null;
        return try fromRow(&st, a);
    }

    pub fn findByBranch(self: *Store, a: std.mem.Allocator, repo_id: []const u8, head_ref: []const u8) !?PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ cols ++ " FROM pull_requests WHERE repo_id = ?1 AND head_ref = ?2 ORDER BY number LIMIT 1");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindText(2, head_ref);
        if (!try st.step()) return null;
        return try fromRow(&st, a);
    }

    pub fn list(self: *Store, a: std.mem.Allocator, repo_id: []const u8) ![]PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ cols ++ " FROM pull_requests WHERE repo_id = ?1 ORDER BY number");
        defer st.finalize();
        try st.bindText(1, repo_id);
        var out = std.ArrayList(PullRequest).empty;
        while (try st.step()) try out.append(a, try fromRow(&st, a));
        return out.toOwnedSlice(a);
    }

    pub fn updateHead(self: *Store, a: std.mem.Allocator, pr_id: []const u8, head_sha: []const u8) !PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE pull_requests SET head_sha = ?1, revision = revision + 1, updated_at = ?2 WHERE id = ?3");
        defer st.finalize();
        try st.bindText(1, head_sha);
        try st.bindText(2, &now);
        try st.bindText(3, pr_id);
        _ = try st.step();
        return (try self.getByIdLocked(a, pr_id)).?;
    }

    pub fn markMerged(self: *Store, a: std.mem.Allocator, pr_id: []const u8, merge_sha: []const u8) !PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE pull_requests SET state = 'merged', merge_sha = ?1, merged_at = ?2, revision = revision + 1, updated_at = ?2 WHERE id = ?3 AND state = 'open'");
        defer st.finalize();
        try st.bindText(1, merge_sha);
        try st.bindText(2, &now);
        try st.bindText(3, pr_id);
        _ = try st.step();
        if (self.db.changes() == 0) return error.Conflict;
        return (try self.getByIdLocked(a, pr_id)).?;
    }

    pub fn close(self: *Store, a: std.mem.Allocator, pr_id: []const u8) !PullRequest {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("UPDATE pull_requests SET state = 'closed', revision = revision + 1, updated_at = ?1 WHERE id = ?2 AND state = 'open'");
        defer st.finalize();
        try st.bindText(1, &now);
        try st.bindText(2, pr_id);
        _ = try st.step();
        if (self.db.changes() == 0) return error.Conflict;
        return (try self.getByIdLocked(a, pr_id)).?;
    }

    pub fn addReview(self: *Store, a: std.mem.Allocator, pr_id: []const u8, reviewer_id: []const u8, state: ReviewState, body: []const u8, head_sha: []const u8) !Review {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO pr_reviews (id, pr_id, reviewer_id, state, body, head_sha, created_at) VALUES (?1,?2,?3,?4,?5,?6,?7)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, pr_id);
        try st.bindText(3, reviewer_id);
        try st.bindText(4, @tagName(state));
        try st.bindText(5, body);
        try st.bindText(6, head_sha);
        try st.bindText(7, &now);
        _ = try st.step();
        return .{
            .id = id,
            .pr_id = try a.dupe(u8, pr_id),
            .reviewer_id = try a.dupe(u8, reviewer_id),
            .state = state,
            .body = try a.dupe(u8, body),
            .head_sha = try a.dupe(u8, head_sha),
            .created_at = try a.dupe(u8, &now),
        };
    }

    pub fn listReviews(self: *Store, a: std.mem.Allocator, pr_id: []const u8) ![]Review {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, pr_id, reviewer_id, state, body, head_sha, created_at FROM pr_reviews WHERE pr_id = ?1 ORDER BY created_at");
        defer st.finalize();
        try st.bindText(1, pr_id);
        var out = std.ArrayList(Review).empty;
        while (try st.step()) {
            try out.append(a, .{
                .id = try a.dupe(u8, st.columnText(0)),
                .pr_id = try a.dupe(u8, st.columnText(1)),
                .reviewer_id = try a.dupe(u8, st.columnText(2)),
                .state = std.meta.stringToEnum(ReviewState, st.columnText(3)) orelse .commented,
                .body = try a.dupe(u8, st.columnText(4)),
                .head_sha = try a.dupe(u8, st.columnText(5)),
                .created_at = try a.dupe(u8, st.columnText(6)),
            });
        }
        return out.toOwnedSlice(a);
    }

    pub fn addReviewComment(self: *Store, a: std.mem.Allocator, pr_id: []const u8, author_id: []const u8, path: []const u8, line: i64, side: []const u8, body: []const u8, head_sha: []const u8) !ReviewComment {
        self.mutex.lock();
        defer self.mutex.unlock();
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO pr_review_comments (id, pr_id, author_id, path, line, side, body, head_sha, created_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, pr_id);
        try st.bindText(3, author_id);
        try st.bindText(4, path);
        try st.bindInt(5, line);
        try st.bindText(6, side);
        try st.bindText(7, body);
        try st.bindText(8, head_sha);
        try st.bindText(9, &now);
        _ = try st.step();
        return .{
            .id = id,
            .pr_id = try a.dupe(u8, pr_id),
            .author_id = try a.dupe(u8, author_id),
            .path = try a.dupe(u8, path),
            .line = line,
            .side = try a.dupe(u8, side),
            .body = try a.dupe(u8, body),
            .head_sha = try a.dupe(u8, head_sha),
            .outdated = false,
            .created_at = try a.dupe(u8, &now),
        };
    }

    pub fn listReviewComments(self: *Store, a: std.mem.Allocator, pr_id: []const u8) ![]ReviewComment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, pr_id, author_id, path, line, side, body, head_sha, outdated, created_at FROM pr_review_comments WHERE pr_id = ?1 ORDER BY created_at");
        defer st.finalize();
        try st.bindText(1, pr_id);
        var out = std.ArrayList(ReviewComment).empty;
        while (try st.step()) {
            try out.append(a, .{
                .id = try a.dupe(u8, st.columnText(0)),
                .pr_id = try a.dupe(u8, st.columnText(1)),
                .author_id = try a.dupe(u8, st.columnText(2)),
                .path = try a.dupe(u8, st.columnText(3)),
                .line = st.columnInt(4),
                .side = try a.dupe(u8, st.columnText(5)),
                .body = try a.dupe(u8, st.columnText(6)),
                .head_sha = try a.dupe(u8, st.columnText(7)),
                .outdated = st.columnInt(8) == 1,
                .created_at = try a.dupe(u8, st.columnText(9)),
            });
        }
        return out.toOwnedSlice(a);
    }

    /// Marks comments anchored to a previous head SHA as outdated.
    pub fn markOutdated(self: *Store, pr_id: []const u8, current_head: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("UPDATE pr_review_comments SET outdated = 1 WHERE pr_id = ?1 AND head_sha != ?2");
        defer st.finalize();
        try st.bindText(1, pr_id);
        try st.bindText(2, current_head);
        _ = try st.step();
    }

    pub fn linkIssue(self: *Store, pr_id: []const u8, issue_id: []const u8, issue_number: i64) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("INSERT OR IGNORE INTO pr_links (pr_id, issue_id, issue_number) VALUES (?1,?2,?3)");
        defer st.finalize();
        try st.bindText(1, pr_id);
        try st.bindText(2, issue_id);
        try st.bindInt(3, issue_number);
        _ = try st.step();
    }

    pub const IssueLink = struct { issue_id: []const u8, issue_number: i64 };

    pub fn linkedIssues(self: *Store, a: std.mem.Allocator, pr_id: []const u8) ![]IssueLink {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT issue_id, issue_number FROM pr_links WHERE pr_id = ?1");
        defer st.finalize();
        try st.bindText(1, pr_id);
        var out = std.ArrayList(IssueLink).empty;
        while (try st.step()) {
            try out.append(a, .{ .issue_id = try a.dupe(u8, st.columnText(0)), .issue_number = st.columnInt(1) });
        }
        return out.toOwnedSlice(a);
    }
};

test "pull request store: create, review, merge state" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var store = try Store.open(io, a, ":memory:");
    defer store.closeDb();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const al = arena.allocator();
    const pr = try store.create(al, "repo-1", 7, "alice", "Title", "Body", "workers/atlas/x", "aaaa", "main", "bbbb");
    try std.testing.expectEqual(@as(i64, 7), pr.number);
    const got = (try store.getByNumber(al, "repo-1", 7)).?;
    try std.testing.expectEqualStrings("workers/atlas/x", got.head_ref);
    _ = try store.addReview(al, pr.id, "bob", .approved, "LGTM", "aaaa");
    const reviews = try store.listReviews(al, pr.id);
    try std.testing.expectEqual(@as(usize, 1), reviews.len);
    const merged = try store.markMerged(al, pr.id, "cccc");
    try std.testing.expectEqual(PrState.merged, merged.state);
}

test "pull request store used from a worker thread" {
    const io = std.testing.io;
    const path = "/tmp/opencode/pr-thread-test.sqlite";
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    var store = try Store.open(io, std.heap.page_allocator, path);
    defer store.closeDb();
    const Ctx = struct {
        store: *Store,
        fn run(ctx: @This()) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            _ = try ctx.store.create(arena.allocator(), "repo-1", 1, "alice", "T", "B", "head", "aaaa", "main", "bbbb");
        }
    };
    const t = try std.Thread.spawn(.{}, Ctx.run, .{Ctx{ .store = &store }});
    t.join();
}
