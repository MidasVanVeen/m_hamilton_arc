const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const arc_dependency = b.dependency("m_hamilton_arc", .{
        .target = target,
        .optimize = optimize,
    });

    const common_module = b.addModule("examples_common", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .imports = &.{
            .{
                .name = "m_hamilton_arc",
                .module = arc_dependency.module("m_hamilton_arc"),
            },
        },
    });

    const common_tests = b.addTest(.{
        .root_module = common_module,
    });
    const run_common_tests = b.addRunArtifact(common_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_common_tests.step);
}
