//! The Chasen application package. Each library is also available on its own.
pub const core = @import("chasen_core");
pub const ui = @import("chasen_ui");
pub const anim = @import("chasen_anim");
pub const graphics = @import("chasen_graphics");
pub const ui_graphics = @import("chasen_ui_graphics");
pub const graphics_chasen = @import("chasen_graphics_chasen");

// Preserve the public runtime API used by existing @import("chasen") applications.
pub const runtime = core.runtime;
pub const style = core.style;
pub const TextStyle = core.TextStyle;
pub const Color = core.Color;
pub const Underline = core.Underline;
pub const surface = core.surface;
pub const Surface = core.Surface;
pub const Column = core.Column;
pub const Cell = core.Cell;
pub const CellChar = core.CellChar;
pub const CursorShape = core.CursorShape;
pub const Size = core.Size;
pub const Position = core.Position;
pub const Rect = core.Rect;
pub const PrintResult = core.PrintResult;
pub const terminal_image = core.terminal_image;
pub const TerminalImageHandle = core.TerminalImageHandle;
pub const TerminalImageRequestId = core.TerminalImageRequestId;
pub const TerminalImageFit = core.TerminalImageFit;
pub const TerminalImageOptions = core.TerminalImageOptions;
pub const TerminalImageLoadError = core.TerminalImageLoadError;
pub const TerminalImagePathLoadError = core.TerminalImagePathLoadError;
pub const TerminalImagePathLoaderFn = core.TerminalImagePathLoaderFn;
pub const TerminalImageLoaderVaxis = core.TerminalImageLoaderVaxis;
pub const TerminalImageLoaderImage = core.TerminalImageLoaderImage;
pub const foreground_command = core.foreground_command;
pub const ForegroundCommandCwd = core.ForegroundCommandCwd;
pub const ForegroundCommandEnvironment = core.ForegroundCommandEnvironment;
pub const ForegroundCommandQueueError = core.ForegroundCommandQueueError;
pub const ForegroundCommandRequestId = core.ForegroundCommandRequestId;
pub const ForegroundCommandFailure = core.ForegroundCommandFailure;
pub const ForegroundCommandOutcome = core.ForegroundCommandOutcome;
pub const ForegroundCommandResult = core.ForegroundCommandResult;
pub const clipboard = core.clipboard;
pub const ClipboardCopyRequestId = core.ClipboardCopyRequestId;
pub const ClipboardCopyOutcome = core.ClipboardCopyOutcome;
pub const ClipboardCopyResult = core.ClipboardCopyResult;
pub const ctx = core.ctx;
pub const Ctx = core.Ctx;
pub const TaskStartError = core.TaskStartError;
pub const TaskId = core.TaskId;
pub const Borrowed = core.Borrowed;
pub const TimerStartError = core.TimerStartError;
pub const TimerOutcome = core.TimerOutcome;
pub const WatchRequestId = core.WatchRequestId;
pub const WatchOptions = core.WatchOptions;
pub const WatchExclusion = core.WatchExclusion;
pub const WatchNotice = core.WatchNotice;
pub const WatchOutcome = core.WatchOutcome;
pub const WatchFailure = core.WatchFailure;
pub const UndeliveredPolicy = core.UndeliveredPolicy;
pub const testing = core.testing;
pub const state_store = core.state_store;
pub const ComponentStateStore = core.ComponentStateStore;
pub const ComponentStateInitContext = core.ComponentStateInitContext;
pub const ComponentStateDeinitContext = core.ComponentStateDeinitContext;
pub const text = core.text;
pub const stats = core.stats;
pub const RuntimeEventKind = core.RuntimeEventKind;
pub const RuntimeStats = core.RuntimeStats;
pub const StatsFn = core.StatsFn;
pub const trace = core.trace;
pub const TraceEvent = core.TraceEvent;
pub const TraceFn = core.TraceFn;
pub const runtime_effect = core.runtime_effect;
pub const RuntimeEffectKind = core.RuntimeEffectKind;
pub const EffectSupport = core.EffectSupport;
pub const BrowserInitialEffects = core.BrowserInitialEffects;
pub const Key = core.Key;
pub const Frame = core.Frame;
pub const Event = core.Event;
pub const AppDeinitContext = core.AppDeinitContext;
pub const RuntimeOptions = core.RuntimeOptions;
pub const KeyboardProtocol = core.KeyboardProtocol;
pub const MouseCoordinateProtocol = core.MouseCoordinateProtocol;
pub const TerminalOptions = core.TerminalOptions;
pub const RunOptions = core.RunOptions;
pub const run = core.run;
pub const runWith = core.runWith;

test "a UI component draws into the application surface" {
    var fixture: testing.TestSurface = undefined;
    try fixture.init(4, 1);
    defer fixture.deinit();
    const label = ui.Label.init(.{ .text = "Zig" });
    label.view(&fixture.surface, .{});
    try fixture.expectCellText(.{ .col = 2, .row = 0 }, "g");
}

test "the application package exposes its runtime and companion modules" {
    const std = @import("std");
    inline for (comptime std.meta.declarations(core)) |name| {
        try std.testing.expect(@hasDecl(@This(), name));
    }
    try std.testing.expect(Position == core.Position and Position == surface.Position);
    try std.testing.expect(Position == ui.MessageBlock.Point);
    try std.testing.expectEqual(@as(f32, 0.5), anim.progress(1, 2));
    try std.testing.expectEqualStrings("⠁", graphics.braille.glyph(1));
    _ = ui_graphics.LoadingIndicator;
    const loader: TerminalImagePathLoaderFn = graphics_chasen.pngPathLoader;
    _ = loader;
}
