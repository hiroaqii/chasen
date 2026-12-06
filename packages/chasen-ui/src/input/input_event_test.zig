const std = @import("std");
const chasen = @import("chasen");
const ui = @import("../root.zig");

fn key(text: []const u8) chasen.Event {
    return .{ .key_press = .{ .codepoint = chasen.Key.multicodepoint, .text = text } };
}

test "a printable key inserts all its scalars before existing text in one edit" {
    const accents: [128][2]u8 = @splat("\u{301}".*);
    const long_cluster = "e" ++ std.mem.asBytes(&accents);
    inline for (.{ ui.TextInput, ui.PasswordInput, ui.TextArea }) |Editor| {
        inline for (.{ "🇫🇷", "👩‍👩‍👧‍👦", "日本語", long_cluster }) |typed| {
            var editor = try Editor.init(std.testing.allocator, .{ .value = "🇮!" });
            defer editor.deinit();
            try editor.update(.home);
            var bytes = typed.*;
            try std.testing.expectEqual(.handled, try editor.applyEvent(key(&bytes)));
            @memset(&bytes, '?');
            try std.testing.expectEqualStrings(typed ++ "🇮!", editor.text());
            try editor.update(.{ .insert = 'x' });
            try std.testing.expectEqualStrings(typed ++ "x🇮!", editor.text());
        }
    }
}

test "input outcomes distinguish commands, printable text and submission" {
    inline for (.{ ui.TextInput, ui.PasswordInput, ui.NumberInput, ui.TextArea }) |Editor| {
        const multiline = Editor == ui.TextArea;
        var editor = try Editor.init(std.testing.allocator, .{ .value = "12" });
        defer editor.deinit();
        try std.testing.expect(!@hasDecl(Editor, "handleEvent") and !@hasDecl(Editor, "messagesForEvent"));
        inline for (@typeInfo(Editor.Msg).@"union".field_types) |Payload| {
            try std.testing.expect(Payload == void or Payload == u21);
        }
        for ([_]u21{ chasen.Key.home, chasen.Key.right, chasen.Key.delete, chasen.Key.end, chasen.Key.left, chasen.Key.backspace }) |cp| {
            try std.testing.expectEqual(.handled, try editor.applyEvent(.{ .key_press = .{ .codepoint = cp } }));
        }
        try std.testing.expectEqualStrings("1", editor.text());
        try std.testing.expectEqual(if (multiline) ui.InputOutcome.handled else .submit, try editor.applyEvent(.{
            .key_press = .{ .codepoint = chasen.Key.enter, .text = "xyz" },
        }));
        try std.testing.expectEqualStrings(if (multiline) "\n1" else "1", editor.text());
        for ([_]u21{ chasen.Key.up, chasen.Key.down }) |cp| {
            try std.testing.expectEqual(if (multiline) ui.InputOutcome.handled else .ignored, try editor.applyEvent(.{ .key_press = .{ .codepoint = cp } }));
        }
        try std.testing.expectEqual(.ignored, try editor.applyEvent(.focus_in));
        try std.testing.expectEqual(.ignored, try editor.applyEvent(.{ .key_press = .{ .codepoint = chasen.Key.f1 } }));
    }
}

test "invalid UTF-8 and command-modified keys leave the whole input unchanged" {
    inline for (.{ ui.TextInput, ui.PasswordInput, ui.NumberInput, ui.TextArea }) |Editor| {
        var editor = try Editor.init(std.testing.allocator, .{ .value = "9" });
        defer editor.deinit();
        try editor.update(.home);
        for ([_]chasen.Event{ key(""), key("1\x80"), key("\xff"), key("1\n2"), key("1\x7f"), key("1\u{80}"), .{ .paste = "12\xc2" } }) |event| {
            try std.testing.expectEqual(.ignored, try editor.applyEvent(event));
        }
        inline for (.{ "ctrl", "alt", "super", "hyper", "meta" }) |modifier| {
            var event = key("12");
            @field(event.key_press.mods, modifier) = true;
            try std.testing.expectEqual(.ignored, try editor.applyEvent(event));
        }
        var shifted = key("12");
        shifted.key_press.mods = .{ .shift = true, .caps_lock = true, .num_lock = true };
        try std.testing.expectEqual(.handled, try editor.applyEvent(shifted));
        try std.testing.expectEqualStrings("129", editor.text());
    }
}

test "single-line paste drops controls and uses one grapheme edit" {
    inline for (.{ ui.TextInput, ui.PasswordInput }) |Editor| {
        var editor = try Editor.init(std.testing.allocator, .{ .value = "🇮!" });
        defer editor.deinit();
        try editor.update(.home);
        try std.testing.expectEqual(.ignored, try editor.applyEvent(.{ .paste = "\n\r\t\x00\x7f\u{80}" }));
        var bytes = "🇫\r\n🇷\t\x00\x7f\u{9f}".*;
        try std.testing.expectEqual(.handled, try editor.applyEvent(.{ .paste = &bytes }));
        @memset(&bytes, '?');
        try std.testing.expectEqualStrings("🇫🇷🇮!", editor.text());
    }
}

test "byte-limited input accepts a whole key and filters paste by remaining scalar size" {
    const initial: [511]u8 = @splat('x');
    var input = try ui.TextInput.init(std.testing.allocator, .{ .value = &initial, .max_bytes = 512, .paste_whitespace = .space });
    defer input.deinit();
    for ([_][]const u8{ "é", "ab", "éa", "🇫🇷" }) |typed| {
        try std.testing.expectEqual(.ignored, try input.applyEvent(key(typed)));
    }
    try input.update(.{ .insert = '界' });
    try std.testing.expectEqualStrings(&initial, input.text());
    try std.testing.expectEqual(initial.len, input.cursor);
    try std.testing.expectEqual(.handled, try input.applyEvent(.{ .paste = "界éa" }));
    try std.testing.expectEqualStrings(&initial ++ "a", input.text());
    try std.testing.expectEqual(.ignored, try input.applyEvent(.{ .paste = "x" }));
    try input.update(.clear);
    try std.testing.expectEqual(.handled, try input.applyEvent(.{ .paste = "a\r\n\t\x01\x7f\u{9f}b" }));
    try std.testing.expectEqualStrings("a   b", input.text());
    try std.testing.expectError(error.TextTooLong, ui.TextInput.init(std.testing.allocator, .{ .value = "界", .max_bytes = 2 }));

    var flag = try ui.TextInput.init(std.testing.allocator, .{ .value = "🇮", .max_bytes = 11 });
    defer flag.deinit();
    try flag.update(.home);
    try std.testing.expectEqual(.ignored, try flag.applyEvent(key("🇫🇷")));
    try std.testing.expectEqualStrings("🇮", flag.text());
    try std.testing.expectEqual(0, flag.cursor);

    var zero = try ui.TextInput.init(std.testing.failing_allocator, .{ .max_bytes = 0 });
    defer zero.deinit();
    try std.testing.expectEqual(.ignored, try zero.applyEvent(key("a")));
    try zero.update(.{ .insert = 'b' });
    try std.testing.expectEqualStrings("", zero.text());
}

test "TextArea pastes normalized explicit lines and horizontal whitespace" {
    var area = try ui.TextArea.init(std.testing.allocator, .{ .value = "!" });
    defer area.deinit();
    try area.update(.home);
    try std.testing.expectEqual(.handled, try area.applyEvent(.{ .paste = "一\r\n二\r三\n\t四\x7f\u{80}" }));
    try std.testing.expectEqualStrings("一\n二\n三\n\t四!", area.text());
    try std.testing.expectEqual(3, area.cursorLine());
    try std.testing.expectEqual(.handled, try area.applyEvent(.{ .key_press = .{ .codepoint = chasen.Key.enter } }));
    try std.testing.expectEqualStrings("一\n二\n三\n\t四\n!", area.text());
}

test "initial values and programmatic scalar edits keep their original bytes" {
    inline for (.{ ui.TextInput, ui.TextArea, ui.PasswordInput }) |Editor| {
        var editor = try Editor.init(std.testing.allocator, .{ .value = "a\t界\n" });
        defer editor.deinit();
        try editor.update(.{ .insert = '\t' });
        try std.testing.expectEqualStrings("a\t界\n\t", editor.text());
        try std.testing.expectError(error.Utf8CannotEncodeSurrogateHalf, editor.update(.{ .insert = 0xd800 }));
        try std.testing.expectError(error.CodepointTooLarge, editor.update(.{ .insert = 0x110000 }));
        try std.testing.expectEqualStrings("a\t界\n\t", editor.text());
    }
}

test "NumberInput filters a whole key or paste using its insertion position" {
    for ([_]bool{ true, false }) |allow_negative| {
        for ([_]chasen.Event{ key("-1x界2-"), .{ .paste = "-1x界2-" } }) |event| {
            var number = try ui.NumberInput.init(std.testing.allocator, .{ .allow_negative = allow_negative });
            defer number.deinit();
            try std.testing.expectEqual(.handled, try number.applyEvent(event));
            try std.testing.expectEqualStrings(if (allow_negative) "-12" else "12", number.text());
            try number.update(.{ .insert = 'x' });
            try number.update(.{ .insert = '-' });
            try number.update(.home);
            try std.testing.expectEqual(if (allow_negative) ui.InputOutcome.ignored else .handled, try number.applyEvent(key("34")));
            try std.testing.expectEqualStrings(if (allow_negative) "-12" else "3412", number.text());
        }
    }
    var number = try ui.NumberInput.init(std.testing.allocator, .{});
    defer number.deinit();
    try std.testing.expectEqual(.handled, try number.applyEvent(key("12")));
    try std.testing.expectEqual(.ignored, try number.applyEvent(.{ .paste = "界\n-" }));
    try std.testing.expectEqualStrings("12", number.text());
}

test "event input can alias the field allocation across movement and allocation failure" {
    const Case = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const initial: [129]u8 = @splat('x');
            var input = try ui.TextInput.init(allocator, .{ .value = &initial });
            defer input.deinit();
            input.cursor = 1;
            const result = input.applyEvent(.{ .paste = input.text() }) catch |err| {
                try std.testing.expectEqualStrings(&initial, input.text());
                try std.testing.expectEqual(1, input.cursor);
                return err;
            };
            try std.testing.expectEqual(.handled, result);
            try std.testing.expectEqualStrings(&initial ++ &initial, input.text());
            try std.testing.expectEqual(1 + initial.len, input.cursor);
            try input.update(.home);
            try std.testing.expectEqual(.handled, try input.applyEvent(key(input.text()[1..4])));
            try std.testing.expectEqual(3, input.cursor);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.run, .{});
}

test "an aliased key or filtered paste reads the original bytes on both sides of the cursor" {
    var input = try ui.TextInput.init(std.testing.allocator, .{ .value = "0123456" });
    defer input.deinit();
    try input.value.ensureUnusedCapacity(input.allocator, 16);
    input.cursor = 2;
    try std.testing.expectEqual(.handled, try input.applyEvent(key(input.text()[1..5])));
    try std.testing.expectEqualStrings("01123423456", input.text());
    try std.testing.expectEqual(6, input.cursor);

    var area = try ui.TextArea.init(std.testing.allocator, .{ .value = "a\r\nb\tc" });
    defer area.deinit();
    area.cursor = 3;
    try std.testing.expectEqual(.handled, try area.applyEvent(.{ .paste = area.text() }));
    try std.testing.expectEqualStrings("a\r\na\nb\tcb\tc", area.text());
}

test "ordinary keys and filtered paste need only the available field storage" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var input = try ui.TextInput.init(failing.allocator(), .{});
    defer input.deinit();
    try input.value.ensureUnusedCapacity(input.allocator, 32);
    failing.fail_index = failing.alloc_index;
    failing.resize_fail_index = failing.resize_index;
    try std.testing.expectEqual(.handled, try input.applyEvent(key("🇫🇷")));
    try std.testing.expectEqual(.handled, try input.applyEvent(.{ .paste = "a\nb" }));
    const large: [512]u8 = @splat('c');
    for ([_]chasen.Event{ key(&large), .{ .paste = &large } }) |event| {
        try std.testing.expectError(error.OutOfMemory, input.applyEvent(event));
        try std.testing.expectEqualStrings("🇫🇷ab", input.text());
        try std.testing.expectEqual("🇫🇷ab".len, input.cursor);
    }
}
