const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const arc_dependency = b.dependency("m_hamilton_arc", .{
        .target = target,
        .optimize = optimize,
    });
    const common_dependency = b.dependency("examples_common", .{
        .target = target,
        .optimize = optimize,
    });

    const executable = b.addExecutable(.{
        .name = "subscribers",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{
                    .name = "m_hamilton_arc",
                    .module = arc_dependency.module("m_hamilton_arc"),
                },
                .{
                    .name = "examples_common",
                    .module = common_dependency.module("examples_common"),
                },
            },
        }),
    });

    b.installArtifact(executable);

    const run_command = b.addRunArtifact(executable);
    run_command.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_command.addArgs(args);

    const run_step = b.step("run", "Run the Hamilton ARC subscribers example");
    run_step.dependOn(&run_command.step);

    const executable_tests = b.addTest(.{
        .root_module = executable.root_module,
    });
    const run_executable_tests = b.addRunArtifact(executable_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_executable_tests.step);
}
