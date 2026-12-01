# chasen-graphics

Small terminal graphics primitive package for [Chasen](https://github.com/hiroaqii/chasen)
terminal applications.

The Zig module name is `chasen_graphics`.

The `chasen_graphics` module uses only the Zig standard library. Its PNG/JPEG
decoders are implemented in this package. Chasen integration lives in a
separate module.

## Requirements

Zig 0.17.1.

## Current Status

Experimental; the API may change. Image format support is limited; see
[Image Processing](docs/GRAPHICS.md#image-processing) for supported formats.

## Scope

The package provides:

- glyph and symbol sets
- spinner and progress glyph data
- ASCII / glyph brightness ramps
- Braille dot helpers
- cell sampling for Blocks, Arc, and Ripple loading indicators
- pixel / image fallback helpers
- backend-neutral terminal image placement policy
- PNG/JPEG decoding, PNG encoding, resizing, and cropping
- optional Chasen terminal image loader adapter

Out of scope:

- animation timing
- UI component state
- app-specific image download or cache policy
- integration with external image decoder libraries

## Modules and Dependencies

| Zig module | Purpose | Dependencies |
| --- | --- | --- |
| `chasen_graphics` | Glyphs, loading indicators, pixel/image helpers, and terminal image policy | Zig standard library |
| `chasen_graphics_chasen` | Image loaders and placement conversion for Chasen | `chasen_graphics` and Chasen |

Default builds use the Zig standard library alone. Enabling the image adapter also
resolves `chasen-core`.

## Installation

From your application's Zig project:

```sh
zig fetch --save https://github.com/hiroaqii/chasen/releases/download/chasen-graphics-v0.2.0/chasen-graphics-0.2.0.tar.gz
```

Add the dependency to `build.zig`. This complete example builds `src/main.zig`
with the core module:

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const graphics = b.dependency("chasen_graphics", .{
        .target = target,
        .optimize = optimize,
    });
    const exe = b.addExecutable(.{
        .name = "graphics-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "chasen_graphics", .module = graphics.module("chasen_graphics") }},
        }),
    });
    b.installArtifact(exe);
}
```

### Optional Chasen adapter

Before `b.installArtifact(exe)`, use the graphics dependency to resolve the
optional adapter and its matching runtime module:

```zig
const chasen = graphics.builder.dependency("chasen_core", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("chasen", chasen.module("chasen_core"));
exe.root_module.addImport("chasen_graphics_chasen", @import("chasen_graphics").chasenAdapter(graphics));
exe.use_llvm = true;
exe.use_lld = if (target.result.os.tag == .linux) true else null;
```

The LLVM backend and Linux LLD setting match Chasen's native build configuration.
In `src/main.zig`, import `chasen` and `chasen_graphics_chasen` to use the adapter.
See the [terminal image example](examples/terminal_image/main.zig) for wiring
`decodedImagePathLoader` into `chasen.runWith`.

## Usage

The application owns animation timing and rendering. This example samples a
loading indicator and prints its glyphs once; a Chasen application would draw
the same cells to its surface and use `intensity` to choose a style.

Save this as `src/main.zig`, then run `zig build` and
`./zig-out/bin/graphics-demo`:

```zig
const std = @import("std");
const graphics = @import("chasen_graphics");

pub fn main() void {
    // One full animation cycle is 1.0. The caller supplies the phase.
    const phase = 0.25;
    const dims = graphics.loading.dimensions(.arc, .small);
    for (0..dims.height) |row| {
        for (0..dims.width) |col| {
            const cell = graphics.loading.sample(.arc, .small, phase, @intCast(col), @intCast(row));
            // Glyphs are borrowed for program lifetime; no allocation is needed.
            std.debug.print("{s}", .{cell.glyph});
        }
        std.debug.print("\n", .{});
    }
}
```

Use [chasen-anim](https://github.com/hiroaqii/chasen/tree/main/packages/chasen-anim) for frame counters,
phases, or easing if needed. It is not a dependency of this package.

## API Guide

See the [Graphics API Guide](docs/GRAPHICS.md) for available helpers and their
behavior:

- [Glyphs, blocks, and brightness ramps](docs/GRAPHICS.md#glyphs)
- [Pixels and Braille](docs/GRAPHICS.md#pixel)
- [Loading indicators](docs/GRAPHICS.md#loading-indicators)
- [Image processing and supported formats](docs/GRAPHICS.md#image-processing)
- [Terminal image policy and Chasen integration](docs/GRAPHICS.md#terminal-images)

## Development

Run the core tests from `packages/chasen-graphics`:

```sh
zig build test
```

Run core and Chasen adapter tests, build the terminal image example, and run
the Braille mask example:

```sh
zig build -Dchasen-adapter=true test check-chasen-adapter check-terminal-image run-braille-mask --summary all
```

The command above compiles the terminal image example without launching it.
Displaying it requires an interactive terminal with Kitty graphics support.
The Braille mask example prints text and can run without an interactive terminal.

The `test` step covers the graphics module. Enable the adapter to run its own tests.

## License

See [LICENSE](LICENSE).
