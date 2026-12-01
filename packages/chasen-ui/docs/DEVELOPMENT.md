# Development

## Module and Example Dependencies

The core `chasen_ui` source module imports Chasen only. The optional
`chasen_ui_graphics` adapter adds graphics; the example dependencies below do not
mean the main UI module imports graphics or animation.

| Module or examples | Extra dependencies beyond Chasen/UI |
| --- | --- |
| Standard component examples (including `spinner`) | None |
| `chasen_ui_graphics`, adapter tests | `chasen_graphics` |
| `rating`, `badge`, `alert` examples | `chasen_graphics` for glyph presets |
| `animated_feedback`, `loading_indicators` examples | `chasen_anim` and `chasen_graphics` |

The checkout builds against the sibling packages under `packages/`. Release
archives pin the matching package archives by URL and hash. Use `-Dgraphics=true`
for the graphics adapter and glyph examples. Use `-Dintegrations=true` for all
optional modules, examples, and tests.

## Build and Test

Run from `packages/chasen-ui`:

```sh
zig build test check-examples
zig build -Dintegrations=true test check-examples
```

The first command runs the UI module and terminal-serialization tests and builds
the basic examples. The second also runs the loading-adapter and gallery tests
and compiles the optional examples.

Focused checks:

```sh
zig build test-terminal-serialization
zig build -Dintegrations=true test-loading-indicator test-loading_indicators
zig build check-panel
zig build run-panel
zig build --help
```

`test-loading-indicator` tests the optional adapter;
`test-loading_indicators` tests the gallery's timing and controls. `check-<name>`
builds an example; `run-<name>` launches it. Interactive examples need a terminal.
Zig fetches the requested lazy dependencies and reruns build configuration before
executing these steps. A dependency download failure fails the build; it does not
silently skip the adapter or integration examples.

For drawing assertions without an interactive terminal, use
`chasen.testing.TestSurface`; see the component
source tests and [Chasen's component authoring guide](https://github.com/hiroaqii/chasen/blob/main/packages/chasen-core/docs/AUTHORING_COMPONENTS.md).

## Continuous Integration

The [monorepo CI workflow](https://github.com/hiroaqii/chasen/tree/main/.github/workflows)
checks the UI together with the packages in the same checkout on Linux and macOS.

## Source Map

| Path | Purpose |
| --- | --- |
| `src/root.zig` | Main `chasen_ui` public exports |
| `src/graphics.zig` | Optional `chasen_ui_graphics` exports |
| `src/input` | Input components |
| `src/navigation` | Focus, selection, lists, scrolling |
| `src/display` | Display components and loading adapter |
| `src/structure` | Panels, overlays, tables, trees |
| `src/layout.zig` | Rectangle geometry helpers |
| `src/text` | Byte/cell projection and presentation |
| `src/viewport.zig` | Collection range/offset helper |
| `examples` | Runnable component and integration examples |
| `test` | Terminal-serialization checks |

The package's `.paths` includes examples, tests, and these guides. See the
[README](../README.md)
for basic usage and [Components](COMPONENTS.md) for the public catalog.
