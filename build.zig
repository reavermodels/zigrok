const std = @import("std");

/// Build script of `zigrok`: the CLI executable plus smoke tests that run
/// the binary, mirroring the suite of the other zrok clients.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zrok_dep = b.dependency("zrok", .{
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "zigrok",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zrok", .module = zrok_dep.module("zrok") },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the CLI");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    // ------------------------------------------------------------------
    // smoke tests: run the binary like the other zrok clients do
    // ------------------------------------------------------------------
    const test_step = b.step("test", "Run smoke tests of the binary");

    const version_cmd = b.addRunArtifact(exe);
    version_cmd.addArg("--version");
    version_cmd.expectStdOutMatch("zigrok");
    test_step.dependOn(&version_cmd.step);

    const help_cmd = b.addRunArtifact(exe);
    help_cmd.addArg("--help");
    help_cmd.expectStdOutMatch("configuration");
    help_cmd.expectStdOutMatch("overview");
    help_cmd.expectStdOutMatch("env");
    help_cmd.expectStdOutMatch("share");
    help_cmd.expectStdOutMatch("access");
    help_cmd.expectStdOutMatch("agent");
    help_cmd.expectStdOutMatch("metrics");
    test_step.dependOn(&help_cmd.step);

    const unknown_cmd = b.addRunArtifact(exe);
    unknown_cmd.addArg("definitely-not-a-command");
    unknown_cmd.expectExitCode(1);
    test_step.dependOn(&unknown_cmd.step);
}
