//! WorkItems v1 contract DTOs (SPEC §7.1).
//!
//! These are the only types exchanged across the provider boundary. Providers
//! own their storage; the kernel owns numbering and the locator.

const std = @import("std");

pub const contract_name = "workitems@1";

pub const Context = struct {
    contract: []const u8 = contract_name,
    actor_id: []const u8,
    repository_id: []const u8,
    correlation_id: []const u8,
    idempotency_key: []const u8,
};

pub const IssueState = enum { open, closed };

pub const Issue = struct {
    id: []const u8,
    repository_id: []const u8,
    number: i64,
    author_id: []const u8,
    title: []const u8,
    body: []const u8,
    state: IssueState = .open,
    assignee_ids: []const []const u8 = &.{},
    labels: []const []const u8 = &.{},
    milestone: ?[]const u8 = null,
    revision: i64 = 1,
    created_at: []const u8,
    updated_at: []const u8,
    closed_at: ?[]const u8 = null,
    comment_count: i64 = 0,
    /// Optional provider-namespaced extension data. Core fields must not be
    /// duplicated here; consumers ignore unknown namespaces.
    extensions: ?std.json.Value = null,
};

pub const Comment = struct {
    id: []const u8,
    issue_id: []const u8,
    author_id: []const u8,
    body: []const u8,
    created_at: []const u8,
    updated_at: []const u8,
    revision: i64 = 1,
};

pub const CreateInput = struct {
    context: Context,
    number: i64,
    title: []const u8,
    body: []const u8,
    author_id: []const u8,
};

pub const GetInput = struct {
    context: Context,
    issue_id: []const u8,
};

pub const ListInput = struct {
    context: Context,
    state: ?IssueState = null,
    assignee_id: ?[]const u8 = null,
    cursor: ?[]const u8 = null,
    limit: u32 = 50,
};

pub const ListResult = struct {
    items: []Issue,
    next_cursor: ?[]const u8 = null,
};

pub const UpdateInput = struct {
    context: Context,
    issue_id: []const u8,
    expected_revision: i64,
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,
};

pub const AssignInput = struct {
    context: Context,
    issue_id: []const u8,
    expected_revision: i64,
    assignee_ids: []const []const u8,
};

pub const CommentCreateInput = struct {
    context: Context,
    issue_id: []const u8,
    author_id: []const u8,
    body: []const u8,
};

pub const CommentListInput = struct {
    context: Context,
    issue_id: []const u8,
};

pub const CommentListResult = struct {
    items: []Comment,
};

pub const StateInput = struct {
    context: Context,
    issue_id: []const u8,
    expected_revision: i64,
};

/// Canonical export/import document. A replacement provider may use a wholly
/// different internal schema as long as it round-trips this document.
pub const ExportDocument = struct {
    schema_version: u32 = 1,
    provider: []const u8,
    repository_id: []const u8,
    exported_at: []const u8,
    issues: []Issue,
    comments: []Comment,
};

pub const ImportResult = struct {
    imported_issues: i64,
    imported_comments: i64,
};

pub const HelloResult = struct {
    name: []const u8,
    version: []const u8,
    protocol: Protocol = .{},
    capabilities: []const []const u8 = &.{},
};

pub const Protocol = struct {
    major: u32 = 1,
    minor: u32 = 0,
};

pub const DescribeResult = struct {
    provider_id: []const u8,
    contract: []const u8 = contract_name,
    operations: []const []const u8,
    features: []const []const u8 = &.{},
};
