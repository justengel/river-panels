//! The layout engine, exported for the panel page.
//!
//! The page writes one command into the scratch buffer and calls `demo_cmd`.
//! `demo_scene` then fills a buffer the page reads. Codes: 0 ok, 1 pinned,
//! 2 no focused window, 3 no focused pane, 4 nothing to undo, 5 unknown
//! window, 6 unknown command, 7 bad flags, 8 bad tab, 9 out of memory,
//! 10 any other refusal.

const std = @import("std");
const layout = @import("layout.zig");
const cli = @import("cli.zig");

var ready: bool = false;
var session: layout.Session = undefined;
var scratch: [2048]u8 = undefined;
var scene: std.ArrayList(u8) = .empty;

const fallback = "M -1 0 0 -1 0 0 28\n";

export fn demo_init() i32 {
    if (ready) return 0;
    session = layout.Session.init(std.heap.wasm_allocator) catch return 9;
    ready = true;
    return 0;
}

export fn demo_scratch() [*]u8 {
    return &scratch;
}

export fn demo_scratch_len() u32 {
    return scratch.len;
}

export fn demo_cmd(len: u32) i32 {
    if (!ready) return 10;
    if (len > scratch.len) return 7;
    var buf: [2048]u8 = undefined;
    const action = cli.parseLine(scratch[0..len], &buf) catch |err| return code(err);
    switch (action) {
        .list, .theme_show => {},
        .theme_background => |request| session.applyBackground(request) catch |err| return code(err),
        .theme_preset => |name| session.applyPreset(name) catch |err| return code(err),
        .grant, .startup, .bind, .screenshot, .idle => return 10,
        .share => |cmd| {
            const text = cli.runShare(&session, cmd, std.heap.wasm_allocator) catch |err| return code(err);
            std.heap.wasm_allocator.free(text);
        },
        .layout => |cmd| session.apply(cmd) catch |err| return code(err),
    }
    return 0;
}

export fn demo_scene(width: u32, height: u32) i32 {
    if (!ready) return 10;
    const w: u32 = if (width == 0) 800 else @min(width, 8192);
    const h: u32 = if (height == 0) 600 else @min(height, 8192);
    rebuild(w, h);
    return 0;
}

export fn demo_scene_ptr() [*]const u8 {
    if (scene.items.len == 0) return fallback.ptr;
    return scene.items.ptr;
}

export fn demo_scene_len() u32 {
    if (scene.items.len == 0) return fallback.len;
    return @intCast(scene.items.len);
}

fn rebuild(w: u32, h: u32) void {
    var allocating: std.Io.Writer.Allocating = .init(std.heap.wasm_allocator);
    defer allocating.deinit();
    session.writeScene(.{ .x = 0, .y = 0, .width = w, .height = h }, &allocating.writer) catch {
        replace(fallback);
        return;
    };
    replace(allocating.written());
}

fn replace(bytes: []const u8) void {
    scene.clearRetainingCapacity();
    scene.appendSlice(std.heap.wasm_allocator, bytes) catch scene.clearRetainingCapacity();
}

fn code(err: anyerror) i32 {
    if (err == error.Pinned) return 1;
    if (err == error.NoFocusedWindow) return 2;
    if (err == error.NoFocusedPane) return 3;
    if (err == error.NothingToUndo) return 4;
    if (err == error.UnknownWindow) return 5;
    if (err == error.BadCommand) return 6;
    if (err == error.MissingFlag or err == error.BadFlag) return 7;
    if (err == error.BadTab) return 8;
    if (err == error.OutOfMemory) return 9;
    return 10;
}
