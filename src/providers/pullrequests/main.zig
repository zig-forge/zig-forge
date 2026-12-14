//! Pull requests provider: independently executing component owning the PR
//! database. Serves PullRequests v1 / Reviews v1 over framed local RPC.

const std = @import("std");
const forge = @import("forge");
const rpc = forge.rpc;
const common = forge.provider_common;
const prc = forge.pullrequests;
const Store = forge.pullrequest_store.Store;

const provider_id = "builtin.pullrequests";
const version = "0.1.0";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = common.parseArgs(init, provider_id) catch {
        std.log.err("usage: zigforge-pullrequests --socket PATH --db PATH [--name ID]", .{});
        return error.InvalidArgument;
    };
    if (std.mem.lastIndexOfScalar(u8, args.db, '/')) |idx| {
        try std.Io.Dir.cwd().createDirPath(io, args.db[0..idx]);
    }
    var store = try Store.open(io, gpa, args.db);
    defer store.closeDb();

    var server = try common.prepareSocket(io, args.socket);
    defer server.deinit(io);
    std.log.info("pull request provider {s} listening on {s}", .{ args.name, args.socket });

    while (true) {
        const stream = server.accept(io) catch continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var conn = rpc.ServerConnection{ .io = io, .stream = stream, .allocator = a };
        defer conn.close();

        const req = (conn.readRequest() catch continue) orelse continue;
        const method = req.method orelse {
            try conn.respond(req.id, null, rpc.rpcErrorCode(rpc.code.invalid_request, "missing method"));
            continue;
        };
        const result = dispatch(&store, a, method, req.params) catch |err| {
            if (err != error.Unsupported) std.log.warn("{s} failed: {s}", .{ method, @errorName(err) });
            try conn.respond(req.id, null, common.errorObject(err));
            continue;
        };
        try conn.respond(req.id, result, null);
        if (std.mem.eql(u8, method, "provider.shutdown")) return;
    }
}

fn dispatch(store: *Store, a: std.mem.Allocator, method: []const u8, params: ?std.json.Value) !std.json.Value {
    if (std.mem.eql(u8, method, "provider.hello")) {
        return rpc.toValue(a, .{
            .name = provider_id,
            .version = version,
            .protocol = .{ .major = 1, .minor = 0 },
            .capabilities = &.{ "pullrequests@1", "reviews@1" },
        });
    }
    if (std.mem.eql(u8, method, "provider.describe")) {
        return rpc.toValue(a, .{
            .provider_id = provider_id,
            .contract = prc.contract_name,
            .operations = &.{
                "pr.create",       "pr.get_by_id",   "pr.get_by_number", "pr.find_by_branch",
                "pr.list",         "pr.update_head", "pr.mark_outdated", "pr.add_review",
                "pr.list_reviews", "pr.add_review_comment", "pr.list_review_comments",
                "pr.mark_merged",  "pr.close",       "pr.link_issue",    "pr.linked_issues",
            },
            .features = &.{ "sqlite-relational", "reviews@1" },
        });
    }
    if (std.mem.eql(u8, method, "provider.health")) return rpc.toValue(a, .{ .ready = true, .provider = provider_id });
    if (std.mem.eql(u8, method, "provider.shutdown")) return rpc.toValue(a, .{ .bye = true });

    const p = try common.requireParams(params);

    if (std.mem.eql(u8, method, "pr.create")) {
        const in = try rpc.fromValue(a, struct {
            repo_id: []const u8, number: i64, author_id: []const u8, title: []const u8,
            body: []const u8, head_ref: []const u8, head_sha: []const u8,
            base_ref: []const u8, base_sha: []const u8,
        }, p);
        return rpc.toValue(a, try store.create(a, in.repo_id, in.number, in.author_id, in.title, in.body, in.head_ref, in.head_sha, in.base_ref, in.base_sha));
    }
    if (std.mem.eql(u8, method, "pr.get_by_id")) {
        const in = try rpc.fromValue(a, struct { id: []const u8 }, p);
        return rpc.toValue(a, (try store.getById(a, in.id)) orelse return error.NotFound);
    }
    if (std.mem.eql(u8, method, "pr.get_by_number")) {
        const in = try rpc.fromValue(a, struct { repo_id: []const u8, number: i64 }, p);
        return rpc.toValue(a, (try store.getByNumber(a, in.repo_id, in.number)) orelse return error.NotFound);
    }
    if (std.mem.eql(u8, method, "pr.find_by_branch")) {
        const in = try rpc.fromValue(a, struct { repo_id: []const u8, head_ref: []const u8 }, p);
        return rpc.toValue(a, (try store.findByBranch(a, in.repo_id, in.head_ref)) orelse return error.NotFound);
    }
    if (std.mem.eql(u8, method, "pr.list")) {
        const in = try rpc.fromValue(a, struct { repo_id: []const u8 }, p);
        return rpc.toValue(a, try store.list(a, in.repo_id));
    }
    if (std.mem.eql(u8, method, "pr.update_head")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, head_sha: []const u8 }, p);
        return rpc.toValue(a, try store.updateHead(a, in.pr_id, in.head_sha));
    }
    if (std.mem.eql(u8, method, "pr.mark_outdated")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, current_head: []const u8 }, p);
        try store.markOutdated(in.pr_id, in.current_head);
        return rpc.toValue(a, .{});
    }
    if (std.mem.eql(u8, method, "pr.add_review")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, reviewer_id: []const u8, state: prc.ReviewState, body: []const u8, head_sha: []const u8 }, p);
        return rpc.toValue(a, try store.addReview(a, in.pr_id, in.reviewer_id, in.state, in.body, in.head_sha));
    }
    if (std.mem.eql(u8, method, "pr.list_reviews")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8 }, p);
        return rpc.toValue(a, try store.listReviews(a, in.pr_id));
    }
    if (std.mem.eql(u8, method, "pr.add_review_comment")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, author_id: []const u8, path: []const u8, line: i64, side: []const u8, body: []const u8, head_sha: []const u8 }, p);
        return rpc.toValue(a, try store.addReviewComment(a, in.pr_id, in.author_id, in.path, in.line, in.side, in.body, in.head_sha));
    }
    if (std.mem.eql(u8, method, "pr.list_review_comments")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8 }, p);
        return rpc.toValue(a, try store.listReviewComments(a, in.pr_id));
    }
    if (std.mem.eql(u8, method, "pr.mark_merged")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, merge_sha: []const u8 }, p);
        return rpc.toValue(a, try store.markMerged(a, in.pr_id, in.merge_sha));
    }
    if (std.mem.eql(u8, method, "pr.close")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8 }, p);
        return rpc.toValue(a, try store.close(a, in.pr_id));
    }
    if (std.mem.eql(u8, method, "pr.link_issue")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8, issue_id: []const u8, issue_number: i64 }, p);
        try store.linkIssue(in.pr_id, in.issue_id, in.issue_number);
        return rpc.toValue(a, .{});
    }
    if (std.mem.eql(u8, method, "pr.linked_issues")) {
        const in = try rpc.fromValue(a, struct { pr_id: []const u8 }, p);
        return rpc.toValue(a, try store.linkedIssues(a, in.pr_id));
    }
    return error.Unsupported;
}
