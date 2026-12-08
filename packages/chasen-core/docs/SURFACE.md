# Surface Drawing

Chasen views draw directly to a `Surface`.

## Drawing Model

A `Surface` is Chasen's drawing target. It represents a rectangular terminal
cell area where `view` writes text, styles, cursor changes, and terminal image
placements.

The root `Surface` covers the whole terminal screen. A child surface covers a
smaller clipped rectangle inside its parent.

`chasen.Position` identifies a cell relative to that surface. Its two fields,
`col: u16` and `row: u16`, are required. Column 0 is the left edge and row 0
is the top edge. For a child surface, count from the child's own top-left cell.

```zig
pub fn view(self: *const App, surface: *chasen.Surface) !void {
    _ = self;
    surface.clearAll();

    _ = surface.borrowTextAt(.{ .col = 0, .row = 0 }, "Hello", .{ .bold = true });
}
```

## Why Cells Instead of Strings

Chasen does not make `view` return a string. Instead, `view` draws directly to a
`Surface`.

String-returning views are simple and work well for text-only output, but they
make the final screen a flat byte stream. Once styles, clipping, cursor
placement, child regions, terminal images, or future non-terminal backends are
involved, Chasen needs to preserve cell-level structure.

`Surface` keeps drawing cell-based and explicit. The app draws into coordinates,
child surfaces define clipped regions, and the runtime can decide how to present
those cells through the terminal backend.

This also avoids building ANSI strings only to measure, clip, strip, or
reinterpret them later. Chasen keeps `view` as immediate drawing, while higher
level layout and widgets can be built above it when needed.

This gives applications direct access to:

- cell coordinates
- text styles
- child surfaces
- clipping
- cursor placement
- terminal image handles
- frame-scoped text allocation

`chasen.Cell` is a Chasen-owned text/style cell. It does not expose the
underlying terminal backend cell type. `Surface.readCell` is useful for tests
and same-frame read-modify-write effects. Its `char.grapheme` slice borrows the
bytes referenced by the screen buffer. Copy them into app-owned memory to keep
them in model or component state across frames.

`CellChar.width = 0` means "unknown or backend-measured width". It is not a
trailing/continuation marker for wide text. If an app needs wide-text traversal,
it should derive that policy from its own text model, not from width-zero cells.

## Text Lifetimes

Use `Surface.textAt` and `Column.text` for text assembled in a temporary
buffer. They copy the input into the frame arena before drawing. Once the call
succeeds, you can overwrite or free your buffer. Use `printAt` or `Column.print`
to format directly into that arena.

```zig
_ = try surface.textAt(.{ .col = 0, .row = 0 }, dynamic_label, .{});
_ = try surface.printAt(.{ .col = 0, .row = 1 }, .{}, "count: {d}", .{count});
```

Use `borrowTextAt` or `Column.borrowText` when the bytes stay valid and
unchanged through the end of the terminal render, which runs **after**
`App.view` returns. String literals and stable frame-owned text satisfy this
contract. A stack buffer local to `view` expires too soon. With a headless
`TestSurface`, keep borrowed text valid until the last read from any cell or
retained slice that references it.

```zig
_ = surface.borrowTextAt(.{ .col = 0, .row = 0 }, "static label", .{});
```

If temporary input must pass through a drawing callback that returns `void`,
use `try surface.copyText(input)` in the caller that can propagate allocation
errors. Pass the returned slice to the callback, which can draw it with
`borrowTextAt` for that frame. Bytes already allocated with
`surface.frameAllocator()` can be borrowed directly under the same lifetime
contract. The frame arena resets before each render and retains capacity.

`textAt`, `borrowTextAt`, and `printAt` draw without wrapping. They stop
before the first grapheme that does not fit in the remaining cells, leaving
that grapheme and all later text undrawn. Width follows the terminal's active
width method, not UTF-8 byte length; combining sequences remain whole.
`PrintResult.col` and `row` describe the processed prefix. Right-edge clipping
or an LF newline sets `overflow`; text ending exactly at the edge does not.

## Writing and Filling Cells

`writeCell`, `fill`, and `fillAll` copy the bytes in `cell.char.grapheme`
into the frame arena. A fill takes at most one copy for the entire region.
If the operation runs out of memory, it returns the error and leaves every
target cell as it was. If clipping leaves no cells to write, it succeeds
without allocating. An empty grapheme at a valid position still writes the
cell's width and style.

```zig
try surface.writeCell(.{ .col = col, .row = row }, cell);
surface.fillBorrowed(rect, .{ .style = background_style }); // Default grapheme is a static space.
```

`writeCellBorrowed`, `fillBorrowed`, and `fillAllBorrowed` share the
lifetime contract of `borrowTextAt`, allocate nothing during the call, and
return `void`. For a same-frame style change, the grapheme returned by
`readCell` can be written back under its original lifetime contract:

```zig
const pos: chasen.Position = .{ .col = col, .row = row };
if (surface.readCell(pos)) |original| {
    var selected = original;
    selected.style.bold = true;
    surface.writeCellBorrowed(pos, selected);
}
```

When migrating, rename `Surface.copyTextAt` to `Surface.textAt` and
`Column.copyText` to `Column.text`. Both retain their existing copy and
error behavior. Replace the separate column and row arguments of the three
text methods on `Surface`, the single-cell reads and writes, and `showCursor`
with one position. The `TestSurface` helpers `cellText` and `expectCellText` take
that same position. Add `try` to cell writes and fills that need a frame-owned
copy, or use the corresponding borrowed method for stable input.

## Column Layout

`surface.column(.{ .gap = 1 })` places text elements from top to bottom.
`Column.text`, `Column.borrowText`, and `Column.print` wrap at grapheme
boundaries and share the same row advancement. The borrowed and frame-owned
lifetimes above also apply to these methods.

A grapheme that does not fit in the remaining cells moves to the next row
before drawing. For example, width 4 and `"abcあ"` place `あ` at column 0 of
the next row, leaving the last cell of the first row unchanged. If the next
row is outside the available height, or the grapheme is wider than the entire
column, that grapheme and the rest of the element are not drawn. Neither
Surface nor Column text drawing places a wide grapheme across its right edge.

`gap` is the line distance from the last text row to the next element:
`gap=1` places it on the adjacent row, `gap=2` leaves one blank row, and
`gap=0` reuses the last row. Filling a row exactly does not add an empty row.
For example, in a column of width 4, `"abcd"` followed by `"x"` with `gap=1`
places `x` on row 1; `"abcdefgh"` followed by `"x"` places it on row 2.

Empty text still advances by `gap`. Explicit trailing LF newlines keep their
existing line movement before `gap` is added, including a newline immediately
after a full row (the wrap and explicit newline both advance). Zero-width
graphemes do not add a text row. When the available height is exhausted, further
text is not drawn; a height-overflow result keeps its existing row advancement.

## Child Surfaces

`Surface.child(Rect)` creates a clipped local drawing area.

```zig
// A Rect describes a rectangular cell area on the parent surface.
// This one starts at column 2, row 3, and is 40 cells wide by 10 cells tall.
const body_rect = chasen.Rect{
    .col = 2,
    .row = 3,
    .width = 40,
    .height = 10,
};

// child() creates a clipped drawing surface for that rectangle.
var body = surface.child(body_rect);

// Coordinates inside the child are local: (0, 0) is the top-left cell of body.
_ = body.borrowTextAt(.{ .col = 0, .row = 0 }, "local coordinates", .{});
```

Child surfaces make it possible to build app-local panels, lists, editors,
overlays, and previews without requiring a framework-owned component tree.

> [!NOTE]
> For larger layouts, use
> [`chasen-ui.layout`](../../chasen-ui) helpers to compute
> these `Rect` values. Chasen core keeps layout explicit, but real apps do not
> need to hand-write every rectangle calculation. `chasen-ui.layout` provides
> small allocation-free helpers while the app still owns layout policy and
> passes child surfaces to components.

## Further Reading

See [Authoring Components](AUTHORING_COMPONENTS.md) for cell access, Unicode
width, styles, and testing drawing code with an in-memory surface.
