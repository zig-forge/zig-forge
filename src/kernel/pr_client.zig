//! Kernel-side client for the PullRequests v1 / Reviews v1 provider.
//!
//! Preserves the previous in-process store API so callers did not have to
//! learn a second abstraction; every method is one authorized RPC.

const std = @import("std");
const rpc = @import("../infra/rpc.zig");
const prc = @import("../contracts/pullrequests.zig");

pub const PullRequest = prc.PullRequest;
pub const Review = prc.Review;
pub const ReviewComment = prc.ReviewComment;
pub const IssueLink = prc.IssueLink;
pub const PrState = prc.PrState;
pub const ReviewState = prc.ReviewState;

const ProviderManager = @import("providers.zig").ProviderManager;

pub const Client = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    socket: []const u8,
    /// When set, calls go through the supervised registry so a dead provider
    /// is restarted. Set by the application after the registry exists.
    manager: ?*ProviderManager = null,

    pub fn init(io: std.Io, allocator: std.mem.Allocator, socket: []const u8) Client {
        return .{ .io = io, .allocator = allocator, .socket = socket };
    }

    /// No-op: the provider process owns the database lifetime.
    pub fn closeDb(self: *Client) void {
        _ = self;
    }

    fn call(self: *Client, method: []const u8, params: anytype) !std.json.Value {
        if (self.manager) |manager| {
            return manager.callOn(self.allocator, "builtin.pullrequests", method, params);
        }
        var client = rpc.Client.init(self.io, self.allocator, self.socket);
        return client.call(method, params) catch |err| {
            if (client.last_error) |le| {
                if (le.code == rpc.code.not_found) return error.NotFound;
                if (le.code == rpc.code.conflict) return error.Conflict;
                if (le.code == rpc.code.unsupported) return error.Unsupported;
            }
            return err;
        };
    }

    fn decode(self: *Client, comptime T: type, method: []const u8, params: anytype) !T {
        const value = try self.call(method, params);
        return rpc.fromValue(self.allocator, T, value);
    }

    pub fn create(self: *Client, a: std.mem.Allocator, repo_id: []const u8, number: i64, author_id: []const u8, title: []const u8, body: []const u8, head_ref: []const u8, head_sha: []const u8, base_ref: []const u8, base_sha: []const u8) !PullRequest {
        return self.decode(PullRequest, "pr.create", .{
            .repo_id = repo_id, .number = number, .author_id = author_id, .title = title,
            .body = body, .head_ref = head_ref, .head_sha = head_sha,
            .base_ref = base_ref, .base_sha = base_sha,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                _ = a;
                return err;
            },
        };
    }

    pub fn getById(self: *Client, a: std.mem.Allocator, id: []const u8) !?PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.get_by_id", .{ .id = id }) catch |err| switch (err) {
            error.NotFound => null,
            else => err,
        };
    }

    pub fn getByNumber(self: *Client, a: std.mem.Allocator, repo_id: []const u8, number: i64) !?PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.get_by_number", .{ .repo_id = repo_id, .number = number }) catch |err| switch (err) {
            error.NotFound => null,
            else => err,
        };
    }

    pub fn findByBranch(self: *Client, a: std.mem.Allocator, repo_id: []const u8, head_ref: []const u8) !?PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.find_by_branch", .{ .repo_id = repo_id, .head_ref = head_ref }) catch |err| switch (err) {
            error.NotFound => null,
            else => err,
        };
    }

    pub fn list(self: *Client, a: std.mem.Allocator, repo_id: []const u8) ![]PullRequest {
        _ = a;
        return self.decode([]PullRequest, "pr.list", .{ .repo_id = repo_id });
    }

    pub fn updateHead(self: *Client, a: std.mem.Allocator, pr_id: []const u8, head_sha: []const u8) !PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.update_head", .{ .pr_id = pr_id, .head_sha = head_sha });
    }

    pub fn markOutdated(self: *Client, pr_id: []const u8, current_head: []const u8) !void {
        _ = try self.call("pr.mark_outdated", .{ .pr_id = pr_id, .current_head = current_head });
    }

    pub fn addReview(self: *Client, a: std.mem.Allocator, pr_id: []const u8, reviewer_id: []const u8, state: ReviewState, body: []const u8, head_sha: []const u8) !Review {
        _ = a;
        return self.decode(Review, "pr.add_review", .{ .pr_id = pr_id, .reviewer_id = reviewer_id, .state = state, .body = body, .head_sha = head_sha });
    }

    pub fn listReviews(self: *Client, a: std.mem.Allocator, pr_id: []const u8) ![]Review {
        _ = a;
        return self.decode([]Review, "pr.list_reviews", .{ .pr_id = pr_id });
    }

    pub fn addReviewComment(self: *Client, a: std.mem.Allocator, pr_id: []const u8, author_id: []const u8, path: []const u8, line: i64, side: []const u8, body: []const u8, head_sha: []const u8) !ReviewComment {
        _ = a;
        return self.decode(ReviewComment, "pr.add_review_comment", .{ .pr_id = pr_id, .author_id = author_id, .path = path, .line = line, .side = side, .body = body, .head_sha = head_sha });
    }

    pub fn listReviewComments(self: *Client, a: std.mem.Allocator, pr_id: []const u8) ![]ReviewComment {
        _ = a;
        return self.decode([]ReviewComment, "pr.list_review_comments", .{ .pr_id = pr_id });
    }

    pub fn markMerged(self: *Client, a: std.mem.Allocator, pr_id: []const u8, merge_sha: []const u8) !PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.mark_merged", .{ .pr_id = pr_id, .merge_sha = merge_sha });
    }

    pub fn close(self: *Client, a: std.mem.Allocator, pr_id: []const u8) !PullRequest {
        _ = a;
        return self.decode(PullRequest, "pr.close", .{ .pr_id = pr_id });
    }

    pub fn linkIssue(self: *Client, pr_id: []const u8, issue_id: []const u8, issue_number: i64) !void {
        _ = try self.call("pr.link_issue", .{ .pr_id = pr_id, .issue_id = issue_id, .issue_number = issue_number });
    }

    pub fn linkedIssues(self: *Client, a: std.mem.Allocator, pr_id: []const u8) ![]IssueLink {
        _ = a;
        return self.decode([]IssueLink, "pr.linked_issues", .{ .pr_id = pr_id });
    }
};
