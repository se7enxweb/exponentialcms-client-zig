//! A project that takes the client the way its users do (CI: zig fetch --save, then zig build).
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const client = b.dependency("exponentialcms_client", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "exponentialcms", .module = client.module("exponentialcms") }},
        }),
    });
    b.installArtifact(exe);
}
