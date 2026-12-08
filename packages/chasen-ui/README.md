# chasen-ui

chasen-ui is a small UI primitives package for
[Chasen](https://github.com/hiroaqii/chasen) terminal applications.

The Zig module name is `chasen_ui`.

## What chasen-ui Is

Chasen core provides the runtime: terminal setup, event loop, typed messages,
runtime effects, and immediate cell drawing through `Surface`.

chasen-ui builds on that core with reusable input behavior, drawing components,
and layout and text helpers. Applications compose these pieces by passing
app-positioned child surfaces to components.

The package is intentionally small. Applications own their semantic state,
screen structure, layout policy, event routing, and visual design. Components
may retain local interaction state, but do not take over those responsibilities.

See [Components and Guides](#components-and-guides) for the available APIs and
their usage guides.

## What chasen-ui Is Not

chasen-ui is not a retained widget framework.

It intentionally does not provide:

- an automatic layout engine
- a retained component tree
- a global theme system
- a router or screen manager
- implicit focus ownership for the whole app
- a full desktop-style widget toolkit

The usual pattern is: the app decides where something belongs, creates a child
`Surface`, and asks a chasen-ui component or helper to draw inside that clipped
region.

## Requirements

- Zig **0.17.1**, as declared by `minimum_zig_version`.

## Installation

From your application's Zig project:

```sh
zig fetch --save https://github.com/hiroaqii/chasen/releases/download/chasen-ui-v0.2.1/chasen-ui-0.2.1.tar.gz
```

Add the dependency to `build.zig`. This complete example builds `src/main.zig`.
Obtain Chasen from the UI dependency so the application and components use the
same Chasen module:

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ui_dep = b.dependency("chasen_ui", .{
        .target = target,
        .optimize = optimize,
    });
    const chasen_dep = ui_dep.builder.dependency("chasen_core", .{
        .target = target,
        .optimize = optimize,
    });
    const exe = b.addExecutable(.{
        .name = "ui-demo",
        .use_llvm = true,
        .use_lld = if (target.result.os.tag == .linux) true else null,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "chasen", .module = chasen_dep.module("chasen_core") },
                .{ .name = "chasen_ui", .module = ui_dep.module("chasen_ui") },
            },
        }),
    });
    b.installArtifact(exe);
}
```

The default build uses `chasen-core`. To add graphics-backed components, pass your UI dependency to
`@import("chasen_ui").graphicsAdapter(ui_dep)` in `build.zig`. See the
[loading indicator guide](docs/LOADING_INDICATORS.md) for a complete example.

## How It Fits With Chasen

Chasen delivers a terminal event to `app.handleEvent` and immediately calls
`app.update` with the returned message. For a focused text field, the app
forwards the key or paste event in that message and calls
`try field.applyEvent(event)` during the update. The field copies the accepted
text and reports `.ignored`, `.handled`, or `.submit`.

```mermaid
flowchart TD
    Runtime["Chasen runtime"]

    subgraph Input["Input and updates"]
        AppInput["app.handleEvent"]
        AppUpdate["app.update"]
        Field["Focused field.applyEvent"]
        ComponentInput["Other controls' handleEvent / update"]
        AppInput -->|"Return an App.Msg for immediate update"| AppUpdate
        AppUpdate -->|"Key or paste event"| Field
        AppInput -->|"Map other controls' actions"| ComponentInput
        AppUpdate -->|"Apply other controls' actions"| ComponentInput
    end

    subgraph Drawing["Drawing"]
        AppView["app.view"]
        Layout["App calculates Rect regions"]
        ChildSurface["Surface.child(Rect)"]
        ComponentView["component.view / draw"]
        Draw["Draw cells inside provided Surface"]
        AppView --> Layout
        Layout --> ChildSurface
        ChildSurface --> ComponentView
        ComponentView --> Draw
    end

    Runtime -->|"Terminal event"| AppInput
    Runtime -->|"Timer or task message"| AppUpdate
    Runtime -->|"When rendering"| AppView

    classDef runtime fill:#f4f4f5,stroke:#71717a,color:#18181b;
    classDef app fill:#e8f5ff,stroke:#2f80ed,color:#0b2a42;
    classDef core fill:#fff7ed,stroke:#f97316,color:#431407;
    classDef ui fill:#f0fdf4,stroke:#22c55e,color:#052e16;

    class Runtime runtime;
    class AppInput,AppUpdate,AppView,Layout app;
    class ChildSurface,Draw core;
    class Field,ComponentInput,ComponentView ui;
```

- Chasen owns terminal setup, event delivery, redraw decisions, and rendering.
- The app owns component instances, event routing, and screen policy.
- The key text and paste bytes are borrowed for this dispatch. Consume the
  event in the immediate update. For deferred work, store an owned copy of
  the needed data.

See [Component Model](docs/COMPONENTS.md#component-model) for message mapping,
redraw behavior, and state and text lifetimes.

## Basic Usage

The app creates a region and passes that region to a component. Components draw
inside the surface they receive; they do not decide their own screen position.

Save this as `src/main.zig`, then run `zig build` and
`./zig-out/bin/ui-demo` in an interactive terminal. Press Esc to quit.

```zig
const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");

const App = struct {
    pub const Msg = union(enum) {
        pub const undelivered_policy = .plain;

        quit,
    };

    pub fn handleEvent(self: *const App, event: chasen.Event) ?Msg {
        _ = self;
        return switch (event) {
            .key_press => |key| if (key.matches(chasen.Key.escape, .{})) .quit else null,
            else => null,
        };
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        _ = self;
        switch (msg) {
            .quit => ctx.quit(),
        }
    }

    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        _ = self;
        surface.clearAll();

        // The app decides placement. This Rect is relative to the root surface.
        var panel_area = surface.child(.{
            .col = 2,
            .row = 2,
            .width = 48,
            .height = 10,
        });

        // Panel draws only border chrome and exposes the inner content surface.
        const frame = ui.Panel.frame(&panel_area, .{
            .title = "chasen-ui",
            .padding = .{ .top = 1, .right = 2, .bottom = 1, .left = 2 },
            .border = .rounded,
        });
        frame.view();

        var content = frame.contentSurface();
        _ = content.borrowTextAt(
            .{ .col = 0, .row = 0 },
            "Components draw inside app-owned regions.",
            .{},
        );
        _ = content.borrowTextAt(.{ .col = 0, .row = 2 }, "Esc: quit", .{ .fg = .gray });
    }
};

pub fn main(init: std.process.Init) !void {
    try chasen.run(init, App{});
}
```

## Components and Guides

| Area | Examples | Guide |
| --- | --- | --- |
| Input | `TextInput`, `TextArea`, `PasswordInput`, `NumberInput`, `Select`, `Checkbox`, `Radio`, `Button` | [Components](docs/COMPONENTS.md#input) |
| Navigation | `ListViewport`, `ColumnList`, `BlockViewport`, `FocusList` | [Lists and navigation](docs/COMPONENTS.md#lists-and-navigation) |
| Structure | `Panel`, `Overlay`, `Modal`, `Box`, `Table`, `Tree` | [Structure](docs/COMPONENTS.md#structure) |
| Display | `Paragraph`, `StatusLine`, `Spinner`, `Badge`, `key_hint` | [Display](docs/COMPONENTS.md#display) |
| Layout | `Rect` splitting, padding, grids, and stacks | [Layout and child surfaces](docs/LAYOUT.md) |
| Text | `text_projection`, `text_presentation` | [Text geometry](docs/COMPONENTS.md#text-geometry-and-presentation) |
| Optional graphics | `chasen_ui_graphics.LoadingIndicator` | [Loading indicators](docs/LOADING_INDICATORS.md) |

Applications own semantic state and route events into component updates.
Components can retain local state, but do not own the runtime or the whole app's
focus. Borrowed text must remain valid while retained and through terminal
rendering; use frame-owned copies for text generated during `view`.

## Recommended Starting Examples

From `packages/chasen-ui`, run `zig build run-<name>` for the basic examples:

| Example | Demonstrates |
| --- | --- |
| `layout_helpers` | Calculate rectangles and create child surfaces |
| `panel` | Frame and app-owned content |
| `column_list` | Table-like list rows |
| `block_viewport` | Variable-height scrolling |
| `overlay` | Popup foreground UI |
| `text_input` | Editable input state |
| `settings` | Compose several primitives |
| `loading_indicators` | Spinner presets and optional multiline indicators |

```sh
zig build run-panel
zig build check-examples
zig build --help
```

Run the loading gallery with `zig build -Dintegrations=true run-loading_indicators`. Its controls,
sizes, and timing policy are in [Loading Indicators](docs/LOADING_INDICATORS.md).

## Development

```sh
zig build test
zig build check-panel
zig build check-examples
```

See [Development](docs/DEVELOPMENT.md) for focused test commands, optional
example dependencies, and the source map.

## License

See [LICENSE](LICENSE).
