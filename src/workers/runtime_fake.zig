//! Deterministic fake agent runtime for offline tests and the first demo.
//!
//! It is deliberately not an LLM: it applies scripted edits derived from the
//! task text so the whole assignment → branch → PR → review → merge pipeline
//! can be exercised reproducibly.

const std = @import("std");
const rt = @import("runtime.zig");
pub const Outcome = rt.Outcome;
pub const Result = rt.Result;

pub const Task = struct {
    assignment_id: []const u8,
    issue_number: i64,
    title: []const u8,
    body: []const u8,
    review_round: i64,
    feedback: []const u8 = "",
    clarified: bool = false,
};

fn findLine(body: []const u8, prefix: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, prefix)) {
            return std.mem.trim(u8, trimmed[prefix.len..], " \t\r");
        }
    }
    return null;
}

pub fn run(io: std.Io, a: std.mem.Allocator, workspace: []const u8, task: Task) !Result {
    var changed = std.ArrayList([]const u8).empty;

    if (task.review_round > 0) {
        const rel = try std.fmt.allocPrint(a, "worker-notes/issue-{d}.md", .{task.issue_number});
        const abs = try std.fmt.allocPrint(a, "{s}/{s}", .{ workspace, rel });
        if (std.mem.lastIndexOfScalar(u8, abs, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, abs[0..i]);
        const existing = std.Io.Dir.cwd().readFileAlloc(io, abs, a, .limited(1024 * 1024)) catch try a.dupe(u8, "");
        const addition = try std.fmt.allocPrint(a, "\nReview round {d} addressed: {s}\n", .{ task.review_round, if (task.feedback.len > 0) task.feedback else "requested changes" });
        const merged = try std.mem.concat(a, u8, &.{ existing, addition });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs, .data = merged });
        try changed.append(a, rel);
        return .{
            .outcome = .ready_for_review,
            .summary = try std.fmt.allocPrint(a, "Addressed review round {d} for issue #{d}", .{ task.review_round, task.issue_number }),
            .changed_paths = try changed.toOwnedSlice(a),
            .session_ref = try std.fmt.allocPrint(a, "fake-session-{s}", .{task.assignment_id}),
        };
    }

    if (!task.clarified and std.mem.indexOf(u8, task.body, "FAKE_CLARIFY") != null) {
        return .{
            .outcome = .clarification_required,
            .summary = "Need clarification before implementing",
            .question = "Which target should the change use: the fixture file or the worker notes file?",
        };
    }

    if (findLine(task.body, "FAKE_FILE:")) |path| {
        const content = findLine(task.body, "FAKE_CONTENT:") orelse "created by deterministic fake runtime\n";
        const abs = try std.fmt.allocPrint(a, "{s}/{s}", .{ workspace, path });
        if (std.mem.lastIndexOfScalar(u8, abs, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, abs[0..i]);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs, .data = content });
        try changed.append(a, try a.dupe(u8, path));
    } else {
        const rel = try std.fmt.allocPrint(a, "worker-notes/issue-{d}.md", .{task.issue_number});
        const abs = try std.fmt.allocPrint(a, "{s}/{s}", .{ workspace, rel });
        if (std.mem.lastIndexOfScalar(u8, abs, '/')) |i| try std.Io.Dir.cwd().createDirPath(io, abs[0..i]);
        const content = try std.fmt.allocPrint(a, "# Worker notes for issue #{d}\n\nTask: {s}\n\n{s}\n", .{ task.issue_number, task.title, task.body });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs, .data = content });
        try changed.append(a, rel);
    }

    return .{
        .outcome = .ready_for_review,
        .summary = try std.fmt.allocPrint(a, "Implemented deterministic change for issue #{d}", .{task.issue_number}),
        .changed_paths = try changed.toOwnedSlice(a),
        .session_ref = try std.fmt.allocPrint(a, "fake-session-{s}", .{task.assignment_id}),
    };
}
