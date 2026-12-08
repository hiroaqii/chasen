const std = @import("std");
const chasen = @import("chasen");
const ui = @import("chasen_ui");

// This example shows a TextInput component that owns editable text memory.
//
// The app forwards the terminal event to update, where the field applies the
// edit and the app decides what to do on submit.
const App = struct {
    allocator: ?std.mem.Allocator = null,
    input: ?ui.TextInput = null,
    last_submitted: ?[]const u8 = null,

    pub const Msg = union(enum) {
        pub const undelivered_policy = .plain;

        input_event: chasen.Event,
        quit,
    };

    pub fn init(self: *App, ctx: *chasen.Ctx(Msg)) !void {
        self.allocator = ctx.allocator();

        // Components that own memory should use the app allocator from Ctx.
        // This keeps their lifetime tied to the app, not to a render frame.
        self.input = try ui.TextInput.init(self.allocator.?, .{
            .placeholder = "Type something and press Enter",
        });
    }

    pub fn deinit(self: *App, _: chasen.AppDeinitContext) void {
        // Chasen calls this on normal shutdown and app init/update errors.
        // Optional fields also make cleanup safe after partial initialization.
        self.clearSubmitted();
        if (self.input) |*input| {
            input.deinit();
            self.input = null;
        }
    }

    pub fn handleEvent(self: *const App, event: chasen.Event) ?Msg {
        switch (event) {
            .key_press => |key| {
                if (key.matches(chasen.Key.escape, .{})) return .quit;
            },
            .paste => {},
            else => return null,
        }
        // Chasen calls update immediately, while the event text is still valid.
        return if (self.input != null) .{ .input_event = event } else null;
    }

    pub fn update(self: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        switch (msg) {
            .input_event => |event| switch (try self.input.?.applyEvent(event)) {
                .ignored => ctx.redraw().skip(),
                .handled => self.clearSubmitted(),
                .submit => {
                    try self.setSubmitted(self.input.?.text());
                    try self.input.?.update(.clear);
                },
            },
            .quit => ctx.quit(),
        }
    }

    pub fn view(self: *const App, sfc: *chasen.Surface) !void {
        _ = sfc.borrowTextAt(.{ .col = 0, .row = 0 }, "TextInput Example", .{ .bold = true });
        _ = sfc.borrowTextAt(.{ .col = 0, .row = 1 }, "Enter: submit  Esc: quit", .{ .fg = .gray });

        if (self.input) |*input| {
            // view only draws. Input handling and mutation happen in
            // handleEvent/update above.
            var input_area = sfc.child(.{ .col = 0, .row = 3, .width = 40, .height = 1 });
            input.view(&input_area, .{});

            _ = sfc.borrowTextAt(.{ .col = 0, .row = 5 }, "Value:", .{ .fg = .gray });
            _ = sfc.borrowTextAt(.{ .col = 7, .row = 5 }, input.text(), .{});
        }

        if (self.last_submitted) |submitted| {
            _ = sfc.borrowTextAt(.{ .col = 0, .row = 7 }, "Submitted:", .{ .fg = .{ .index = 2 } });
            _ = sfc.borrowTextAt(.{ .col = 11, .row = 7 }, submitted, .{ .fg = .{ .index = 2 } });
        }
    }

    fn setSubmitted(self: *App, text: []const u8) !void {
        self.clearSubmitted();
        self.last_submitted = try self.allocator.?.dupe(u8, text);
    }

    fn clearSubmitted(self: *App) void {
        if (self.last_submitted) |submitted| {
            self.allocator.?.free(submitted);
            self.last_submitted = null;
        }
    }
};

pub fn main(init: std.process.Init) !void {
    try chasen.run(init, App{});
}
