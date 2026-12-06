const std = @import("std");
const chasen = @import("chasen");

pub const GraphemeRange = struct {
    start: usize,
    end: usize,
};

/// Result of synchronously applying a terminal event to an input widget.
pub const InputOutcome = enum {
    /// No binding or accepted text. The field is unchanged.
    ignored,
    /// Accepted text or a recognized edit, including movement at a boundary.
    handled,
    /// Enter in a single-line field. The application decides what to submit.
    submit,
};

pub const PasteWhitespace = enum { strip, space };

pub const Content = union(enum) {
    single_line: PasteWhitespace,
    multiline,
    number: NumberRule,
};

pub const NumberRule = enum {
    digits,
    leading_minus,
    blocked,

    pub fn accepts(self: NumberRule, cp: u21, inserted: usize) bool {
        if (self == .blocked) return false;
        if (cp >= '0' and cp <= '9') return true;
        return cp == '-' and self == .leading_minus and inserted == 0;
    }
};

pub fn applyEvent(editor: anytype, event: chasen.Event, content: Content, max_bytes: ?usize) !InputOutcome {
    const available = remainingBytes(max_bytes, editor.value.items.len);
    switch (event) {
        .key_press => |key| {
            const Msg = @TypeOf(editor.*).Msg;
            if (keyCommand(Msg, key)) |msg| {
                if (@hasField(Msg, "submit") and msg == .submit) return .submit;
                try editor.update(msg);
                return .handled;
            }
            const view = keyText(key) orelse return .ignored;
            if (view.bytes.len > available) return .ignored;
            return insert(editor, view, if (content == .number) content else null, available);
        },
        .paste => |bytes| {
            const view = std.unicode.Utf8View.init(bytes) catch return .ignored;
            return insert(editor, view, content, available);
        },
        else => return .ignored,
    }
}

fn keyCommand(comptime Msg: type, key: chasen.Key) ?Msg {
    if (key.matches(chasen.Key.enter, .{})) return if (@hasField(Msg, "submit")) .submit else .insert_newline;
    if (key.matches(chasen.Key.backspace, .{})) return .backspace;
    if (key.matches(chasen.Key.delete, .{})) return .delete;
    if (key.matches(chasen.Key.left, .{})) return .move_left;
    if (key.matches(chasen.Key.right, .{})) return .move_right;
    if (key.matches(chasen.Key.home, .{})) return .home;
    if (key.matches(chasen.Key.end, .{})) return .end;
    if (@hasField(Msg, "move_up") and key.matches(chasen.Key.up, .{})) return .move_up;
    if (@hasField(Msg, "move_down") and key.matches(chasen.Key.down, .{})) return .move_down;
    return null;
}

fn keyText(key: chasen.Key) ?std.unicode.Utf8View {
    if (key.mods.ctrl or key.mods.alt or key.mods.super or key.mods.hyper or key.mods.meta) {
        return null;
    }

    const text = key.text orelse return null;
    if (text.len == 0) return null;
    const view = std.unicode.Utf8View.init(text) catch return null;
    var iter = view.iterator();
    while (iter.nextCodepoint()) |codepoint| {
        if (!isPrintable(codepoint)) return null;
    }
    return view;
}

pub fn isPrintable(codepoint: u21) bool {
    return codepoint >= 0x20 and codepoint != 0x7f and !(codepoint >= 0x80 and codepoint <= 0x9f);
}

pub fn insertCodepoint(editor: anytype, codepoint: u21, max_bytes: ?usize) !void {
    var buf: [4]u8 = undefined;
    const len = try std.unicode.utf8Encode(codepoint, &buf);
    const available = remainingBytes(max_bytes, editor.value.items.len);
    if (len <= available) _ = try insert(editor, .initUnchecked(buf[0..len]), null, available);
}

fn remainingBytes(max_bytes: ?usize, used: usize) usize {
    return (max_bytes orelse std.math.maxInt(usize)) -| used;
}

// Count before opening the gap, so allocation errors leave the value and cursor
// untouched. Both filtered paste and a whole IME key produce one edit.
fn insert(editor: anytype, view: std.unicode.Utf8View, filter: ?Content, available: usize) !InputOutcome {
    const len = if (filter) |content| filteredBytes(view, content, available, null) else view.bytes.len;
    if (len == 0) return .ignored;
    std.debug.assert(len <= available);

    // An application can pass field.text() back as an event. Opening the gap
    // can relocate the allocation or move the source within the same buffer.
    const allocation = editor.value.allocatedSlice();
    const overlaps = allocation.len != 0 and
        @intFromPtr(view.bytes.ptr) < @intFromPtr(allocation.ptr + allocation.len) and
        @intFromPtr(allocation.ptr) < @intFromPtr(view.bytes.ptr + view.bytes.len);
    const copy = if (overlaps) try editor.allocator.dupe(u8, view.bytes) else null;
    defer if (copy) |bytes| editor.allocator.free(bytes);
    const source = copy orelse view.bytes;
    const start = insertionBoundary(editor.value.items, editor.cursor);
    const gap = try editor.value.addManyAt(editor.allocator, start, len);
    if (filter) |content| {
        const written = filteredBytes(.initUnchecked(source), content, available, gap);
        std.debug.assert(written == gap.len);
    } else {
        @memcpy(gap, source);
    }
    editor.cursor = cursorAfterEdit(editor.value.items, start + len);
    return .handled;
}

fn filteredBytes(view: std.unicode.Utf8View, content: Content, available: usize, output: ?[]u8) usize {
    var iter = view.iterator();
    var len: usize = 0;
    while (iter.nextCodepointSlice()) |scalar| {
        const cp = std.unicode.utf8Decode(scalar) catch unreachable;
        const accepted: []const u8 = switch (content) {
            .single_line => |whitespace| switch (cp) {
                '\r', '\n', '\t' => if (whitespace == .space) " " else continue,
                else => if (isPrintable(cp)) scalar else continue,
            },
            .multiline => switch (cp) {
                '\r' => newline: {
                    if (iter.peekCodepoint() == '\n') _ = iter.nextCodepoint();
                    break :newline "\n";
                },
                '\n', '\t' => scalar,
                else => if (isPrintable(cp)) scalar else continue,
            },
            .number => |rule| if (rule.accepts(cp, len)) scalar else continue,
        };
        if (accepted.len > available - len) continue;
        if (output) |dest| @memcpy(dest[len..][0..accepted.len], accepted);
        len += accepted.len;
    }
    return len;
}

pub fn deleteRange(value: *std.ArrayList(u8), range: GraphemeRange) usize {
    value.replaceRangeAssumeCapacity(range.start, range.end - range.start, "");
    return cursorAfterEdit(value.items, range.start);
}

fn cursorAfterEdit(bytes: []const u8, offset: usize) usize {
    std.debug.assert(offset <= bytes.len);
    if (offset == 0 or offset == bytes.len) return offset;
    // If the edit joined both sides, continue after the whole new grapheme.
    return nextGraphemeEnd(bytes, offset - 1);
}

pub fn previousGraphemeStart(bytes: []const u8, index: usize) usize {
    const target = @min(index, bytes.len);
    if (target == 0) return 0;

    var previous: usize = 0;
    var iter = chasen.text.graphemeIterator(bytes);
    while (iter.next()) |grapheme| {
        if (grapheme.start >= target) break;
        const end = grapheme.start + grapheme.len;
        if (end >= target) return grapheme.start;
        previous = grapheme.start;
    }
    return previous;
}

pub fn nextGraphemeEnd(bytes: []const u8, index: usize) usize {
    const target = @min(index, bytes.len);
    if (target >= bytes.len) return bytes.len;

    var iter = chasen.text.graphemeIterator(bytes);
    while (iter.next()) |grapheme| {
        const end = grapheme.start + grapheme.len;
        if (grapheme.start <= target and target < end) return end;
        if (grapheme.start > target) return end;
    }
    return bytes.len;
}

pub fn graphemeBeforeOrContaining(bytes: []const u8, index: usize) GraphemeRange {
    const target = @min(index, bytes.len);
    var previous: GraphemeRange = .{ .start = 0, .end = 0 };
    var iter = chasen.text.graphemeIterator(bytes);
    while (iter.next()) |grapheme| {
        const range: GraphemeRange = .{
            .start = grapheme.start,
            .end = grapheme.start + grapheme.len,
        };
        if (range.start < target and target <= range.end) return range;
        if (range.end >= target) return previous;
        previous = range;
    }
    return previous;
}

pub fn graphemeAtOrContaining(bytes: []const u8, index: usize) GraphemeRange {
    const target = @min(index, bytes.len);
    var iter = chasen.text.graphemeIterator(bytes);
    while (iter.next()) |grapheme| {
        const range: GraphemeRange = .{
            .start = grapheme.start,
            .end = grapheme.start + grapheme.len,
        };
        if (range.start <= target and target < range.end) return range;
        if (range.start > target) return range;
    }
    return .{ .start = bytes.len, .end = bytes.len };
}

pub fn insertionBoundary(bytes: []const u8, index: usize) usize {
    const target = @min(index, bytes.len);
    if (target == 0 or target == bytes.len) return target;
    var iter = chasen.text.graphemeIterator(bytes);
    while (iter.next()) |grapheme| {
        const end = grapheme.start + grapheme.len;
        if (target == grapheme.start or target == end) return target;
        if (grapheme.start < target and target < end) return grapheme.start;
        if (grapheme.start > target) return grapheme.start;
    }
    return bytes.len;
}

pub const VisibleLine = struct {
    text: []const u8,
    cursor_col: u16,
};

/// Find the earliest grapheme that leaves a cell for the cursor. Both ends
/// move forward, passing each grapheme to `widths.displayWidth` at most twice.
pub fn visibleLine(bytes: []const u8, cursor: usize, width: u16, widths: anytype) VisibleLine {
    if (width == 0) return .{ .text = bytes[0..0], .cursor_col = 0 };

    const target = @min(cursor, bytes.len);
    var end_iter = chasen.text.graphemeIterator(bytes);
    var start_iter = end_iter;
    var start: usize = 0;
    var end: usize = 0;
    var cells: u32 = 0; // The window plus one incoming grapheme can exceed u16.
    while (end < target) {
        const added = end_iter.next().?;
        end = added.start + added.len;
        if (end > target) break; // An interior cursor uses the grapheme's leading cell.
        cells += widths.displayWidth(added.bytes(bytes));
        while (cells >= width) {
            const removed = start_iter.next().?;
            cells -= widths.displayWidth(removed.bytes(bytes));
            start = removed.start + removed.len;
        }
    }
    return .{ .text = bytes[start..], .cursor_col = @intCast(cells) };
}

test "text edit grapheme movement handles wide combining and emoji clusters" {
    const text = "aあe\u{301}👩‍🚀b";

    try std.testing.expectEqual(@as(usize, "aあe\u{301}".len), previousGraphemeStart(text, "aあe\u{301}👩‍🚀".len));
    try std.testing.expectEqual(@as(usize, "a".len), previousGraphemeStart(text, "aあ".len));
    try std.testing.expectEqual(@as(usize, "aあ".len), nextGraphemeEnd(text, "a".len));
    try std.testing.expectEqual(@as(usize, "aあe\u{301}👩‍🚀".len), nextGraphemeEnd(text, "aあe\u{301}".len));
}

test "text edit range helpers repair indexes inside grapheme clusters" {
    const text = "ae\u{301}b";

    const before = graphemeBeforeOrContaining(text, "ae".len);
    try std.testing.expectEqual(@as(usize, "a".len), before.start);
    try std.testing.expectEqual(@as(usize, "ae\u{301}".len), before.end);

    const at = graphemeAtOrContaining(text, "ae".len);
    try std.testing.expectEqual(@as(usize, "a".len), at.start);
    try std.testing.expectEqual(@as(usize, "ae\u{301}".len), at.end);
}

test "text edit insertion boundary snaps inside grapheme to start" {
    const text = "ae\u{301}b";

    try std.testing.expectEqual(@as(usize, "a".len), insertionBoundary(text, "ae".len));
    try std.testing.expectEqual(@as(usize, "ae\u{301}".len), insertionBoundary(text, "ae\u{301}".len));
}

test "text edit printable predicate covers control boundaries" {
    try std.testing.expect(isPrintable(0x20));
    try std.testing.expect(isPrintable('あ'));
    try std.testing.expect(!isPrintable(0x1f));
    try std.testing.expect(!isPrintable(0x7f));
    try std.testing.expect(!isPrintable(0x80));
    try std.testing.expect(!isPrintable(0x9f));
}

test "text editors place the cursor after a grapheme joined across an insertion" {
    const ui = @import("../root.zig");
    inline for (.{ ui.TextInput, ui.TextArea, ui.PasswordInput }) |Editor| {
        const Case = struct { value: []const u8, key_text: ?[]const u8 };
        for ([_]Case{
            .{ .value = "k👨🔧z", .key_text = null },
            .{ .value = "k🔧z", .key_text = "👨\u{200d}" },
        }) |case| {
            var editor = try Editor.init(std.testing.allocator, .{ .value = case.value });
            defer editor.deinit();
            try editor.update(.move_left);
            try editor.update(.move_left);
            if (case.key_text) |typed| {
                try std.testing.expectEqual(.handled, try editor.applyEvent(.{ .key_press = .{
                    .codepoint = chasen.Key.multicodepoint,
                    .text = typed,
                } }));
            } else {
                try editor.update(.{ .insert = 0x200d });
            }
            try std.testing.expectEqualStrings("k👨‍🔧z", editor.text());
            const cursor = if (Editor == ui.PasswordInput) editor.input.cursor else editor.cursor;
            try std.testing.expectEqual("k👨‍🔧".len, cursor);

            try editor.update(.{ .insert = '!' });
            try std.testing.expectEqualStrings("k👨‍🔧!z", editor.text());
            try editor.update(.move_left);
            try editor.update(.backspace);
            try std.testing.expectEqualStrings("k!z", editor.text());
        }
    }
}

test "text editors keep the cursor on a grapheme boundary after deletion" {
    const ui = @import("../root.zig");
    const Case = struct { initial: []const u8, before_cursor: []const u8, after_cursor: []const u8 };
    const cases = [_]Case{
        .{ .initial = "🇫-🇮", .before_cursor = "🇫🇮", .after_cursor = "" },
        .{ .initial = "👨\u{200d}-🔧", .before_cursor = "👨‍🔧", .after_cursor = "" },
        .{ .initial = "a-b", .before_cursor = "a", .after_cursor = "b" },
    };
    inline for (.{ ui.TextInput, ui.TextArea, ui.PasswordInput }) |Editor| {
        inline for (cases) |case| {
            const before = "k" ++ case.before_cursor;
            const after = case.after_cursor ++ "z";
            for ([_]Editor.Msg{ .backspace, .delete }) |msg| {
                var editor = try Editor.init(std.testing.allocator, .{ .value = "k" ++ case.initial ++ "z" });
                defer editor.deinit();
                try editor.update(.move_left);
                try editor.update(.move_left);
                if (msg == .delete) try editor.update(.move_left);

                try editor.update(msg);
                try std.testing.expectEqualStrings(before ++ after, editor.text());
                const cursor = if (Editor == ui.PasswordInput) editor.input.cursor else editor.cursor;
                try std.testing.expectEqual(before.len, cursor);
                try editor.update(.{ .insert = '!' });
                try std.testing.expectEqualStrings(before ++ "!" ++ after, editor.text());
            }
        }
    }
}
