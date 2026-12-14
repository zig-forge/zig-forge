const std = @import("std");

test {
    _ = @import("infra/sqlite.zig");
    _ = @import("infra/rpc.zig");
    _ = @import("infra/http_util.zig");
    _ = @import("infra/uuid.zig");
    _ = @import("infra/time.zig");
    _ = @import("kernel/passwords.zig");
    _ = @import("kernel/store.zig");
    _ = @import("kernel/pullrequests.zig");
    _ = @import("workers/store.zig");
    _ = @import("workers/runtime_fake.zig");
    _ = @import("workers/runtime_codex.zig");
    _ = @import("workers/runtime_opencode.zig");
}
