const std = @import("std");
const vaxis = @import("vaxis");
const cell_mod = @import("cell.zig");
const style = @import("style.zig");
const terminal_image = @import("terminal_image.zig");
const text_mod = @import("text.zig");
const vaxis_convert = @import("vaxis_convert.zig");
const TextStyle = style.TextStyle;

pub const Cell = cell_mod.Cell;
pub const CellChar = cell_mod.CellChar;

/// Terminal cursor shape.
pub const CursorShape = cell_mod.CursorShape;

pub const TerminalImageHandle = terminal_image.TerminalImageHandle;
pub const TerminalImageOptions = terminal_image.TerminalImageOptions;

/// Size of a drawable surface, in terminal cells.
pub const Size = struct {
    width: u16,
    height: u16,
};

/// Zero-based cell position relative to the top-left of the target Surface.
pub const Position = struct {
    col: u16,
    row: u16,
};

/// A rectangular region, in terminal cells.
pub const Rect = struct {
    col: u16,
    row: u16,
    width: u16,
    height: u16,
};

/// Result of printing text into a surface.
pub const PrintResult = struct {
    col: u16,
    row: u16,
    overflow: bool,

    fn fromVaxis(result: vaxis.Window.PrintResult) PrintResult {
        return .{
            .col = result.col,
            .row = result.row,
            .overflow = result.overflow,
        };
    }
};

/// Options for creating a `Column` layout.
pub const ColumnOptions = struct {
    /// Line distance between elements. gap=1 means adjacent rows (default),
    /// gap=2 leaves one blank line between elements.
    gap: u16 = 1,
};

/// A drawable surface.
///
/// The current terminal backend stores a vaxis window internally, but app and
/// component code should draw through `Surface` methods instead of reaching
/// into backend-specific handles.
pub const Surface = struct {
    backend: BackendStorage align(@alignOf(vaxis.Window)),
    arena: std.mem.Allocator,
    image_registry: ?*terminal_image.Registry = null,

    const BackendStorage = [@sizeOf(vaxis.Window)]u8;

    /// Construct a vaxis-backed `Surface`.
    ///
    /// This is an internal terminal-runtime/testing hook. App and component
    /// code should receive a `Surface` from Chasen and draw through its public
    /// methods rather than constructing one directly.
    pub fn initVaxis(win: vaxis.Window, arena: std.mem.Allocator, image_registry: ?*terminal_image.Registry) Surface {
        var surface: Surface = .{
            .backend = undefined,
            .arena = arena,
            .image_registry = image_registry,
        };
        surface.vaxisWindow().* = win;
        return surface;
    }

    /// Rebind the underlying vaxis screen for `chasen.testing.TestSurface`.
    ///
    /// This is not part of the stable app-facing drawing API.
    pub fn bindVaxisScreenForTesting(self: *Surface, screen: *vaxis.Screen) void {
        self.vaxisWindow().screen = screen;
    }

    fn vaxisWindow(self: *Surface) *vaxis.Window {
        return @ptrCast(&self.backend);
    }

    fn vaxisWindowConst(self: *const Surface) *const vaxis.Window {
        return @ptrCast(&self.backend);
    }

    /// Return the current drawable size in terminal cells.
    pub fn size(self: *const Surface) Size {
        const win = self.vaxisWindowConst();
        return .{
            .width = win.width,
            .height = win.height,
        };
    }

    /// Return the frame-scoped allocator.
    ///
    /// Memory allocated from this allocator is reset after the current frame.
    /// Do not store references to it in Model, Msg, or ComponentStateStore state.
    pub fn frameAllocator(self: *const Surface) std.mem.Allocator {
        return self.arena;
    }

    /// Write one cell, copying its grapheme into the frame arena. A clipped
    /// write does not allocate. On allocation failure the cell is unchanged.
    pub fn writeCell(self: *Surface, pos: Position, cell: Cell) !void {
        if (!self.containsCell(pos)) return;
        self.vaxisWindow().writeCell(pos.col, pos.row, try self.copyCell(cell));
    }

    /// Write without allocating. Keep the grapheme bytes valid and unchanged
    /// through render completion, or through their last read on a TestSurface.
    pub fn writeCellBorrowed(self: *Surface, pos: Position, cell: Cell) void {
        if (!self.containsCell(pos)) return;
        self.vaxisWindow().writeCell(pos.col, pos.row, vaxis_convert.cellToVaxis(cell));
    }

    fn copyCell(self: *Surface, cell: Cell) !vaxis.Cell {
        var copied = cell;
        copied.char.grapheme = try self.copyText(cell.char.grapheme);
        return vaxis_convert.cellToVaxis(copied);
    }

    fn containsCell(self: *const Surface, pos: Position) bool {
        const rect: Rect = .{ .col = pos.col, .row = pos.row, .width = 1, .height = 1 };
        return self.clippedCellRect(rect) != null;
    }

    /// Read one cell at `pos`.
    ///
    /// The returned cell is a borrowed view of screen-buffer text. Use it for
    /// same-frame inspection or read-modify-write operations. Copy
    /// `cell.char.grapheme` before storing the result in app or component state.
    pub fn readCell(self: *const Surface, pos: Position) ?Cell {
        const cell = self.vaxisWindowConst().readCell(pos.col, pos.row) orelse return null;
        return vaxis_convert.cellFromVaxis(cell);
    }

    /// Print borrowed styled text at `pos` without wrapping.
    /// Stop before the first grapheme that exceeds the remaining cell width.
    /// The result position follows the printed prefix; clipping or LF sets
    /// `overflow`, while text that ends exactly at the right edge does not.
    ///
    /// This is the explicit borrowed-text escape hatch. The string is not
    /// copied, so keep `str` valid and unchanged until the current frame
    /// finishes rendering. On TestSurface keep it through its last read.
    ///
    /// Use string literals or model and component buffers that stay unchanged
    /// through rendering. For a temporary or reusable buffer, use `textAt`.
    /// Use `printAt` to format directly into frame memory.
    pub fn borrowTextAt(self: *Surface, pos: Position, str: []const u8, ts: TextStyle) PrintResult {
        const win = self.vaxisWindow();
        var prefix = str;
        var remaining = win.width -| pos.col;
        var iter = text_mod.graphemeIterator(str);
        while (iter.next()) |grapheme| {
            const bytes = grapheme.bytes(str);
            // Let the backend retain its existing full-row and LF terminals.
            if (remaining == 0 or std.mem.eql(u8, bytes, "\n")) break;
            const width = win.gwidth(bytes);
            if (width > remaining) {
                prefix = str[0 .. @intFromPtr(bytes.ptr) - @intFromPtr(str.ptr)];
                break;
            }
            remaining -= width;
        }
        var result: PrintResult = .fromVaxis(win.printSegment(.{
            .text = prefix,
            .style = vaxis_convert.textStyleToVaxis(ts),
        }, .{
            .col_offset = pos.col,
            .row_offset = pos.row,
            .wrap = .none,
        }));
        result.overflow = result.overflow or prefix.len < str.len;
        return result;
    }

    /// Copy `str` into the frame allocator and return the copied text.
    ///
    /// The returned slice remains valid until the current frame finishes
    /// rendering. This is useful when dynamic text must be passed through a
    /// borrowed API, such as a component view option.
    pub fn copyText(self: *Surface, str: []const u8) ![]const u8 {
        return self.arena.dupe(u8, str);
    }

    /// Copy `str` into the frame allocator, then print it with `borrowTextAt`.
    ///
    /// Use this for dynamic text that already exists as a slice but may not
    /// live until render completion. It is the safe default when a caller is
    /// unsure whether `borrowTextAt` is valid.
    pub fn textAt(self: *Surface, pos: Position, str: []const u8, ts: TextStyle) !PrintResult {
        const copied = try self.copyText(str);
        return self.borrowTextAt(pos, copied, ts);
    }

    /// Format text into the frame allocator, then print it with `borrowTextAt`.
    ///
    /// This is the safe default for formatted text created during `view`. It
    /// avoids borrowing a temporary stack buffer or short-lived formatting
    /// result.
    pub fn printAt(
        self: *Surface,
        pos: Position,
        ts: TextStyle,
        comptime fmt: []const u8,
        args: anytype,
    ) !PrintResult {
        const str = try std.fmt.allocPrint(self.arena, fmt, args);
        return self.borrowTextAt(pos, str, ts);
    }

    /// Return the terminal display width of `str`.
    pub fn displayWidth(self: *const Surface, str: []const u8) u16 {
        _ = self;
        return text_mod.displayWidth(str);
    }

    /// Fill the visible part of `rect` with one frame-owned copy of the
    /// grapheme. A fully clipped rect does not allocate. On allocation
    /// failure the entire target is unchanged.
    pub fn fill(self: *Surface, rect: Rect, cell: Cell) !void {
        const visible = self.clippedCellRect(rect) orelse return;
        const copied = try self.copyCell(cell);
        self.windowForRect(visible).fill(copied);
    }

    /// Fill without allocating, with the same lifetime as writeCellBorrowed.
    pub fn fillBorrowed(self: *Surface, rect: Rect, cell: Cell) void {
        const visible = self.clippedCellRect(rect) orelse return;
        self.windowForRect(visible).fill(vaxis_convert.cellToVaxis(cell));
    }

    // Intersect in window-local coordinates. Check before creating a vaxis
    // child: its signed 17-bit offset cannot represent every off-screen sum.
    fn clippedCellRect(self: *const Surface, rect: Rect) ?Rect {
        const win = self.vaxisWindowConst();
        const cols = clipCellSpan(
            rect.col,
            rect.width,
            win.width,
            win.x_off,
            win.parent_x_off,
            win.screen.width,
        ) orelse return null;
        const rows = clipCellSpan(
            rect.row,
            rect.height,
            win.height,
            win.y_off,
            win.parent_y_off,
            win.screen.height,
        ) orelse return null;
        return .{ .col = cols.start, .row = rows.start, .width = cols.len, .height = rows.len };
    }

    const CellSpan = struct { start: u16, len: u16 };

    fn clipCellSpan(
        start: u16,
        len: u16,
        window_len: u16,
        offset: i17,
        parent_offset: i17,
        screen_len: u16,
    ) ?CellSpan {
        const first = @max(@as(i32, start), -@as(i32, offset), -@as(i32, parent_offset));
        const end = @min(@as(i32, start) + len, @as(i32, window_len), @as(i32, screen_len) - offset);
        if (first >= end) return null;
        return .{ .start = @intCast(first), .len = @intCast(end - first) };
    }

    /// Clear `rect` to the default terminal cell.
    pub fn clear(self: *Surface, rect: Rect) void {
        self.windowForRect(rect).clear();
    }

    /// Create a child surface clipped to `rect`.
    pub fn child(self: *Surface, rect: Rect) Surface {
        return .initVaxis(self.windowForRect(rect), self.arena, self.image_registry);
    }

    /// Draw a previously loaded terminal image into this surface.
    ///
    /// Loading/transmitting images is a runtime effect. `view` should only use
    /// handles already delivered to the application model.
    pub fn drawTerminalImage(self: *Surface, handle: TerminalImageHandle, opts: TerminalImageOptions) terminal_image.DrawError!void {
        const registry = self.image_registry orelse return error.TerminalImageRegistryUnavailable;
        return registry.draw(self.vaxisWindow().*, handle, opts);
    }

    /// Scroll `rect` upward by `rows`, inserting blank rows at the bottom.
    pub fn scroll(self: *Surface, rect: Rect, rows: u16) void {
        if (rows == 0 or rect.width == 0 or rect.height == 0) return;

        var child_window = self.windowForRect(rect);
        if (rows >= child_window.height) {
            child_window.clear();
            return;
        }

        var row: u16 = 0;
        while (row < child_window.height - rows) : (row += 1) {
            var col: u16 = 0;
            while (col < child_window.width) : (col += 1) {
                const cell = child_window.readCell(col, row + rows) orelse vaxis.Cell{};
                child_window.writeCell(col, row, cell);
            }
        }

        child_window.child(.{
            .x_off = 0,
            .y_off = @intCast(child_window.height - rows),
            .width = child_window.width,
            .height = rows,
        }).clear();
    }

    fn windowForRect(self: *Surface, rect: Rect) vaxis.Window {
        return self.vaxisWindow().child(.{
            .x_off = @intCast(rect.col),
            .y_off = @intCast(rect.row),
            .width = rect.width,
            .height = rect.height,
        });
    }

    /// Show the terminal cursor at `pos`.
    pub fn showCursor(self: *Surface, pos: Position) void {
        self.vaxisWindow().showCursor(pos.col, pos.row);
    }

    /// Hide the terminal cursor.
    pub fn hideCursor(self: *Surface) void {
        self.vaxisWindow().hideCursor();
    }

    /// Set the terminal cursor shape.
    pub fn setCursorShape(self: *Surface, shape: CursorShape) void {
        self.vaxisWindow().setCursorShape(vaxis_convert.cursorShapeToVaxis(shape));
    }

    fn fullRect(self: *const Surface) Rect {
        const extent = self.size();
        return .{ .col = 0, .row = 0, .width = extent.width, .height = extent.height };
    }

    /// Fill the entire surface with the copy and error guarantees of fill.
    pub fn fillAll(self: *Surface, cell: Cell) !void {
        try self.fill(self.fullRect(), cell);
    }

    /// Fill the entire surface without allocating. See writeCellBorrowed.
    pub fn fillAllBorrowed(self: *Surface, cell: Cell) void {
        self.fillBorrowed(self.fullRect(), cell);
    }

    /// Clear the entire surface to the default terminal cell.
    pub fn clearAll(self: *Surface) void {
        self.vaxisWindow().clear();
    }

    /// Create a vertical column layout within this surface.
    pub fn column(self: *Surface, opts: ColumnOptions) Column {
        return .initVaxis(self.vaxisWindow().*, self.arena, opts);
    }
};

/// A vertical layout that places text elements top-to-bottom.
pub const Column = struct {
    backend: BackendStorage align(@alignOf(vaxis.Window)),
    arena: std.mem.Allocator,
    row: u16,
    gap: u16,

    const BackendStorage = [@sizeOf(vaxis.Window)]u8;

    fn initVaxis(win: vaxis.Window, arena: std.mem.Allocator, opts: ColumnOptions) Column {
        var column: Column = .{
            .backend = undefined,
            .arena = arena,
            .row = 0,
            .gap = opts.gap,
        };
        column.vaxisWindow().* = win;
        return column;
    }

    fn vaxisWindow(self: *Column) *vaxis.Window {
        return @ptrCast(&self.backend);
    }

    /// Print borrowed styled text with grapheme wrapping, then advance `gap`
    /// rows from the last text row. Filling a row exactly adds no extra row.
    /// Empty text still advances by `gap`; explicit trailing newlines retain
    /// their line movement. Text beyond the available height is not drawn.
    /// A grapheme that exceeds the remaining cells wraps before it is drawn.
    /// If it exceeds the entire column width, it and later text are not drawn.
    ///
    /// This has the same lifetime requirement as `Surface.borrowTextAt`: the
    /// caller must keep the bytes valid and unchanged until the current frame
    /// finishes rendering. Use `text` for a temporary or reusable buffer and
    /// `print` to format directly into frame memory.
    pub fn borrowText(self: *Column, str: []const u8, ts: TextStyle) void {
        const result: vaxis.Window.PrintResult = result: {
            const win = self.vaxisWindow();
            const text_style = vaxis_convert.textStyleToVaxis(ts);
            var row = self.row;
            var col: u16 = 0;
            var iter = text_mod.graphemeIterator(str);
            const overflow = while (iter.next()) |grapheme| {
                if (col >= win.width) {
                    row += 1;
                    col = 0;
                }
                if (row >= win.height) break true;
                const bytes = grapheme.bytes(str);
                if (std.mem.eql(u8, bytes, "\n")) {
                    row +|= 1;
                    col = 0;
                    continue;
                }
                const width = win.gwidth(bytes);
                if (width == 0) continue;
                if (width > win.width) break true;
                if (width > win.width - col) {
                    row += 1;
                    col = 0;
                    if (row >= win.height) break true;
                }
                win.writeCell(col, row, .{
                    .char = .{ .grapheme = bytes, .width = @intCast(width) },
                    .style = text_style,
                    .wrapped = col + width >= win.width,
                });
                col += width;
            } else false;
            if (col >= win.width) {
                row += 1;
                col = 0;
            }
            break :result .{ .row = row, .col = col, .overflow = overflow };
        };
        var last_row = result.row;
        if (!result.overflow and result.col == 0 and result.row > self.row) {
            // The backend also returns col=0 after LF. Only discount an unused
            // row reached by wrapping text, preserving explicit line movement.
            var ends_in_text = false;
            var iter = text_mod.graphemeIterator(str);
            while (iter.next()) |grapheme| {
                const bytes = grapheme.bytes(str);
                if (std.mem.eql(u8, bytes, "\n")) {
                    ends_in_text = false;
                } else if (self.vaxisWindow().gwidth(bytes) > 0) {
                    ends_in_text = true;
                }
            }
            if (ends_in_text) last_row -= 1;
        }
        self.row = last_row + self.gap;
    }

    /// Copy text into the frame allocator, then draw and advance as `borrowText`.
    ///
    /// This is the safe column API for dynamic slices whose original storage
    /// may not live until render completion.
    pub fn text(self: *Column, str: []const u8, ts: TextStyle) !void {
        const copied = try self.arena.dupe(u8, str);
        self.borrowText(copied, ts);
    }

    /// Format text into the frame allocator, then draw with the default style
    /// and advance as `borrowText`.
    ///
    /// This is the safe column API for formatted text created during `view`.
    /// Returns an error if formatting allocation fails.
    pub fn print(self: *Column, comptime fmt: []const u8, args: anytype) !void {
        const str = try std.fmt.allocPrint(self.arena, fmt, args);
        self.borrowText(str, .{});
    }
};

const TestSurface = struct {
    screen: vaxis.Screen,
    arena: std.heap.ArenaAllocator,
    surface: Surface,

    fn deinit(self: *@This()) void {
        self.arena.deinit();
        self.screen.deinit(std.testing.allocator);
    }

    /// Window stores a pointer to Screen and Surface stores an allocator backed
    /// by the arena, so bind after TestSurface has moved into the caller's
    /// stack slot.
    fn bind(self: *@This()) void {
        self.surface.bindVaxisScreenForTesting(&self.screen);
        self.surface.arena = self.arena.allocator();
    }
};

fn testSurface(width: u16, height: u16) !TestSurface {
    var screen = try vaxis.Screen.init(std.testing.allocator, .{
        .cols = width,
        .rows = height,
        .x_pixel = 0,
        .y_pixel = 0,
    });
    screen.width_method = .unicode;
    const window: vaxis.Window = .{
        .x_off = 0,
        .y_off = 0,
        .parent_x_off = 0,
        .parent_y_off = 0,
        .width = width,
        .height = height,
        .screen = undefined,
    };
    return .{
        .screen = screen,
        .arena = .init(std.testing.allocator),
        .surface = .initVaxis(window, undefined, null),
    };
}

test "Column text APIs advance from the last wrapped text row" {
    const cases = .{
        .{ "abc", @as(u16, 1) },
        .{ "abcd", @as(u16, 1) },
        .{ "abcdefgh", @as(u16, 2) },
    };
    inline for (.{ .borrow, .copy, .format }) |api| {
        inline for (cases) |case| {
            var ts = try testSurface(4, 4);
            ts.bind();
            defer ts.deinit();
            var column = ts.surface.column(.{});
            switch (api) {
                .borrow => column.borrowText(case[0], .{}),
                .copy => try column.text(case[0], .{}),
                .format => try column.print("{s}", .{case[0]}),
                else => unreachable,
            }
            column.borrowText("x", .{});

            for (case[0], 0..) |_, i| {
                try std.testing.expectEqualStrings(case[0][i .. i + 1], ts.surface.readCell(.{
                    .col = @intCast(i % 4),
                    .row = @intCast(i / 4),
                }).?.char.grapheme);
            }
            const cell = ts.surface.readCell(.{ .col = 0, .row = case[1] }).?;
            try std.testing.expectEqualStrings("x", cell.char.grapheme);
        }
    }
}

test "Column preserves gap and explicit empty or newline movement" {
    const cases = .{
        .{ "abcd", @as(u16, 2), @as(u16, 2) },
        .{ "abcdefgh", @as(u16, 2), @as(u16, 3) },
        .{ "abcd", @as(u16, 0), @as(u16, 0) },
        .{ "", @as(u16, 1), @as(u16, 1) },
        .{ "ab\n", @as(u16, 1), @as(u16, 2) },
        .{ "abcd\n", @as(u16, 1), @as(u16, 3) },
        .{ "abcd\n\u{200b}", @as(u16, 1), @as(u16, 3) },
        .{ "abcd\u{200b}", @as(u16, 1), @as(u16, 1) },
    };
    inline for (cases) |case| {
        var ts = try testSurface(4, 5);
        ts.bind();
        defer ts.deinit();
        var column = ts.surface.column(.{ .gap = case[1] });
        column.borrowText(case[0], .{});
        column.borrowText("x", .{});
        const marker = ts.surface.readCell(.{ .col = 0, .row = case[2] }).?;
        try std.testing.expectEqualStrings("x", marker.char.grapheme);
        if (case[2] > 1) {
            for (0..4) |col| {
                const cell = ts.surface.readCell(.{ .col = @intCast(col), .row = case[2] - 1 }).?;
                try std.testing.expectEqualStrings(" ", cell.char.grapheme);
            }
        }
    }
}

test "Column height exhaustion does not draw outside the child" {
    for ([_][]const u8{ "abcd", "abcde" }) |str| {
        var ts = try testSurface(6, 3);
        ts.bind();
        defer ts.deinit();
        try ts.surface.fillAll(.{ .char = .{ .grapheme = "#", .width = 1 } });
        var child = ts.surface.child(.{ .col = 1, .row = 1, .width = 4, .height = 1 });
        var column = child.column(.{});
        column.borrowText(str, .{});
        column.borrowText("x", .{});
        for (0..3) |row| {
            for (0..6) |col| {
                const expected = if (row == 1 and col >= 1 and col <= 4) str[col - 1 .. col] else "#";
                const cell = ts.surface.readCell(.{ .col = @intCast(col), .row = @intCast(row) }).?;
                try std.testing.expectEqualStrings(expected, cell.char.grapheme);
            }
        }
    }
}

test "Column text APIs wrap wide graphemes within the child" {
    inline for (.{ .borrow, .copy, .format }) |api| {
        var ts = try testSurface(6, 5);
        ts.bind();
        defer ts.deinit();
        try ts.surface.fillAll(.{ .char = .{ .grapheme = "#", .width = 1 } });
        var child = ts.surface.child(.{ .col = 1, .row = 1, .width = 4, .height = 3 });
        var column = child.column(.{});
        const str = "abcあe\u{301}!";
        switch (api) {
            .borrow => column.borrowText(str, .{}),
            .copy => try column.text(str, .{}),
            .format => try column.print("{s}", .{str}),
            else => unreachable,
        }
        column.borrowText("x", .{});
        const expected = [_][6][]const u8{
            .{ "#", "#", "#", "#", "#", "#" },
            .{ "#", "a", "b", "c", "#", "#" },
            .{ "#", "あ", "#", "e\u{301}", "!", "#" },
            .{ "#", "x", "#", "#", "#", "#" },
            .{ "#", "#", "#", "#", "#", "#" },
        };
        for (expected, 0..) |row, y| {
            for (row, 0..) |grapheme, x| {
                const cell = ts.surface.readCell(.{ .col = @intCast(x), .row = @intCast(y) }).?;
                try std.testing.expectEqualStrings(grapheme, cell.char.grapheme);
            }
        }
        const wide_cell = child.readCell(.{ .col = 0, .row = 1 }).?;
        try std.testing.expectEqual(@as(u8, 2), wide_cell.char.width);
    }
}

test "Column stops wide text at insufficient width or height" {
    inline for (.{ .{ 1, 2, "あx" }, .{ 4, 1, "abcあx" } }) |case| {
        var ts = try testSurface(6, 4);
        ts.bind();
        defer ts.deinit();
        try ts.surface.fillAll(.{ .char = .{ .grapheme = "#", .width = 1 } });
        var child = ts.surface.child(.{ .col = 1, .row = 1, .width = case[0], .height = case[1] });
        var column = child.column(.{});
        column.borrowText(case[2], .{ .bold = true });
        for (0..4) |row| {
            for (0..6) |col| {
                const drawn = case[0] == 4 and row == 1 and col >= 1 and col <= 3;
                const expected = if (drawn) "abc"[col - 1 .. col] else "#";
                const cell = ts.surface.readCell(.{ .col = @intCast(col), .row = @intCast(row) }).?;
                try std.testing.expectEqualStrings(expected, cell.char.grapheme);
                try std.testing.expectEqual(drawn, cell.style.bold);
            }
        }
    }
}

test "Position requires both u16 cell coordinates" {
    const fields = @typeInfo(Position).@"struct";
    try std.testing.expectEqual(2, fields.field_names.len);
    try std.testing.expect(@FieldType(Position, "col") == u16);
    try std.testing.expect(@FieldType(Position, "row") == u16);
    inline for (fields.field_attrs) |field| {
        try std.testing.expect(field.default_value_ptr == null);
    }
}

test "Surface.size returns window dimensions" {
    var ts = try testSurface(12, 7);
    ts.bind();
    defer ts.deinit();

    const size_value = ts.surface.size();
    try std.testing.expectEqual(@as(u16, 12), size_value.width);
    try std.testing.expectEqual(@as(u16, 7), size_value.height);
}

test "Surface.frameAllocator returns configured allocator" {
    var ts = try testSurface(2, 2);
    ts.bind();
    defer ts.deinit();

    const ptr = try ts.surface.frameAllocator().create(u32);
    defer ts.surface.frameAllocator().destroy(ptr);
    ptr.* = 42;
    try std.testing.expectEqual(@as(u32, 42), ptr.*);
}

test "Surface.writeCell writes through to the window" {
    var ts = try testSurface(3, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    try ts.surface.writeCell(pos, .{
        .char = .{ .grapheme = "x", .width = 1 },
        .style = .{ .bold = true },
    });

    const cell = ts.surface.readCell(pos).?;
    try std.testing.expectEqualStrings("x", cell.char.grapheme);
    try std.testing.expect(cell.style.bold);
}

test "Surface.writeCell and readCell roundtrip Chasen-owned cell fields" {
    var ts = try testSurface(3, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    const expected: Cell = .{
        .char = .{ .grapheme = "x", .width = 1 },
        .style = .{
            .bold = true,
            .fg = .gray,
            .underline = .curly,
            .underline_color = .{ .index = 5 },
        },
    };
    try ts.surface.writeCell(pos, expected);

    const actual = ts.surface.readCell(pos).?;
    try std.testing.expect(actual.eql(expected));
}

test "Surface.writeCell and readCell roundtrip wide text cell" {
    var ts = try testSurface(3, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    try ts.surface.writeCell(pos, .{ .char = .{ .grapheme = "あ", .width = 2 } });

    const actual = ts.surface.readCell(pos).?;
    try std.testing.expectEqualStrings("あ", actual.char.grapheme);
    try std.testing.expectEqual(@as(u8, 2), actual.char.width);
}

test "Surface.writeCell and readCell preserve unknown text width" {
    var ts = try testSurface(3, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    try ts.surface.writeCell(pos, .{ .char = .{ .grapheme = "x", .width = 0 } });

    const actual = ts.surface.readCell(pos).?;
    try std.testing.expectEqualStrings("x", actual.char.grapheme);
    try std.testing.expectEqual(@as(u8, 0), actual.char.width);
}

test "Surface.readCell reads through from the window" {
    var ts = try testSurface(3, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 2, .row = 1 };

    try ts.surface.writeCell(pos, .{ .char = .{ .grapheme = "r", .width = 1 } });

    const cell = ts.surface.readCell(pos).?;
    try std.testing.expectEqualStrings("r", cell.char.grapheme);
    try std.testing.expect(ts.surface.readCell(.{ .col = 3, .row = 1 }) == null);
}

test "Surface.displayWidth uses terminal width rules" {
    var ts = try testSurface(10, 2);
    ts.bind();
    defer ts.deinit();

    try std.testing.expectEqual(@as(u16, 3), ts.surface.displayWidth("abc"));
}

test "Surface.displayWidth handles wide characters" {
    var ts = try testSurface(10, 2);
    ts.bind();
    defer ts.deinit();

    try std.testing.expectEqual(@as(u16, 2), ts.surface.displayWidth("あ"));
}

test "Surface.displayWidth matches chasen text unicode width" {
    var ts = try testSurface(10, 2);
    ts.bind();
    defer ts.deinit();

    try std.testing.expectEqual(text_mod.displayWidth("👩‍🚀"), ts.surface.displayWidth("👩‍🚀"));
    try std.testing.expectEqual(text_mod.displayWidth("🇯🇵"), ts.surface.displayWidth("🇯🇵"));
}

test "Surface.displayWidth saturates long text" {
    var ts = try testSurface(10, 2);
    ts.bind();
    defer ts.deinit();

    const long_text = try std.testing.allocator.alloc(u8, @as(usize, std.math.maxInt(u16)) + 1);
    defer std.testing.allocator.free(long_text);
    @memset(long_text, 'a');

    try std.testing.expectEqual(std.math.maxInt(u16), ts.surface.displayWidth(long_text));
}

test "Surface.borrowTextAt prints unwrapped styled text at coordinates" {
    var ts = try testSurface(4, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    const result = ts.surface.borrowTextAt(pos, "abc", .{ .fg = .{ .index = 2 } });

    try std.testing.expectEqual(@as(u16, 4), result.col);
    try std.testing.expectEqual(@as(u16, 0), result.row);
    try std.testing.expect(!result.overflow);

    const a = ts.surface.readCell(pos).?;
    const c = ts.surface.readCell(.{ .col = 3, .row = 0 }).?;
    try std.testing.expectEqualStrings("a", a.char.grapheme);
    try std.testing.expectEqualStrings("c", c.char.grapheme);
    try std.testing.expect(a.style.fg.eql(.{ .index = 2 }));
}

test "Surface text APIs clip whole graphemes at the child right edge" {
    const Case = struct {
        col: u16,
        str: []const u8,
        end: u16,
        overflow: bool,
        cells: [4][]const u8 = .{ "#", "#", "#", "#" },
        api: enum { borrow, copy, format } = .borrow,
    };
    const cases = [_]Case{
        .{ .col = 4, .str = "x", .end = 4, .overflow = true },
        .{ .col = 3, .str = "x", .end = 4, .overflow = false, .cells = .{ "#", "#", "#", "x" } },
        .{ .col = 2, .str = "あ", .end = 4, .overflow = false, .cells = .{ "#", "#", "あ", "#" } },
        .{ .col = 3, .str = "あ", .end = 3, .overflow = true },
        .{ .col = 1, .str = "abあ", .end = 3, .overflow = true, .cells = .{ "#", "a", "b", "#" }, .api = .copy },
        .{ .col = 1, .str = "abあ", .end = 3, .overflow = true, .cells = .{ "#", "a", "b", "#" }, .api = .format },
        .{ .col = 3, .str = "e\u{301}x", .end = 4, .overflow = true, .cells = .{ "#", "#", "#", "e\u{301}" } },
        .{ .col = 0, .str = "", .end = 0, .overflow = false },
        .{ .col = 0, .str = "\nX", .end = 0, .overflow = true },
        .{ .col = 0, .str = "\u{200b}", .end = 0, .overflow = false },
        .{ .col = 3, .str = "x\u{200b}", .end = 4, .overflow = true, .cells = .{ "#", "#", "#", "x" } },
        .{ .col = 5, .str = "x", .end = 5, .overflow = true },
    };
    for (cases) |case| {
        var ts = try testSurface(6, 3);
        ts.bind();
        defer ts.deinit();
        try ts.surface.fillAll(.{ .char = .{ .grapheme = "#", .width = 1 } });
        var child = ts.surface.child(.{ .col = 1, .row = 1, .width = 4, .height = 1 });
        const pos: Position = .{ .col = case.col, .row = 0 };
        const result = switch (case.api) {
            .borrow => child.borrowTextAt(pos, case.str, .{ .bold = true }),
            .copy => try child.textAt(pos, case.str, .{ .bold = true }),
            .format => try child.printAt(pos, .{ .bold = true }, "{s}", .{case.str}),
        };
        try std.testing.expectEqual(PrintResult{ .col = case.end, .row = 0, .overflow = case.overflow }, result);
        for (0..3) |row| {
            for (0..6) |col| {
                const expected = if (row == 1 and col >= 1 and col <= 4) case.cells[col - 1] else "#";
                const cell = ts.surface.readCell(.{ .col = @intCast(col), .row = @intCast(row) }).?;
                try std.testing.expectEqualStrings(expected, cell.char.grapheme);
                try std.testing.expectEqual(!std.mem.eql(u8, expected, "#"), cell.style.bold);
                if (cell.style.bold) try std.testing.expect(cell.char.width <= 5 - col);
            }
        }
    }
}

test "Surface.copyText copies text into the frame allocator" {
    var ts = try testSurface(4, 2);
    ts.bind();
    defer ts.deinit();

    var buf: [4]u8 = .{ 'a', 'b', 'c', 'd' };
    const copied = try ts.surface.copyText(buf[0..]);
    buf[0] = 'z';

    try std.testing.expectEqualStrings("abcd", copied);
}

test "Surface.textAt copies and prints dynamic text" {
    var ts = try testSurface(8, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 1, .row = 0 };

    var buf: [4]u8 = .{ 't', 'e', 's', 't' };
    const result = try ts.surface.textAt(pos, buf[0..], .{ .bold = true });
    buf[0] = 'x';

    try std.testing.expectEqual(@as(u16, 5), result.col);
    try std.testing.expectEqual(@as(u16, 0), result.row);
    try std.testing.expect(!result.overflow);

    const first = ts.surface.readCell(pos).?;
    try std.testing.expectEqualStrings("t", first.char.grapheme);
    try std.testing.expect(first.style.bold);
}

test "Surface.printAt formats text into the frame allocator" {
    var ts = try testSurface(12, 2);
    ts.bind();
    defer ts.deinit();
    const pos: Position = .{ .col = 0, .row = 0 };

    const result = try ts.surface.printAt(pos, .{ .fg = .{ .index = 3 } }, "line {d}", .{3});

    try std.testing.expectEqual(@as(u16, 6), result.col);
    try std.testing.expectEqual(@as(u16, 0), result.row);
    try std.testing.expect(!result.overflow);

    const l = ts.surface.readCell(pos).?;
    const three = ts.surface.readCell(.{ .col = 5, .row = 0 }).?;
    try std.testing.expectEqualStrings("l", l.char.grapheme);
    try std.testing.expectEqualStrings("3", three.char.grapheme);
    try std.testing.expect(l.style.fg.eql(.{ .index = 3 }));
}

test "Surface.fill and clear affect a rect" {
    var ts = try testSurface(3, 3);
    ts.bind();
    defer ts.deinit();

    try ts.surface.fill(.{ .col = 1, .row = 1, .width = 2, .height = 2 }, .{
        .char = .{ .grapheme = "#", .width = 1 },
        .style = .{ .dim = true },
    });

    const outside = ts.surface.readCell(.{ .col = 0, .row = 0 }).?;
    const inside = ts.surface.readCell(.{ .col = 2, .row = 2 }).?;
    try std.testing.expectEqualStrings(" ", outside.char.grapheme);
    try std.testing.expectEqualStrings("#", inside.char.grapheme);
    try std.testing.expect(inside.style.dim);

    ts.surface.clear(.{ .col = 1, .row = 1, .width = 2, .height = 2 });

    const cleared = ts.surface.readCell(.{ .col = 2, .row = 2 }).?;
    try std.testing.expectEqualStrings(" ", cleared.char.grapheme);
    try std.testing.expect(!cleared.style.dim);

    const cleared_raw = ts.screen.readCell(2, 2).?;
    try std.testing.expect(cleared_raw.default);
}

test "Surface.child returns a clipped child surface" {
    var ts = try testSurface(4, 3);
    ts.bind();
    defer ts.deinit();

    var child = ts.surface.child(.{ .col = 1, .row = 1, .width = 2, .height = 1 });

    const child_size = child.size();
    try std.testing.expectEqual(@as(u16, 2), child_size.width);
    try std.testing.expectEqual(@as(u16, 1), child_size.height);
    try std.testing.expectEqual(ts.surface.frameAllocator().ptr, child.frameAllocator().ptr);

    try child.writeCell(.{ .col = 0, .row = 0 }, .{ .char = .{ .grapheme = "a", .width = 1 } });
    try child.writeCell(.{ .col = 1, .row = 0 }, .{ .char = .{ .grapheme = "b", .width = 1 } });
    try child.writeCell(.{ .col = 2, .row = 0 }, .{ .char = .{ .grapheme = "x", .width = 1 } });

    const outside = ts.surface.readCell(.{ .col = 0, .row = 1 }).?;
    const a = ts.surface.readCell(.{ .col = 1, .row = 1 }).?;
    const b = ts.surface.readCell(.{ .col = 2, .row = 1 }).?;
    const clipped = ts.surface.readCell(.{ .col = 3, .row = 1 }).?;

    try std.testing.expectEqualStrings(" ", outside.char.grapheme);
    try std.testing.expectEqualStrings("a", a.char.grapheme);
    try std.testing.expectEqualStrings("b", b.char.grapheme);
    try std.testing.expectEqualStrings(" ", clipped.char.grapheme);
}

test "Surface.child preserves terminal image registry reference" {
    var ts = try testSurface(4, 3);
    ts.bind();
    defer ts.deinit();

    var registry: terminal_image.Registry = .{};
    defer registry.deinit(std.testing.allocator);
    ts.surface.image_registry = &registry;

    const child = ts.surface.child(.{ .col = 1, .row = 1, .width = 2, .height = 1 });

    try std.testing.expect(child.image_registry != null);
    try std.testing.expectEqual(&registry, child.image_registry.?);
}

test "Surface.drawTerminalImage reports missing registry" {
    var ts = try testSurface(4, 3);
    ts.bind();
    defer ts.deinit();

    try std.testing.expectError(
        error.TerminalImageRegistryUnavailable,
        ts.surface.drawTerminalImage(.{ .id = 1, .generation = 1 }, .{}),
    );
}

test "Surface.child clamps rect to parent bounds" {
    var ts = try testSurface(4, 3);
    ts.bind();
    defer ts.deinit();

    var child = ts.surface.child(.{ .col = 3, .row = 2, .width = 5, .height = 5 });

    const child_size = child.size();
    try std.testing.expectEqual(@as(u16, 1), child_size.width);
    try std.testing.expectEqual(@as(u16, 1), child_size.height);

    try child.fillAll(.{ .char = .{ .grapheme = "x", .width = 1 } });

    const outside = ts.surface.readCell(.{ .col = 2, .row = 2 }).?;
    const inside = ts.surface.readCell(.{ .col = 3, .row = 2 }).?;

    try std.testing.expectEqualStrings(" ", outside.char.grapheme);
    try std.testing.expectEqualStrings("x", inside.char.grapheme);
}

test "Surface.scroll affects only the requested rect" {
    var ts = try testSurface(4, 4);
    ts.bind();
    defer ts.deinit();
    const surface = &ts.surface;

    try surface.writeCell(.{ .col = 1, .row = 1 }, .{ .char = .{ .grapheme = "a", .width = 1 } });
    try surface.writeCell(.{ .col = 1, .row = 2 }, .{ .char = .{ .grapheme = "b", .width = 1 } });
    try surface.writeCell(.{ .col = 1, .row = 3 }, .{ .char = .{ .grapheme = "c", .width = 1 } });
    try surface.writeCell(.{ .col = 0, .row = 2 }, .{ .char = .{ .grapheme = "x", .width = 1 } });

    surface.scroll(.{ .col = 1, .row = 1, .width = 2, .height = 3 }, 1);

    const unchanged = surface.readCell(.{ .col = 0, .row = 2 }).?;
    const row1 = surface.readCell(.{ .col = 1, .row = 1 }).?;
    const row2 = surface.readCell(.{ .col = 1, .row = 2 }).?;
    const row3 = surface.readCell(.{ .col = 1, .row = 3 }).?;

    try std.testing.expectEqualStrings("x", unchanged.char.grapheme);
    try std.testing.expectEqualStrings("b", row1.char.grapheme);
    try std.testing.expectEqualStrings("c", row2.char.grapheme);
    try std.testing.expectEqualStrings(" ", row3.char.grapheme);
}

test "Surface.scroll preserves backend cell metadata" {
    var ts = try testSurface(4, 4);
    ts.bind();
    defer ts.deinit();

    ts.screen.writeCell(1, 2, .{
        .char = .{ .grapheme = "i", .width = 1 },
        .image = .{ .img_id = 42, .options = .{} },
    });

    ts.surface.scroll(.{ .col = 1, .row = 1, .width = 2, .height = 2 }, 1);

    const moved = ts.screen.readCell(1, 1).?;
    try std.testing.expect(moved.image != null);
    try std.testing.expectEqual(@as(u32, 42), moved.image.?.img_id);
}

test "Surface.scroll clears rect when rows reaches height" {
    var ts = try testSurface(4, 4);
    ts.bind();
    defer ts.deinit();
    const surface = &ts.surface;

    try surface.writeCell(.{ .col = 1, .row = 1 }, .{ .char = .{ .grapheme = "a", .width = 1 } });
    try surface.writeCell(.{ .col = 1, .row = 2 }, .{ .char = .{ .grapheme = "b", .width = 1 } });
    try surface.writeCell(.{ .col = 0, .row = 2 }, .{ .char = .{ .grapheme = "x", .width = 1 } });

    surface.scroll(.{ .col = 1, .row = 1, .width = 2, .height = 2 }, 2);

    const unchanged = surface.readCell(.{ .col = 0, .row = 2 }).?;
    const cleared_top = surface.readCell(.{ .col = 1, .row = 1 }).?;
    const cleared_bottom = surface.readCell(.{ .col = 1, .row = 2 }).?;

    try std.testing.expectEqualStrings("x", unchanged.char.grapheme);
    try std.testing.expectEqualStrings(" ", cleared_top.char.grapheme);
    try std.testing.expectEqualStrings(" ", cleared_bottom.char.grapheme);

    const cleared_raw = ts.screen.readCell(1, 1).?;
    try std.testing.expect(cleared_raw.default);
}

test "Surface cursor APIs update screen cursor state" {
    var ts = try testSurface(4, 3);
    ts.bind();
    defer ts.deinit();

    ts.surface.showCursor(.{ .col = 2, .row = 1 });
    try std.testing.expect(ts.screen.cursor_vis);
    try std.testing.expectEqual(@as(u16, 2), ts.screen.cursor.col);
    try std.testing.expectEqual(@as(u16, 1), ts.screen.cursor.row);

    ts.surface.setCursorShape(.beam);
    try std.testing.expectEqual(vaxis.Cell.CursorShape.beam, ts.screen.cursor_shape);

    ts.surface.hideCursor();
    try std.testing.expect(!ts.screen.cursor_vis);
}

test "Surface.fillAll and clearAll affect the whole surface" {
    var ts = try testSurface(2, 2);
    ts.bind();
    defer ts.deinit();

    try ts.surface.fillAll(.{
        .char = .{ .grapheme = "#", .width = 1 },
        .style = .{ .dim = true },
    });

    const filled = ts.surface.readCell(.{ .col = 1, .row = 1 }).?;
    try std.testing.expectEqualStrings("#", filled.char.grapheme);
    try std.testing.expect(filled.style.dim);

    ts.surface.clearAll();

    const cleared = ts.surface.readCell(.{ .col = 1, .row = 1 }).?;
    try std.testing.expectEqualStrings(" ", cleared.char.grapheme);
    try std.testing.expect(!cleared.style.dim);

    const cleared_raw = ts.screen.readCell(1, 1).?;
    try std.testing.expect(cleared_raw.default);
}
