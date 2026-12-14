//! Language-neutral runtime result types shared by adapters.

const std = @import("std");

pub const Outcome = enum { ready_for_review, clarification_required, blocked, no_change, failed };

pub const Result = struct {
    outcome: Outcome,
    summary: []const u8,
    question: ?[]const u8 = null,
    changed_paths: []const []const u8 = &.{},
    session_ref: ?[]const u8 = null,
    limitations: []const []const u8 = &.{},
};
