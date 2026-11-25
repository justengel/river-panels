//! Tab chrome for a River session.
//!
//! The layout engine stays the source of truth. This file turns an
//! arrangement into the shell geometry a session would draw, and it maps
//! the four session keys onto the commands that already exist.
//!
//! A `river_shell_surface_v1` is positioned with its node's `set_position`
//! and sized by the buffer the session commits. This file is that geometry.
//! The Wayland messages are in `wire.zig`. Nothing here opens a socket.
//!
//! One window still has one position. A second live copy is not drawn.
//! A collapsed pane's content rectangle is empty. The window adapter keeps
//! hiding that window; this file does not propose a zero size for it.

const std = @import("std");
const layout = @import("layout.zig");
const grants = @import("grants.zig");

/// xkbcommon keysyms. Tab, Up, Down, and Return.
pub const Keysym = struct {
    pub const tab: u32 = 0xff09;
    pub const up: u32 = 0xff52;
    pub const down: u32 = 0xff54;
    pub const ret: u32 = 0xff0d;
};

/// `river_seat_v1.modifiers`. Alt is mod1.
pub const Mod = struct {
    pub const shift: u32 = 1;
    pub const alt: u32 = 8;
};

const Binding = struct {
    keysym: u32,
    modifiers: u32,
    action: []const u8,
    kind: union(enum) {
        layout: layout.Command,
        confirm,
    },
};

const bindings = [_]Binding{
    .{ .keysym = Keysym.tab, .modifiers = Mod.alt, .action = "panel next", .kind = .{ .layout = .{ .cycle_panel = .next } } },
    .{ .keysym = Keysym.tab, .modifiers = Mod.alt | Mod.shift, .action = "panel previous", .kind = .{ .layout = .{ .cycle_panel = .previous } } },
    .{ .keysym = Keysym.down, .modifiers = Mod.alt, .action = "workspace next", .kind = .{ .layout = .{ .cycle_workspace = .next } } },
    .{ .keysym = Keysym.up, .modifiers = Mod.alt, .action = "workspace previous", .kind = .{ .layout = .{ .cycle_workspace = .previous } } },
    .{ .keysym = Keysym.ret, .modifiers = Mod.alt, .action = "grant confirm", .kind = .confirm },
};

pub const binding_count: usize = bindings.len;

pub fn bindingSpec(index: usize) struct { keysym: u32, modifiers: u32 } {
    return .{ .keysym = bindings[index].keysym, .modifiers = bindings[index].modifiers };
}

pub fn bindingText(gpa: std.mem.Allocator) ![]u8 {
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();
    for (bindings) |binding| {
        try allocating.writer.print("binding {d} {d} {s}\n", .{ binding.keysym, binding.modifiers, binding.action });
    }
    return try allocating.toOwnedSlice();
}

/// A press applies the bound command. The protocol also sends a release
/// of the same key; that does not cycle again.
pub fn press(session: *layout.Session, keysym: u32, modifiers: u32) !void {
    const binding = find(keysym, modifiers) orelse return error.Unbound;
    switch (binding.kind) {
        .layout => |cmd| try session.apply(cmd),
        .confirm => try grants.confirm(session),
    }
}

pub fn release(keysym: u32, modifiers: u32) !void {
    if (find(keysym, modifiers) == null) return error.Unbound;
}

fn find(keysym: u32, modifiers: u32) ?Binding {
    for (bindings) |binding| {
        if (binding.keysym == keysym and binding.modifiers == modifiers) return binding;
    }
    return null;
}

/// One `shell` line per bar, then its `tab` slots, then one `content` line
/// per pane. Coordinates are the output origin plus the layout rectangle.
/// The caller frees the result.
pub fn writeShell(session: *const layout.Session, output: layout.Rect, origin_x: i32, origin_y: i32, gpa: std.mem.Allocator) ![]u8 {
    var arranged = try session.arrange(output, gpa);
    defer arranged.deinit();
    return writeFrames(session, &arranged, origin_x, origin_y, gpa);
}

/// One cover line per output while the desk is locked. An open desk is empty.
pub fn writeCovers(session: *const layout.Session, gpa: std.mem.Allocator) ![]u8 {
    if (!session.isLocked()) return gpa.dupe(u8, "");
    var order = try gpa.alloc(usize, session.outputLen());
    defer gpa.free(order);
    for (order, 0..) |*slot, index| slot.* = index;
    var i: usize = 1;
    while (i < order.len) : (i += 1) {
        var j = i;
        while (j > 0 and session.outputInfo(order[j - 1]).id > session.outputInfo(order[j]).id) : (j -= 1) {
            const tmp = order[j - 1];
            order[j - 1] = order[j];
            order[j] = tmp;
        }
    }
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    errdefer allocating.deinit();
    for (order) |index| {
        const info = session.outputInfo(index);
        try allocating.writer.print("cover {} {} {} {} {}\n", .{
            info.id,
            info.x,
            info.y,
            info.width,
            info.height,
        });
    }
    return try allocating.toOwnedSlice();
}

/// Bars for the windows on one monitor. One monitor keeps today's geometry.
/// An output with no windows on the focused workspace is an empty string.
pub fn writeOutputShell(session: *const layout.Session, id: layout.OutputId, gpa: std.mem.Allocator) ![]u8 {
    const info = outputNamed(session, id) orelse return error.UnknownOutput;
    const rect = layout.Rect{ .x = 0, .y = 0, .width = info.logicalWidth(), .height = info.logicalHeight() };
    if (session.outputLen() < 2) return writeShell(session, rect, info.x, info.y, gpa);
    var arranged = try session.arrangeOutput(id, gpa);
    defer arranged.deinit();
    return writeFrames(session, &arranged, info.x, info.y, gpa);
}

fn outputNamed(session: *const layout.Session, id: layout.OutputId) ?layout.OutputInfo {
    var index: usize = 0;
    while (index < session.outputLen()) : (index += 1) {
        const info = session.outputInfo(index);
        if (info.id == id) return info;
    }
    return null;
}

fn writeFrames(session: *const layout.Session, arranged: *const layout.Arrangement, origin_x: i32, origin_y: i32, gpa: std.mem.Allocator) ![]u8 {
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();
    const writer = &allocating.writer;

    var index: usize = 0;
    while (index < arranged.frames.len) {
        const pane = arranged.frames[index].pane;
        const content = arranged.frames[index].content;
        while (index < arranged.frames.len and arranged.frames[index].pane == pane) : (index += 1) {
            const frame = arranged.frames[index];
            try writer.print("shell {d} {s} {d} {d} {d} {d} {s} {s}\n", .{
                frame.pane,
                @tagName(frame.edge),
                frame.bar.x + origin_x,
                frame.bar.y + origin_y,
                frame.bar.width,
                frame.bar.height,
                labelName(frame.label_mode),
                @tagName(frame.name_orientation),
            });
            for (frame.tabs, 0..) |tab, slot| {
                const span = tabSpan(frame, slot);
                const title = session.windowTitle(tab) orelse "";
                const selected: u8 = if (frame.selected == tab) 1 else 0;
                try writer.print("tab {d} {s} {d} {d} {d} {d} {d} {d} {s}\n", .{
                    frame.pane,
                    @tagName(frame.edge),
                    slot,
                    span.x + origin_x,
                    span.y + origin_y,
                    span.width,
                    span.height,
                    selected,
                    title,
                });
            }
        }
        try writer.print("content {d} {d} {d} {d} {d}\n", .{
            pane,
            content.x + origin_x,
            content.y + origin_y,
            content.width,
            content.height,
        });
    }
    return try allocating.toOwnedSlice();
}

const Slot = struct { x: i32, y: i32, width: u32, height: u32 };

fn tabSpan(frame: layout.PaneFrame, slot: usize) Slot {
    const count = frame.tabs.len;
    const along = switch (frame.edge) {
        .top, .bottom => frame.bar.width,
        .left, .right => frame.bar.height,
    };
    const start = slotStart(along, count, slot);
    const len = slotLen(along, count, slot);
    return switch (frame.edge) {
        .top, .bottom => .{
            .x = frame.bar.x + @as(i32, @intCast(start)),
            .y = frame.bar.y,
            .width = len,
            .height = frame.bar.height,
        },
        .left, .right => .{
            .x = frame.bar.x,
            .y = frame.bar.y + @as(i32, @intCast(start)),
            .width = frame.bar.width,
            .height = len,
        },
    };
}

fn slotStart(total: u32, count: usize, slot: usize) u32 {
    var start: u32 = 0;
    for (0..slot) |index| start += slotLen(total, count, index);
    return start;
}

fn slotLen(total: u32, count: usize, slot: usize) u32 {
    if (count == 0 or total == 0) return 0;
    const n: u32 = @intCast(count);
    const base = total / n;
    const extra = total % n;
    return base + @intFromBool(slot < extra);
}

fn labelName(mode: layout.LabelMode) []const u8 {
    return switch (mode) {
        .icon => "icon",
        .name => "name",
        .vertical_text => "vertical-text",
        .id => "id",
    };
}

const screen = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

fn fresh() !layout.Session {
    return layout.Session.init(std.testing.allocator);
}

fn shellOf(session: *const layout.Session, origin_x: i32, origin_y: i32) ![]u8 {
    return writeShell(session, screen, origin_x, origin_y, std.testing.allocator);
}

test "bindings are the four session keys" {
    const text = try bindingText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\binding 65289 8 panel next
        \\binding 65289 9 panel previous
        \\binding 65364 8 workspace next
        \\binding 65362 8 workspace previous
        \\binding 65293 8 grant confirm
        \\
    , text);
}

test "two tabs share the top bar and the content sits below it" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 400 28 0 Firefox
        \\tab 1 top 1 400 0 400 28 1 Terminal
        \\content 1 0 28 800 572
        \\
    , text);
}

test "one pane can draw a bar on the top and the left" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Terminal" }, .edge = .left } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 0 Firefox
        \\shell 1 left 0 28 28 572 name horizontal
        \\tab 1 left 0 0 28 28 572 1 Terminal
        \\content 1 28 28 772 572
        \\
    , text);
}

test "a pane can draw a bar on every edge" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try session.apply(.{ .new_window = .{ .title = "Mail" } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Terminal" }, .edge = .left } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Notes" }, .edge = .bottom } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Mail" }, .edge = .right } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 0 Firefox
        \\shell 1 bottom 0 572 800 28 name horizontal
        \\tab 1 bottom 0 0 572 800 28 0 Notes
        \\shell 1 left 0 28 28 544 name horizontal
        \\tab 1 left 0 0 28 28 544 0 Terminal
        \\shell 1 right 772 28 28 544 name horizontal
        \\tab 1 right 0 772 28 28 544 1 Mail
        \\content 1 28 28 744 544
        \\
    , text);
}

test "label mode is name, icon, or vertical text" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .change_label_mode = .icon });
    const icon = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(icon);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 icon horizontal
        \\tab 1 top 0 0 0 800 28 1 Firefox
        \\content 1 0 28 800 572
        \\
    , icon);

    try session.apply(.{ .change_label_mode = .vertical_text });
    try session.apply(.{ .change_name_orientation = .vertical });
    const vertical = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(vertical);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 vertical-text vertical
        \\tab 1 top 0 0 0 800 28 1 Firefox
        \\content 1 0 28 800 572
        \\
    , vertical);
}

test "shell coordinates include the output origin" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const text = try shellOf(&session, 100, 40);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 100 40 800 28 name horizontal
        \\tab 1 top 0 100 40 800 28 1 Firefox
        \\content 1 100 68 800 572
        \\
    , text);
}

test "an empty sibling pane still has a bar and its own content" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 400 28 name horizontal
        \\tab 1 top 0 0 0 400 28 1 Firefox
        \\content 1 0 28 400 572
        \\shell 2 top 400 0 400 28 name horizontal
        \\content 2 400 28 400 572
        \\
    , text);
}

test "a dialog is not a tab bar" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Save") == null);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 1 Firefox
        \\content 1 0 28 800 572
        \\
    , text);
}

test "a collapsed pane has an empty content rectangle" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .collapse = .{ .title = "Terminal" } });
    const text = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 400 28 0 Firefox
        \\tab 1 top 1 400 0 400 28 1 Terminal
        \\content 1 0 0 0 0
        \\
    , text);
    try std.testing.expect(std.mem.indexOf(u8, text, "propose_dimensions") == null);
}

test "another workspace is not a second live copy" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .move_to_workspace = .{ .target = .{ .title = "Terminal" }, .workspace = 2 } });

    const away = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(away);
    try std.testing.expect(std.mem.indexOf(u8, away, "Terminal") != null);
    try std.testing.expect(std.mem.indexOf(u8, away, "Firefox") == null);

    try session.apply(.{ .focus_workspace = 1 });
    const home = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(home);
    try std.testing.expect(std.mem.indexOf(u8, home, "Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, home, "Terminal") == null);
}

test "Alt+Tab and Shift+Alt+Tab cycle panels" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });

    try press(&session, Keysym.tab, Mod.alt);
    const next = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(next);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 400 28 1 Firefox
        \\tab 1 top 1 400 0 400 28 0 Terminal
        \\content 1 0 28 800 572
        \\
    , next);

    try release(Keysym.tab, Mod.alt);
    const held = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(held);
    try std.testing.expectEqualStrings(next, held);

    try press(&session, Keysym.tab, Mod.alt | Mod.shift);
    const back = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(back);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 400 28 0 Firefox
        \\tab 1 top 1 400 0 400 28 1 Terminal
        \\content 1 0 28 800 572
        \\
    , back);
}

test "Alt+Down and Alt+Up cycle workspaces" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .focus_workspace = 2 });
    try session.apply(.{ .focus_workspace = 1 });

    try press(&session, Keysym.down, Mod.alt);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 2), session.focusedWorkspace());
    const empty = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("", empty);
    try std.testing.expectError(error.NoFocusedWindow, press(&session, Keysym.tab, Mod.alt));

    try press(&session, Keysym.up, Mod.alt);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 1), session.focusedWorkspace());
    const home = try shellOf(&session, 0, 0);
    defer std.testing.allocator.free(home);
    try std.testing.expect(std.mem.indexOf(u8, home, "Firefox") != null);
}

test "each output draws its own bars and an empty output draws none" {
    var session = try fresh();
    defer session.deinit();
    try session.noteOutput(1, 800, 600);
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });

    const alone = try writeOutputShell(&session, 1, std.testing.allocator);
    defer std.testing.allocator.free(alone);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 1 Firefox
        \\content 1 0 28 800 572
        \\
    , alone);

    try session.noteOutput(2, 1280, 720);
    const stayed = try writeOutputShell(&session, 1, std.testing.allocator);
    defer std.testing.allocator.free(stayed);
    try std.testing.expectEqualStrings(alone, stayed);
    const empty = try writeOutputShell(&session, 2, std.testing.allocator);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("", empty);

    try session.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    const left = try writeOutputShell(&session, 1, std.testing.allocator);
    defer std.testing.allocator.free(left);
    try std.testing.expectEqualStrings("", left);
    const right = try writeOutputShell(&session, 2, std.testing.allocator);
    defer std.testing.allocator.free(right);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 1280 28 name horizontal
        \\tab 1 top 0 0 0 1280 28 1 Firefox
        \\content 1 0 28 1280 692
        \\
    , right);
}

test "an unbound key is not a command" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try std.testing.expectError(error.Unbound, press(&session, 0xff1b, Mod.alt));
    try std.testing.expectError(error.Unbound, release(0xff1b, Mod.alt));
    try std.testing.expectEqual(session.findTitle("Firefox"), session.focusedId());
}
