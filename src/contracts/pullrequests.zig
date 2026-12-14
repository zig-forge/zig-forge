//! PullRequests v1 / Reviews v1 contract DTOs. Serialized across the
//! provider boundary; never Zig memory layouts.

const std = @import("std");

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


pub const IssueLink = struct { issue_id: []const u8, issue_number: i64 };

pub const contract_name = "pullrequests@1";
pub const reviews_contract_name = "reviews@1";
