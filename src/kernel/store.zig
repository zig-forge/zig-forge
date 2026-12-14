//! Kernel store: identity, repositories, locators, provider bindings,
//! durable event log and audit. Owns the kernel SQLite database only.

const std = @import("std");
const sync = @import("../infra/sync.zig");
const sqlite = @import("../infra/sqlite.zig");
const uuid = @import("../infra/uuid.zig");
const time = @import("../infra/time.zig");
const passwords = @import("passwords.zig");

pub const PrincipalKind = enum { human, worker, service };
pub const Visibility = enum { private, public };
pub const ObjectKind = enum { work_item, pull_request };

pub const Principal = struct {
    id: []const u8,
    kind: PrincipalKind,
    login: []const u8,
    display_name: []const u8,
    enabled: bool,
    is_admin: bool,
    created_at: []const u8,
};

pub const Repository = struct {
    id: []const u8,
    owner_id: []const u8,
    owner_login: []const u8,
    name: []const u8,
    visibility: Visibility,
    default_branch: []const u8,
    storage_path: []const u8,
    protected_main: bool,
    created_at: []const u8,
};

pub const Locator = struct {
    repo_id: []const u8,
    number: i64,
    kind: ObjectKind,
    object_id: []const u8,
    provider_id: []const u8,
};

pub const Binding = struct {
    scope: []const u8,
    capability: []const u8,
    provider_id: []const u8,
    generation: i64,
};

pub const ProviderInstance = struct {
    id: []const u8,
    version: []const u8,
    exe_path: []const u8,
    socket: []const u8,
    db_path: []const u8,
    capability: []const u8,
    manifest: []const u8,
    approved: bool,
    created_at: []const u8,
};

pub const Event = struct {
    seq: i64,
    event_id: []const u8,
    type: []const u8,
    repo_id: ?[]const u8,
    subject_kind: ?[]const u8,
    subject_id: ?[]const u8,
    subject_number: ?i64,
    actor_id: ?[]const u8,
    payload: []const u8,
    occurred_at: []const u8,
};

pub const Store = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    /// Directory containing kernel.sqlite. Repository storage paths are
    /// derived from it at read time so one data directory works at any mount
    /// path (native vs container); legacy absolute paths in rows are ignored.
    data_dir: []const u8 = "",
    mutex: sync.Mutex = .{},
    db: sqlite.Db,

    pub fn open(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Store {
        var store = Store{
            .io = io,
            .allocator = allocator,
            .data_dir = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| try allocator.dupe(u8, path[0..i]) else "",
            .db = try sqlite.Db.open(path),
        };
        try store.migrate();
        return store;
    }

    pub fn close(self: *Store) void {
        self.db.close();
    }

    fn migrate(self: *Store) !void {
        try self.db.exec(
            \\PRAGMA journal_mode=WAL;
            \\PRAGMA foreign_keys=ON;
            \\CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);
            \\CREATE TABLE IF NOT EXISTS principals (
            \\  id TEXT PRIMARY KEY, kind TEXT NOT NULL, login TEXT NOT NULL UNIQUE,
            \\  display_name TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
            \\  is_admin INTEGER NOT NULL DEFAULT 0, password_hash TEXT,
            \\  created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS tokens (
            \\  id TEXT PRIMARY KEY, principal_id TEXT NOT NULL REFERENCES principals(id),
            \\  name TEXT NOT NULL, digest TEXT NOT NULL UNIQUE, scopes TEXT NOT NULL DEFAULT '',
            \\  created_at TEXT NOT NULL, revoked_at TEXT
            \\);
            \\CREATE TABLE IF NOT EXISTS sessions (
            \\  id TEXT PRIMARY KEY, principal_id TEXT NOT NULL REFERENCES principals(id),
            \\  digest TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL, expires_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS repositories (
            \\  id TEXT PRIMARY KEY, owner_id TEXT NOT NULL REFERENCES principals(id),
            \\  name TEXT NOT NULL, visibility TEXT NOT NULL, default_branch TEXT NOT NULL,
            \\  storage_path TEXT NOT NULL, protected_main INTEGER NOT NULL DEFAULT 1,
            \\  created_at TEXT NOT NULL, UNIQUE(owner_id, name)
            \\);
            \\CREATE TABLE IF NOT EXISTS repo_number_sequences (
            \\  repo_id TEXT PRIMARY KEY REFERENCES repositories(id), next_number INTEGER NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS object_locators (
            \\  repo_id TEXT NOT NULL REFERENCES repositories(id), number INTEGER NOT NULL,
            \\  kind TEXT NOT NULL, object_id TEXT NOT NULL, provider_id TEXT NOT NULL,
            \\  PRIMARY KEY(repo_id, number)
            \\);
            \\CREATE TABLE IF NOT EXISTS provider_bindings (
            \\  scope TEXT NOT NULL, capability TEXT NOT NULL, provider_id TEXT NOT NULL,
            \\  generation INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(scope, capability)
            \\);
            \\CREATE TABLE IF NOT EXISTS event_log (
            \\  seq INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT NOT NULL UNIQUE,
            \\  type TEXT NOT NULL, repo_id TEXT, subject_kind TEXT, subject_id TEXT,
            \\  subject_number INTEGER, actor_id TEXT, payload TEXT NOT NULL,
            \\  occurred_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS audit (
            \\  id INTEGER PRIMARY KEY AUTOINCREMENT, actor_id TEXT, action TEXT NOT NULL,
            \\  repo_id TEXT, object_ref TEXT, decision TEXT NOT NULL, detail TEXT,
            \\  occurred_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS idempotency (
            \\  key TEXT PRIMARY KEY, result TEXT NOT NULL, created_at TEXT NOT NULL
            \\);
            \\CREATE TABLE IF NOT EXISTS provider_instances (
            \\  id TEXT PRIMARY KEY, version TEXT NOT NULL, exe_path TEXT NOT NULL,
            \\  socket TEXT NOT NULL, db_path TEXT NOT NULL, capability TEXT NOT NULL,
            \\  manifest TEXT NOT NULL, approved INTEGER NOT NULL DEFAULT 0,
            \\  created_at TEXT NOT NULL
            \\);
        );
    }

    // ---- identity ---------------------------------------------------------

    pub fn createPrincipal(
        self: *Store,
        allocator: std.mem.Allocator,
        kind: PrincipalKind,
        login: []const u8,
        display_name: []const u8,
        is_admin: bool,
        password: ?[]const u8,
    ) !Principal {
        self.mutex.lock();
        defer self.mutex.unlock();

        const id = try uuid.newAlloc(self.io, allocator);
        const now = try allocator.dupe(u8, &time.nowRfc3339(self.io));
        const hash = if (password) |p| try passwords.hash(allocator, self.io, p) else null;
        var st = try self.db.prepare(
            "INSERT INTO principals (id, kind, login, display_name, enabled, is_admin, password_hash, created_at) VALUES (?1,?2,?3,?4,1,?5,?6,?7)",
        );
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, @tagName(kind));
        try st.bindText(3, login);
        try st.bindText(4, display_name);
        try st.bindInt(5, if (is_admin) 1 else 0);
        if (hash) |h| try st.bindText(6, h) else try st.bindNull(6);
        try st.bindText(7, now);
        _ = try st.step();
        return .{
            .id = id,
            .kind = kind,
            .login = try allocator.dupe(u8, login),
            .display_name = try allocator.dupe(u8, display_name),
            .enabled = true,
            .is_admin = is_admin,
            .created_at = now,
        };
    }

    pub fn countPrincipals(self: *Store) !i64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT COUNT(*) FROM principals");
        defer st.finalize();
        if (try st.step()) return st.columnInt(0);
        return 0;
    }

    pub fn findPrincipalByLogin(self: *Store, allocator: std.mem.Allocator, login: []const u8) !?Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, kind, login, display_name, enabled, is_admin, created_at FROM principals WHERE login = ?1");
        defer st.finalize();
        try st.bindText(1, login);
        if (!try st.step()) return null;
        return try principalFromRow(&st, allocator);
    }

    pub fn getPrincipal(self: *Store, allocator: std.mem.Allocator, id: []const u8) !?Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, kind, login, display_name, enabled, is_admin, created_at FROM principals WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        return try principalFromRow(&st, allocator);
    }

    pub fn listPrincipals(self: *Store, allocator: std.mem.Allocator) ![]Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, kind, login, display_name, enabled, is_admin, created_at FROM principals ORDER BY login");
        defer st.finalize();
        var list = std.ArrayList(Principal).empty;
        while (try st.step()) try list.append(allocator, try principalFromRow(&st, allocator));
        return list.toOwnedSlice(allocator);
    }

    pub fn checkPassword(self: *Store, allocator: std.mem.Allocator, login: []const u8, password: []const u8) !?Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, kind, login, display_name, enabled, is_admin, created_at, password_hash FROM principals WHERE login = ?1 AND enabled = 1");
        defer st.finalize();
        try st.bindText(1, login);
        if (!try st.step()) return null;
        const hash = st.columnText(7);
        if (hash.len == 0) return null;
        // Password verification is done while holding the store lock; the
        // Argon2 parameters are recorded in the hash string.
        const ok = passwords.verify(allocator, self.io, password, hash) catch false;
        if (!ok) return null;
        return try principalFromRow(&st, allocator);
    }

    pub fn setPassword(self: *Store, principal_id: []const u8, password: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const hash = try passwords.hash(self.allocator, self.io, password);
        defer self.allocator.free(hash);
        var st = try self.db.prepare("UPDATE principals SET password_hash = ?1 WHERE id = ?2");
        defer st.finalize();
        try st.bindText(1, hash);
        try st.bindText(2, principal_id);
        _ = try st.step();
    }

    /// Creates a token; the raw value is returned once and only its SHA-256
    /// digest is stored.
    pub fn createToken(self: *Store, allocator: std.mem.Allocator, principal_id: []const u8, name: []const u8, scopes: []const u8) ![]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var raw: [32]u8 = undefined;
        try self.io.randomSecure(&raw);
        const raw_hex = std.fmt.bytesToHex(&raw, .lower);
        const token = try std.fmt.allocPrint(allocator, "zf_{s}", .{raw_hex[0..]});
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(token, &digest, .{});
        const digest_hex = try std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(&digest, .lower)[0..]});
        const id = try uuid.newAlloc(self.io, allocator);
        const now = try allocator.dupe(u8, &time.nowRfc3339(self.io));
        var st = try self.db.prepare("INSERT INTO tokens (id, principal_id, name, digest, scopes, created_at) VALUES (?1,?2,?3,?4,?5,?6)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, principal_id);
        try st.bindText(3, name);
        try st.bindText(4, digest_hex);
        try st.bindText(5, scopes);
        try st.bindText(6, now);
        _ = try st.step();
        return token;
    }

    pub fn authenticateToken(self: *Store, allocator: std.mem.Allocator, token: []const u8) !?Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(token, &digest, .{});
        const digest_hex = try std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(&digest, .lower)[0..]});
        defer allocator.free(digest_hex);
        var st = try self.db.prepare(
            "SELECT p.id, p.kind, p.login, p.display_name, p.enabled, p.is_admin, p.created_at FROM principals p JOIN tokens t ON t.principal_id = p.id WHERE t.digest = ?1 AND t.revoked_at IS NULL AND p.enabled = 1",
        );
        defer st.finalize();
        try st.bindText(1, digest_hex);
        if (!try st.step()) return null;
        return try principalFromRow(&st, allocator);
    }

    pub fn createSession(self: *Store, allocator: std.mem.Allocator, principal_id: []const u8, ttl_seconds: i64) ![]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var raw: [32]u8 = undefined;
        try self.io.randomSecure(&raw);
        const raw_hex = std.fmt.bytesToHex(&raw, .lower);
        const token = try std.fmt.allocPrint(allocator, "s_{s}", .{raw_hex[0..]});
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(token, &digest, .{});
        const digest_hex = try std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(&digest, .lower)[0..]});
        const id = try uuid.newAlloc(self.io, allocator);
        const now_ts = std.Io.Timestamp.now(self.io, .real).toSeconds();
        const now = try allocator.dupe(u8, &time.epochSecondsToRfc3339(now_ts));
        const expires = try allocator.dupe(u8, &time.epochSecondsToRfc3339(now_ts + ttl_seconds));
        var st = try self.db.prepare("INSERT INTO sessions (id, principal_id, digest, created_at, expires_at) VALUES (?1,?2,?3,?4,?5)");
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, principal_id);
        try st.bindText(3, digest_hex);
        try st.bindText(4, now);
        try st.bindText(5, expires);
        _ = try st.step();
        return token;
    }

    pub fn authenticateSession(self: *Store, allocator: std.mem.Allocator, token: []const u8) !?Principal {
        self.mutex.lock();
        defer self.mutex.unlock();
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(token, &digest, .{});
        const digest_hex = try std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(&digest, .lower)[0..]});
        defer allocator.free(digest_hex);
        const now = try allocator.dupe(u8, &time.nowRfc3339(self.io));
        defer allocator.free(now);
        var st = try self.db.prepare(
            "SELECT p.id, p.kind, p.login, p.display_name, p.enabled, p.is_admin, p.created_at FROM principals p JOIN sessions s ON s.principal_id = p.id WHERE s.digest = ?1 AND s.expires_at > ?2 AND p.enabled = 1",
        );
        defer st.finalize();
        try st.bindText(1, digest_hex);
        try st.bindText(2, now);
        if (!try st.step()) return null;
        return try principalFromRow(&st, allocator);
    }

    // ---- repositories -----------------------------------------------------

    pub fn createRepository(
        self: *Store,
        allocator: std.mem.Allocator,
        id: []const u8,
        owner: Principal,
        name: []const u8,
        visibility: Visibility,
        storage_path: []const u8,
    ) !Repository {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = try allocator.dupe(u8, &time.nowRfc3339(self.io));
        var st = try self.db.prepare(
            "INSERT INTO repositories (id, owner_id, name, visibility, default_branch, storage_path, protected_main, created_at) VALUES (?1,?2,?3,?4,'main',?5,1,?6)",
        );
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, owner.id);
        try st.bindText(3, name);
        try st.bindText(4, @tagName(visibility));
        try st.bindText(5, storage_path);
        try st.bindText(6, now);
        _ = try st.step();
        var seq = try self.db.prepare("INSERT INTO repo_number_sequences (repo_id, next_number) VALUES (?1, 1)");
        defer seq.finalize();
        try seq.bindText(1, id);
        _ = try seq.step();
        return .{
            .id = id,
            .owner_id = owner.id,
            .owner_login = owner.login,
            .name = try allocator.dupe(u8, name),
            .visibility = visibility,
            .default_branch = "main",
            .storage_path = try allocator.dupe(u8, storage_path),
            .protected_main = true,
            .created_at = now,
        };
    }

    pub fn findRepository(self: *Store, allocator: std.mem.Allocator, owner: []const u8, name: []const u8) !?Repository {
        self.mutex.lock();
        defer self.mutex.unlock();
        const repo = try self.findRepositoryLocked(allocator, owner, name);
        return if (repo) |r| try self.runtimePath(allocator, r) else null;
    }

    fn runtimePath(self: *Store, allocator: std.mem.Allocator, repo: Repository) !Repository {
        if (self.data_dir.len == 0) return repo;
        var copy = repo;
        copy.storage_path = try std.fmt.allocPrint(allocator, "{s}/repos/{s}.git", .{ self.data_dir, repo.id });
        return copy;
    }

    pub fn findRepositoryById(self: *Store, allocator: std.mem.Allocator, id: []const u8) !?Repository {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare(
            "SELECT r.id, r.owner_id, p.login, r.name, r.visibility, r.default_branch, r.storage_path, r.protected_main, r.created_at FROM repositories r JOIN principals p ON p.id = r.owner_id WHERE r.id = ?1",
        );
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        return try self.runtimePath(allocator, try repositoryFromRow(&st, allocator));
    }

    fn findRepositoryLocked(self: *Store, allocator: std.mem.Allocator, owner: []const u8, name: []const u8) !?Repository {
        var st = try self.db.prepare(
            "SELECT r.id, r.owner_id, p.login, r.name, r.visibility, r.default_branch, r.storage_path, r.protected_main, r.created_at FROM repositories r JOIN principals p ON p.id = r.owner_id WHERE p.login = ?1 AND r.name = ?2",
        );
        defer st.finalize();
        try st.bindText(1, owner);
        try st.bindText(2, name);
        if (!try st.step()) return null;
        return try repositoryFromRow(&st, allocator);
    }

    pub fn listRepositories(self: *Store, allocator: std.mem.Allocator) ![]Repository {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare(
            "SELECT r.id, r.owner_id, p.login, r.name, r.visibility, r.default_branch, r.storage_path, r.protected_main, r.created_at FROM repositories r JOIN principals p ON p.id = r.owner_id ORDER BY p.login, r.name",
        );
        defer st.finalize();
        var list = std.ArrayList(Repository).empty;
        while (try st.step()) try list.append(allocator, try self.runtimePath(allocator, try repositoryFromRow(&st, allocator)));
        return list.toOwnedSlice(allocator);
    }

    // ---- numbering and locators ------------------------------------------

    pub fn reserveNumber(self: *Store, repo_id: []const u8) !i64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("UPDATE repo_number_sequences SET next_number = next_number + 1 WHERE repo_id = ?1 RETURNING next_number - 1");
        defer st.finalize();
        try st.bindText(1, repo_id);
        if (!try st.step()) return error.RepositoryNotFound;
        return st.columnInt(0);
    }

    pub fn insertLocator(self: *Store, repo_id: []const u8, number: i64, kind: ObjectKind, object_id: []const u8, provider_id: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("INSERT INTO object_locators (repo_id, number, kind, object_id, provider_id) VALUES (?1,?2,?3,?4,?5)");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindInt(2, number);
        try st.bindText(3, @tagName(kind));
        try st.bindText(4, object_id);
        try st.bindText(5, provider_id);
        _ = try st.step();
    }

    pub fn lookupLocator(self: *Store, allocator: std.mem.Allocator, repo_id: []const u8, number: i64) !?Locator {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT repo_id, number, kind, object_id, provider_id FROM object_locators WHERE repo_id = ?1 AND number = ?2");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindInt(2, number);
        if (!try st.step()) return null;
        return .{
            .repo_id = try allocator.dupe(u8, st.columnText(0)),
            .number = st.columnInt(1),
            .kind = std.meta.stringToEnum(ObjectKind, st.columnText(2)) orelse return error.CorruptLocator,
            .object_id = try allocator.dupe(u8, st.columnText(3)),
            .provider_id = try allocator.dupe(u8, st.columnText(4)),
        };
    }

    /// Seeds the sequence above every occupied number (used by import).
    pub fn seedNumber(self: *Store, repo_id: []const u8, number: i64) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("UPDATE repo_number_sequences SET next_number = MAX(next_number, ?2 + 1) WHERE repo_id = ?1");
        defer st.finalize();
        try st.bindText(1, repo_id);
        try st.bindInt(2, number);
        _ = try st.step();
    }

    // ---- provider bindings -----------------------------------------------

    pub fn setBinding(self: *Store, scope: []const u8, capability: []const u8, provider_id: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare(
            "INSERT INTO provider_bindings (scope, capability, provider_id, generation) VALUES (?1,?2,?3,1) ON CONFLICT(scope, capability) DO UPDATE SET provider_id = excluded.provider_id, generation = provider_bindings.generation + 1",
        );
        defer st.finalize();
        try st.bindText(1, scope);
        try st.bindText(2, capability);
        try st.bindText(3, provider_id);
        _ = try st.step();
    }

    pub fn getBinding(self: *Store, allocator: std.mem.Allocator, repo_id: ?[]const u8, capability: []const u8) !?Binding {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (repo_id) |rid| {
            const scope = try std.fmt.allocPrint(allocator, "repo:{s}", .{rid});
            if (try self.getBindingLocked(allocator, scope, capability)) |b| return b;
        }
        return self.getBindingLocked(allocator, "instance", capability);
    }

    fn getBindingLocked(self: *Store, allocator: std.mem.Allocator, scope: []const u8, capability: []const u8) !?Binding {
        var st = try self.db.prepare("SELECT scope, capability, provider_id, generation FROM provider_bindings WHERE scope = ?1 AND capability = ?2");
        defer st.finalize();
        try st.bindText(1, scope);
        try st.bindText(2, capability);
        if (!try st.step()) return null;
        return .{
            .scope = try allocator.dupe(u8, st.columnText(0)),
            .capability = try allocator.dupe(u8, st.columnText(1)),
            .provider_id = try allocator.dupe(u8, st.columnText(2)),
            .generation = st.columnInt(3),
        };
    }

    pub fn listBindings(self: *Store, allocator: std.mem.Allocator) ![]Binding {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT scope, capability, provider_id, generation FROM provider_bindings ORDER BY scope, capability");
        defer st.finalize();
        var list = std.ArrayList(Binding).empty;
        while (try st.step()) {
            try list.append(allocator, .{
                .scope = try allocator.dupe(u8, st.columnText(0)),
                .capability = try allocator.dupe(u8, st.columnText(1)),
                .provider_id = try allocator.dupe(u8, st.columnText(2)),
                .generation = st.columnInt(3),
            });
        }
        return list.toOwnedSlice(allocator);
    }

    // ---- provider registry ----------------------------------------------

    pub fn upsertProviderInstance(
        self: *Store,
        a: std.mem.Allocator,
        id: []const u8,
        version: []const u8,
        exe_path: []const u8,
        socket: []const u8,
        db_path: []const u8,
        capability: []const u8,
        manifest: []const u8,
        approved: bool,
    ) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare(
            "INSERT INTO provider_instances (id, version, exe_path, socket, db_path, capability, manifest, approved, created_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9) ON CONFLICT(id) DO UPDATE SET version=excluded.version, exe_path=excluded.exe_path, socket=excluded.socket, db_path=excluded.db_path, capability=excluded.capability, manifest=excluded.manifest, approved=excluded.approved",
        );
        defer st.finalize();
        try st.bindText(1, id);
        try st.bindText(2, version);
        try st.bindText(3, exe_path);
        try st.bindText(4, socket);
        try st.bindText(5, db_path);
        try st.bindText(6, capability);
        try st.bindText(7, manifest);
        try st.bindInt(8, if (approved) 1 else 0);
        try st.bindText(9, &now);
        _ = try st.step();
        _ = a;
    }

    pub fn getProviderInstance(self: *Store, a: std.mem.Allocator, id: []const u8) !?ProviderInstance {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, version, exe_path, socket, db_path, capability, manifest, approved, created_at FROM provider_instances WHERE id = ?1");
        defer st.finalize();
        try st.bindText(1, id);
        if (!try st.step()) return null;
        return try providerFromRow(&st, a);
    }

    pub fn listProviderInstances(self: *Store, a: std.mem.Allocator) ![]ProviderInstance {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("SELECT id, version, exe_path, socket, db_path, capability, manifest, approved, created_at FROM provider_instances ORDER BY id");
        defer st.finalize();
        var out = std.ArrayList(ProviderInstance).empty;
        while (try st.step()) try out.append(a, try providerFromRow(&st, a));
        return out.toOwnedSlice(a);
    }

    // ---- events and audit ------------------------------------------------

    pub fn appendEvent(
        self: *Store,
        type_name: []const u8,
        repo_id: ?[]const u8,
        subject_kind: ?[]const u8,
        subject_id: ?[]const u8,
        subject_number: ?i64,
        actor_id: ?[]const u8,
        payload: []const u8,
    ) !i64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.appendEventLocked(type_name, repo_id, subject_kind, subject_id, subject_number, actor_id, payload);
    }

    fn appendEventLocked(
        self: *Store,
        type_name: []const u8,
        repo_id: ?[]const u8,
        subject_kind: ?[]const u8,
        subject_id: ?[]const u8,
        subject_number: ?i64,
        actor_id: ?[]const u8,
        payload: []const u8,
    ) !i64 {
        var ev_id_buf: [36]u8 = undefined;
        uuid.new(self.io, &ev_id_buf);
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare(
            "INSERT INTO event_log (event_id, type, repo_id, subject_kind, subject_id, subject_number, actor_id, payload, occurred_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
        );
        defer st.finalize();
        try st.bindText(1, &ev_id_buf);
        try st.bindText(2, type_name);
        if (repo_id) |v| try st.bindText(3, v) else try st.bindNull(3);
        if (subject_kind) |v| try st.bindText(4, v) else try st.bindNull(4);
        if (subject_id) |v| try st.bindText(5, v) else try st.bindNull(5);
        if (subject_number) |v| try st.bindInt(6, v) else try st.bindNull(6);
        if (actor_id) |v| try st.bindText(7, v) else try st.bindNull(7);
        try st.bindText(8, payload);
        try st.bindText(9, &now);
        _ = try st.step();
        return self.db.lastInsertRowId();
    }

    pub fn listEvents(self: *Store, allocator: std.mem.Allocator, after_seq: i64, limit: usize) ![]Event {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare(
            "SELECT seq, event_id, type, repo_id, subject_kind, subject_id, subject_number, actor_id, payload, occurred_at FROM event_log WHERE seq > ?1 ORDER BY seq LIMIT ?2",
        );
        defer st.finalize();
        try st.bindInt(1, after_seq);
        try st.bindInt(2, @intCast(limit));
        var list = std.ArrayList(Event).empty;
        while (try st.step()) {
            try list.append(allocator, .{
                .seq = st.columnInt(0),
                .event_id = try allocator.dupe(u8, st.columnText(1)),
                .type = try allocator.dupe(u8, st.columnText(2)),
                .repo_id = if (st.columnIsNull(3)) null else try allocator.dupe(u8, st.columnText(3)),
                .subject_kind = if (st.columnIsNull(4)) null else try allocator.dupe(u8, st.columnText(4)),
                .subject_id = if (st.columnIsNull(5)) null else try allocator.dupe(u8, st.columnText(5)),
                .subject_number = if (st.columnIsNull(6)) null else st.columnInt(6),
                .actor_id = if (st.columnIsNull(7)) null else try allocator.dupe(u8, st.columnText(7)),
                .payload = try allocator.dupe(u8, st.columnText(8)),
                .occurred_at = try allocator.dupe(u8, st.columnText(9)),
            });
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn audit(self: *Store, actor_id: ?[]const u8, action: []const u8, repo_id: ?[]const u8, object_ref: ?[]const u8, decision: []const u8, detail: ?[]const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const now = time.nowRfc3339(self.io);
        var st = try self.db.prepare("INSERT INTO audit (actor_id, action, repo_id, object_ref, decision, detail, occurred_at) VALUES (?1,?2,?3,?4,?5,?6,?7)");
        defer st.finalize();
        if (actor_id) |v| try st.bindText(1, v) else try st.bindNull(1);
        try st.bindText(2, action);
        if (repo_id) |v| try st.bindText(3, v) else try st.bindNull(3);
        if (object_ref) |v| try st.bindText(4, v) else try st.bindNull(4);
        try st.bindText(5, decision);
        if (detail) |v| try st.bindText(6, v) else try st.bindNull(6);
        try st.bindText(7, &now);
        _ = try st.step();
    }

    /// Simple idempotency record. Returns false if the key already existed.
    pub fn rememberIdempotency(self: *Store, allocator: std.mem.Allocator, key: []const u8, result: []const u8) !bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        var st = try self.db.prepare("INSERT OR IGNORE INTO idempotency (key, result, created_at) VALUES (?1,?2,?3)");
        defer st.finalize();
        try st.bindText(1, key);
        try st.bindText(2, result);
        const now = try allocator.dupe(u8, &time.nowRfc3339(self.io));
        defer allocator.free(now);
        try st.bindText(3, now);
        _ = try st.step();
        return self.db.changes() == 1;
    }
};

fn providerFromRow(st: *sqlite.Stmt, allocator: std.mem.Allocator) !ProviderInstance {
    return .{
        .id = try allocator.dupe(u8, st.columnText(0)),
        .version = try allocator.dupe(u8, st.columnText(1)),
        .exe_path = try allocator.dupe(u8, st.columnText(2)),
        .socket = try allocator.dupe(u8, st.columnText(3)),
        .db_path = try allocator.dupe(u8, st.columnText(4)),
        .capability = try allocator.dupe(u8, st.columnText(5)),
        .manifest = try allocator.dupe(u8, st.columnText(6)),
        .approved = st.columnInt(7) == 1,
        .created_at = try allocator.dupe(u8, st.columnText(8)),
    };
}

fn principalFromRow(st: *sqlite.Stmt, allocator: std.mem.Allocator) !Principal {
    return .{
        .id = try allocator.dupe(u8, st.columnText(0)),
        .kind = std.meta.stringToEnum(PrincipalKind, st.columnText(1)) orelse .service,
        .login = try allocator.dupe(u8, st.columnText(2)),
        .display_name = try allocator.dupe(u8, st.columnText(3)),
        .enabled = st.columnInt(4) == 1,
        .is_admin = st.columnInt(5) == 1,
        .created_at = try allocator.dupe(u8, st.columnText(6)),
    };
}

fn repositoryFromRow(st: *sqlite.Stmt, allocator: std.mem.Allocator) !Repository {
    return .{
        .id = try allocator.dupe(u8, st.columnText(0)),
        .owner_id = try allocator.dupe(u8, st.columnText(1)),
        .owner_login = try allocator.dupe(u8, st.columnText(2)),
        .name = try allocator.dupe(u8, st.columnText(3)),
        .visibility = std.meta.stringToEnum(Visibility, st.columnText(4)) orelse .private,
        .default_branch = try allocator.dupe(u8, st.columnText(5)),
        .storage_path = try allocator.dupe(u8, st.columnText(6)),
        .protected_main = st.columnInt(7) == 1,
        .created_at = try allocator.dupe(u8, st.columnText(8)),
    };
}

test "kernel store: principal, token, repo, numbering, locator" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var store = try Store.open(io, a, ":memory:");
    defer store.close();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const al = arena.allocator();

    const user = try store.createPrincipal(al, .human, "alice", "Alice", true, "hunter2");
    const again = try store.checkPassword(al, "alice", "hunter2");
    try std.testing.expect(again != null);
    try std.testing.expectEqualStrings("alice", again.?.login);

    const token = try store.createToken(al, user.id, "cli", "read,write");
    const authed = try store.authenticateToken(al, token);
    try std.testing.expect(authed != null);

    const repo = try store.createRepository(al, "repo-1", user, "demo", .private, "/tmp/demo.git");
    const n1 = try store.reserveNumber(repo.id);
    const n2 = try store.reserveNumber(repo.id);
    try std.testing.expectEqual(@as(i64, 1), n1);
    try std.testing.expectEqual(@as(i64, 2), n2);

    try store.insertLocator(repo.id, n1, .work_item, "issue-abc", "builtin.issues");
    const loc = (try store.lookupLocator(al, repo.id, n1)).?;
    try std.testing.expectEqualStrings("issue-abc", loc.object_id);
    try std.testing.expectEqual(ObjectKind.work_item, loc.kind);

    try store.setBinding("instance", "workitems", "builtin.issues");
    const b = (try store.getBinding(al, repo.id, "workitems")).?;
    try std.testing.expectEqualStrings("builtin.issues", b.provider_id);

    _ = try store.appendEvent("work_item.created.v1", repo.id, "work_item", "issue-abc", n1, user.id, "{}");
    const events = try store.listEvents(al, 0, 10);
    try std.testing.expectEqual(@as(usize, 1), events.len);
}
