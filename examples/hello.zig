const std = @import("std");
const chasen = @import("chasen");

const App = struct {
    label: chasen.ui.Label = .init(.{ .text = "Hello, Chasen! Press Esc to quit." }),

    pub const Msg = enum {
        quit,
        pub const undelivered_policy = .plain;
    };

    pub fn handleEvent(_: *const App, event: chasen.Event) ?Msg {
        return switch (event) {
            .key_press => |key| if (key.matches(chasen.Key.escape, .{})) .quit else null,
            else => null,
        };
    }

    pub fn update(_: *App, msg: Msg, ctx: *chasen.Ctx(Msg)) !void {
        switch (msg) {
            .quit => ctx.quit(),
        }
    }

    pub fn view(self: *const App, surface: *chasen.Surface) !void {
        self.label.view(surface, .{});
    }
};

pub fn main(init: std.process.Init) !void {
    try chasen.run(init, App{});
}
