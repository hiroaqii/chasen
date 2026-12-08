const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");

// This example demonstrates the key hint drawing helper. It is not tied to
// footers: the same item list can be drawn in a panel, overlay, status row, or
// the bottom of the screen.
const KeyHintExample = struct {
    pub const Msg = union(enum) {
        pub const undelivered_policy = .plain;

        quit,
    };

    pub fn view(self: *const KeyHintExample, sfc: *chasen.Surface) !void {
        _ = self;
        sfc.clearAll();

        _ = sfc.borrowTextAt(.{ .col = 0, .row = 0 }, "Key Hint Example", .{ .bold = true });
        _ = sfc.borrowTextAt(
            .{ .col = 0, .row = 2 },
            "One-line hints use item-boundary ellipsis when they do not fit:",
            .{},
        );

        _ = try ui.key_hint.draw(sfc, 0, 4, &.{
            ui.key_hint.item("Up/Down/j/k", "move"),
            ui.key_hint.item("Enter", "open"),
            ui.key_hint.item("/", "filter"),
            ui.key_hint.item("Esc/q", "quit"),
        }, .{
            .style = .{ .dim = true },
            .key_style = .{ .bold = true },
        });

        _ = sfc.borrowTextAt(
            .{ .col = 0, .row = 7 },
            "Two-line hints wrap at item boundaries:",
            .{},
        );

        _ = try ui.key_hint.draw(sfc, 0, 9, &.{
            ui.key_hint.item("Up/Down/j/k", "move"),
            ui.key_hint.item("Enter", "detail"),
            ui.key_hint.item("/", "filter"),
            ui.key_hint.item("s", "sort"),
            ui.key_hint.item("r", "refresh"),
            ui.key_hint.item("q", "quit"),
        }, .{
            .style = .{ .dim = true },
            .key_style = .{ .bold = true },
            .max_lines = 2,
            .overflow = .wrap,
        });

        _ = sfc.borrowTextAt(.{ .col = 0, .row = 13 }, "q: quit", .{ .fg = .gray });
    }

    pub fn handleEvent(self: *const KeyHintExample, event: chasen.Event) ?Msg {
        _ = self;
        return switch (event) {
            .key_press => |key| switch (key.codepoint) {
                'q' => .quit,
                else => null,
            },
            else => null,
        };
    }

    pub fn update(self: *KeyHintExample, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        _ = self;
        switch (msg) {
            .quit => ctx.quit(),
        }
    }
};

pub fn main(init: std.process.Init) !void {
    try chasen.run(init, KeyHintExample{});
}
