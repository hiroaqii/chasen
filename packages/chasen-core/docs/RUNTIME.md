# Runtime and Effects

## Application Lifecycle

Chasen separates input handling, state updates, side effects, and rendering.

Startup is simple from the application side. `init` is optional, and effects
queued during `init` are drained before the first render.

Before the first render, Chasen also delivers the initial terminal size when it
is available, so apps that care about layout can initialize size-dependent state
through the normal event/update path.

The diagram below shows a normal event-loop turn. Nodes starting with `app.`
are implemented by the application author. The other nodes are handled by the
Chasen runtime.

```mermaid
flowchart TD
    Event["Runtime event<br/>key / mouse / paste / resize / focus / frame"]
    RuntimeMsg["Queued task result Msg"]
    TimerNotice["Queued non-owning Timer Notice"]
    Notify["app timer callback(Notice, Outcome, Allocator) ?Msg"]
    Continue["Internal effect-drain continuation"]
    Handle["app.handleEvent?(Event) ?Msg"]
    Update["app.update(Msg, *Ctx)"]
    Effects["Runtime drains pending Requests<br/>and completion messages"]
    NeedRender{"Redraw needed?<br/>Resize always redraws"}
    View["app.view(*Surface)"]
    Render["Terminal render"]
    Skip["No redraw"]

    Event --> Handle
    Handle -->|"Msg"| Update
    Handle -->|"null"| Effects
    RuntimeMsg --> Update
    TimerNotice --> Notify
    Notify -->|"Msg"| Update
    Notify -->|"null"| Effects
    Continue --> Effects
    Update --> Effects
    Effects -->|"completion Msg"| Update
    Effects -->|"drain complete or round limit reached"| NeedRender
    NeedRender -->|"yes"| View
    View --> Render
    NeedRender -->|"no"| Skip

    classDef app fill:#e8f5ff,stroke:#2f80ed,color:#0b2a42;
    classDef runtime fill:#f4f4f5,stroke:#71717a,color:#18181b;
    classDef decision fill:#fff7ed,stroke:#f97316,color:#431407;

    class Handle,Update,View,Notify app;
    class Event,RuntimeMsg,TimerNotice,Continue,Effects,Render,Skip runtime;
    class NeedRender decision;
```

Timer callbacks create Msgs on the runtime thread; task workers return Msgs.
Both reach update without passing through `handleEvent`.
Requested frame events go through `handleEvent`, so an animation app maps
`Event.frame` into its own `Msg` before `update` advances state.

If `handleEvent` returns `null` or is omitted, that event produces no app message.
The runtime still drains pending effects before deciding whether to redraw.
Effect completion messages, such as foreground-command or clipboard results,
go directly to `update` during the drain. Those updates can queue more effects
and request a redraw even when the original event produced no message.

The return edge from `update` resumes effect processing. Follow-up work is
processed in bounded rounds; remaining work continues in a later event-loop
turn. An internal continuation event enters the drain without calling
`handleEvent`.

Redraw is needed if any update in the turn requests it or a terminal resize
occurs. Resize forces a redraw even when `handleEvent` returns `null` or an
update calls `ctx.redraw().skip()`. It still passes through effect drain before
`view` and terminal rendering, so the screen buffer matches the new terminal
size.

Internally, `Events` owns bracketed-paste accumulation and the shared synchronous
`handleEvent`/`update` path. Each message resets redraw suppression before update;
an update error still leaves its message owned by the app. The small `Renderer`
inside Program owns the reusable frame arena and keeps view and terminal paint
timings separate. Program retains event/frame counters, effect-drain boundaries,
forced resize redraws, and the final stats callback for each turn.

## Runtime Configuration

`chasen.run(init, app)` uses `init.gpa` and `init.io`. For explicit configuration,
`chasen.runWith` takes `runtime.allocator`, `runtime.io`, and terminal options.

The terminal requires a concurrent `std.Io` whose reads, waits, and sleeps can
be canceled. With the pinned libvaxis, a POSIX terminal needs at least two
concurrent slots: one for libvaxis' SIGWINCH handler and one for input. Tasks
(worker and supervisor), timers, and frames require additional capacity.
Two slots are the simultaneous terminal baseline. Joining a reader does not
guarantee that a finite backend can immediately reuse its slot; start/restart
can still fail with insufficient capacity. Chasen cleans up and returns the
failure without retrying admission. Use the default Threaded configuration for
ordinary operation, and allow additional capacity for application work.
The SIGWINCH future lives from Tty initialization through terminal teardown,
including foreground commands; stopping the input reader joins only that reader.
Keep the Io alive until `runWith` returns and all terminal cleanup has finished.

The runtime allocator is shared by the runtime thread, application callbacks
(through `ctx.allocator()`), and task workers. Choose an allocator whose
implementation and configuration support concurrent allocation and freeing.
The `std.mem.Allocator` type alone does not guarantee thread safety, and Chasen
does not add synchronization around it. The caller must keep the allocator alive
until `runWith` returns, including shutdown cleanup.

`Surface.frameAllocator()` is separate frame-scoped scratch storage for `view`.
Its memory is reset for the next frame; do not retain it or its allocations in
tasks or persistent application state. A thread-safe runtime allocator does not
make this frame arena safe for worker use. See [text lifetimes](SURFACE.md#text-lifetimes).

## Input and Messages

The internal `TerminalSession` is initialized in its final storage and owns the
TTY buffer, Tty, Vaxis, input loop, terminal modes, resize polling, and suspension
flag. It coordinates reader stop/restart around feature changes and foreground
handoff. Program joins resize polling before the producer shutdown barrier;
reader cancellation needs neither another concurrency slot nor a DSR response.
`TerminalEffects` owns the image registry and processes foreground, clipboard,
and image requests at their existing separate effect stages. App dispatch stays
outside the session, and foreground restore does not emit a new resize event.

`handleEvent` separates raw terminal input from application state transitions.

A terminal key press is not always an application action. The same key event
might become `.quit`, `.move_down`, `.open_picker`, or no message at all,
depending on the current screen and app state. By returning `?Msg`,
`handleEvent` lets the app explicitly decide which events matter.

This keeps `update` focused on domain messages instead of terminal/runtime event
details. Timer notices are converted by their registered callbacks on runtime,
and task results arrive as Msgs. Both skip `handleEvent` and go directly to
`update`. Requested frame events still go
through `handleEvent`, which lets animation apps decide whether a frame matters
for their current state.

For apps that do not need keyboard, mouse, paste, resize, or focus handling,
`handleEvent` can be omitted entirely.

## Effects Through Ctx

The fragments below illustrate independent requests inside `init` or `update`;
callbacks and application-specific values must be supplied by the app.

Chasen does not make `update` return a command value. Instead, `update` receives
`*chasen.Ctx(Msg)` and queues runtime effects explicitly.

Queued effects have [pending request limits](#pending-request-limits). The timer
examples use non-owning Notice values and mandatory callbacks; see
[Timer Notice ownership](RUNTIME_MESSAGE_OWNERSHIP.md#timer-notice-ownership)
before passing references.

```zig
// Stop the runtime after the current update/effect cycle.
ctx.quit();

// Request one future frame event. Animations call this again while they continue.
ctx.frame().request();

// Skip the redraw after this update. Queued effects are still drained.
ctx.redraw().skip();

// Run background work that does not need captured app-owned context.
_ = try ctx.task().spawn(.{
    .run = Task.run,
    .failed = Task.failed,
});

// With no Msg.TimerNotice declaration, use void and a callback.
try ctx.timer().tick("reload", 1_000_000_000, {}, reloadNotice);

// The callback handles both fired and failed outcomes.
try ctx.timer().every("clock", 1_000_000_000, {}, clockNotice);

// Cancel a pending or running timer with this id.
try ctx.timer().cancel("clock");

// Queue a terminal image load. The request id lets the app ignore stale results.
const request_id = try ctx.image().loadPath(path, loaded, failed);

// Release an app-owned terminal image handle when it is no longer displayed.
try ctx.image().unload(handle);

// Send text to the terminal clipboard with a best-effort OSC 52 write.
const clipboard_request_id = try ctx.terminal().copyToClipboard(.{
    .text = text,
    .finished = App.clipboardCopyFinished,
});

// `ClipboardCopyResult.request_id` is the same opaque id. Keep any semantic
// page/surface metadata in app state under this id and take it on completion.
```

`Ctx` borrows an initialized `Requests(Msg)` owner; it holds no pending queues.
Most effects are stored in that owner and drained after `init` or `update` returns.
The runtime supplies its allocator and Io explicitly and keeps it in stable
storage. Apps use the received `*Ctx` only during `init`/`update` on the runtime
thread. Headless tests use an explicitly initialized
[`TestCtx`](RUNTIME_MESSAGE_OWNERSHIP.md#tests-and-migration).
Task cancellation is an immediate notification; it still leaves joining and
result cleanup to the runtime.

`TaskRuntime(Msg)` owns live task nodes, starts workers, reaps completed
supervisors, and handles cancellation and joining. Program binds it to Requests
only in its final storage and unbinds it after joining. Shared terminal event
and completion-buffer types live in `program_types.zig`; backend-independent
frame timing lives in `runtime.zig`. The public root keeps the same event and
option exports.

`TimerRuntime(Msg)` owns typed stable nodes containing copied IDs, Notice,
callback, delay, and Future. The effect
coordinator calls its cancel, tick, and every stages in that order; Program shuts
it down before joining tasks. Same-ID replacement cancels and joins the old Future before
starting the replacement. Tracking capacity is reserved before worker admission.
Workers post copied Notice/callback values, independent of node and ID lifetime,
using the non-owning queue-post helper shared with frames. Completed one-shot
retention is described below.

`ctx.quit()` remains a direct shortcut because it is used by almost every
interactive app. `ctx.allocator()`, `ctx.io()`, and `ctx.now()` are direct
accessors because they are not runtime effects.

`ctx.redraw().skip()` suppresses redraw for the current message only. Its flag
is reset before each `update`; queued effects still drain. Resize redraws even
when the app suppresses redraw.

The internal `Effects(Msg)` owns the runtime-thread completion buffer, the
continuation-wake flag, and the live watch owner. It borrows other owners during each drain;
Program keeps startup, event turns, rendering, and shutdown order explicit.
Each effect-drain pass processes runtime-thread completions, foreground commands,
clipboard writes, watch reconciliation/notices, tasks, timer cancels, one-shot timers, repeating timers, images,
and frame requests in that order. Follow-up synchronous effects are processed
in at most eight rounds. Remaining work schedules one coalesced continuation
event. If the queue is full, its existing events already guarantee another turn;
the flag stays clear so a later drain can enqueue a wake.
The eight-round limit bounds repeated passes, not elapsed time: a long-running
callback or foreground command can still delay the event loop.

Queued request stages detach their fixed-capacity value batch immediately before use.
Follow-up requests occupy separate pending storage, so an update cannot overwrite
the batch being processed. On error, the stage releases its unconsumed suffix;
the request owner separately releases new pending work. Detaching adds no heap
allocation and does not change the existing stage order or queue limits.

For task callback signatures, admission-error handling, cancellation, cleanup,
and worker concurrency costs, see [Runtime Message Ownership](RUNTIME_MESSAGE_OWNERSHIP.md).
The [task cancellation example](../examples/task_cancellation/main.zig) shows
owned work, replace/close actions, and generation checks for late results.

## Pending Request Limits

Most effects first enter a fixed-capacity pending queue in `Requests`. Its slots
count requests that the runtime has not yet taken for processing. Each stage of
effect drain detaches its batch and empties that pending queue, making the slots
available for new requests even while the detached work is running.

The current capacities and queue-full errors are:

| Request through `Ctx` | Pending capacity | Queue-full error |
| --- | --- | --- |
| `task().spawn` / `spawnOwned` | 16 shared | `TaskLimitExceeded` |
| `timer().tick` | 8 | `TimerLimitExceeded` |
| `timer().every` | 8 | `TimerLimitExceeded` |
| `timer().cancel` | 8 | `TimerCancelLimitExceeded` |
| `image().loadPath` | 8 | `TerminalImageLoadLimitExceeded` |
| `image().unload` | 8 | `TerminalImageUnloadLimitExceeded` |
| `terminal().runForegroundCommand` | 1 | `ForegroundCommandLimitExceeded` |
| `terminal().copyToClipboard` | 4 | `ClipboardCopyLimitExceeded` |

These are current implementation capacities, not configurable settings or
guarantees that the numbers will remain unchanged. Handle admission errors.
For example, submitting a seventeenth task before the task stage drains the
queue fails; already-running tasks do not occupy those pending slots. Replacing
an entry already pending in the same `tick` or `every` queue reuses its node
and slot without allocation. `every(0)` returns `InvalidInterval` before any
allocation or replacement; `tick(0)` is allowed.
An accepted `cancel` removes matching pending timers and queues cancellation of
running timers; if admission fails, it leaves those timers unchanged.

These limits do not cap the total number of running tasks or timers, the number
of bytes in their payloads, or the runtime's total memory use. Backend concurrency
limits are separate, and starting accepted work can still fail. `frame().request`
coalesces requests; `task().requestCancel` notifies directly instead of using a
queue in this table.

Watches instead retain at most eight desired IDs across pending and active
generations. A new ID beyond that limit returns `WatchLimitExceeded`; replacement
of an existing ID reuses its slot. See [Filesystem watching](#filesystem-watching).

Ownership on admission depends on the API:

- `spawnOwned` transfers its context only on success. On an admission error,
  the caller still owns it and no task callback runs. After success, Chasen owns
  cleanup, including when the task never starts. See the
  [owned-task example](RUNTIME_MESSAGE_OWNERSHIP.md#queueing-an-owned-task).
- Timer calls allocate a typed node with copied ID, and copy the non-owning
  Notice. Referents remain caller-owned; use explicit Borrowed as described in
  [Timer Notice ownership](RUNTIME_MESSAGE_OWNERSHIP.md#timer-notice-ownership).
- Image path loads, clipboard writes, and foreground commands own copies of their
  queued inputs after admission. The caller retains the original inputs. A
  foreground `.dir` cwd duplicates the descriptor; the caller retains the
  original. Failed admission releases any partially acquired internal copies.
- A rejected `image().unload` has not scheduled release of that handle. The app
  must still arrange its release, for example by queueing it in a later update.

Queue-full errors are only part of each API's error set. Copying inputs can fail
with `OutOfMemory`; task admission can return `TaskIdExhausted`; foreground
requests also validate their inputs. A successful call means admission, not
successful execution or delivery. Timer tracking/worker start failures are
reported to the registered callback; see [Timers and Frames](#timers-and-frames).

## Effect Contract Overview

Admission, execution, and result delivery are separate stages. On an admission
error, handle the error in `init`/`update`: choose a fallback, retry in a later
update, or propagate it to end the run. Repeating a queue-full call in a tight
loop inside the same update does not let the runtime drain pending requests.
This is different from a worker waiting to deliver a result into a full event
queue; those retries and cancellation/shutdown ownership are handled by the
runtime. See [message ownership](RUNTIME_MESSAGE_OWNERSHIP.md#ownership-states).

| Effect | Ownership after admission | Execution and result | Cancellation / shutdown |
| --- | --- | --- | --- |
| Task | `spawnOwned` transfers context cleanup; borrowed referents stay app-owned. | `run` returns Msg or Canceled (no Msg); `failed` handles start failure. Work errors belong in Msg. | Cooperative `requestCancel`; cleanup also runs for accepted work discarded before start. Queued Msgs are not revoked. |
| Timer | Runtime owns node/ID and copies non-owning Notice; referents stay app-owned. | `notify` receives `.fired` or start `.failed`, and may return Msg or null. | Cancel/replacement does not retract queued notices. Shutdown drops notices without calling `notify`. |
| Filesystem watch | Runtime copies root and filter paths. | Runtime-thread `notify` receives ready/dirty/terminal values; no native event payload enters Msg. | Cancel/replacement invalidates old notices before Msg creation. Runtime stops and joins the native producer before freeing its input. |
| Foreground command | Runtime owns copied argv/environment/path or duplicated cwd descriptor. | `finished` reports exit, signal, stopped job, failure, or abandonment; normal delivery follows TUI resume. | No per-request cancel API. Shutdown abandons queued commands; abandonment/fatal-restore Msgs use undelivered cleanup. |
| Clipboard copy | Runtime owns copied text. | `finished` reports local send/failure; `.sent` does not prove clipboard acceptance. | No per-request cancel API; pending text is released without `finished` during shutdown. |
| Image path load | Runtime owns copied path; app manages a delivered image handle. | `loaded` / `failed` reports loader outcome, including unsupported loading. | No per-request cancel API; unload stale handles. Shutdown releases remaining registry handles. |
| Frame request | No payload ownership; repeated requests coalesce. | A frame event goes through `handleEvent`; start failure consumes the request without a failure callback. | Shutdown cancels the producer; foreground suspension cancels and reschedules it. |

`image().unload` queues handle release without a completion callback;
`redraw().skip` changes the current update's redraw decision without producing
a result. These operations do not share the task/timer notification lifecycle.

Once a Msg reaches `update`, its ownership belongs to the app even if update
fails. Undelivered owned Msgs follow the root Msg cleanup policy. For exact
cleanup order and callback behavior, see
[task ownership](RUNTIME_MESSAGE_OWNERSHIP.md#task-context-and-cancellation),
[timer ownership](RUNTIME_MESSAGE_OWNERSHIP.md#timer-notice-ownership), and the
terminal-effect sections below.

## Filesystem Watching

Linux uses inotify and macOS uses FSEvents. Other native targets, including
Windows, finish accepted starts with `failed(.unsupported)`. The runtime-only
Wasm API compiles, but browser watching is unsupported.

```zig
const request_id = try ctx.watch().start(1, .{
    .path = "config",         // a directory; relative to cwd at native startup
    .select = "settings.ini", // exact relative entry, including atomic replacement
}, watchNotice);
// Cancel from a later update (start then cancel in one update starts nothing):
ctx.watch().cancel(1);        // allocation-free; an unknown ID is a no-op

fn watchNotice(notice: chasen.WatchNotice, _: std.mem.Allocator) ?Msg {
    return .{ .watch = notice };
}
```

The caller's `u64` ID names a watch. Each accepted start returns a distinct
`WatchRequestId` for that run. `WatchNotice` contains only `id`, `request_id`, and
`outcome`; store application metadata outside it. The callback runs on the runtime
thread, may return Msg or null, and should be short. Request again from the Msg's
`update`, using the received Ctx.

`start` copies its path/rules before acceptance. Invalid input, allocation, ID
exhaustion, or a full watch table rejects the call without changing the old watch.
Acceptance is not readiness: `ready` follows native coverage establishment. Begin
the initial read then, and retain any `changed`/`rescan` arriving during a slow read
so a successor read can reconcile it. Notifications are coalesced dirty hints,
not an operation log or a snapshot-freshness guarantee.

| Outcome | Meaning and consumer action |
| --- | --- |
| `ready` | Coverage established; begin the initial read. |
| `changed` | Selected data may have changed; read current state. |
| `rescan` | Coverage remains healthy, but the change is coarse; reconcile current state. |
| `failed` | This generation ended and its resources were released. Choose a new start or a fallback. |

Failure reasons are `unsupported`, `path_not_found`, `not_directory`,
`access_denied`, `out_of_memory`, `resource_limit`, `worker_unavailable`,
`io_failure`, `root_lost`, `overflow`, and `coverage_lost`. Overflow or uncertain
coverage is terminal; Chasen does not automatically rebuild or retry. Failure
takes priority over pending ready/dirty notices. Cancellation, replacement, and
quit discard old notices before invoking the callback. An accepted replacement's
startup failure does not revive the previous generation.

Within one update, start then cancel starts nothing; cancel then start or several
replacements starts only the last accepted generation. Cancel/replacement changes
the desired generation immediately; the next effect drain stops and joins stale
producers. At most eight notices are delivered per drain in round-robin order.
Full queues and normal foreground close/reopen retain mailbox state; after reopen
it is drained without requiring another filesystem event or keypress.

`recursive` defaults to true. With false, precise notifications cover only direct
entries and `select` cannot contain a slash. `select` is one exact relative path. `exclude`
accepts up to 16 `.exact` or `.subtree` relative paths; subtree matching uses path
component boundaries. Rules cannot be absolute or contain empty, `.` or `..`
components. There are no globs or Git-specific rules.

For a repository-root watch, an application can set
`.exclude = &.{ .{ .subtree = ".git" }, .{ .subtree = "zig-out" } }` to suppress
precise Git metadata and build-output notifications. Add `.zig-cache` the same
way if needed. These are caller-chosen paths, not built-in Git policy.

Filters select precise notifications, not native coverage. Coarse changes and
coverage/identity failures bypass filters; on Linux, excluded directories still
consume the registration budget. On macOS, directory/coarse events and uncertain
case, Unicode spelling, or root-prefix matches produce `rescan`, even when a filter
or `recursive = false` would exclude a precise event. macOS requires UTF-8 paths
and filters; unsupported encoding ends the accepted generation with
`failed(.unsupported)`.

The root must be a directory; watch a file through its parent
and `select`. A root symlink resolves once to its canonical target at startup;
retargeting the alias does not switch the watch. Descendant symlinks are not
traversed. Detected root/ancestor identity loss is terminal. Inotify cannot report
every filesystem operation (for example, mounting over a directory), so consumers
that need stronger freshness must retain their own reconciliation policy.

Limits are internal, not public settings. Both backends allow eight watches/run,
4,095 bytes/path, depth 64, and 16 KiB copied input/watch. Input-limit rejection is
synchronous; native exhaustion ends with `failed(.resource_limit)`.

Linux additionally limits each watch to 4,096 registered directories including
ancestors and 1 MiB stored paths, each instance to 65,536 registrations, and each
scan/catch-up pass to 65,536 entries/events. Each active Linux watch uses one
thread and two persistent FDs; stop wakes idle poll without allocation.

macOS uses one FSEvents stream and serial dispatch queue per watch, with a fixed
root/ancestor identity snapshot. Canonical and event paths have the same byte/depth
limits above. Each callback accepts at most 65,536 events and 1 MiB of path bytes,
without allocating or walking the tree. Dropped events terminate with `overflow`;
root/ancestor loss with `root_lost`; event-ID wrap, mount/unmount, or unknown flags
with `coverage_lost`. Stop invalidates the stream, and join drains callbacks before
releasing the stream, queue, and callback context. Framework-owned process-wide
pools may remain after the last watch; cleanup does not promise a cold-process
FD/thread count.

Unused watching adds only fixed metadata, with no allocation, thread, native
handle, filesystem I/O, or periodic wake. Both backends join before freeing native
input and storage. This assumes local filesystems and completing OS calls, not
forcibly interruptible I/O. Native notifications cannot detect every silent service
failure; consumers needing stronger freshness retain their own reconciliation.

The [filesystem_watch example](../examples/filesystem_watch/main.zig) reads a small
file after ready/dirty and leaves retry/manual reading to the user:

```sh
mkdir -p watch-demo
printf 'hello\n' > watch-demo/message.txt
zig build run-filesystem_watch
```

Edit or atomically replace that file from another terminal. `s` starts/replaces,
`c` cancels, `r` reads manually (also after unsupported/failure), and `q` quits.
The example reads at most 4 KiB synchronously for clarity; slow work belongs in
an application task. For generated Msg cleanup, see
[Watch Notice ownership](RUNTIME_MESSAGE_OWNERSHIP.md#watch-notice-ownership).

## Timers and Frames

`tick(id, delay_ns, notice, notify)` schedules one notification;
`every(id, interval_ns, notice, notify)` repeats until canceled or replaced.
Notice is the dedicated `Msg.TimerNotice` type, or void when omitted. Root Msg
aliases and recursively nested bare pointers/slices are rejected. References
must use genuine `Borrowed(Ref)` wrappers. Simple applications need no Notice
enum or generation:

```zig
fn clockNotice(_: void, outcome: chasen.TimerOutcome, _: std.mem.Allocator) ?Msg {
    return switch (outcome) {
        .fired => .tick,
        .failed => .timer_unavailable,
    };
}
// Inside init/update:
try ctx.timer().every("clock", std.time.ns_per_s, {}, clockNotice);
```

The mandatory callback receives `.fired` or
`.failed(error.OutOfMemory / error.ConcurrencyUnavailable)` on the runtime
thread. It may return a Msg (including an owned value using its allocator), or
explicitly return null. It must not block or reenter effects/runtime driving.
Failure handlers should release application waiting/running state. An accepted
request that cannot start invokes the failure path exactly once; it cannot also
fire. There is no automatic retry. Cancellation, replacement, quit, and shutdown
do not manufacture start failures.

IDs are copied into the node's allocation; temporary ID strings are allowed.
Replacing an ID still pending in the same queue reuses that node. Running
replacement cancels and joins the old worker before starting the new one.
`every(0)` fails with `InvalidInterval` before allocation or state changes;
`tick(0)` is allowed. Admission errors leave existing pending/running timers
unchanged. A valid replacement whose later start fails does not restore the
old timer. Tracking storage is reserved before worker admission, eliminating
a firing-versus-tracking-failure race.

`cancel(id)` removes matching pending timers and queues cancellation for a
running timer. It can fail with OutOfMemory or TimerCancelLimitExceeded; failure
leaves existing timers intact. In one update, `cancel(id); tick(id, ...)` keeps
the new tick: stages process cancel, then tick, then every. If both timer kinds
use the same ID, every is processed last. A notice already posted is not
retracted; carry application generations/identity in Notice when staleness
matters. See the [tick example](../examples/tick/main.zig).

Repeating timers use fixed delay: wait, post Notice, then wait again. They do
not compensate for update/render time and skip firing during foreground
suspension. Queue delivery uses cancellable retries without making the runtime
thread post to its own full queue. Runtime converts a fired Notice immediately
before update; failure Msgs use the completion buffer. Shutdown drops queued
notices without invoking callbacks. See
[Timer Notice ownership](RUNTIME_MESSAGE_OWNERSHIP.md#timer-notice-ownership)
for Borrowed lifetime and generated Msg cleanup.

One allocation stores each pending/running node and its ID; no Notice payload
box or fixed inline-size limit is used. A large common Notice increases every
node/notification's size, and callback-created owned Msgs can allocate. This
contract does not promise lower total allocation bytes or RSS.

Completed one-shot nodes are joined and reclaimed at the next effect-drain
entrance. The worker publishes completion after its work, then tries one
payload-free wake without waiting for queue capacity. If the queue is full,
an existing event supplies that next turn. Completion after the fired notice
was consumed still produces a wake, so idle reclamation needs no extra user
input, same-ID registration, or shutdown.

The completion flag is not proof that the backend has returned: runtime awaits
the Future before freeing its node and copied ID. Reaping skips active timers,
including long sleeps and notice-post retries. It may wait for a completed
worker's final finite wake/backend return; it holds no event-queue lock.
Foreground commands or long application callbacks can delay effect drains;
there is no wall-clock reclamation deadline. With fair backend scheduling and
finite app work, the next effect-drain opportunity makes progress. Registry
capacity may retain its concurrency high-water mark, while completed node/ID/
Future storage does not grow with the total number of sequential timer IDs.

`ctx.frame().request` requests one future frame event paced from the last
delivered frame, and is coalesced while a frame is already in flight. Animation
code should use `Frame.delta_ns` or `Frame.now_ns` for time-based movement
instead of assuming an exact frame rate. If an app has been idle without
frames, or if a foreground command interrupts a scheduled frame, the next
delivered frame can include a large elapsed delta.

Internally, `FrameRuntime` owns the single frame future and the delivered
timestamp/index. Receiving a frame joins its producer before advancing that
timeline. A frame canceled during foreground suspension is joined and requested
again without advancing either value. Requests coalesce while a frame is in
flight; start failure consumes the request, and shutdown cancels the producer.

## Clipboard

Terminal clipboard writes use OSC 52 and are best-effort. A `.sent` result means
Chasen emitted the clipboard sequence to the tty; it does not prove that the
terminal or tmux accepted the payload. Detectable local write failures are
reported through the `finished` callback. `copyToClipboard` returns a
`ClipboardCopyRequestId`, and the callback receives the same id in
`ClipboardCopyResult`. Chasen owns the physical write only; apps should correlate
that id with request-time page or operation-surface metadata when completion
presentation depends on semantic origin.

## Foreground Commands

Use `ctx.terminal().runForegroundCommand` to run an interactive external command
with terminal ownership temporarily handed off from the TUI. This fragment
belongs in `update`; the callback maps completion into an application message:

```zig
_ = try ctx.terminal().runForegroundCommand(.{
    .argv = &.{ "vi", "notes.txt" },
    .finished = App.commandFinished,
});
```

```zig
fn commandFinished(result: chasen.ForegroundCommandResult) Msg {
    return .{ .command_finished = result };
}
```

Declare `command_finished: chasen.ForegroundCommandResult` in `Msg` and handle
its outcome in `update`. Completion includes the request id and an exit code,
signal, stopped-job result, runtime failure, or abandonment. Normal app-message
delivery is deferred until TUI resume. A stopped job is terminated and reaped;
this API does not keep resumable shell jobs. Cleanup or terminal-restoration
failures are fatal to the runtime; their callback messages are disposed as
undelivered rather than passed to `update`.

Commands execute the supplied argv directly, without shell parsing. On Linux and
macOS, the terminal runtime opens the application's controlling terminal
(`/dev/tty`) through libvaxis. The child's stdin, stdout, and stderr all connect
to that tty; they do not inherit the parent's stdin/stdout/stderr redirections.

Foreground execution requires a build target whose minimum OS version is Linux
5.10 or later, or macOS 13 or later. This check uses the configured target's
minimum version, not the running OS's version string. Linux also probes
`close_range` at runtime: the syscall must be available and permitted. A missing
syscall or a sandbox policy that rejects the probe makes execution unsupported.
macOS does not require `close_range`.

Other target OSes, including Windows, are unsupported. When the support check
rejects execution, no child is launched and the `finished` callback receives a
result whose outcome is `.failed` with `.stage = .unsupported` and
`.error_name = "Unsupported"`. These OS requirements apply specifically to
foreground commands. See the
[foreground command example](../examples/foreground_command/main.zig).

Arguments are copied while queueing. The default cwd and environment are inherited
at spawn time. A `.cwd = .{ .path = path }` copies the path but resolves it at
spawn time; `.cwd = .{ .dir = dir }` duplicates an open directory descriptor and
preserves directory identity across renames. The caller retains its original
handle. `.environment = .{ .replace = &map }` copies the map, including an empty
replacement. A bare executable name uses the parent's PATH even with a replacement
environment; use an absolute executable path when that distinction matters.

## Terminal Images and Options

`ctx.image().loadPath` needs a loader configured through
`chasen.runWith`'s `terminal.image_path_loader` field. The default is null, so
`chasen.run` reports `.unsupported` for path loads. Chasen provides image handles
and placement; an external adapter supplies decoding and transmission.

In an app with a loader matching `chasen.TerminalImagePathLoaderFn`:

```zig
try chasen.runWith(.{
    .runtime = .{ .allocator = init.gpa, .io = init.io },
    .terminal = .{
        .env_map = init.environ_map,
        .image_path_loader = image_loader,
    },
}, App{});
```

Custom image loaders using `TerminalImageLoaderVaxis.transmitImage` now pass
`(allocator, tty, bytes, width, height, format)`. Use a PNG file's bytes for
`.png`, or packed pixels for `.rgb` and `.rgba`. `loadImage` reads PNG files
and PNG buffers. To send bytes that are already Base64-encoded, use
`transmitPreEncodedImage(tty, bytes, width, height, format)`.

The optional `image_loader_context` is caller-owned. Image load callbacks receive
a request id for stale-result checks. Delivered image handles are app-managed:
queue `ctx.image().unload(handle)` when no longer needed, including stale loads.
During shutdown the runtime releases remaining registry handles; see
[message ownership](RUNTIME_MESSAGE_OWNERSHIP.md#runtime-thread-callbacks).

Other `runWith` options include opt-in mouse reporting (`terminal.mouse`),
cell-based mouse coordinates by default, and opt-in Kitty keyboard support
(`terminal.keyboard_protocol = .kitty`). The default keyboard protocol is
`.legacy`. Runtime options expose optional stats and trace callbacks; see the
[runtime_stats](../examples/runtime_stats/main.zig) and
[runtime_trace](../examples/runtime_trace/main.zig) examples.

## Browser / Wasm Boundary

The package exports `chasen_runtime` separately from the terminal `chasen_core` module.
It exposes backend-independent Ctx, ownership, stats, trace, and effect-policy
types. `zig build check-runtime-wasm` compiles a small usage check for
`wasm32-freestanding`; it does not validate a browser renderer or every API.

Apps can share model/update logic, but need their own browser view and runner.
`BrowserInitialEffects` describes an experimental subset: message dispatch,
timers, frames, redraw suppression, and quit. Tasks and terminal-specific effects
are outside that subset. Chasen does not ship a browser implementation of
terminal `Surface`.
