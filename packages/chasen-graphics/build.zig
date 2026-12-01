const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("chasen_graphics", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });

    const run_mod_tests = b.addRunArtifact(mod_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);

    const braille_mask_example = b.addExecutable(.{
        .name = "braille-mask",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/braille_mask.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "chasen_graphics", .module = mod },
            },
        }),
    });

    const run_braille_mask_example = b.addRunArtifact(braille_mask_example);
    const run_braille_mask_step = b.step("run-braille-mask", "Run the Braille dot mask example");
    run_braille_mask_step.dependOn(&run_braille_mask_example.step);

    const enable_adapter = b.option(bool, "chasen-adapter", "Enable the Chasen image adapter and its checks") orelse false;
    if (!enable_adapter) return;
    const dep = b.lazyDependency("chasen_core", .{
        .target = target,
        .optimize = optimize,
    }) orelse return;

    const check_chasen_adapter_step = b.step("check-chasen-adapter", "Build the optional Chasen terminal image adapter");
    const chasen_adapter_mod = addChasenAdapter(b, mod, dep.module("chasen_core"));

    const chasen_adapter_tests = b.addTest(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = chasen_adapter_mod,
    });
    const run_chasen_adapter_tests = b.addRunArtifact(chasen_adapter_tests);
    check_chasen_adapter_step.dependOn(&run_chasen_adapter_tests.step);

    const terminal_image_example = b.addExecutable(.{
        .name = "terminal-image",
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/terminal_image/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "chasen", .module = dep.module("chasen_core") },
                .{ .name = "chasen_graphics_chasen", .module = chasen_adapter_mod },
            },
        }),
    });

    const check_terminal_image_step = b.step("check-terminal-image", "Build the terminal image example");
    check_terminal_image_step.dependOn(&terminal_image_example.step);

    const run_terminal_image = b.addRunArtifact(terminal_image_example);
    const run_terminal_image_step = b.step("run-terminal-image", "Run the terminal image example");
    run_terminal_image_step.dependOn(&run_terminal_image.step);
}

/// Use the adapter alongside a normally configured graphics dependency without
/// creating a second instance of the graphics module.
pub fn chasenAdapter(graphics: *std.Build.Dependency) *std.Build.Module {
    const b = graphics.builder;
    if (b.modules.get("chasen_graphics_chasen")) |adapter| return adapter;
    const mod = graphics.module("chasen_graphics");
    const core = b.dependency("chasen_core", .{
        .target = mod.resolved_target.?,
        .optimize = mod.optimize.?,
    }).module("chasen_core");
    return addChasenAdapter(b, mod, core);
}

fn addChasenAdapter(b: *std.Build, graphics: *std.Build.Module, core: *std.Build.Module) *std.Build.Module {
    return b.addModule("chasen_graphics_chasen", .{
        .root_source_file = b.path("src/chasen_adapter.zig"),
        .target = graphics.resolved_target,
        .optimize = graphics.optimize,
        .imports = &.{
            .{ .name = "chasen", .module = core },
            .{ .name = "chasen_graphics", .module = graphics },
        },
    });
}
