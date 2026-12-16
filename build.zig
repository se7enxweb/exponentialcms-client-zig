const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The module a dependent project imports: b.dependency("exponentialcms_client", ...).module("exponentialcms")
    const module = b.addModule("exponentialcms", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const mock_url = b.option([]const u8, "mock-url", "The mock of the API the client tests run against (tests/mock_server.py)");
    const test_options = b.addOptions();
    test_options.addOption(?[]const u8, "mock_url", mock_url);

    const unit_tests = b.addTest(.{ .root_module = module });
    const client_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/client_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "exponentialcms", .module = module }},
        }),
    });
    client_tests.root_module.addOptions("test_options", test_options);

    const test_step = b.step("test", "Run the unit tests and the client tests (these against -Dmock-url)");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    test_step.dependOn(&b.addRunArtifact(client_tests).step);

    const children = b.addExecutable(.{
        .name = "children",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/children.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "exponentialcms", .module = module }},
        }),
    });
    b.installArtifact(children);
    const run_children = b.addRunArtifact(children);
    // Zig 0.17 passes the arguments after `--` with addPassthruArgs; Zig 0.16 gives them as b.args.
    if (comptime @hasDecl(std.Build.Step.Run, "addPassthruArgs")) {
        run_children.addPassthruArgs();
    } else if (b.args) |args| {
        run_children.addArgs(args);
    }
    b.step("children", "Run the example: zig build children -- <base url> [location id] [language]").dependOn(&run_children.step);
}
