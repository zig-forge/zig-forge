//! Deterministic fault injection for resilience tests.
//!
//! Only active when ZIGFORGE_TEST_FAULTS=1; production paths never read it.
//! Each fault is a one-shot marker removed from the environment after use so
//! retries are not poisoned forever.

const std = @import("std");

pub const Fault = enum { after_pr_create, after_push, provider_crash };

pub fn enabled() bool {
    return std.c.getenv("ZIGFORGE_TEST_FAULTS") != null;
}

extern "c" fn unsetenv(name: [*:0]const u8) c_int;

pub fn hit(fault: Fault) bool {
    if (!enabled()) return false;
    const name: [:0]const u8 = switch (fault) {
        .after_pr_create => "ZIGFORGE_FAULT_AFTER_PR_CREATE",
        .after_push => "ZIGFORGE_FAULT_AFTER_PUSH",
        .provider_crash => "ZIGFORGE_FAULT_PROVIDER_CRASH",
    };
    const value = std.c.getenv(name) orelse return false;
    if (!std.mem.eql(u8, std.mem.span(value), "1")) return false;
    // One-shot: clear so a retry can succeed.
    _ = unsetenv(name.ptr);
    return true;
}
