//! Default issues provider storage. Owns its SQLite database; the kernel
//! never opens this file.

const std = @import("std");
const sync = forge.sync;
const forge = @import("forge");
const sqlite = forge.sqlite;
const uuid = forge.uuid;
const time = forge.time;
const wi = forge.workitems;

pub const Store = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    mutex: sync.Mutex = .{},
    db: sqlite.Db,
    provider_id: []const u8,

    pub fn open(io: std.Io, allocator: std.mem.Allocator, path: []const u8, provider_id: []const u8) !Store {
        var self = Store{
            .io = io,
            .allocator = allocator,
            .db = try sqlite.Db.open(path),
            .provider_id = provider_id,
        };
        try self.db.exec(
            \\PRAGMA journal_mode=WAL;
            \\PRAGMA foreign_keys=ON;
            \\CREATE TABLE IF NOT EXISTS issues (
            \\  id TEXT PRIMARY KEY, repository_id TEXT NOT NULL, number INTEGER NOT NULL,
            \\  author_id TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
            \\  state TEXT NOT NULL, revision INTEGER NOT NULL,
            \\  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, closed_at TEXT,
            \\  UNIQUE(repository_id, number)
            \\);
            \\CREATE TABLE IF NOT EXISTS issue_assignees (
            \\  issue_id TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
            \\  principal_id TEXT NOT NULL, PRIMARY KEY(issue_id, principal_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS issue_comments (
            \\  id TEXT PRIMARY KEY, issue_id TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
            \\  author_id TEXT NOT NULL, body TEXT NOT NULL,
            \\  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, revision INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS idempotency (key TEXT PRIMARY KEY, result TEXT NOT NULL);
            \\CREATE INDEX IF NOT EXISTS issues_repo_state ON issues(repository_id, state);
        );
        return self;
    }

    pub fn close(self: *Store) void {
        self.db.close();
    }

    fn remember(self: *Store, allocator: std.mem.Allocator, key: []const u8) !?std.json.Value {
        var st = try self.db.prepare("SELECT result FROM idempotency WHERE key = ?1");
        defer st.finalize();
        try st.bindText(1, key);
        if (try st.step()) {
            const text = st.columnText(0);
            return try std.json.parseFromSliceLeaky(std.json.Value, allocator, text, .{ .allocate = .alloc_always });
        }
        return null;
    }

    fn storeResult(self: *Store, key: []const u8, result: anytype) !void {
        const text = try std.json.Stringify.valueAlloc(self.allocator, result, .{});
        defer self.allocator.free(text);
        var st = try self.db.prepare("INSERT OR REPLACE INTO idempotency (key, result) VALUES (?1, ?2)");
        defer st.finalize();
        try st.bindText(1, key);
        try st.bindText(2, text);
        _ = try st.step();
    }

    fn loadAssignees(self: *Store, allocator: std.mem.Allocator, issue_id: []const u8) ![]const []const u8 {
        var st = try self.db.prepare("SELECT principal_id FROM issue_assignees WHERE issue_id = ?1 ORDER BY principal_id");
        defer st.finalize();
        try st.bindText(1, issue_id);
        var list = std.ArrayList([]const u8).empty;
        while (try st.step()) try list.append(allocator, try allocator.dupe(u8, st.columnText(0)));
        return list.toOwnedSlice(allocator);
    }

    fn countComments(self: *Store, issue_id: []const u8) !i64 {
        var st = try self.db.prepare("SELECT COUNT(*) FROM issue_comments WHERE issue_id = ?1");
        defer st.finalize();
        try st.bindText(1, issue_id);
        if (try st.step()) return st.columnInt(0);
        return 0;
    }

    fn issueFromRow(self: *Store, st: *sqlite.Stmt, allocator: std.mem.Allocator) !wi.Issue {
        const id = try allocator.dupe(u8, st.columnText(0));
        return .{
            .id = id,
            .repository_id = try allocator.dupe(u8, st.columnText(1)),
            .number = st.columnInt(2),
            .author_id = try allocator.dupe(u8, st.columnText(3)),
            .title = try allocator.dupe(u8, st.columnText(4)),
            .body = try allocator.dupe(u8, st.columnText(5)),
            .state = std.meta.stringToEnum(wi.IssueState, st.columnText(6)) orelse .open,
            .revision = st.columnInt(7),
            .created_at = try allocator.dupe(u8, st.columnText(8)),
            .updated_at = try allocator.dupe(u8, st.columnText(9)),
            .closed_at = if (st.columnIsNull(10)) null else try allocator.dupe(u8, st.columnText(10)),
            .assignee_ids = try self.loadAssignees(allocator, id),
            .comment_count = try self.countComments(id),
        };
    }

    const select_cols = "id, repository_id, number, author_id, title, body, state, revision, created_at, updated_at, closed_at";

    pub fn createIssue(self: *Store, allocator: std.mem.Allocator, input: wi.CreateInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(allocator, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, allocator, v, .{ .allocate = .alloc_always });
        }
        const id = try uuid.newAlloc(self.io, allocator);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO issues (id, repository_id, number, author_id, title, body, state, revision, created_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,'open',1,?7,?7)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, input.context.repository_id);
        try st.bindInt(3, input.number);
        try st.bindText(4, input.author_id);
        try st.bindText(5, input.title);
        try st.bindText(6, input.body);
        try st.bindText(7, &now);
        _ = try st.step();

        var g = try self.db.prepare("SELECT " ++ select_cols ++ " FROM issues WHERE id = ?1");
        defer g.finalize();
        try g.bindText(1, id);
        _ = try g.step();
        const issue = try self.issueFromRow(&g, allocator);
        try self.storeResult(input.context.idempotency_key, issue);
        return issue;
    }

    pub fn getIssue(self: *Store, allocator: std.mem.Allocator, issue_id: []const u8) !?wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ select_cols ++ " FROM issues WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, issue_id);
        if (!try st.step()) return null;
        return try self.issueFromRow(&st, allocator);
    }

    pub fn getByNumber(self: *Store, allocator: std.mem.Allocator, repo_id: []const u8, number: i64) !?wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ select_cols ++ " FROM issues WHERE repository_id = ?1 AND number = ?2");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindInt(2, number);
        if (!try st.step()) return null;
        return try self.issueFromRow(&st, allocator);
    }

    pub fn listIssues(self: *Store, allocator: std.mem.Allocator, input: wi.ListInput) !wi.ListResult {
        self.mutex.lock();
        defer self.mutex.unlock();
        const offset: i64 = if (input.cursor) |c| std.fmt.parseInt(i64, c, 10) catch 0 else 0;
        var st = try self.db.prepare(
            "SELECT " ++ select_cols ++ " FROM issues WHERE repository_id = ?1 AND (?2 IS NULL OR state = ?2) AND (?3 IS NULL OR id IN (SELECT issue_id FROM issue_assignees WHERE principal_id = ?3)) ORDER BY number LIMIT ?4 OFFSET ?5",
        );
        defer st.finalize();
        try st.bindText(1, input.context.repository_id);
        if (input.state) |s| try st.bindText(2, @tagName(s)) else try st.bindNull(2);
        if (input.assignee_id) |aid| try st.bindText(3, aid) else try st.bindNull(3);
        try st.bindInt(4, @intCast(input.limit));
        try st.bindInt(5, offset);
        var list = std.ArrayList(wi.Issue).empty;
        while (try st.step()) try list.append(allocator, try self.issueFromRow(&st, allocator));
        const next: ?[]const u8 = if (list.items.len == input.limit)
            try std.fmt.allocPrint(allocator, "{d}", .{offset + input.limit})
        else
            null;
        return .{ .items = try list.toOwnedSlice(allocator), .next_cursor = next };
    }

    pub fn updateIssue(self: *Store, allocator: std.mem.Allocator, input: wi.UpdateInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(allocator, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, allocator, v, .{ .allocate = .alloc_always });
        }
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare(
            "UPDATE issues SET title = COALESCE(?1, title), body = COALESCE(?2, body), revision = revision + 1, updated_at = ?3 WHERE id = ?4 AND revision = ?5",
        );
        defer st.finalize();
        if (input.title) |v| try st.bindText(1, v) else try st.bindNull(1);
        if (input.body) |v| try st.bindText(2, v) else try st.bindNull(2);
        try st.bindText(3, &now);
        try st.bindText(4, input.issue_id);
        try st.bindInt(5, input.expected_revision);
        _ = try st.step();
        if (self.db.changes() == 0) return error.Conflict;
        const issue = (try self.getIssueLocked(allocator, input.issue_id)).?;
        try self.storeResult(input.context.idempotency_key, issue);
        return issue;
    }

    fn getIssueLocked(self: *Store, allocator: std.mem.Allocator, issue_id: []const u8) !?wi.Issue {
        var st = try self.db.prepare("SELECT " ++ select_cols ++ " FROM issues WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, issue_id);
        if (!try st.step()) return null;
        return try self.issueFromRow(&st, allocator);
    }

    pub fn assign(self: *Store, allocator: std.mem.Allocator, input: wi.AssignInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(allocator, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, allocator, v, .{ .allocate = .alloc_always });
        }
        var chk = try self.db.prepare("SELECT revision FROM issues WHERE id = ?1");
        defer chk.finalize();
        try chk.bindText(1, input.issue_id);
        if (!try chk.step()) return error.NotFound;
        if (chk.columnInt(0) != input.expected_revision) return error.Conflict;

        var del = try self.db.prepare("DELETE FROM issue_assignees WHERE issue_id = ?1");
        defer del.finalize();
        try del.bindText(1, input.issue_id);
        _ = try del.step();
        for (input.assignee_ids) |aid| {
            var ins = try self.db.prepare("INSERT INTO issue_assignees (issue_id, principal_id) VALUES (?1, ?2)");
            defer ins.finalize();
            try ins.bindText(1, input.issue_id);
            try ins.bindText(2, aid);
            _ = try ins.step();
        }
        const now = time.nowRfc3339(self.io);
        var upd = try self.db.prepare("UPDATE issues SET revision = revision + 1, updated_at = ?1 WHERE id = ?2");
        defer upd.finalize();
        try upd.bindText(1, &now);
        try upd.bindText(2, input.issue_id);
        _ = try upd.step();
        const issue = (try self.getIssueLocked(allocator, input.issue_id)).?;
        try self.storeResult(input.context.idempotency_key, issue);
        return issue;
    }

    pub fn addComment(self: *Store, allocator: std.mem.Allocator, input: wi.CommentCreateInput) !wi.Comment {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(allocator, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Comment, allocator, v, .{ .allocate = .alloc_always });
        }
        const id = try uuid.newAlloc(self.io, allocator);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO issue_comments (id, issue_id, author_id, body, created_at, updated_at, revision) VALUES (?1,?2,?3,?4,?5,?5,1)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, input.issue_id);
        try st.bindText(3, input.author_id);
        try st.bindText(4, input.body);
        try st.bindText(5, &now);
        _ = try st.step();
        var upd = try self.db.prepare("UPDATE issues SET updated_at = ?1 WHERE id = ?2");
        defer upd.finalize();
        try upd.bindText(1, &now);
        try upd.bindText(2, input.issue_id);
        _ = try upd.step();
        const comment = wi.Comment{
            .id = id,
            .issue_id = try allocator.dupe(u8, input.issue_id),
            .author_id = try allocator.dupe(u8, input.author_id),
            .body = try allocator.dupe(u8, input.body),
            .created_at = try allocator.dupe(u8, &now),
            .updated_at = try allocator.dupe(u8, &now),
        };
        try self.storeResult(input.context.idempotency_key, comment);
        return comment;
    }

    pub fn listComments(self: *Store, allocator: std.mem.Allocator, issue_id: []const u8) ![]wi.Comment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, issue_id, author_id, body, created_at, updated_at, revision FROM issue_comments WHERE issue_id = ?1 ORDER BY created_at, id");
        defer st.finalize();
        try st.bindText(1, issue_id);
        var list = std.ArrayList(wi.Comment).empty;
        while (try st.step()) {
            try list.append(allocator, .{
                .id = try allocator.dupe(u8, st.columnText(0)),
                .issue_id = try allocator.dupe(u8, st.columnText(1)),
                .author_id = try allocator.dupe(u8, st.columnText(2)),
                .body = try allocator.dupe(u8, st.columnText(3)),
                .created_at = try allocator.dupe(u8, st.columnText(4)),
                .updated_at = try allocator.dupe(u8, st.columnText(5)),
                .revision = st.columnInt(6),
            });
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn setState(self: *Store, allocator: std.mem.Allocator, input: wi.StateInput, state: wi.IssueState) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(allocator, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, allocator, v, .{ .allocate = .alloc_always });
        }
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare(
            "UPDATE issues SET state = ?1, revision = revision + 1, updated_at = ?2, closed_at = CASE WHEN ?1 = 'closed' THEN ?2 ELSE NULL END WHERE id = ?3 AND revision = ?4",
        );
        defer st.finalize();
        try st.bindText(1, @tagName(state));
        try st.bindText(2, &now);
        try st.bindText(3, input.issue_id);
        try st.bindInt(4, input.expected_revision);
        _ = try st.step();
        if (self.db.changes() == 0) return error.Conflict;
        const issue = (try self.getIssueLocked(allocator, input.issue_id)).?;
        try self.storeResult(input.context.idempotency_key, issue);
        return issue;
    }

    pub fn exportAll(self: *Store, allocator: std.mem.Allocator, repo_id: []const u8) !wi.ExportDocument {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT " ++ select_cols ++ " FROM issues WHERE repository_id = ?1 ORDER BY number");
        defer st.finalize();
        try st.bindText(1, repo_id);
        var issues = std.ArrayList(wi.Issue).empty;
        while (try st.step()) try issues.append(allocator, try self.issueFromRow(&st, allocator));

        var comments = std.ArrayList(wi.Comment).empty;
        for (issues.items) |issue| {
            var cs = try self.db.prepare("SELECT id, issue_id, author_id, body, created_at, updated_at, revision FROM issue_comments WHERE issue_id = ?1 ORDER BY created_at, id");
            defer cs.finalize();
            try cs.bindText(1, issue.id);
            while (try cs.step()) {
                try comments.append(allocator, .{
                    .id = try allocator.dupe(u8, cs.columnText(0)),
                    .issue_id = try allocator.dupe(u8, cs.columnText(1)),
                    .author_id = try allocator.dupe(u8, cs.columnText(2)),
                    .body = try allocator.dupe(u8, cs.columnText(3)),
                    .created_at = try allocator.dupe(u8, cs.columnText(4)),
                    .updated_at = try allocator.dupe(u8, cs.columnText(5)),
                    .revision = cs.columnInt(6),
                });
            }
        }
        return .{
            .provider = self.provider_id,
            .repository_id = try allocator.dupe(u8, repo_id),
            .exported_at = try allocator.dupe(u8, &time.nowRfc3339(self.io)),
            .issues = try issues.toOwnedSlice(allocator),
            .comments = try comments.toOwnedSlice(allocator),
        };
    }

    pub fn importDocument(self: *Store, allocator: std.mem.Allocator, doc: wi.ExportDocument) !wi.ImportResult {
        self.mutex.lock();
        defer self.mutex.unlock();
        var issues: i64 = 0;
        var comments: i64 = 0;
        for (doc.issues) |issue| {
            var st = try self.db.prepare(
                "INSERT INTO issues (id, repository_id, number, author_id, title, body, state, revision, created_at, updated_at, closed_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11) ON CONFLICT(id) DO UPDATE SET title=excluded.title, body=excluded.body, state=excluded.state, revision=excluded.revision, updated_at=excluded.updated_at, closed_at=excluded.closed_at",
            );
            defer st.finalize();
            try st.bindText(1, issue.id);
            try st.bindText(2, issue.repository_id);
            try st.bindInt(3, issue.number);
            try st.bindText(4, issue.author_id);
            try st.bindText(5, issue.title);
            try st.bindText(6, issue.body);
            try st.bindText(7, @tagName(issue.state));
            try st.bindInt(8, issue.revision);
            try st.bindText(9, issue.created_at);
            try st.bindText(10, issue.updated_at);
            if (issue.closed_at) |v| try st.bindText(11, v) else try st.bindNull(11);
            _ = try st.step();
            issues += 1;
            for (issue.assignee_ids) |aid| {
                var as = try self.db.prepare("INSERT OR IGNORE INTO issue_assignees (issue_id, principal_id) VALUES (?1, ?2)");
                defer as.finalize();
                try as.bindText(1, issue.id);
                try as.bindText(2, aid);
                _ = try as.step();
            }
        }
        for (doc.comments) |comment| {
            var st = try self.db.prepare(
                "INSERT INTO issue_comments (id, issue_id, author_id, body, created_at, updated_at, revision) VALUES (?1,?2,?3,?4,?5,?6,?7) ON CONFLICT(id) DO UPDATE SET body=excluded.body, updated_at=excluded.updated_at, revision=excluded.revision",
            );
            defer st.finalize();
            try st.bindText(1, comment.id);
            try st.bindText(2, comment.issue_id);
            try st.bindText(3, comment.author_id);
            try st.bindText(4, comment.body);
            try st.bindText(5, comment.created_at);
            try st.bindText(6, comment.updated_at);
            try st.bindInt(7, comment.revision);
            _ = try st.step();
            comments += 1;
        }
        _ = allocator;
        return .{ .imported_issues = issues, .imported_comments = comments };
    }
};
