const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast });

    const libcsv = b.dependency("libcsv", .{});

    const translate = b.addTranslateC(.{
        .root_source_file = libcsv.path("csv.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.addIncludePath(libcsv.path(""));
    const csv_mod = translate.createModule();

    const httpz = b.dependency("httpz", .{ .target = target, .optimize = optimize });
    const zts = b.dependency("zts", .{ .target = target, .optimize = optimize });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = optimize != .Debug,
        .imports = &.{
            .{ .name = "csv", .module = csv_mod },
            .{ .name = "httpz", .module = httpz.module("httpz") },
            .{ .name = "zts", .module = zts.module("zts") },
        },
    });

    exe_mod.addCSourceFile(.{ .file = libcsv.path("libcsv.c"), .flags = &.{} });
    exe_mod.addIncludePath(libcsv.path(""));

    const exe = b.addExecutable(.{
        .name = "wsb-plan",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    if (b.args) |args| run.addArgs(args);
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run.step);
}
