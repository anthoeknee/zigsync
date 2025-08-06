const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "zigsync",
        .root_source_file = .{ .cwd_relative = "src/main.zig" },
        .target = target,
        .optimize = optimize,
    });

    // Add crypto library for secure hashing
    exe.linkSystemLibrary("crypto");

    // Add zlib for compression support
    exe.linkSystemLibrary("z");

    // Add network libraries
    exe.linkSystemLibrary("c");
    exe.linkSystemLibrary("m");

    b.installArtifact(exe);

    // Create library for embedding in other applications
    const lib = b.addStaticLibrary(.{
        .name = "zigsync",
        .root_source_file = .{ .cwd_relative = "src/lib.zig" },
        .target = target,
        .optimize = optimize,
    });

    lib.linkSystemLibrary("crypto");
    lib.linkSystemLibrary("z");
    lib.linkSystemLibrary("c");
    lib.linkSystemLibrary("m");

    b.installArtifact(lib);

    // Tests
    const unit_tests = b.addTest(.{
        .root_source_file = .{ .cwd_relative = "src/lib.zig" },
        .target = target,
        .optimize = optimize,
    });

    unit_tests.linkSystemLibrary("crypto");
    unit_tests.linkSystemLibrary("z");
    unit_tests.linkSystemLibrary("c");
    unit_tests.linkSystemLibrary("m");

    const run_unit_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);

    // Documentation
    const docs = b.addInstallDirectory(.{
        .source_dir = exe.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });

    const docs_step = b.step("docs", "Build documentation");
    docs_step.dependOn(&docs.step);
}
