# Chasen (茶筅)

Chasen is a terminal UI library for Zig. Its application package combines a typed
event loop, cell-based drawing, UI building blocks, animation and graphics.
Draw into a `chasen.Surface` yourself or pass a child surface to a UI component.

## Try the example

With Zig 0.17.1, run this from the repository root. Press Esc to quit.

```sh
zig build run-example
```

The [example](examples/hello.zig) draws a `chasen.ui.Label` and handles input with
`chasen.Event`. Both come from a single `@import("chasen")`.

## Use Chasen in an application

Install the application package from its versioned release archive.

```sh
zig fetch --save https://github.com/hiroaqii/chasen/releases/download/chasen-v0.2.1/chasen-0.2.1.tar.gz
```

To use a local checkout during development, put
`.chasen = .{ .path = "../chasen" }` in the dependencies of your
`build.zig.zon`, adjusting the path to your checkout. In either case,
add the application module to your executable in `build.zig`.

```zig
const chasen = b.dependency("chasen", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("chasen", chasen.module("chasen"));
```

Existing applications can continue using `chasen.run`, `chasen.Ctx`,
`chasen.Surface` and the other runtime declarations. Use `chasen.ui` for UI
components, `chasen.anim` for animation and `chasen.graphics` for graphics.
The integration modules are available as `chasen.ui_graphics` (graphics-backed
UI components) and `chasen.graphics_chasen` (terminal image loaders).

## Packages

| Package | Use it for | Basic dependencies |
| --- | --- | --- |
| [chasen-core](packages/chasen-core) | Build your own UI with events, effects and drawing surfaces | libvaxis |
| [chasen-ui](packages/chasen-ui) | Build components with input, selection, layout and text helpers | chasen-core |
| [chasen-anim](packages/chasen-anim) | Compute animation frames and transitions | Zig standard library |
| [chasen-graphics](packages/chasen-graphics) | Decode images and generate terminal graphics | Zig standard library |

Each package can also be installed from its own release archive. When moving
from 0.1.x, update any libraries that expose Chasen types to use the same core.
The [runtime guide](packages/chasen-core/docs/RUNTIME.md) describes the app
lifecycle. The [component guide](packages/chasen-ui/docs/COMPONENTS.md) covers
input, drawing and composing UI components.

## Write a widget for Chasen applications

A widget can depend on `chasen-ui` alone and return a `chasen_ui.Label` to an
application that imports `chasen`. In the widget's `build.zig.zon`, pin the UI
archive and hash used by the application's Chasen release. For local development,
point the widget's UI dependency at `packages/chasen-ui` in the same checkout
the application uses for `chasen`.

Zig gives dependencies with different build arguments distinct module identities.
Forward the same explicit target and optimization mode at each level, including
native Debug builds. For example, the widget can export a `status_widget` module.

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ui = b.dependency("chasen_ui", .{ .target = target, .optimize = optimize });
    const widget = b.addModule("status_widget", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    widget.addImport("chasen_ui", ui.module("chasen_ui"));
}
```

The widget's `src/root.zig` can then expose a label.

```zig
const ui = @import("chasen_ui");

pub fn statusLabel(text: []const u8) ui.Label {
    return ui.Label.init(.{ .text = text });
}
```

In the application's `build.zig`, import both modules into the executable.

```zig
const options = .{ .target = target, .optimize = optimize };
exe.root_module.addImport("chasen", b.dependency("chasen", options).module("chasen"));
const widget = b.dependency("status_widget", options);
exe.root_module.addImport("status_widget", widget.module("status_widget"));
```

The application's view can draw the returned value on its `*chasen.Surface`.

```zig
const label: chasen.ui.Label = @import("status_widget").statusLabel("Ready");
label.view(surface, .{});
```

For graphics-backed widgets, attach an adapter to the same dependency instance
in the widget's `build.zig`. Use `@import("chasen_ui").graphicsAdapter(ui)` for
`chasen_ui_graphics` or `@import("chasen_graphics").chasenAdapter(graphics)`
for `chasen_graphics_chasen`. Pass the resulting module to `widget.addImport`.
The umbrella already exposes both through `chasen.ui_graphics` and
`chasen.graphics_chasen`.

## Development and releases

`TMPDIR="${TMPDIR:-/tmp}" zig build test` runs the application and package tests.
The Linux foreground-command test creates an isolated PTY fixture in that directory.
Package-specific commands, including optional adapters and examples, are documented in each
package's README. The monorepo uses relative paths during development so a
change to the runtime can be tested against its consumers in the same checkout.

Each package has its own version in `build.zig.zon` and its own release tag,
such as `chasen-v0.2.0` or `chasen-ui-v0.2.0`. The checkout's
`release-pins.json` records which version of each dependency to put in a
package's archive, including dependencies used by adapters and examples.
Keep each published asset at its original URL with its original contents.

To release a UI fix, bump the UI manifest and commit the change. Build the
archive from that commit and attach it to the corresponding UI release tag:

```sh
python3 scripts/package-release.py --package chasen-ui --ref HEAD --output release
```

The existing `chasen` release keeps its original UI. To adopt the new UI later,
change the UI version under `"chasen"` in `release-pins.json`, bump the root
manifest, commit, then build and publish the umbrella:

```sh
python3 scripts/package-release.py --package chasen --ref HEAD --output release
```

The packager downloads pinned dependencies from their release URLs and records
their Zig hashes. It rejects changes to an already published package/version.
When adopting a new core in the umbrella, select UI and graphics releases
that use the same core, so shared types such as `Surface` remain compatible.
Pass `--package` more than once to prepare dependent releases together.
For the first 0.2.0 release, omit it to generate all five archives in one run.
Upload core and animation first, then graphics, UI and the umbrella. An
individual tag can also be passed to `--ref` to reproduce its archive.

Run the release checks with Zig 0.17.1 and Python 3.12:

```sh
python3 scripts/smoke-release.py
python3 scripts/check-release-upgrades.py
```
