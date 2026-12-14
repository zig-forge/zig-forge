//! UTC timestamp helpers.

const std = @import("std");

/// RFC 3339 / ISO 8601 UTC timestamp with second precision, e.g.
/// `2026-12-14T10:00:00Z`.
pub fn nowRfc3339(io: std.Io) [20]u8 {
    const ts = std.Io.Timestamp.now(io, .real);
    return epochSecondsToRfc3339(ts.toSeconds());
}

pub fn epochSecondsToRfc3339(secs: i64) [20]u8 {
    const epoch = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(secs, 0)) };
    const day = epoch.getEpochDay();
    const year_day = day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_secs = epoch.getDaySeconds();

    var out: [20]u8 = undefined;
    _ = std.fmt.bufPrint(&out, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
    }) catch unreachable;
    return out;
}

test "epoch formatting" {
    try std.testing.expectEqualStrings("1970-01-01T00:00:00Z", &epochSecondsToRfc3339(0));
    try std.testing.expectEqualStrings("2026-12-14T10:00:00Z", &epochSecondsToRfc3339(1797242400));
}
