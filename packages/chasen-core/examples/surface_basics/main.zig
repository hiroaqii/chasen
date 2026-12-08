const std = @import("std");
const chasen = @import("chasen");

// This example demonstrates the Surface drawing rules that component packages
// rely on: borrowed text lifetimes, frame-owned formatted text, child clipping,
// and cursor coordinates inside a child surface.
const SurfaceBasics = struct {
    pub const Msg = union(enum) {
        pub const undelivered_policy = .plain;

        quit,
    };

    pub fn handleEvent(self: *const SurfaceBasics, event: chasen.Event) ?Msg {
        _ = self;
        return switch (event) {
            .key_press => |key| switch (key.codepoint) {
                'q' => .quit,
                else => null,
            },
            else => null,
        };
    }

    pub fn update(self: *SurfaceBasics, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        _ = self;
        switch (msg) {
            .quit => ctx.quit(),
        }
    }

    pub fn view(self: *const SurfaceBasics, sfc: *chasen.Surface) !void {
        _ = self;
        sfc.clearAll();

        _ = sfc.borrowTextAt(.{ .col = 0, .row = 0 }, "Surface Basics", .{ .bold = true });
        _ = sfc.borrowTextAt(.{ .col = 0, .row = 1 }, "q: quit", .{ .fg = .gray });

        // A string literal stays valid and unchanged through terminal rendering.
        // Model buffers must also keep their bytes unchanged after view returns,
        // until rendering finishes. Use textAt to reuse a buffer sooner.
        _ = sfc.borrowTextAt(.{ .col = 0, .row = 3 }, "borrowTextAt: borrowed static text", .{});

        // Formatted text created during view should use printAt. It stores the
        // formatted bytes in the frame allocator before drawing.
        _ = try sfc.printAt(.{ .col = 0, .row = 4 }, .{}, "printAt: frame-owned number {d}", .{42});

        // If a temporary string must be passed through a borrowed API or view
        // option, copy it into the frame allocator first.
        var tmp: [64]u8 = undefined;
        const temp_title = try std.fmt.bufPrint(&tmp, "copyText: {s}", .{"safe option text"});
        const copied_title = try sfc.copyText(temp_title);
        drawBorrowedLabel(sfc, .{ .col = 0, .row = 5 }, copied_title);

        // The title is frame-owned, so we can now reuse tmp. textAt also
        // copies its input before returning.
        const next_label = try std.fmt.bufPrint(&tmp, "textAt: {s}", .{"reused stack buffer"});
        _ = try sfc.textAt(.{ .col = 0, .row = 6 }, next_label, .{});

        const panel = chasen.Rect{ .col = 0, .row = 8, .width = 30, .height = 6 };
        sfc.fillBorrowed(panel, .{ .char = .{ .grapheme = ".", .width = 1 }, .style = .{ .dim = true } });

        var child = sfc.child(.{
            .col = panel.col + 2,
            .row = panel.row + 1,
            .width = 18,
            .height = 3,
        });

        // Child coordinates are local to the child rectangle. This text is
        // clipped by the child width; it does not draw over the parent.
        _ = child.borrowTextAt(
            .{ .col = 0, .row = 0 },
            "child surface clips this long line",
            .{ .fg = .{ .index = 6 } },
        );
        _ = child.borrowTextAt(.{ .col = 0, .row = 1 }, "local row 1", .{});

        // showCursor also uses local child coordinates. This places the
        // terminal cursor at parent (panel.col + 2 + 4, panel.row + 1 + 2).
        child.showCursor(.{ .col = 4, .row = 2 });

        _ = sfc.borrowTextAt(
            .{ .col = 0, .row = 15 },
            "Cursor at child column 4, row 2",
            .{ .dim = true },
        );
    }
};

fn drawBorrowedLabel(surface: *chasen.Surface, pos: chasen.Position, label: []const u8) void {
    _ = surface.borrowTextAt(pos, label, .{ .fg = .{ .index = 2 } });
}

pub fn main(init: std.process.Init) !void {
    try chasen.run(init, SurfaceBasics{});
}
