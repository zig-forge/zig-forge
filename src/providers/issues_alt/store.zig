//! Alternate issues provider storage: a schemaless JSON document store.
//!
//! Deliberately different from the default provider's normalized relational
//! schema: each issue is one JSON document, comments are JSON payload rows and
//! filtering happens in Zig rather than SQL. It implements the same WorkItems
//! v1 contract and additionally exposes structured acceptance criteria under
//! its own extension namespace.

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
            \\CREATE TABLE IF NOT EXISTS work_item_documents (
            \\  id TEXT PRIMARY KEY, repository_id TEXT NOT NULL, number INTEGER NOT NULL,
            \\  revision INTEGER NOT NULL, document TEXT NOT NULL, updated_at TEXT NOT NULL,
            \\  UNIQUE(repository_id, number)
            \\);
            \\CREATE TABLE IF NOT EXISTS document_comments (
            \\  id TEXT PRIMARY KEY, document_id TEXT NOT NULL, payload TEXT NOT NULL,
            \\  created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS import_batches (
            \\  id TEXT PRIMARY KEY, source_provider TEXT NOT NULL, imported_at TEXT NOT NULL,
            \\  issue_count INTEGER NOT NULL, comment_count INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS idempotency (key TEXT PRIMARY KEY, result TEXT NOT NULL);
        );
        return self;
    }

    pub fn close(self: *Store) void {
        self.db.close();
    }

    fn remember(self: *Store, a: std.mem.Allocator, key: []const u8) !?std.json.Value {
        var st = try self.db.prepare("SELECT result FROM idempotency WHERE key = ?1");
        defer st.finalize();
        try st.bindText(1, key);
        if (try st.step()) {
            return try std.json.parseFromSliceLeaky(std.json.Value, a, st.columnText(0), .{ .allocate = .alloc_always });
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

    fn acceptanceCriteria(self: *Store, a: std.mem.Allocator, body: []const u8) !std.json.Value {
        _ = self;
        var items: std.json.Array = .init(a);
        var it = std.mem.splitScalar(u8, body, '\n');
        while (it.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (std.mem.startsWith(u8, trimmed, "AC:")) {
                const text = std.mem.trim(u8, trimmed[3..], " \t");
                try items.append(.{ .string = try a.dupe(u8, text) });
            } else if (std.mem.startsWith(u8, trimmed, "- [ ] ")) {
                try items.append(.{ .string = try a.dupe(u8, trimmed[6..]) });
            }
        }
        var ns = std.json.ObjectMap.empty;
        try ns.put(a, "acceptance_criteria", .{ .array = items });
        var ext = std.json.ObjectMap.empty;
        try ext.put(a, "example.issues-alt", .{ .object = ns });
        return .{ .object = ext };
    }

    fn decorate(self: *Store, a: std.mem.Allocator, issue: wi.Issue) !wi.Issue {
        var copy = issue;
        copy.extensions = try self.acceptanceCriteria(a, issue.body);
        return copy;
    }

    fn countComments(self: *Store, issue_id: []const u8) !i64 {
        var st = try self.db.prepare("SELECT COUNT(*) FROM document_comments WHERE document_id = ?1");
        defer st.finalize();
        try st.bindText(1, issue_id);
        if (try st.step()) return st.columnInt(0);
        return 0;
    }

    fn loadById(self: *Store, a: std.mem.Allocator, id: []const u8) !?wi.Issue {
        var st = try self.db.prepare("SELECT document FROM work_item_documents WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        var issue = try std.json.parseFromSliceLeaky(wi.Issue, a, st.columnText(0), .{ .allocate = .alloc_always });
        issue.comment_count = try self.countComments(id);
        return try self.decorate(a, issue);
    }

    fn loadByNumber(self: *Store, a: std.mem.Allocator, repo: []const u8, number: i64) !?wi.Issue {
        var st = try self.db.prepare("SELECT id FROM work_item_documents WHERE repository_id = ?1 AND number = ?2");
        defer st.finalize();
        try st.bindText(1, repo);
        try st.bindInt(2, number);
        if (!try st.step()) return null;
        return self.loadById(a, st.columnText(0));
    }

    fn save(self: *Store, issue: wi.Issue) !void {
        const clean = wi.Issue{
            .id = issue.id,
            .repository_id = issue.repository_id,
            .number = issue.number,
            .author_id = issue.author_id,
            .title = issue.title,
            .body = issue.body,
            .state = issue.state,
            .assignee_ids = issue.assignee_ids,
            .labels = issue.labels,
            .milestone = issue.milestone,
            .revision = issue.revision,
            .created_at = issue.created_at,
            .updated_at = issue.updated_at,
            .closed_at = issue.closed_at,
            .comment_count = issue.comment_count,
            .extensions = null,
        };
        const text = try std.json.Stringify.valueAlloc(self.allocator, clean, .{});
        defer self.allocator.free(text);
        var st = try self.db.prepare(
            "INSERT INTO work_item_documents (id, repository_id, number, revision, document, updated_at) VALUES (?1,?2,?3,?4,?5,?6) ON CONFLICT(id) DO UPDATE SET revision=excluded.revision, document=excluded.document, updated_at=excluded.updated_at",
        );
        defer st.finalize();
        try st.bindText(1, issue.id);
        try st.bindText(2, issue.repository_id);
        try st.bindInt(3, issue.number);
        try st.bindInt(4, issue.revision);
        try st.bindText(5, text);
        try st.bindText(6, issue.updated_at);
        _ = try st.step();
    }

    pub fn createIssue(self: *Store, a: std.mem.Allocator, input: wi.CreateInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(a, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, a, v, .{ .allocate = .alloc_always });
        }
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        const issue = wi.Issue{
            .id = id,
            .repository_id = try a.dupe(u8, input.context.repository_id),
            .number = input.number,
            .author_id = try a.dupe(u8, input.author_id),
            .title = try a.dupe(u8, input.title),
            .body = try a.dupe(u8, input.body),
            .created_at = try a.dupe(u8, &now),
            .updated_at = try a.dupe(u8, &now),
        };
        try self.save(issue);
        const decorated = try self.decorate(a, issue);
        try self.storeResult(input.context.idempotency_key, decorated);
        return decorated;
    }

    pub fn getIssue(self: *Store, a: std.mem.Allocator, id: []const u8) !?wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.loadById(a, id);
    }

    pub fn getByNumber(self: *Store, a: std.mem.Allocator, repo: []const u8, number: i64) !?wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.loadByNumber(a, repo, number);
    }

    pub fn listIssues(self: *Store, a: std.mem.Allocator, input: wi.ListInput) !wi.ListResult {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT document FROM work_item_documents WHERE repository_id = ?1 ORDER BY number");
        defer st.finalize();
        try st.bindText(1, input.context.repository_id);
        const offset: usize = if (input.cursor) |c| std.fmt.parseInt(usize, c, 10) catch 0 else 0;
        var matched = std.ArrayList(wi.Issue).empty;
        while (try st.step()) {
            var issue = try std.json.parseFromSliceLeaky(wi.Issue, a, st.columnText(0), .{ .allocate = .alloc_always });
            issue.comment_count = try self.countComments(issue.id);
            if (input.state) |s| if (issue.state != s) continue;
            if (input.assignee_id) |aid| {
                var found = false;
                for (issue.assignee_ids) |x| if (std.mem.eql(u8, x, aid)) {
                    found = true;
                };
                if (!found) continue;
            }
            try matched.append(a, try self.decorate(a, issue));
        }
        const end = @min(matched.items.len, offset + input.limit);
        const items = if (offset >= matched.items.len) &[_]wi.Issue{} else matched.items[offset..end];
        const next: ?[]const u8 = if (end < matched.items.len) try std.fmt.allocPrint(a, "{d}", .{end}) else null;
        return .{ .items = try a.dupe(wi.Issue, items), .next_cursor = next };
    }

    pub fn updateIssue(self: *Store, a: std.mem.Allocator, input: wi.UpdateInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(a, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, a, v, .{ .allocate = .alloc_always });
        }
        var issue = (try self.loadById(a, input.issue_id)) orelse return error.NotFound;
        if (issue.revision != input.expected_revision) return error.Conflict;
        if (input.title) |v| issue.title = try a.dupe(u8, v);
        if (input.body) |v| issue.body = try a.dupe(u8, v);
        issue.revision += 1;
        issue.updated_at = try a.dupe(u8, &time.nowRfc3339(self.io));
        try self.save(issue);
        const decorated = try self.decorate(a, issue);
        try self.storeResult(input.context.idempotency_key, decorated);
        return decorated;
    }

    pub fn assign(self: *Store, a: std.mem.Allocator, input: wi.AssignInput) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(a, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, a, v, .{ .allocate = .alloc_always });
        }
        var issue = (try self.loadById(a, input.issue_id)) orelse return error.NotFound;
        if (issue.revision != input.expected_revision) return error.Conflict;
        var ids = std.ArrayList([]const u8).empty;
        for (input.assignee_ids) |x| try ids.append(a, try a.dupe(u8, x));
        issue.assignee_ids = try ids.toOwnedSlice(a);
        issue.revision += 1;
        issue.updated_at = try a.dupe(u8, &time.nowRfc3339(self.io));
        try self.save(issue);
        const decorated = try self.decorate(a, issue);
        try self.storeResult(input.context.idempotency_key, decorated);
        return decorated;
    }

    pub fn addComment(self: *Store, a: std.mem.Allocator, input: wi.CommentCreateInput) !wi.Comment {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(a, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Comment, a, v, .{ .allocate = .alloc_always });
        }
        _ = (try self.loadById(a, input.issue_id)) orelse return error.NotFound;
        const id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        const comment = wi.Comment{
            .id = id,
            .issue_id = try a.dupe(u8, input.issue_id),
            .author_id = try a.dupe(u8, input.author_id),
            .body = try a.dupe(u8, input.body),
            .created_at = try a.dupe(u8, &now),
            .updated_at = try a.dupe(u8, &now),
        };
        const payload = try std.json.Stringify.valueAlloc(self.allocator, comment, .{});
        defer self.allocator.free(payload);
        var st = try self.db.prepare("INSERT INTO document_comments (id, document_id, payload, created_at) VALUES (?1,?2,?3,?4)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, input.issue_id);
        try st.bindText(3, payload);
        try st.bindText(4, &now);
        _ = try st.step();
        try self.storeResult(input.context.idempotency_key, comment);
        return comment;
    }

    pub fn listComments(self: *Store, a: std.mem.Allocator, issue_id: []const u8) ![]wi.Comment {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT payload FROM document_comments WHERE document_id = ?1 ORDER BY created_at, id");
        defer st.finalize();
        try st.bindText(1, issue_id);
        var list = std.ArrayList(wi.Comment).empty;
        while (try st.step()) {
            try list.append(a, try std.json.parseFromSliceLeaky(wi.Comment, a, st.columnText(0), .{ .allocate = .alloc_always }));
        }
        return list.toOwnedSlice(a);
    }

    pub fn setState(self: *Store, a: std.mem.Allocator, input: wi.StateInput, state: wi.IssueState) !wi.Issue {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (try self.remember(a, input.context.idempotency_key)) |v| {
            return try std.json.parseFromValueLeaky(wi.Issue, a, v, .{ .allocate = .alloc_always });
        }
        var issue = (try self.loadById(a, input.issue_id)) orelse return error.NotFound;
        if (issue.revision != input.expected_revision) return error.Conflict;
        issue.state = state;
        issue.revision += 1;
        const now = time.nowRfc3339(self.io);
        issue.updated_at = try a.dupe(u8, &now);
        issue.closed_at = if (state == .closed) try a.dupe(u8, &now) else null;
        try self.save(issue);
        const decorated = try self.decorate(a, issue);
        try self.storeResult(input.context.idempotency_key, decorated);
        return decorated;
    }

    pub fn exportAll(self: *Store, a: std.mem.Allocator, repo_id: []const u8) !wi.ExportDocument {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id FROM work_item_documents WHERE repository_id = ?1 ORDER BY number");
        defer st.finalize();
        try st.bindText(1, repo_id);
        var issues = std.ArrayList(wi.Issue).empty;
        var comments = std.ArrayList(wi.Comment).empty;
        while (try st.step()) {
            const issue = (try self.loadById(a, st.columnText(0))).?;
            try issues.append(a, issue);
            var cs = try self.db.prepare("SELECT payload FROM document_comments WHERE document_id = ?1 ORDER BY created_at, id");
            defer cs.finalize();
            try cs.bindText(1, issue.id);
            while (try cs.step()) {
                try comments.append(a, try std.json.parseFromSliceLeaky(wi.Comment, a, cs.columnText(0), .{ .allocate = .alloc_always }));
            }
        }
        return .{
            .provider = self.provider_id,
            .repository_id = try a.dupe(u8, repo_id),
            .exported_at = try a.dupe(u8, &time.nowRfc3339(self.io)),
            .issues = try issues.toOwnedSlice(a),
            .comments = try comments.toOwnedSlice(a),
        };
    }

    pub fn importDocument(self: *Store, a: std.mem.Allocator, doc: wi.ExportDocument) !wi.ImportResult {
        self.mutex.lock();
        defer self.mutex.unlock();
        var issue_count: i64 = 0;
        var comment_count: i64 = 0;
        for (doc.issues) |issue| {
            try self.save(issue);
            issue_count += 1;
        }
        for (doc.comments) |comment| {
            const payload = try std.json.Stringify.valueAlloc(self.allocator, comment, .{});
            defer self.allocator.free(payload);
            var st = try self.db.prepare("INSERT OR REPLACE INTO document_comments (id, document_id, payload, created_at) VALUES (?1,?2,?3,?4)");
            defer st.finalize();
            try st.bindText(1, comment.id);
            try st.bindText(2, comment.issue_id);
            try st.bindText(3, payload);
            try st.bindText(4, comment.created_at);
            _ = try st.step();
            comment_count += 1;
        }
        const batch_id = try uuid.newAlloc(self.io, a);
        const now = time.nowRfc3339(self.io);
        var b = try self.db.prepare("INSERT INTO import_batches (id, source_provider, imported_at, issue_count, comment_count) VALUES (?1,?2,?3,?4,?5)");
        defer b.finalize();
        try b.bindText(1, batch_id);
        try b.bindText(2, doc.provider);
        try b.bindText(3, &now);
        try b.bindInt(4, issue_count);
        try b.bindInt(5, comment_count);
        _ = try b.step();
        return .{ .imported_issues = issue_count, .imported_comments = comment_count };
    }
};
