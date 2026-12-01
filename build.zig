const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const options = .{ .target = target, .optimize = optimize };
    const core = b.dependency("chasen_core", options);
    const anim = b.dependency("chasen_anim", options);
    const ui = b.dependency("chasen_ui", options);
    const graphics = b.dependency("chasen_graphics", options);

    const chasen = b.addModule("chasen", .{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/root.zig"),
        .imports = &.{
            .{ .name = "chasen_core", .module = core.module("chasen_core") },
            .{ .name = "chasen_ui", .module = ui.module("chasen_ui") },
            .{ .name = "chasen_anim", .module = anim.module("chasen_anim") },
            .{ .name = "chasen_graphics", .module = graphics.module("chasen_graphics") },
            .{ .name = "chasen_ui_graphics", .module = @import("chasen_ui").graphicsAdapter(ui) },
            .{ .name = "chasen_graphics_chasen", .module = @import("chasen_graphics").chasenAdapter(graphics) },
        },
    });
    // Keep the runtime-only module available to existing build.zig consumers.
    b.modules.put(b.allocator, "chasen_runtime", core.module("chasen_runtime")) catch @panic("OOM");

    const example = b.addExecutable(.{
        .name = "hello-chasen",
        .use_llvm = true,
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/hello.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "chasen", .module = chasen }},
        }),
    });
    b.step("run-example", "Run the quickstart TUI").dependOn(&b.addRunArtifact(example).step);

    const tests = b.addTest(.{ .root_module = chasen, .use_llvm = true });
    const facade_step = b.step("test-facade", "Test the public chasen module and build the quickstart");
    facade_step.dependOn(&b.addRunArtifact(tests).step);
    facade_step.dependOn(&example.step);

    const test_step = b.step("test", "Run the Chasen package suites");
    test_step.dependOn(facade_step);
    for ([_]*std.Build.Dependency{ core, ui, anim, graphics }) |dep| {
        test_step.dependOn(&dep.builder.top_level_steps.get("test").?.step);
    }
}
