const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // Dynamic linking matters for musl container builds: the forge loads
    // SQLite at runtime with dlopen, which a static musl binary cannot do.
    const dynamic = b.option(bool, "dynamic", "Link executables dynamically") orelse false;
    const linkage: ?std.builtin.LinkMode = if (dynamic) .dynamic else null;

    // Shared forge module: contracts + infrastructure + kernel + providers.
    const forge = b.addModule("forge", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const exe = b.addExecutable(.{
        .linkage = linkage,
        .name = "zigforge",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "forge", .module = forge }},
            .link_libc = true,
        }),
    });
    b.installArtifact(exe);

    const issues = b.addExecutable(.{
        .linkage = linkage,
        .name = "zigforge-issues",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/providers/issues/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "forge", .module = forge }},
            .link_libc = true,
        }),
    });
    b.installArtifact(issues);

    const issues_alt = b.addExecutable(.{
        .linkage = linkage,
        .name = "zigforge-issues-alt",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/providers/issues_alt/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "forge", .module = forge }},
            .link_libc = true,
        }),
    });
    b.installArtifact(issues_alt);

    const pulls = b.addExecutable(.{
        .linkage = linkage,
        .name = "zigforge-pullrequests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/providers/pullrequests/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "forge", .module = forge }},
            .link_libc = true,
        }),
    });
    b.installArtifact(pulls);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "forge", .module = forge }},
            .link_libc = true,
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the forge");
    run_step.dependOn(&run_cmd.step);
}
