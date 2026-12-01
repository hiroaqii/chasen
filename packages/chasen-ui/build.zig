const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const chasen_dep = b.dependency("chasen_core", .{
        .target = target,
        .optimize = optimize,
    });
    const chasen_mod = chasen_dep.module("chasen_core");

    const mod = b.addModule("chasen_ui", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "chasen", .module = chasen_mod },
        },
    });

    const mod_tests = b.addTest(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = mod,
    });

    const run_mod_tests = b.addRunArtifact(mod_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);

    const vaxis_dep = chasen_dep.builder.dependency("vaxis", .{
        .target = target,
        .optimize = optimize,
    });
    const terminal_serialization_tests = b.addTest(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/terminal_serialization.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "chasen_ui", .module = mod },
                .{ .name = "chasen", .module = chasen_mod },
                .{ .name = "vaxis", .module = vaxis_dep.module("vaxis") },
            },
        }),
    });
    const run_terminal_serialization_tests = b.addRunArtifact(terminal_serialization_tests);
    test_step.dependOn(&run_terminal_serialization_tests.step);

    const terminal_serialization_step = b.step(
        "test-terminal-serialization",
        "Run terminal serialization tests against pinned Vaxis",
    );
    terminal_serialization_step.dependOn(&run_terminal_serialization_tests.step);

    const example_names = [_][]const u8{
        "text_input",
        "text_area",
        "form_field",
        "password_input",
        "number_input",
        "checkbox",
        "radio",
        "button",
        "list",
        "block_viewport",
        "column_list",
        "selectable_list",
        "multi_select_list",
        "menu",
        "tabs",
        "breadcrumbs",
        "box",
        "panel",
        "modal",
        "overlay",
        "table",
        "tree",
        "accordion",
        "layout_helpers",
        "spinner",
        "progress_bar",
        "gauge",
        "toast",
        "divider",
        "label",
        "paragraph",
        "status_line",
        "key_hint",
        "select",
        "settings",
    };
    const check_examples_step = b.step("check-examples", "Build all examples");

    for (example_names) |name| {
        const example_exe = b.addExecutable(.{
            .use_llvm = true,
            .use_lld = if (target.result.os.tag == .linux) true else null,
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}/main.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "chasen", .module = chasen_mod },
                    .{ .name = "chasen_ui", .module = mod },
                },
            }),
        });

        const check_example_step = b.step(
            b.fmt("check-{s}", .{name}),
            b.fmt("Build the {s} example", .{name}),
        );
        check_example_step.dependOn(&example_exe.step);
        check_examples_step.dependOn(&example_exe.step);

        const run_example = b.addRunArtifact(example_exe);
        const run_example_step = b.step(
            b.fmt("run-{s}", .{name}),
            b.fmt("Run the {s} example", .{name}),
        );
        run_example_step.dependOn(&run_example.step);
    }

    const graphics_adapter = b.option(bool, "graphics", "Expose chasen_ui_graphics and build the graphics examples") orelse false;
    const integrations = b.option(bool, "integrations", "Build all adapter and animation examples and tests") orelse false;
    if (!graphics_adapter and !integrations) return;

    const graphics = b.lazyDependency("chasen_graphics", .{
        .target = target,
        .optimize = optimize,
    }) orelse return;

    const loading_test_step = b.step("test-loading-indicator", "Test the optional loading display");
    const graphics_ui_mod = addGraphicsAdapter(b, chasen_mod, graphics.module("chasen_graphics"));
    const loading_tests = b.addRunArtifact(b.addTest(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = graphics_ui_mod,
    }));
    loading_test_step.dependOn(&loading_tests.step);
    test_step.dependOn(&loading_tests.step);

    for ([_][]const u8{ "rating", "badge", "alert" }) |name| {
        const check_example_step = b.step(
            b.fmt("check-{s}", .{name}),
            b.fmt("Build the {s} example", .{name}),
        );
        const run_example_step = b.step(
            b.fmt("run-{s}", .{name}),
            b.fmt("Run the {s} example", .{name}),
        );

        const example_exe = b.addExecutable(.{
            .use_llvm = true,
            .use_lld = if (target.result.os.tag == .linux) true else null,
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}/main.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "chasen", .module = chasen_mod },
                    .{ .name = "chasen_ui", .module = mod },
                    .{ .name = "chasen_graphics", .module = graphics.module("chasen_graphics") },
                },
            }),
        });
        check_example_step.dependOn(&example_exe.step);
        check_examples_step.dependOn(&example_exe.step);
        run_example_step.dependOn(&b.addRunArtifact(example_exe).step);
    }

    if (!integrations) return;
    const anim = b.lazyDependency("chasen_anim", .{
        .target = target,
        .optimize = optimize,
    }) orelse return;

    const gallery_test_step = b.step("test-loading_indicators", "Test gallery timing and controls");
    const gallery_check_step = b.step("check-loading_indicators", "Build the loading_indicators example");
    const gallery_run_step = b.step("run-loading_indicators", "Run the loading_indicators example");
    const gallery_mod = b.createModule(.{
        .root_source_file = b.path("examples/loading_indicators/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "chasen", .module = chasen_mod },
            .{ .name = "chasen_ui", .module = mod },
            .{ .name = "chasen_ui_graphics", .module = graphics_ui_mod },
            .{ .name = "chasen_anim", .module = anim.module("chasen_anim") },
            .{ .name = "chasen_graphics", .module = graphics.module("chasen_graphics") },
        },
    });
    const gallery_exe = b.addExecutable(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .name = "loading_indicators",
        .root_module = gallery_mod,
    });
    gallery_check_step.dependOn(&gallery_exe.step);
    check_examples_step.dependOn(&gallery_exe.step);
    gallery_run_step.dependOn(&b.addRunArtifact(gallery_exe).step);
    const gallery_tests = b.addRunArtifact(b.addTest(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = gallery_mod,
    }));
    gallery_test_step.dependOn(&gallery_tests.step);
    test_step.dependOn(&gallery_tests.step);

    const animated_feedback_check_step = b.step("check-animated_feedback", "Build the animated_feedback example");
    const animated_feedback_run_step = b.step("run-animated_feedback", "Run the animated_feedback example");
    const animated_feedback_exe = b.addExecutable(.{
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .name = "animated_feedback",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/animated_feedback/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "chasen", .module = chasen_mod },
                .{ .name = "chasen_ui", .module = mod },
                .{ .name = "chasen_anim", .module = anim.module("chasen_anim") },
                .{ .name = "chasen_graphics", .module = graphics.module("chasen_graphics") },
            },
        }),
    });

    animated_feedback_check_step.dependOn(&animated_feedback_exe.step);
    check_examples_step.dependOn(&animated_feedback_exe.step);

    const run_animated_feedback = b.addRunArtifact(animated_feedback_exe);
    animated_feedback_run_step.dependOn(&run_animated_feedback.step);
}

/// Attach the optional adapter to a normally configured UI dependency. Downstream
/// widget libraries can share that same dependency and its public types.
pub fn graphicsAdapter(ui: *std.Build.Dependency) *std.Build.Module {
    const b = ui.builder;
    if (b.modules.get("chasen_ui_graphics")) |adapter| return adapter;
    const mod = ui.module("chasen_ui");
    const options = .{ .target = mod.resolved_target.?, .optimize = mod.optimize.? };
    const core = b.dependency("chasen_core", options).module("chasen_core");
    const graphics = b.dependency("chasen_graphics", options).module("chasen_graphics");
    return addGraphicsAdapter(b, core, graphics);
}

fn addGraphicsAdapter(b: *std.Build, core: *std.Build.Module, graphics: *std.Build.Module) *std.Build.Module {
    return b.addModule("chasen_ui_graphics", .{
        .root_source_file = b.path("src/graphics.zig"),
        .target = core.resolved_target,
        .optimize = core.optimize,
        .imports = &.{
            .{ .name = "chasen", .module = core },
            .{ .name = "chasen_graphics", .module = graphics },
        },
    });
}
