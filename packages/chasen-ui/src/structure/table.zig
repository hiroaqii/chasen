const std = @import("std");
const chasen = @import("chasen");
const layout = @import("../layout.zig");

/// A small display-only table component.
///
/// `Table` borrows column definitions and row cell text. It draws fixed-width
/// columns into a clipped region, but it does not own sorting, selection,
/// scrolling, column resizing, or data loading. Applications prepare the rows
/// they want to show and decide what each cell means.
pub const Table = struct {
    /// Table grid style.
    pub const Grid = enum {
        /// Draw cells only, without header separator or borders.
        none,
        /// Draw the current lightweight style: cells plus optional header separator.
        minimal,
        /// Draw spreadsheet-like outer borders, column separators, and row separators.
        full,
    };

    /// Glyphs used when `ViewOptions.grid` is `.full`.
    ///
    /// Glyphs are expected to occupy one terminal cell.
    pub const GridStyle = struct {
        top_left: []const u8 = "+",
        top: []const u8 = "-",
        top_join: []const u8 = "+",
        top_right: []const u8 = "+",
        left: []const u8 = "|",
        join: []const u8 = "+",
        right: []const u8 = "|",
        bottom_left: []const u8 = "+",
        bottom: []const u8 = "-",
        bottom_join: []const u8 = "+",
        bottom_right: []const u8 = "+",
        vertical: []const u8 = "|",
        horizontal: []const u8 = "-",

        pub const ascii: GridStyle = .{};
        pub const rounded: GridStyle = .{
            .top_left = "╭",
            .top = "─",
            .top_join = "┬",
            .top_right = "╮",
            .left = "│",
            .join = "┼",
            .right = "│",
            .bottom_left = "╰",
            .bottom = "─",
            .bottom_join = "┴",
            .bottom_right = "╯",
            .vertical = "│",
            .horizontal = "─",
        };
    };

    /// One table column.
    pub const Column = struct {
        /// Header label borrowed by the component.
        header: []const u8,
        /// Fixed column width in terminal cells.
        width: u16,
        /// Alignment used for header and cell text.
        alignment: layout.HorizontalAlign = .left,
        /// Optional style override for this column's body cells.
        cell_style: ?chasen.TextStyle = null,
    };

    /// One borrowed row. Missing cells are rendered as empty strings.
    pub const Row = []const []const u8;

    /// Horizontal padding inside a fixed-width table cell.
    pub const CellPadding = struct {
        left: u16 = 0,
        right: u16 = 0,
    };

    /// Initial values used when constructing a `Table`.
    pub const Options = struct {
        /// Column definitions borrowed by the component for its lifetime.
        columns: []const Column = &.{},
        /// Row cells borrowed by the component for its lifetime.
        rows: []const Row = &.{},
    };

    /// Rendering options for `Table.view`.
    pub const ViewOptions = struct {
        /// Spaces between columns.
        column_gap: u16 = 2,
        /// Grid chrome drawn around and between table cells.
        grid: Grid = .minimal,
        /// Glyphs used for `.full` grid chrome.
        grid_style: GridStyle = .ascii,
        /// Whether to draw the header row.
        show_header: bool = true,
        /// Whether to draw a separator row after the header.
        show_separator: bool = true,
        /// Whether `.full` grid mode draws separator rows between body rows.
        body_separators: bool = true,
        /// Style used for header text.
        header_style: chasen.TextStyle = .{ .bold = true },
        /// Style used for separator glyphs.
        separator_style: chasen.TextStyle = .{ .dim = true },
        /// Style used for body cell text.
        cell_style: chasen.TextStyle = .{},
        /// Left/right padding inside header and body cells.
        cell_padding: CellPadding = .{},
    };

    /// Rendered-row slice for partial table drawing.
    ///
    /// `skip_rows` and `max_rows` count rendered terminal rows, including table
    /// chrome such as full-grid borders, headers, and separators. This matches
    /// `BlockViewport` row units.
    pub const ViewSlice = struct {
        /// Number of rendered table rows to skip before drawing.
        skip_rows: usize = 0,
        /// Maximum rendered table rows to draw. `null` means no explicit limit.
        max_rows: ?usize = null,
    };

    /// Column definitions borrowed by the component.
    columns: []const Column = &.{},
    /// Row cells borrowed by the component.
    rows: []const Row = &.{},

    /// Create a table.
    pub fn init(opts: Options) Table {
        return .{
            .columns = opts.columns,
            .rows = opts.rows,
        };
    }

    /// Return the table's natural display width before parent clipping.
    pub fn naturalWidth(self: *const Table, column_gap: u16) u16 {
        return columnsWidth(self.columns, column_gap);
    }

    /// Return the table's natural display width for a grid mode.
    pub fn naturalWidthFor(self: *const Table, column_gap: u16, grid: Grid) u16 {
        return switch (grid) {
            .none, .minimal => columnsWidth(self.columns, column_gap),
            .full => fullGridWidth(self.columns),
        };
    }

    /// Return the body-row capacity for the default minimal grid.
    pub fn visibleRowCapacity(self: *const Table, height: u16, show_header: bool, show_separator: bool) usize {
        return self.visibleRowCapacityFor(height, show_header, show_separator, .minimal);
    }

    /// Return how many body rows can be drawn for a grid mode.
    ///
    /// This scalar helper keeps the original API shape. For `.full` grids,
    /// `show_separator` is treated as both the header separator and body-row
    /// separator setting. Use `visibleRowCapacityForOptions` when the table
    /// view uses `ViewOptions.body_separators`.
    pub fn visibleRowCapacityFor(self: *const Table, height: u16, show_header: bool, show_separator: bool, grid: Grid) usize {
        return self.visibleRowCapacityForOptions(height, .{
            .grid = grid,
            .show_header = show_header,
            .show_separator = show_separator,
            .body_separators = show_separator,
        });
    }

    /// Return how many body rows fit at this height, independent of the number
    /// of rows supplied. A final visible body row can fill the last screen row.
    pub fn visibleRowCapacityForOptions(self: *const Table, height: u16, opts: ViewOptions) usize {
        _ = self;
        const body_space: usize = height -| rowsBeforeBody(opts);
        // Full grids draw a body row before each separator or bottom border.
        if (opts.grid == .full and opts.body_separators) return (body_space + 1) / 2;
        return body_space;
    }

    /// Draw the table into the provided clipped surface region.
    pub fn view(self: *const Table, surface: *chasen.Surface, opts: ViewOptions) void {
        self.viewSlice(surface, opts, .{});
    }

    /// Draw a rendered-row slice of the table into the provided clipped region.
    pub fn viewSlice(self: *const Table, surface: *chasen.Surface, opts: ViewOptions, slice: ViewSlice) void {
        const size = surface.size();
        const width = size.width;
        const height = size.height;
        if (width == 0 or height == 0 or self.columns.len == 0) return;

        if (opts.grid == .full) {
            drawFullGrid(surface, self.columns, self.rows, opts, slice, width, height);
            return;
        }

        var sink = RowSliceSink.init(slice, height);
        if (opts.show_header) {
            if (sink.nextRow()) |row| drawHeader(surface, row, self.columns, opts.column_gap, opts.header_style, opts.cell_padding, width);
            if (sink.done()) return;
        }

        if (hasHeaderSeparator(opts)) {
            if (sink.nextRow()) |row| drawSeparator(surface, row, self.columns, opts.column_gap, opts.separator_style, width);
            if (sink.done()) return;
        }

        for (self.rows) |cells| {
            if (sink.nextRow()) |row| drawRow(surface, row, self.columns, cells, opts.column_gap, opts.cell_style, opts.cell_padding, width);
            if (sink.done()) break;
        }
    }

    /// Return the number of rendered terminal rows for these view options.
    pub fn renderedRowCountForOptions(self: *const Table, opts: ViewOptions) usize {
        const rows = rowsBeforeBody(opts) + self.rows.len;
        if (opts.grid != .full) return rows;
        const separators = if (opts.body_separators) self.rows.len -| 1 else 0;
        return rows + separators + 1; // bottom border
    }
};

const RowSliceSink = struct {
    skip_rows: usize,
    max_rows: usize,
    source_row: usize = 0,
    drawn_rows: u16 = 0,
    surface_height: u16,

    fn init(slice: Table.ViewSlice, surface_height: u16) RowSliceSink {
        const max_rows = slice.max_rows orelse std.math.maxInt(usize);
        return .{
            .skip_rows = slice.skip_rows,
            .max_rows = max_rows,
            .surface_height = surface_height,
        };
    }

    fn nextRow(self: *RowSliceSink) ?u16 {
        defer self.source_row += 1;
        if (self.source_row < self.skip_rows) return null;
        if (self.drawn_rows >= self.surface_height) return null;
        if (@as(usize, self.drawn_rows) >= self.max_rows) return null;

        const row = self.drawn_rows;
        self.drawn_rows += 1;
        return row;
    }

    fn done(self: *const RowSliceSink) bool {
        return self.drawn_rows >= self.surface_height or @as(usize, self.drawn_rows) >= self.max_rows;
    }
};

fn columnsWidth(columns: []const Table.Column, column_gap: u16) u16 {
    var width: u16 = 0;
    for (columns, 0..) |column, i| {
        if (i > 0) width +|= column_gap;
        width +|= column.width;
    }
    return width;
}

fn fullGridWidth(columns: []const Table.Column) u16 {
    var width: u16 = 1;
    for (columns) |column| {
        width +|= column.width;
        width +|= 1;
    }
    return width;
}

fn hasHeaderSeparator(opts: Table.ViewOptions) bool {
    return opts.show_header and opts.show_separator and opts.grid != .none;
}

fn rowsBeforeBody(opts: Table.ViewOptions) u16 {
    var rows: u16 = @intFromBool(opts.grid == .full); // top border
    if (opts.show_header) rows += 1;
    if (hasHeaderSeparator(opts)) rows += 1;
    return rows;
}

fn drawFullGrid(
    surface: *chasen.Surface,
    columns: []const Table.Column,
    rows: []const Table.Row,
    opts: Table.ViewOptions,
    slice: Table.ViewSlice,
    max_width: u16,
    max_height: u16,
) void {
    if (max_width == 0 or max_height == 0) return;

    var sink = RowSliceSink.init(slice, max_height);
    if (sink.nextRow()) |row| drawGridLine(surface, row, columns, opts.grid_style, .top, opts.separator_style, max_width);
    if (sink.done()) return;

    if (opts.show_header) {
        if (sink.nextRow()) |row| drawGridContentRow(surface, row, columns, null, opts.grid_style, opts.separator_style, opts.header_style, opts.cell_padding, max_width);
        if (sink.done()) return;
        if (hasHeaderSeparator(opts)) {
            if (sink.nextRow()) |row| drawGridLine(surface, row, columns, opts.grid_style, .middle, opts.separator_style, max_width);
            if (sink.done()) return;
        }
    }

    for (rows, 0..) |cells, i| {
        if (sink.nextRow()) |row| drawGridContentRow(surface, row, columns, cells, opts.grid_style, opts.separator_style, opts.cell_style, opts.cell_padding, max_width);
        if (sink.done()) return;
        if (i + 1 == rows.len) {
            if (sink.nextRow()) |row| drawGridLine(surface, row, columns, opts.grid_style, .bottom, opts.separator_style, max_width);
            if (sink.done()) return;
        } else if (opts.body_separators) {
            if (sink.nextRow()) |row| drawGridLine(surface, row, columns, opts.grid_style, .middle, opts.separator_style, max_width);
            if (sink.done()) return;
        }
    }

    if (rows.len == 0) {
        if (sink.nextRow()) |row| drawGridLine(surface, row, columns, opts.grid_style, .bottom, opts.separator_style, max_width);
    }
}

const GridLineKind = enum {
    top,
    middle,
    bottom,
};

fn drawGridLine(
    surface: *chasen.Surface,
    row: u16,
    columns: []const Table.Column,
    style: Table.GridStyle,
    kind: GridLineKind,
    text_style: chasen.TextStyle,
    max_width: u16,
) void {
    var cursor: u16 = 0;
    drawGridGlyph(surface, &cursor, row, gridLeftGlyph(style, kind), text_style, max_width);
    for (columns, 0..) |column, i| {
        drawRepeatedGlyph(surface, &cursor, row, style.horizontal, column.width, text_style, max_width);
        const is_last = i + 1 == columns.len;
        drawGridGlyph(surface, &cursor, row, if (is_last) gridRightGlyph(style, kind) else gridJoinGlyph(style, kind), text_style, max_width);
    }
}

fn drawGridContentRow(
    surface: *chasen.Surface,
    row: u16,
    columns: []const Table.Column,
    maybe_cells: ?Table.Row,
    grid_style: Table.GridStyle,
    grid_text_style: chasen.TextStyle,
    default_text_style: chasen.TextStyle,
    padding: Table.CellPadding,
    max_width: u16,
) void {
    var cursor: u16 = 0;
    drawGridGlyph(surface, &cursor, row, grid_style.vertical, grid_text_style, max_width);
    for (columns, 0..) |column, i| {
        if (cursor >= max_width) return;

        const remaining = max_width - cursor;
        const width = @min(column.width, remaining);
        if (width > 0) {
            const text = if (maybe_cells) |cells| cellText(cells, i) else column.header;
            const style = if (maybe_cells != null) column.cell_style orelse default_text_style else default_text_style;
            drawCell(surface, cursor, row, width, text, column.alignment, style, padding);
        }
        cursor +|= column.width;
        drawGridGlyph(surface, &cursor, row, grid_style.vertical, grid_text_style, max_width);
    }
}

fn gridLeftGlyph(style: Table.GridStyle, kind: GridLineKind) []const u8 {
    return switch (kind) {
        .top => style.top_left,
        .middle => style.left,
        .bottom => style.bottom_left,
    };
}

fn gridJoinGlyph(style: Table.GridStyle, kind: GridLineKind) []const u8 {
    return switch (kind) {
        .top => style.top_join,
        .middle => style.join,
        .bottom => style.bottom_join,
    };
}

fn gridRightGlyph(style: Table.GridStyle, kind: GridLineKind) []const u8 {
    return switch (kind) {
        .top => style.top_right,
        .middle => style.right,
        .bottom => style.bottom_right,
    };
}

fn drawGridGlyph(surface: *chasen.Surface, cursor: *u16, row: u16, glyph: []const u8, style: chasen.TextStyle, max_width: u16) void {
    if (cursor.* >= max_width) return;
    _ = surface.borrowTextAt(.{ .col = cursor.*, .row = row }, glyph, style);
    cursor.* +|= 1;
}

fn drawRepeatedGlyph(surface: *chasen.Surface, cursor: *u16, row: u16, glyph: []const u8, count: u16, style: chasen.TextStyle, max_width: u16) void {
    var index: u16 = 0;
    while (index < count and cursor.* < max_width) : (index += 1) {
        _ = surface.borrowTextAt(.{ .col = cursor.*, .row = row }, glyph, style);
        cursor.* +|= 1;
    }
}

fn drawHeader(
    surface: *chasen.Surface,
    row: u16,
    columns: []const Table.Column,
    column_gap: u16,
    style: chasen.TextStyle,
    padding: Table.CellPadding,
    max_width: u16,
) void {
    var cursor: u16 = 0;
    for (columns, 0..) |column, i| {
        if (i > 0) cursor +|= column_gap;
        if (cursor >= max_width) return;

        const remaining = max_width - cursor;
        const width = @min(column.width, remaining);
        if (width > 0) {
            drawCell(surface, cursor, row, width, column.header, column.alignment, style, padding);
        }
        cursor +|= column.width;
    }
}

fn drawRow(
    surface: *chasen.Surface,
    row: u16,
    columns: []const Table.Column,
    cells: Table.Row,
    column_gap: u16,
    style: chasen.TextStyle,
    padding: Table.CellPadding,
    max_width: u16,
) void {
    var cursor: u16 = 0;
    for (columns, 0..) |column, i| {
        if (i > 0) cursor +|= column_gap;
        if (cursor >= max_width) return;

        const remaining = max_width - cursor;
        const width = @min(column.width, remaining);
        if (width > 0) {
            drawCell(surface, cursor, row, width, cellText(cells, i), column.alignment, column.cell_style orelse style, padding);
        }
        cursor +|= column.width;
    }
}

fn drawSeparator(
    surface: *chasen.Surface,
    row: u16,
    columns: []const Table.Column,
    column_gap: u16,
    style: chasen.TextStyle,
    max_width: u16,
) void {
    var cursor: u16 = 0;
    for (columns, 0..) |column, i| {
        if (i > 0) cursor +|= column_gap;
        if (cursor >= max_width) return;

        const remaining = max_width - cursor;
        const width = @min(column.width, remaining);
        var col: u16 = 0;
        while (col < width) : (col += 1) {
            _ = surface.borrowTextAt(.{ .col = cursor + col, .row = row }, "-", style);
        }
        cursor +|= column.width;
    }
}

fn drawCell(
    surface: *chasen.Surface,
    col: u16,
    row: u16,
    width: u16,
    text: []const u8,
    alignment: layout.HorizontalAlign,
    style: chasen.TextStyle,
    padding: Table.CellPadding,
) void {
    const left = @min(padding.left, width);
    const right = @min(padding.right, width - left);
    const text_width = width - left - right;

    fillCellRange(surface, col, row, left, style);
    fillCellRange(surface, col + left + text_width, row, right, style);

    if (text_width == 0) return;

    var child = surface.child(.{
        .col = col + left,
        .row = row,
        .width = text_width,
        .height = 1,
    });
    const drawn_width = chasen.text.displayWidth(text);
    const offset = layout.horizontalOffset(text_width, drawn_width, alignment);
    _ = child.borrowTextAt(.{ .col = offset, .row = 0 }, text, style);
}

fn fillCellRange(surface: *chasen.Surface, col: u16, row: u16, width: u16, style: chasen.TextStyle) void {
    var offset: u16 = 0;
    while (offset < width) : (offset += 1) {
        _ = surface.borrowTextAt(.{ .col = col + offset, .row = row }, " ", style);
    }
}

fn cellText(cells: Table.Row, index: usize) []const u8 {
    if (index >= cells.len) return "";
    return cells[index];
}

test "Table initializes from options" {
    const columns = [_]Table.Column{
        .{ .header = "Name", .width = 12 },
        .{ .header = "Score", .width = 5, .alignment = .right },
    };
    const rows = [_]Table.Row{
        &.{ "Catan", "7.1" },
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    try std.testing.expectEqual(@as(usize, 2), table.columns.len);
    try std.testing.expectEqual(@as(usize, 1), table.rows.len);
}

test "Table naturalWidth includes gaps" {
    const columns = [_]Table.Column{
        .{ .header = "A", .width = 3 },
        .{ .header = "B", .width = 4 },
        .{ .header = "C", .width = 5 },
    };
    const table = Table.init(.{ .columns = &columns });

    try std.testing.expectEqual(@as(u16, 16), table.naturalWidth(2));
}

test "Table naturalWidthFor supports full grid chrome" {
    const columns = [_]Table.Column{
        .{ .header = "A", .width = 3 },
        .{ .header = "B", .width = 4 },
    };
    const table = Table.init(.{ .columns = &columns });

    try std.testing.expectEqual(@as(u16, 10), table.naturalWidthFor(2, .full));
    try std.testing.expectEqual(@as(u16, 9), table.naturalWidthFor(2, .minimal));
    try std.testing.expectEqual(@as(u16, 7), table.naturalWidthFor(0, .none));
}

test "Table natural widths saturate near u16 maximum" {
    const columns = [_]Table.Column{
        .{ .header = "A", .width = std.math.maxInt(u16) },
        .{ .header = "B", .width = std.math.maxInt(u16) },
    };
    const table = Table.init(.{ .columns = &columns });

    try std.testing.expectEqual(std.math.maxInt(u16), table.naturalWidth(1));
    try std.testing.expectEqual(std.math.maxInt(u16), table.naturalWidthFor(1, .full));
}

test "Table visibleRowCapacity reserves header rows" {
    const table = Table.init(.{});

    try std.testing.expectEqual(@as(usize, 3), table.visibleRowCapacity(5, true, true));
    try std.testing.expectEqual(@as(usize, 4), table.visibleRowCapacity(5, true, false));
    try std.testing.expectEqual(@as(usize, 5), table.visibleRowCapacity(5, false, true));
    try std.testing.expectEqual(@as(usize, 0), table.visibleRowCapacity(1, true, true));
}

test "Table visibleRowCapacityFor accounts for full grid lines" {
    const table = Table.init(.{});

    try std.testing.expectEqual(@as(usize, 2), table.visibleRowCapacityFor(7, true, true, .full));
    try std.testing.expectEqual(@as(usize, 5), table.visibleRowCapacityFor(7, true, false, .full));
    try std.testing.expectEqual(@as(usize, 3), table.visibleRowCapacityFor(7, false, true, .full));
    try std.testing.expectEqual(@as(usize, 6), table.visibleRowCapacityFor(7, false, false, .full));
    try std.testing.expectEqual(@as(usize, 5), table.visibleRowCapacityFor(7, true, true, .minimal));
}

test "Table visibleRowCapacityForOptions accounts for body separators" {
    const table = Table.init(.{});

    try std.testing.expectEqual(@as(usize, 2), table.visibleRowCapacityForOptions(7, .{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = true,
    }));
    try std.testing.expectEqual(@as(usize, 4), table.visibleRowCapacityForOptions(7, .{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = false,
    }));
    try std.testing.expectEqual(@as(usize, 5), table.visibleRowCapacityForOptions(7, .{
        .grid = .minimal,
        .show_header = true,
        .show_separator = true,
        .body_separators = false,
    }));
    const max_height = std.math.maxInt(u16);
    try std.testing.expectEqual(max_height - 1, table.visibleRowCapacityFor(max_height, true, true, .none));
    try std.testing.expectEqual(max_height / 2, table.visibleRowCapacityForOptions(max_height, .{
        .grid = .full,
        .show_separator = false,
        .body_separators = true,
    }));
}

test "Table capacity matches the body rows drawn at each clipped height" {
    const flags = [_]bool{ false, true };
    for ([_]Table.Grid{ .none, .minimal, .full }) |grid| {
        for (flags) |header| {
            for (flags) |separator| {
                for (flags) |body_separators| {
                    try expectTableCapacity(.{
                        .grid = grid,
                        .show_header = header,
                        .show_separator = separator,
                        .body_separators = body_separators,
                    });
                }
            }
        }
    }
}

fn expectTableCapacity(opts: Table.ViewOptions) !void {
    const columns = [_]Table.Column{.{ .header = "H", .width = 1 }};
    const rows: [10]Table.Row = @splat(&.{"B"});
    const col: u16 = if (opts.grid == .full) 1 else 0;
    for (0..rows.len + 1) |h| {
        const height: u16 = @intCast(h);
        var ts: chasen.testing.TestSurface = undefined;
        try ts.init(3, height);
        defer ts.deinit();

        for ([_]usize{ 0, 1, rows.len }) |count| {
            ts.screen.clear();
            const table = Table.init(.{ .columns = &columns, .rows = rows[0..count] });
            table.view(&ts.surface, opts);
            var body_rows: usize = 0;
            var rendered_rows: usize = 0;
            for (0..height) |row| {
                const cell = ts.cellText(.{ .col = col, .row = @intCast(row) });
                if (std.mem.eql(u8, cell, "B")) body_rows += 1;
                if (!std.mem.eql(u8, cell, " ")) rendered_rows += 1;
            }
            const capacity = table.visibleRowCapacityForOptions(height, opts);
            try std.testing.expectEqual(@min(capacity, count), body_rows);
            try std.testing.expectEqual(@min(height, table.renderedRowCountForOptions(opts)), rendered_rows);
            if (opts.body_separators == opts.show_separator) {
                const scalar = table.visibleRowCapacityFor(height, opts.show_header, opts.show_separator, opts.grid);
                try std.testing.expectEqual(capacity, scalar);
            }
            if (opts.grid == .minimal) {
                const minimal = table.visibleRowCapacity(height, opts.show_header, opts.show_separator);
                try std.testing.expectEqual(capacity, minimal);
            }
        }
    }
}

test "Table renderedRowCountForOptions accounts for full grid chrome" {
    const rows = [_]Table.Row{
        &.{"one"},
        &.{"two"},
    };
    const table = Table.init(.{ .rows = &rows });

    try std.testing.expectEqual(@as(usize, 7), table.renderedRowCountForOptions(.{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = true,
    }));
    try std.testing.expectEqual(@as(usize, 6), table.renderedRowCountForOptions(.{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = false,
    }));
    try std.testing.expectEqual(@as(usize, 4), table.renderedRowCountForOptions(.{
        .grid = .minimal,
        .show_header = true,
        .show_separator = true,
    }));
}

test "Table viewSlice skips rendered rows in full grid" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 2);
    defer ts.deinit();

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 3 },
    };
    const rows = [_]Table.Row{
        &.{"one"},
        &.{"two"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.viewSlice(&ts.surface, .{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = false,
    }, .{
        .skip_rows = 3,
        .max_rows = 2,
    });

    try ts.expectCellText(.{ .col = 1, .row = 0 }, "o");
    try ts.expectCellText(.{ .col = 1, .row = 1 }, "t");
}

test "Table viewSlice draws real bottom border only when visible" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 2);
    defer ts.deinit();

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 3 },
    };
    const rows = [_]Table.Row{
        &.{"one"},
        &.{"two"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.viewSlice(&ts.surface, .{
        .grid = .full,
        .show_header = true,
        .show_separator = true,
        .body_separators = false,
    }, .{
        .skip_rows = 4,
        .max_rows = 2,
    });

    try ts.expectCellText(.{ .col = 1, .row = 0 }, "t");
    try ts.expectCellText(.{ .col = 0, .row = 1 }, "+");
}

test "Table column cell_style overrides body cell style" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(16, 3);
    defer ts.deinit();

    const accent = chasen.Color{ .rgb = .{ 203, 166, 247 } };
    const columns = [_]Table.Column{
        .{ .header = "A", .width = 3 },
        .{ .header = "B", .width = 3, .cell_style = .{ .fg = accent } },
    };
    const rows = [_]Table.Row{
        &.{ "one", "two" },
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
        .cell_style = .{},
    });

    try std.testing.expect(!ts.surface.readCell(.{ .col = 0, .row = 0 }).?.style.fg.eql(accent));
    try std.testing.expect(ts.surface.readCell(.{ .col = 5, .row = 0 }).?.style.fg.eql(accent));
}

test "Table cell_padding draws header and body padding with their styles" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 4);
    defer ts.deinit();

    const header_color = chasen.Color{ .rgb = .{ 137, 180, 250 } };
    const body_color = chasen.Color{ .rgb = .{ 166, 227, 161 } };
    const columns = [_]Table.Column{
        .{ .header = "H", .width = 5 },
    };
    const rows = [_]Table.Row{
        &.{"a"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .minimal,
        .header_style = .{ .fg = header_color },
        .cell_style = .{ .fg = body_color },
        .cell_padding = .{ .left = 1, .right = 1 },
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 1, .row = 0 }, "H");
    try ts.expectCellText(.{ .col = 4, .row = 0 }, " ");
    try std.testing.expect(
        ts.surface.readCell(.{ .col = 0, .row = 0 }).?.style.fg.eql(header_color),
    );
    try std.testing.expect(
        ts.surface.readCell(.{ .col = 4, .row = 0 }).?.style.fg.eql(header_color),
    );

    try ts.expectCellText(.{ .col = 0, .row = 2 }, " ");
    try ts.expectCellText(.{ .col = 1, .row = 2 }, "a");
    try ts.expectCellText(.{ .col = 4, .row = 2 }, " ");
    try std.testing.expect(ts.surface.readCell(.{ .col = 0, .row = 2 }).?.style.fg.eql(body_color));
    try std.testing.expect(ts.surface.readCell(.{ .col = 4, .row = 2 }).?.style.fg.eql(body_color));
}

test "Table empty cell_padding does not fill unused cell area" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 2);
    defer ts.deinit();

    const unused: chasen.Position = .{ .col = 3, .row = 0 };
    _ = ts.surface.borrowTextAt(unused, "z", .{});

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 5 },
    };
    const rows = [_]Table.Row{
        &.{"x"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
        .cell_style = .{ .fg = chasen.Color{ .rgb = .{ 166, 227, 161 } } },
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, "x");
    try ts.expectCellText(unused, "z");
    const untouched = ts.surface.readCell(unused).?;
    try std.testing.expect(!untouched.style.fg.eql(chasen.Color{ .rgb = .{ 166, 227, 161 } }));
}

test "Table cell_padding uses column cell_style for padding" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 2);
    defer ts.deinit();

    const accent = chasen.Color{ .rgb = .{ 203, 166, 247 } };
    const columns = [_]Table.Column{
        .{ .header = "A", .width = 5, .cell_style = .{ .fg = accent } },
    };
    const rows = [_]Table.Row{
        &.{"x"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
        .cell_padding = .{ .left = 1, .right = 1 },
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 1, .row = 0 }, "x");
    try ts.expectCellText(.{ .col = 4, .row = 0 }, " ");
    try std.testing.expect(ts.surface.readCell(.{ .col = 0, .row = 0 }).?.style.fg.eql(accent));
    try std.testing.expect(ts.surface.readCell(.{ .col = 4, .row = 0 }).?.style.fg.eql(accent));
}

test "Table cell_padding clips text when padding consumes width" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(4, 2);
    defer ts.deinit();

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 2 },
    };
    const rows = [_]Table.Row{
        &.{"x"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
        .cell_padding = .{ .left = 1, .right = 1 },
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 1, .row = 0 }, " ");
}

test "Table cell_padding aligns text inside padded content width" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(8, 2);
    defer ts.deinit();

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 6, .alignment = .right },
    };
    const rows = [_]Table.Row{
        &.{"x"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
        .cell_padding = .{ .left = 1, .right = 1 },
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 4, .row = 0 }, "x");
    try ts.expectCellText(.{ .col = 5, .row = 0 }, " ");
}

test "Table right-aligns wide text by display width" {
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(6, 1);
    defer ts.deinit();

    const columns = [_]Table.Column{
        .{ .header = "A", .width = 4, .alignment = .right },
    };
    const rows = [_]Table.Row{
        &.{"あ"},
    };
    const table = Table.init(.{ .columns = &columns, .rows = &rows });

    table.view(&ts.surface, .{
        .grid = .none,
        .show_header = false,
    });

    try ts.expectCellText(.{ .col = 0, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 1, .row = 0 }, " ");
    try ts.expectCellText(.{ .col = 2, .row = 0 }, "あ");
}
