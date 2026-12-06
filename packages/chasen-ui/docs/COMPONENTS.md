# Components

Public components and helpers are exported from
[`src/root.zig`](../src/root.zig) as `chasen_ui`.

## Component Model

Display-only components draw the values the app gives them.

Interactive components can retain local component state, while the app owns
event routing and decides how component messages affect app state. The catalog
below groups both display and interactive APIs by role.

### Input and Updates

Chasen calls `app.handleEvent` for terminal events. When it returns an
`App.Msg`, Chasen passes the message directly to `app.update` within the same
event dispatch. An app can handle shortcuts first, then forward a key or paste
event to a focused text field. The field reads the event during `applyEvent`
and owns the inserted bytes after the call. Here `App` owns a `ui.TextInput`
named `input` and defines the form's `submitForm` method.

```zig
pub const Msg = union(enum) {
    pub const undelivered_policy = .plain;
    input_event: chasen.Event,
    quit,
};

pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
    return switch (event) {
        .key_press => |key| if (key.matches(chasen.Key.escape, .{})) .quit else .{ .input_event = event },
        .paste => .{ .input_event = event },
        else => null,
    };
}

pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
    switch (msg) {
        .input_event => |event| switch (try self.input.applyEvent(event)) {
            .ignored => ctx.redraw().skip(),
            .handled => {},
            .submit => try self.submitForm(),
        },
        .quit => ctx.quit(),
    }
}
```

The `input_event` payload borrows storage for this dispatch. Consume it in
the immediate update. A queued message, timer, or task needs app-owned
storage for any text it will use later. The field's `InputOutcome` and its
programmatic editing commands are values that can be stored independently.

Other controls, including `Button` and `Checkbox`, map events to their own
value messages with `handleEvent`. The app can pass those messages to the
control's `update`. Timer and task results go straight to `app.update`.
[TextInput example](../examples/text_input/main.zig)

### Drawing and Redraws

Chasen calls `app.view` when a render is needed. The app reads current state,
calculates rectangles, and passes child surfaces to component `view` or `draw`
methods. The runtime presents the resulting cells to the terminal after the
app's view returns. A component does not schedule its own rendering.

An update normally requests a redraw. `ctx.redraw().skip()` suppresses the
redraw for that message, while queued effects still drain. Returning `null`
from `handleEvent` produces no app message for that event. Pending effects still
drain, and their completion messages can trigger updates and redraws. Resize
always redraws, even after `ctx.redraw().skip()`. Initial rendering and resize do
not require an app state change. See [Chasen's runtime guide](../../chasen-core/docs/RUNTIME.md)
for the full runtime lifecycle.

### State and Text Lifetimes

The app owns component instances and controls their lifetime. A component may
own editable buffers or local focus/scroll state; it does not become a
framework-managed object. Call a component's `deinit` when required, including
from the app's optional `deinit` hook at shutdown. Keep cleanup correct on error
paths as well as normal quit.

Use `ctx.quit()` to request shutdown and `App.deinit` to release app-owned components
and buffers. Chasen also calls this hook when `App.init` or a later app callback
returns an error, so track which resources have been initialized. The
[TextInput example](../examples/text_input/main.zig) uses optional fields for
this purpose; a failed init leaves uninitialized fields null.

Borrowed labels, placeholders, rows, frame lists, and other borrowed values must
remain valid for as long as the component retains them and until Chasen finishes
rendering any cells that borrow them. A component `view` returning does not end
that requirement. Use owned app storage for retained data, and frame-owned copies
for generated text used only in the current render. Never keep frame-allocator
memory in a component across frames.

## Input

Use input components when the app needs editable state:

- `TextInput`
- `TextArea`
- `PasswordInput`
- `NumberInput`
- `Select`
- `Checkbox`
- `Radio`
- `Button`
- `FormField`

Call `try field.applyEvent(event)` for `TextInput`, `TextArea`, `PasswordInput`,
and `NumberInput`. A printable key inserts all its text in one edit, including
flags, combining marks, and multi-character IME commits. The cursor moves to
the end of the resulting grapheme. Invalid UTF-8, command-modified text
(Ctrl, Alt, Super, Hyper, Meta), or a key containing a control character is
ignored. Shifted printable text is accepted.

| Outcome | App behavior |
| --- | --- |
| `.ignored` | The key has no binding or the event contains no accepted text. |
| `.handled` | The field accepted the edit or navigation key, including movement at a boundary. |
| `.submit` | Enter in a single-line field. The value remains available to the app. |

Paste must be valid UTF-8. Each field inserts the accepted text as one edit.

| Field | Paste and input policy |
| --- | --- |
| `TextInput`, `PasswordInput` | Single-line paste drops C0, DEL, and C1 controls by default. With `.paste_whitespace = .space`, each CR, LF, or TAB becomes one space, including both bytes of CRLF. |
| `TextArea` | Enter inserts a newline. Paste preserves tabs and LF, normalizes CRLF and lone CR to LF, and drops other C0, DEL, and C1 controls. |
| `NumberInput` | Both keys and paste keep ASCII digits and optionally one leading minus sign. Other printable characters are skipped. For example, `-1x界2-` yields `-12` in an empty field with `allow_negative` enabled. No digits may be inserted before an existing minus. |

`TextInput.Options.max_bytes` and `PasswordInput.Options.max_bytes` default
to `null`. A key that would exceed this UTF-8 byte limit is ignored in full.
A bounded paste skips an oversized scalar and continues with later scalars
that fit. An initial value over the limit returns `error.TextTooLong`.

Use `try field.update(.clear)`, `.home`, or `.{ .insert = codepoint }` for
programmatic edits. Text and password fields copy initial values as supplied
and preserve explicit scalar inserts such as tab. `NumberInput` filters both
initial values and programmatic inserts. A programmatic insert exceeding the
configured byte limit leaves the field unchanged. A failed allocation
preserves both the contents and the cursor.

## Radio Markers

`Radio.view` uses filled and empty circles (`●` / `○`) by default. Set
`ViewOptions.marker` to choose a different appearance without changing the
option state or group behavior:

```zig
const radio = ui.Radio.init(.{ .selected = true, .label = "All changes" });
radio.view(&surface, .{ .marker = .ring });
```

| `ui.Radio.Marker` | Selected | Unselected |
| --- | --- | --- |
| `.circle` (default) | `●` | `○` |
| `.ring` | `◉` | `○` |
| `.diamond` | `◆` | `◇` |

Marker colors still use `style` and `selected_style`; label colors use
`label_style`. The label follows the marker with a one-cell gap (column 2 for
these presets), and `show_cursor` places the cursor on the marker at column 0.

Run `zig build run-radio` and press `1`, `2`, or `3` to compare the markers.

## Lists and Navigation

Use these when the app owns collections, focus, filtering, or scroll state:

- `Viewport`: offset clamp and visible range helper for fixed-size collections
- `ListViewport`: visible range and focus visibility for fixed-height rows
- `ListFilter`: small filter state helper for app-owned lists
- `ColumnList`: table-like list rows with per-column styling and alignment, up
  to `ColumnList.max_columns`
- `BlockViewport`: scrollable content made of variable-height blocks
- `FocusList`: fixed-length focus state for app-owned event routing
- `List`
- `SelectableList`
- `MultiSelectList`: local focus and 64-bit selection mask with derived visible range
- `Menu`
- `Tabs`
- `Breadcrumbs`
- `Accordion`

## Structure

Use these to frame, layer, or group content:

- `Panel`
- `Overlay`
- `Modal`
- `Box`
- `Table`
- `Tree`

## Display

Use these for display-only UI:

- `Paragraph`
- `StatusLine`
- `key_hint`
- `MessageBlock`
- `Spinner`
- `ProgressBar`
- `Gauge`
- `Toast`
- `Rating`
- `Badge`
- `Alert`
- `Divider`
- `Label`

## Text Geometry and Presentation

`ui.text_projection` maps borrowed UTF-8 byte offsets to terminal cells, including
TAB expansion and grapheme boundaries. Construction validates the entire line;
keep the source bytes alive and unchanged while using its projection.

`ui.text_presentation` provides projection-backed ranges, clipping, and terminal
materialization. Geometry values borrow the source. `Clip.materialize` transfers
an allocation to its caller; `drawAt` instead keeps the backing text in the
Surface frame arena. See [projection](../src/text/projection.zig) and
[presentation](../src/text/presentation.zig) for API contracts and tests.

## Related Guides

- [Layout and Child Surfaces](LAYOUT.md): app-owned placement and rectangle helpers.
- [Loading Indicators](LOADING_INDICATORS.md): the optional graphics adapter.
- [Development](DEVELOPMENT.md): example and test commands.
