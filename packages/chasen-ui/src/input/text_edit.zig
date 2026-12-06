const std = @import("std");
const chasen = @import("chasen");

pub const GraphemeRange = struct {
    start: usize,
    end: usize,
};

pub fn keyInsertMsg(comptime Msg: type, key: chasen.Key) ?Msg {
    if (key.mods.ctrl or key.mods.alt or key.mods.super or key.mods.hyper or key.mods.meta) {
        return null;
    }

    const text = key.text orelse return null;
    var iter = (std.unicode.Utf8View.init(text) catch return null).iterator();
    const first = iter.nextCodepoint() orelse return null;
    if (!isPrintable(first)) return null;
    if (iter.i == text.len) return .{ .insert = first };

    while (iter.nextCodepoint()) |codepoint| {
        if (!isPrintable(codepoint)) return null;
    }
    return .{ .insert_text = text };
}

pub fn isPrintable(codepoint: u21) bool {
    return codepoint >= 0x20 and codepoint != 0x7f and !(codepoint >= 0x80 and codepoint <= 0x9f);
}

pub fn insertCodepoint(allocator: std.mem.Allocator, value: *std.ArrayList(u8), cursor: usize, codepoint: u21) !usize {
    var buf: [4]u8 = undefined;
    const len = try std.unicode.utf8Encode(codepoint, &buf);
    return insertBytes(allocator, value, cursor, buf[0..len]);
}

pub fn insertBytes(allocator: std.mem.Allocator, value: *std.ArrayList(u8), cursor: usize, bytes: []const u8) !usize {
    if (bytes.len == 0) return cursor;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
    const start = insertionBoundary(value.items, cursor);
    try value.insertSlice(allocator, start, bytes);
    return cursorAfterEdit(value.items, start + bytes.len);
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

test "text edit maps only printable key text and preserves scalar messages" {
    const Msg = @import("text_input.zig").TextInput.Msg;
    try std.testing.expectEqual(Msg{ .insert = 'x' }, keyInsertMsg(Msg, .{ .codepoint = 'x', .text = "x" }).?);
    try std.testing.expectEqual(Msg{ .insert = 'あ' }, keyInsertMsg(Msg, .{ .codepoint = 'あ', .text = "あ" }).?);
    const shifted = keyInsertMsg(Msg, .{ .codepoint = 'a', .text = "Ab", .mods = .{ .shift = true } }).?;
    try std.testing.expectEqualStrings("Ab", shifted.insert_text);

    for ([_]chasen.Key.Modifiers{ .{ .ctrl = true }, .{ .alt = true }, .{ .super = true }, .{ .hyper = true }, .{ .meta = true } }) |mods| {
        try std.testing.expect(keyInsertMsg(Msg, .{ .codepoint = 'a', .text = "ab", .mods = mods }) == null);
    }
    for ([_]?[]const u8{ null, "", "\x7f", "a\n", "a\u{80}", "\xff", "a\xc2" }) |text| {
        try std.testing.expect(keyInsertMsg(Msg, .{ .codepoint = 'a', .text = text }) == null);
    }
}

test "text editors copy all printable bytes from one key press" {
    const ui = @import("../root.zig");
    inline for (.{ ui.TextInput, ui.TextArea, ui.PasswordInput }) |Editor| {
        inline for (.{ "🇫🇮", "🧑‍🍳", "e\u{301}", "ab" }) |text| {
            var editor = try Editor.init(std.testing.allocator, .{ .value = "[]" });
            defer editor.deinit();
            try editor.update(.move_left);

            var event_bytes = text.*;
            const msg = editor.handleEvent(.{ .key_press = .{
                .codepoint = chasen.Key.multicodepoint,
                .text = &event_bytes,
            } }) orelse return error.MissingKeyText;
            try std.testing.expect(msg == .insert_text);
            try std.testing.expectEqualStrings(text, msg.insert_text);
            try editor.update(msg);
            @memset(&event_bytes, '?');
            try std.testing.expectEqualStrings("[" ++ text ++ "]", editor.text());
            try std.testing.expect(editor.handleEvent(.{ .paste = text }) == null);
        }
    }
}

test "inserting invalid or unallocatable text leaves the editor unchanged" {
    const TextInput = @import("text_input.zig").TextInput;
    var editor = try TextInput.init(std.testing.failing_allocator, .{});
    defer editor.deinit();
    try std.testing.expectError(error.InvalidUtf8, editor.update(.{ .insert_text = "x\xff" }));
    try std.testing.expectError(error.OutOfMemory, editor.update(.{ .insert_text = "🇫🇮" }));
    try std.testing.expectEqualStrings("", editor.text());
    try std.testing.expectEqual(0, editor.cursor);
}

test "text editors place the cursor after a grapheme joined across an insertion" {
    const ui = @import("../root.zig");
    inline for (.{ ui.TextInput, ui.TextArea, ui.PasswordInput }) |Editor| {
        const Case = struct { value: []const u8, msg: Editor.Msg };
        for ([_]Case{
            .{ .value = "k👨🔧z", .msg = .{ .insert = 0x200d } },
            .{ .value = "k🔧z", .msg = .{ .insert_text = "👨\u{200d}" } },
        }) |case| {
            var editor = try Editor.init(std.testing.allocator, .{ .value = case.value });
            defer editor.deinit();
            try editor.update(.move_left);
            try editor.update(.move_left);
            try editor.update(case.msg);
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
