//! Cross-thread mutex that does not depend on the Io implementation.
//!
//! Worker turns run on plain `std.Thread` threads while kernel HTTP requests
//! run on others. Zig 0.17's `Io.Mutex` performs futex waits through the
//! process Io instance, which is intended for threads managed by that Io
//! runtime. Domain stores therefore use libc's pthread mutex (the process
//! already links libc) for short, fully serialized critical sections.

const std = @import("std");

pub const Mutex = struct {
    inner: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,

    pub fn lock(self: *Mutex) void {
        _ = std.c.pthread_mutex_lock(&self.inner);
    }

    pub fn unlock(self: *Mutex) void {
        _ = std.c.pthread_mutex_unlock(&self.inner);
    }
};
