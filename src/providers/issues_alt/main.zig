//! Alternate issues provider: same WorkItems v1 contract, different storage
//! model (JSON documents) and a provider-specific extension for structured
//! acceptance criteria.

const std = @import("std");
const forge = @import("forge");
const rpc = forge.rpc;
const wi = forge.workitems;
const common = forge.provider_common;
const Store = @import("store.zig").Store;

const provider_id = "example.issues-alt";
const version = "0.1.0";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = common.parseArgs(init, provider_id) catch {
        std.log.err("usage: zigforge-issues-alt --socket PATH --db PATH [--name ID]", .{});
        return error.InvalidArgument;
    };
    if (std.mem.lastIndexOfScalar(u8, args.db, '/')) |idx| {
        try std.Io.Dir.cwd().createDirPath(io, args.db[0..idx]);
    }
    var store = try Store.open(io, gpa, args.db, args.name);
    defer store.close();

    var server = try common.prepareSocket(io, args.socket);
    defer server.deinit(io);
    std.log.info("alternate issues provider {s} listening on {s}", .{ args.name, args.socket });

    while (true) {
        const stream = server.accept(io) catch continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var conn = rpc.ServerConnection{ .io = io, .stream = stream, .allocator = a };
        defer conn.close();

        const maybe_req = conn.readRequest() catch continue;
        const req = maybe_req orelse continue;
        const method = req.method orelse {
            try conn.respond(req.id, null, rpc.rpcErrorCode(rpc.code.invalid_request, "missing method"));
            continue;
        };
        const result = dispatch(&store, a, method, req.params) catch |err| {
            try conn.respond(req.id, null, common.errorObject(err));
            continue;
        };
        try conn.respond(req.id, result, null);
        if (std.mem.eql(u8, method, "provider.shutdown")) return;
    }
}

fn dispatch(store: *Store, a: std.mem.Allocator, method: []const u8, params: ?std.json.Value) !std.json.Value {
    if (std.mem.eql(u8, method, "provider.hello")) {
        return rpc.toValue(a, wi.HelloResult{
            .name = provider_id,
            .version = version,
            .capabilities = &.{ "workitems@1", "export", "import", "assignees", "comments", "extension.acceptance_criteria" },
        });
    }
    if (std.mem.eql(u8, method, "provider.describe")) {
        return rpc.toValue(a, wi.DescribeResult{
            .provider_id = provider_id,
            .operations = &.{
                "workitems.create",      "workitems.get",           "workitems.list",
                "workitems.update",      "workitems.assign",        "workitems.comment.create",
                "workitems.comment.list", "workitems.close",        "workitems.reopen",
                "workitems.export",      "workitems.import",
            },
            .features = &.{ "json-document-store", "extension.acceptance_criteria" },
        });
    }
    if (std.mem.eql(u8, method, "provider.health")) {
        return rpc.toValue(a, .{ .ready = true, .provider = provider_id });
    }
    if (std.mem.eql(u8, method, "provider.shutdown")) {
        return rpc.toValue(a, .{ .bye = true });
    }
    if (std.mem.eql(u8, method, "provider.operation_status")) return error.Unsupported;

    const p = try common.requireParams(params);

    if (std.mem.eql(u8, method, "workitems.create")) {
        return rpc.toValue(a, try store.createIssue(a, try rpc.fromValue(a, wi.CreateInput, p)));
    }
    if (std.mem.eql(u8, method, "workitems.get")) {
        const input = try rpc.fromValue(a, wi.GetInput, p);
        const issue = (try store.getIssue(a, input.issue_id)) orelse return error.NotFound;
        if (!std.mem.eql(u8, issue.repository_id, input.context.repository_id)) return error.NotFound;
        return rpc.toValue(a, issue);
    }
    if (std.mem.eql(u8, method, "workitems.list")) {
        return rpc.toValue(a, try store.listIssues(a, try rpc.fromValue(a, wi.ListInput, p)));
    }
    if (std.mem.eql(u8, method, "workitems.update")) {
        return rpc.toValue(a, try store.updateIssue(a, try rpc.fromValue(a, wi.UpdateInput, p)));
    }
    if (std.mem.eql(u8, method, "workitems.assign")) {
        return rpc.toValue(a, try store.assign(a, try rpc.fromValue(a, wi.AssignInput, p)));
    }
    if (std.mem.eql(u8, method, "workitems.comment.create")) {
        const input = try rpc.fromValue(a, wi.CommentCreateInput, p);
        _ = (try store.getIssue(a, input.issue_id)) orelse return error.NotFound;
        return rpc.toValue(a, try store.addComment(a, input));
    }
    if (std.mem.eql(u8, method, "workitems.comment.list")) {
        const input = try rpc.fromValue(a, wi.CommentListInput, p);
        return rpc.toValue(a, wi.CommentListResult{ .items = try store.listComments(a, input.issue_id) });
    }
    if (std.mem.eql(u8, method, "workitems.close")) {
        return rpc.toValue(a, try store.setState(a, try rpc.fromValue(a, wi.StateInput, p), .closed));
    }
    if (std.mem.eql(u8, method, "workitems.reopen")) {
        return rpc.toValue(a, try store.setState(a, try rpc.fromValue(a, wi.StateInput, p), .open));
    }
    if (std.mem.eql(u8, method, "workitems.export")) {
        const input = try rpc.fromValue(a, struct { context: wi.Context }, p);
        return rpc.toValue(a, try store.exportAll(a, input.context.repository_id));
    }
    if (std.mem.eql(u8, method, "workitems.import")) {
        const input = try rpc.fromValue(a, struct { context: wi.Context, document: wi.ExportDocument }, p);
        return rpc.toValue(a, try store.importDocument(a, input.document));
    }
    return error.Unsupported;
}
