const std = @import("std");
const chasen = @import("chasen");
const TextInput = @import("text_input.zig").TextInput;
const text_edit = @import("text_edit.zig");

/// A single-line password input component.
///
/// `PasswordInput` owns editable UTF-8 text through an internal `TextInput`,
/// but draws a mask glyph instead of the real value. Applications still decide
/// what submit means, how to validate the secret, and when to clear it.
pub const PasswordInput = struct {
    /// Internal text editing state.
    input: TextInput,

    /// Initial values used when constructing a `PasswordInput`.
    pub const Options = struct {
        /// Initial input contents. The bytes are copied into the component.
        value: []const u8 = "",
        /// Placeholder text borrowed by the component for its lifetime.
        placeholder: []const u8 = "",
    };

    /// Messages understood by `PasswordInput.update`.
    pub const Msg = TextInput.Msg;

    /// Rendering options for `PasswordInput.view`.
    pub const ViewOptions = struct {
        /// Mask glyph drawn once per visible grapheme.
        mask: []const u8 = "*",
        /// Style used for mask glyphs.
        style: chasen.TextStyle = .{},
        /// Style used when drawing the placeholder.
        placeholder_style: chasen.TextStyle = .{ .fg = .gray },
        /// Whether `view` should place the terminal cursor inside the input.
        show_cursor: bool = true,
    };

    /// Create a password input with copied initial contents.
    ///
    /// The caller owns the returned component and must call `deinit` exactly
    /// once when the component is no longer needed.
    pub fn init(allocator: std.mem.Allocator, opts: Options) !PasswordInput {
        return .{ .input = try TextInput.init(allocator, .{
            .value = opts.value,
            .placeholder = opts.placeholder,
        }) };
    }

    /// Release memory owned by this component.
    pub fn deinit(self: *PasswordInput) void {
        self.input.deinit();
        self.* = undefined;
    }

    /// Return the current secret contents.
    ///
    /// The returned slice is borrowed from the component and becomes invalid
    /// after the next mutating `update` call or `deinit`.
    pub fn text(self: *const PasswordInput) []const u8 {
        return self.input.text();
    }

    /// Apply a component message.
    pub fn update(self: *PasswordInput, msg: Msg) !void {
        try self.input.update(msg);
    }

    /// Convert a Chasen event into a `PasswordInput` message when applicable.
    /// A returned `.insert_text` borrows event text until the synchronous update.
    pub fn handleEvent(self: *const PasswordInput, event: chasen.Event) ?Msg {
        return self.input.handleEvent(event);
    }

    /// Draw the password input into the provided one-line surface region.
    ///
    /// The real value is never drawn. When the input is empty, the placeholder
    /// is shown with `placeholder_style`.
    pub fn view(self: *const PasswordInput, surface: *chasen.Surface, opts: ViewOptions) void {
        const width = surface.size().width;
        if (width == 0) return;

        var cursor_col: u16 = 0;
        if (self.text().len == 0) {
            if (self.input.placeholder.len > 0) {
                _ = surface.borrowTextAt(0, 0, self.input.placeholder, opts.placeholder_style);
            }
        } else {
            cursor_col = self.drawMask(surface, opts, width);
        }

        if (opts.show_cursor) {
            surface.showCursor(cursor_col, 0);
        }
    }

    fn drawMask(self: *const PasswordInput, surface: *chasen.Surface, opts: ViewOptions, width: u16) u16 {
        const mask_width = chasen.text.displayWidth(opts.mask);
        if (mask_width == 0) return 0;
        const line = text_edit.visibleLine(self.text(), self.input.cursor, width, MaskWidth{ .cells = mask_width });
        var iter = chasen.text.graphemeIterator(line.text);
        var col: u16 = 0;
        while (width - col >= mask_width) {
            _ = iter.next() orelse break;
            _ = surface.borrowTextAt(col, 0, opts.mask, opts.style);
            col += mask_width;
        }
        return line.cursor_col;
    }
};

const MaskWidth = struct {
    cells: u16,

    pub fn displayWidth(self: MaskWidth, _: []const u8) u16 {
        return self.cells;
    }
};

test "PasswordInput initializes and delegates editing" {
    var input = try PasswordInput.init(std.testing.allocator, .{
        .value = "abc",
        .placeholder = "password",
    });
    defer input.deinit();

    try std.testing.expectEqualStrings("abc", input.text());
    try input.update(.backspace);
    try std.testing.expectEqualStrings("ab", input.text());
    try input.update(.{ .insert = 'Z' });
    try std.testing.expectEqualStrings("abZ", input.text());
}

test "PasswordInput maps key events through TextInput" {
    var input = try PasswordInput.init(std.testing.allocator, .{});
    defer input.deinit();

    try std.testing.expectEqual(PasswordInput.Msg{ .insert = 'x' }, input.handleEvent(.{
        .key_press = .{ .codepoint = 'x', .text = "x" },
    }).?);
    try std.testing.expectEqual(PasswordInput.Msg.submit, input.handleEvent(.{
        .key_press = .{ .codepoint = '\r' },
    }).?);
}

test "PasswordInput visible mask count keeps cursor in view" {
    try expectMaskedView("abcdef", 6, 5, "*", "**** ", 4);
    try expectMaskedView("abcdef", 2, 5, "*", "*****", 2);
    try expectMaskedView("aあb", "aあb".len, 5, "*", "***  ", 3);
    try expectMaskedView("e\u{301}👨‍🔧🇫🇮", "e\u{301}".len, 5, "*", "***  ", 1);
}

test "PasswordInput full-fits multi-cell masks" {
    try expectMaskedView("abcdef", 6, 5, "##", "#### ", 4);
    try expectMaskedView("abcdef", 0, 5, "##", "#### ", 0);
}

test "PasswordInput visible cursor column uses mask width" {
    try expectMaskedView("abcdef", 3, 8, "**", "********", 6);
    try expectMaskedView("abcdef", 3, 8, "", "        ", 0);
    try expectMaskedView("abcdef", 3, 8, "\u{200b}", "        ", 0);
}

test "PasswordInput visible helpers handle narrow and maximum widths" {
    try expectMaskedView("abcdef", 6, 0, "*", "", 0);
    try expectMaskedView("abcdef", 6, 1, "**", " ", 0);
    try expectMaskedView("abcdef", 6, 1, "*", " ", 0);

    const width = std.math.maxInt(u16);
    const secret = try std.testing.allocator.alloc(u8, @as(usize, width) + 1);
    defer std.testing.allocator.free(secret);
    @memset(secret, 'x');

    const line = text_edit.visibleLine(secret, secret.len, width, MaskWidth{ .cells = 1 });
    try std.testing.expectEqual(width - 1, line.text.len);
    try std.testing.expectEqual(width - 1, line.cursor_col);

    const wide_mask = text_edit.visibleLine("xy", 2, width, MaskWidth{ .cells = width - 1 });
    try std.testing.expectEqualStrings("y", wide_mask.text);
    try std.testing.expectEqual(width - 1, wide_mask.cursor_col);
}

fn expectMaskedView(
    value: []const u8,
    cursor: usize,
    width: u16,
    mask: []const u8,
    expected: []const u8,
    cursor_col: u16,
) !void {
    var input = try PasswordInput.init(std.testing.allocator, .{ .value = value });
    defer input.deinit();
    input.input.cursor = cursor;
    var ts: chasen.testing.TestSurface = undefined;
    try ts.init(width, 1);
    defer ts.deinit();
    input.view(&ts.surface, .{ .mask = mask });
    try ts.expectSnapshot(expected);
    try std.testing.expectEqual(cursor_col, ts.screen.cursor.col);
}
