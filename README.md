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
zig fetch --save https://github.com/hiroaqii/chasen/releases/download/chasen-v0.2.0/chasen-0.2.0.tar.gz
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

Each package can also be installed from its own release archive. If your app
imports multiple modules separately, update the dependencies together when
moving from 0.1.x so all of them share the same core and `Surface` type.
The [runtime guide](packages/chasen-core/docs/RUNTIME.md) describes the app
lifecycle. The [component guide](packages/chasen-ui/docs/COMPONENTS.md) covers
input, drawing and composing UI components.

## Development and releases

`TMPDIR="${TMPDIR:-/tmp}" zig build test` runs the application and package tests.
The Linux foreground-command test creates an isolated PTY fixture in that directory.
Package-specific commands, including optional adapters and examples, are documented in each
package's README. The monorepo uses relative paths during development so a
change to the runtime can be tested against its consumers in the same checkout.

Each package starts at 0.2.0 in this layout and has its own version and release
tag, e.g. `chasen-v0.2.0` and `chasen-ui-v0.2.0`. A tag identifies the
repository snapshot for one package. Keep past 0.1.x releases at their original
URLs.

```sh
python3 scripts/package-release.py --output release
python3 scripts/smoke-release.py
```

The packaging command builds a separate source archive for each package. It
replaces local dependency paths with the corresponding release URLs and Zig
hashes. The smoke test installs from a local HTTP server and builds a fresh
consumer. For a release, attach each versioned archive to the matching tag in
this repository. For 0.2.0, make the core and animation archives available first,
then graphics, UI and the application package.
