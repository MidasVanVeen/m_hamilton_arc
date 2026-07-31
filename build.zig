const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = standard_target(b);
    const optimize = standard_optimize(b);

    const arc_module = add_arc_module(b, target, optimize);
    add_test_steps(b, arc_module);
}

fn standard_target(b: *std.Build) std.Build.ResolvedTarget {
    const target_options: std.Build.StandardTargetOptionsArgs = .{
        .whitelist = null,
        .default_target = .{
            .cpu_arch = null,
            .cpu_model = .determined_by_arch_os,
            .cpu_features_add = .empty,
            .cpu_features_sub = .empty,
            .os_tag = null,
            .os_version_min = null,
            .os_version_max = null,
            .glibc_version = null,
            .android_api_level = null,
            .abi = null,
            .dynamic_linker = null,
            .ofmt = null,
        },
    };

    return b.standardTargetOptions(target_options);
}

fn standard_optimize(b: *std.Build) std.builtin.OptimizeMode {
    const optimize_options: std.Build.StandardOptimizeOptionOptions = .{
        .preferred_optimize_mode = null,
    };

    return b.standardOptimizeOption(optimize_options);
}

fn add_arc_module(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const m_modbus_dependency = b.dependency("m_modbus", .{
        .target = target,
        .optimize = optimize,
    });

    return b.addModule("m_hamilton_arc", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "m_modbus", .module = m_modbus_dependency.module("m_modbus") },
        },
    });
}

fn add_test_steps(
    b: *std.Build,
    arc_module: *std.Build.Module,
) void {
    const library_tests = b.addTest(.{
        .root_module = arc_module,
    });
    const run_library_tests = b.addRunArtifact(library_tests);

    const test_step = b.step("test", "Run library tests");
    test_step.dependOn(&run_library_tests.step);

    const coverage_command = b.addSystemCommand(&.{
        "kcov",
        "--clean",
        "--include-path",
        b.pathFromRoot("src"),
        "--exclude-path",
        b.pathFromRoot("src/testing"),
        b.pathFromRoot("zig-out/coverage"),
    });
    coverage_command.addArtifactArg(library_tests);

    const coverage_step = b.step("coverage", "Run library tests with kcov coverage");
    coverage_step.dependOn(&coverage_command.step);
}
