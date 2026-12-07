//! Layout tree for a River window manager.
//!
//! Panes, tabs, and floats are plain data. Nothing in this file is a Wayland
//! type. `src/river.zig` turns `Placement` into the protocol's position, size,
//! and hide requests. Dialogs ignore the new-window rule and float over their
//! parent. `place` on a tiled window is a drag-out: the window leaves its pane
//! and floats at the given rectangle. Hidden tabs still receive the content
//! size, so the window manager can propose it and then hide them. A pinned
//! window, or a pinned dialog of that window, refuses to close, and that
//! refusal is not an undo entry.

const std = @import("std");
const outline = @import("outline.zig");
const jpeg = @import("jpeg.zig");

pub const WindowId = u64;
pub const NodeId = u32;
pub const WorkspaceId = u32;
pub const OutputId = u32;

pub const OutputInfo = struct {
    id: OutputId,
    x: i32 = 0,
    y: i32 = 0,
    width: u32,
    height: u32,
    /// Layout divides the physical size by this. The protocol reports no scale, so it starts at 1.
    factor: u32 = 1,
    /// wl_output name, the line a portal chooser matches. Empty until that event arrives.
    name: []u8 = &.{},

    pub fn logicalWidth(self: OutputInfo) u32 {
        return self.width / @max(self.factor, 1);
    }

    pub fn logicalHeight(self: OutputInfo) u32 {
        return self.height / @max(self.factor, 1);
    }
};

pub const bar_thickness: u32 = 28;
/// Pane ids for a float's own bar sit above every tree node.
pub const float_bar_bit: NodeId = 0x80000000;

pub fn floatBarPane(id: WindowId) NodeId {
    return float_bar_bit | @as(NodeId, @truncate(id));
}

pub fn floatBarWindow(pane: NodeId) ?WindowId {
    if (pane & float_bar_bit == 0) return null;
    return pane & ~float_bar_bit;
}

pub const BarControl = enum { gear, collapse, maximize, close };

pub const ControlBox = struct {
    kind: BarControl,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
};

const bar_control_pad: i32 = 2;
const bar_control_gap: i32 = 2;
const bar_control_count: i32 = 4;
/// Herdr `.grip` is 22px; `.panel-header` pads 8px before it and gaps 8px after.
const bar_grip_along: i32 = 22;
const bar_grip_pad: i32 = 8;
const bar_lead_gap: i32 = 8;
/// Herdr `.tab-x` is 18px; gap between label and X matches `.tab { gap: 6px }`.
const tab_close_along: i32 = 18;
const tab_label_close_gap: u32 = 6;
/// Herdr `.tab` padding-left is 10px (right stays theme padding, usually 4).
const tab_pad_lead: u32 = 10;
const tab_pad_trail: i32 = 4;

pub const GripBox = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
};

/// Leading grip control on a panel bar. Own hit/paint plate; tabs start after it.
/// Empty when the bar is too small for the trailing strip plus grip and add.
pub fn barGrip(edge: TabEdge, width: i32, height: i32) GripBox {
    if (width <= 0 or height <= 0) return .{};
    const trailing = barControls(edge, width, height);
    if (trailing[0].width <= 0 or trailing[0].height <= 0) return .{};
    const horizontal = edge == .top or edge == .bottom;
    const across: i32 = if (horizontal) height else width;
    const size = @min(across, bar_grip_along);
    const trailing_start = if (horizontal) trailing[0].x else trailing[0].y;
    const add_size = if (horizontal) trailing[0].width else trailing[0].height;
    const need = bar_grip_pad + size + bar_lead_gap + add_size + bar_control_gap;
    if (need > trailing_start) return .{};
    if (horizontal) {
        return .{ .x = bar_grip_pad, .y = 0, .width = size, .height = across };
    }
    return .{ .x = 0, .y = bar_grip_pad, .width = across, .height = size };
}

/// End of the leading grip along the bar (0 when there is no grip).
pub fn barLeadEnd(edge: TabEdge, width: i32, height: i32) i32 {
    const grip = barGrip(edge, width, height);
    if (grip.width <= 0 or grip.height <= 0) return 0;
    const horizontal = edge == .top or edge == .bottom;
    const end = if (horizontal) grip.x + grip.width else grip.y + grip.height;
    return end + bar_lead_gap;
}

/// Start of the trailing gear strip along the bar. Full length when empty.
pub fn barTrailStart(edge: TabEdge, width: i32, height: i32) i32 {
    const horizontal = edge == .top or edge == .bottom;
    const full: i32 = if (horizontal) width else height;
    const trailing = barControls(edge, width, height);
    if (trailing[0].width <= 0 or trailing[0].height <= 0) return full;
    return if (horizontal) trailing[0].x else trailing[0].y;
}

/// Four hit targets on the trailing end of a bar, in Herdr order: gear, collapse,
/// maximize, close. Coordinates are local to the bar. A bar too small to hold them
/// returns empty boxes. Each target is bar-thick when there is room, with a 2px end
/// pad and a 2px gap between buttons so the marks stay readable and easy to press.
/// Hit regions for the panel-close confirm dialog, in output-local pixels.
pub const CloseAskHit = enum { checkbox, cancel, accept, elsewhere };

/// Super-key overview (RP-85). Not an undo step; chrome UI only.
pub const OverviewState = struct {
    query: [64]u8 = @splat(0),
    query_len: u8 = 0,
    /// Index into the filtered entry list from `buildOverview`.
    selected: usize = 0,

    pub fn querySlice(self: *const OverviewState) []const u8 {
        return self.query[0..self.query_len];
    }
};

pub const OverviewKind = enum { window, app };

pub const OverviewEntry = struct {
    kind: OverviewKind,
    pane: ?NodeId = null,
    window: ?WindowId = null,
    collapsed: bool = false,
    title: [64]u8 = @splat(0),
    title_len: u8 = 0,
    cmd: [128]u8 = @splat(0),
    cmd_len: u8 = 0,

    pub fn titleSlice(self: *const OverviewEntry) []const u8 {
        return self.title[0..self.title_len];
    }

    pub fn cmdSlice(self: *const OverviewEntry) []const u8 {
        return self.cmd[0..self.cmd_len];
    }
};

pub const CloseAskBox = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    checkbox: ControlBox,
    cancel: ControlBox,
    accept: ControlBox,
};

/// Confirm card in local coordinates (origin at the card's top-left).
pub fn closeAskCard(theme: Theme) CloseAskBox {
    const width: i32 = 320;
    const height: i32 = 148;
    const pad: i32 = @intCast(@max(theme.padding, 8));
    const check: i32 = 14;
    const btn_w: i32 = 88;
    const btn_h: i32 = 28;
    const check_y = 72;
    const btn_y = height - pad - btn_h;
    const accept_x = width - pad - btn_w;
    const cancel_x = accept_x - pad - btn_w;
    return .{
        .x = 0,
        .y = 0,
        .width = width,
        .height = height,
        .checkbox = .{ .kind = .close, .x = pad, .y = check_y, .width = check, .height = check },
        .cancel = .{ .kind = .close, .x = cancel_x, .y = btn_y, .width = btn_w, .height = btn_h },
        .accept = .{ .kind = .close, .x = accept_x, .y = btn_y, .width = btn_w, .height = btn_h },
    };
}

/// Centered confirm card for trailing-X close-all. Hits use absolute output coords.
pub fn closeAskBox(output: Rect, theme: Theme) CloseAskBox {
    var box = closeAskCard(theme);
    const x = output.x + @divFloor(@as(i32, @intCast(output.width)) - box.width, 2);
    const y = output.y + @divFloor(@as(i32, @intCast(output.height)) - box.height, 2);
    box.x = x;
    box.y = y;
    box.checkbox.x += x;
    box.checkbox.y += y;
    box.cancel.x += x;
    box.cancel.y += y;
    box.accept.x += x;
    box.accept.y += y;
    return box;
}

pub fn closeAskHit(box: CloseAskBox, x: i32, y: i32) CloseAskHit {
    if (insideBox(box.checkbox, x, y)) return .checkbox;
    if (insideBox(box.cancel, x, y)) return .cancel;
    if (insideBox(box.accept, x, y)) return .accept;
    return .elsewhere;
}

fn asciiLower(c: u8) u8 {
    if (c >= 'A' and c <= 'Z') return c + 32;
    return c;
}

fn asciiContainsInsensitive(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > hay.len) return false;
    var start: usize = 0;
    while (start + needle.len <= hay.len) : (start += 1) {
        var ok = true;
        for (needle, 0..) |n, i| {
            if (asciiLower(hay[start + i]) != asciiLower(n)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn fillOverviewTitle(entry: *OverviewEntry, text: []const u8) void {
    const n: u8 = @intCast(@min(text.len, entry.title.len));
    entry.title_len = n;
    @memcpy(entry.title[0..n], text[0..n]);
}

fn fillOverviewCmd(entry: *OverviewEntry, text: []const u8) void {
    const n: u8 = @intCast(@min(text.len, entry.cmd.len));
    entry.cmd_len = n;
    @memcpy(entry.cmd[0..n], text[0..n]);
}

/// Filtered overview rows: startup apps first (matching query), then windows
/// grouped by pane (tabs stay together). Caller frees the slice.
pub fn buildOverview(
    session: *const Session,
    output: Rect,
    gpa: std.mem.Allocator,
    query: []const u8,
    startup_lines: []const []const u8,
) ![]OverviewEntry {
    var list: std.ArrayList(OverviewEntry) = .empty;
    errdefer list.deinit(gpa);
    for (startup_lines) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        if (trimmed.len == 0) continue;
        if (!asciiContainsInsensitive(trimmed, query)) continue;
        var entry = OverviewEntry{ .kind = .app };
        fillOverviewTitle(&entry, trimmed);
        fillOverviewCmd(&entry, trimmed);
        try list.append(gpa, entry);
    }
    var arranged = try session.arrange(output, gpa);
    defer arranged.deinit();
    for (arranged.frames) |frame| {
        if (floatBarWindow(frame.pane) != null) continue;
        for (frame.tabs) |id| {
            const title = session.windowTitle(id) orelse continue;
            if (!asciiContainsInsensitive(title, query)) continue;
            const window = session.at(id) orelse continue;
            var entry = OverviewEntry{
                .kind = .window,
                .pane = frame.pane,
                .window = id,
                .collapsed = window.collapsed or frame.content.width == 0,
            };
            fillOverviewTitle(&entry, title);
            try list.append(gpa, entry);
        }
    }
    // Parentless floats (not already listed as a pane tab).
    for (session.windows.items) |window| {
        if (window.pane != null) continue;
        if (window.desk_grants) continue;
        const title = window.title;
        if (!asciiContainsInsensitive(title, query)) continue;
        var entry = OverviewEntry{
            .kind = .window,
            .pane = null,
            .window = window.id,
            .collapsed = window.collapsed,
        };
        fillOverviewTitle(&entry, title);
        try list.append(gpa, entry);
    }
    return try list.toOwnedSlice(gpa);
}

/// Hit regions for overview rows under the search strip. `row` is 0-based in the entry list.
pub fn overviewRowBox(output: Rect, row: usize, theme: Theme) ControlBox {
    const pad: i32 = @intCast(@max(theme.padding, 8));
    const search_h: i32 = 36;
    const row_h: i32 = @intCast(@max(theme.bar_size + 4, 28));
    const y = output.y + pad + search_h + pad + @as(i32, @intCast(row)) * (row_h + 4);
    return .{
        .kind = .close,
        .x = output.x + pad,
        .y = y,
        .width = @as(i32, @intCast(output.width)) - pad * 2,
        .height = row_h,
    };
}

pub fn overviewSearchBox(output: Rect, theme: Theme) ControlBox {
    const pad: i32 = @intCast(@max(theme.padding, 8));
    return .{
        .kind = .close,
        .x = output.x + pad,
        .y = output.y + pad,
        .width = @as(i32, @intCast(output.width)) - pad * 2,
        .height = 36,
    };
}

fn insideBox(box: ControlBox, x: i32, y: i32) bool {
    if (box.width <= 0 or box.height <= 0) return false;
    if (x < box.x or y < box.y) return false;
    if (x >= box.x + box.width or y >= box.y + box.height) return false;
    return true;
}

pub fn barControls(edge: TabEdge, width: i32, height: i32) [4]ControlBox {
    var boxes = [4]ControlBox{
        .{ .kind = .gear, .x = 0, .y = 0, .width = 0, .height = 0 },
        .{ .kind = .collapse, .x = 0, .y = 0, .width = 0, .height = 0 },
        .{ .kind = .maximize, .x = 0, .y = 0, .width = 0, .height = 0 },
        .{ .kind = .close, .x = 0, .y = 0, .width = 0, .height = 0 },
    };
    if (width <= 0 or height <= 0) return boxes;
    const horizontal = edge == .top or edge == .bottom;
    const along: i32 = if (horizontal) width else height;
    const across: i32 = if (horizontal) height else width;
    const room = along - bar_control_pad;
    if (room < bar_control_count) return boxes;
    var size: i32 = across;
    const gaps = bar_control_gap * (bar_control_count - 1);
    if (size * bar_control_count + gaps > room) size = @divFloor(room - gaps, bar_control_count);
    if (size < 1) size = @divFloor(room, bar_control_count);
    if (size < 1) return boxes;
    const used = size * bar_control_count + gaps;
    const start = along - bar_control_pad - used;
    const kinds = [_]BarControl{ .gear, .collapse, .maximize, .close };
    for (kinds, 0..) |kind, index| {
        const offset = start + @as(i32, @intCast(index)) * (size + bar_control_gap);
        if (horizontal) {
            boxes[index] = .{ .kind = kind, .x = offset, .y = 0, .width = size, .height = across };
        } else {
            boxes[index] = .{ .kind = kind, .x = 0, .y = offset, .width = across, .height = size };
        }
    }
    return boxes;
}

pub const AddBox = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
};

/// Hit target for the `+` add-tab control, placed just after `after` along the bar
/// (typically the end of the last tab). Empty when it would collide with the trailing strip.
pub fn barAddAfter(edge: TabEdge, width: i32, height: i32, after: i32) AddBox {
    const trailing = barControls(edge, width, height);
    if (trailing[0].width <= 0 or trailing[0].height <= 0) return .{};
    const horizontal = edge == .top or edge == .bottom;
    const across: i32 = if (horizontal) height else width;
    const size: i32 = if (horizontal) trailing[0].width else trailing[0].height;
    const trail_at = barTrailStart(edge, width, height);
    const start = after + if (after > 0) bar_control_gap else 0;
    if (start < barLeadEnd(edge, width, height)) return .{};
    if (start + size + bar_control_gap > trail_at) return .{};
    if (horizontal) {
        return .{ .x = start, .y = 0, .width = size, .height = across };
    }
    return .{ .x = 0, .y = start, .width = across, .height = size };
}

/// True when the pane has two or more windows and should show tab chrome (`+`, per-tab X).
pub fn showTabbedChrome(tab_count: usize) bool {
    return tab_count >= 2;
}

/// Room for packed tabs: after the grip, before trailing controls.
/// Tabbed bars also reserve an add (`+`) slot before gear; single-window panel bars do not.
pub fn barTabRoom(edge: TabEdge, width: i32, height: i32, tabbed: bool) struct { start: i32, end: i32 } {
    const lead = barLeadEnd(edge, width, height);
    const trail = barTrailStart(edge, width, height);
    if (!tabbed) {
        if (trail <= lead) return .{ .start = lead, .end = lead };
        return .{ .start = lead, .end = trail };
    }
    const trailing = barControls(edge, width, height);
    if (trailing[0].width <= 0 or trailing[0].height <= 0) return .{ .start = lead, .end = trail };
    const size: i32 = if (edge == .top or edge == .bottom) trailing[0].width else trailing[0].height;
    // Leave space for `+` and a gap before gear.
    const end = trail - bar_control_gap - size;
    if (end <= lead) return .{ .start = lead, .end = lead };
    return .{ .start = lead, .end = end };
}

/// How much of the bar's long axis is left for tab packing (after grip, before add+trailing).
pub fn barTabAlong(edge: TabEdge, width: i32, height: i32, tabbed: bool) u32 {
    const room = barTabRoom(edge, width, height, tabbed);
    if (room.end <= room.start) return 0;
    return @intCast(room.end - room.start);
}

/// Glyph cell width used by the 5×7 paint path. Fallback when advances are unknown.
pub fn tabGlyphWidth(label_size: u32) u32 {
    if (label_size == 0) return 1;
    return @max((label_size * 5) / 7, 1);
}

/// Advance per character for the fallback face estimate (glyph width + 1px tracking).
pub fn tabFaceStep(label_size: u32) u32 {
    if (label_size == 0) return 2;
    return tabGlyphWidth(label_size) + 1;
}

/// Along-axis size of the per-tab X (Herdr `.tab-x` = 18).
pub fn tabCloseAlong(across: i32) u32 {
    if (across < 8) return 0;
    return @intCast(@min(across, tab_close_along));
}

/// Natural tab length from an already-measured face width (Liberation advances or estimate).
/// Caps at Herdr's 200px. `show_close` false skips the X pad (icon rail).
pub fn tabNaturalAlong(
    face_px: u32,
    label: LabelMode,
    label_size: u32,
    padding: u32,
    across: i32,
    show_close: bool,
) u32 {
    const close: u32 = if (show_close) tabCloseAlong(across) else 0;
    const pad_right = padding;
    const pad_left: u32 = switch (label) {
        .name, .vertical_text => @max(padding, tab_pad_lead),
        .icon, .id => padding,
    };
    const face = @max(face_px, if (label_size == 0) @as(u32, 1) else tabGlyphWidth(label_size));
    const gap_before_close: u32 = if (close > 0) tab_label_close_gap else 0;
    const raw = pad_left + face + gap_before_close + close + pad_right;
    return @min(@max(raw, pad_left + gap_before_close + close + pad_right + 1), 200);
}

/// Estimate face width from character count when advances are not measured.
pub fn tabFaceEstimate(title_len: usize, label: LabelMode, label_size: u32) u32 {
    return switch (label) {
        .icon => if (label_size == 0) 8 else label_size,
        .id => blk: {
            const step = tabFaceStep(label_size);
            const digits: u32 = if (title_len == 0) 1 else @min(@as(u32, @intCast(title_len)), 3);
            break :blk step * digits;
        },
        .name, .vertical_text => blk: {
            if (title_len == 0) break :blk if (label_size == 0) 1 else tabGlyphWidth(label_size);
            break :blk tabFaceStep(label_size) * @as(u32, @intCast(title_len));
        },
    };
}

/// Per-tab close hit box in local bar coordinates. Empty when the slot is too
/// small or this edge is an icon rail (left/right with icon labels).
pub fn tabCloseBox(edge: TabEdge, local_x: i32, local_y: i32, slot_w: u32, slot_h: u32, show: bool) ControlBox {
    const empty = ControlBox{ .kind = .close, .x = 0, .y = 0, .width = 0, .height = 0 };
    if (!show or slot_w == 0 or slot_h == 0) return empty;
    const horizontal = edge == .top or edge == .bottom;
    const across: i32 = if (horizontal) @intCast(slot_h) else @intCast(slot_w);
    const along: i32 = if (horizontal) @intCast(slot_w) else @intCast(slot_h);
    var size: i32 = @intCast(tabCloseAlong(across));
    if (size * 2 > along) size = @divFloor(along, 3);
    if (size < 8) return empty;
    // Herdr keeps padding after the X (`padding: 0 4px 0 10px`); inset so the
    // label↔X gap is only `tab_label_close_gap`, not pad+gap.
    const trail: i32 = if (along > size + tab_pad_trail) tab_pad_trail else 0;
    if (horizontal) {
        return .{
            .kind = .close,
            .x = local_x + @as(i32, @intCast(slot_w)) - size - trail,
            .y = local_y,
            .width = size,
            .height = across,
        };
    }
    return .{
        .kind = .close,
        .x = local_x,
        .y = local_y + @as(i32, @intCast(slot_h)) - size - trail,
        .width = across,
        .height = size,
    };
}

/// Per-tab X only on tabbed bars (2+ windows). A narrow left/right icon rail never shows it.
pub fn showTabClose(edge: TabEdge, icon_rail: bool, tab_count: usize) bool {
    if (!showTabbedChrome(tab_count)) return false;
    if (edge == .left or edge == .right) return !icon_rail;
    return true;
}

pub const max_undo: usize = 64;

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

/// One split and the rectangle it occupies. The first child owns `ratio_bps` of the axis.
pub const Seam = struct {
    node: NodeId,
    axis: SplitAxis,
    ratio_bps: u16,
    bounds: Rect,
};

pub const default_output = Rect{ .x = 0, .y = 0, .width = 1920, .height = 1080 };

pub const TabEdge = enum { top, bottom, left, right };
pub const LabelMode = enum { icon, name, vertical_text, id };
pub const NameOrientation = enum { horizontal, vertical };
pub const NewWindowRule = enum { tab, split, float };
pub const SplitToward = enum { left, right, above, below };
pub const SplitAxis = enum { horizontal, vertical };

/// Desk fill from Herdr's `terminal` palette (`--bg`).
pub const herdr_desk: u32 = 0xFF101114;

/// Named theme presets. `herdr` copies cues from justengel/herdr-panels
/// (`terminal`: elev bar, line slots, text glyphs, desk fill). `classic` is the
/// flat greys `Theme{}` still defaults to for tests and old theme files.
/// `theme set` still overrides any field afterward.
pub const ThemePreset = enum { herdr, classic };

/// Colors and sizes the session paints. The defaults are the classic grey bar.
/// Prefer `theme preset herdr` for the product look.
pub const Theme = struct {
    /// The bar around the slots.
    bar: u32 = 0xFF2C2C2C,
    /// The focused slot.
    selected: u32 = 0xFFE6E6E6,
    /// A slot that is not focused. Lighter than the bar so inactive tabs read.
    unselected: u32 = 0xFF3A3A3A,
    /// Glyph on an unselected slot, and the right-click list text.
    glyph: u32 = 0xFFE6E6E6,
    /// Glyph on the focused slot.
    glyph_selected: u32 = 0xFF1A1A1A,
    /// Thickness of a tab bar and of a parentless float's bar. 28 is today's bar.
    bar_size: u32 = bar_thickness,
    /// Inset of a title inside a slot, and of a list row's text.
    padding: u32 = 4,
    /// Space between slots. Zero is the flush split the bars use today.
    gap: u32 = 0,
    /// Glyph height. The bundled face scales its cap height to this.
    /// A loaded bitmap still uses a cell 5/7 as wide. `theme set --label-size 12`
    /// reads closer to normal UI text on a 28px bar.
    label_size: u32 = 7,
    /// Corner radius of a tab slot and a right-click row. Zero is square.
    radius: u32 = 0,
    /// Border thickness inside a tab slot and a right-click row. Zero draws none.
    border: u32 = 0,
    /// Border color. Null follows the current glyph color.
    border_color: ?u32 = null,
    /// Unselected slot under the pointer. Distinct from unselected so hover reads.
    hover: ?u32 = 0xFF4A4A4A,
};

/// A loaded BDF glyph. Bits are packed rows, leftmost pixel in the high bit.
pub const BdfGlyph = struct {
    code: u8,
    width: u32,
    height: u32,
    bits: []u8,
};

/// The bitmap face used in place of the built-in 5 by 7 glyphs.
pub const BdfFont = struct {
    glyphs: []BdfGlyph,

    pub fn deinit(self: *BdfFont, gpa: std.mem.Allocator) void {
        for (self.glyphs) |glyph| gpa.free(glyph.bits);
        gpa.free(self.glyphs);
        self.* = .{ .glyphs = &.{} };
    }

    pub fn find(self: *const BdfFont, code: u8) ?BdfGlyph {
        for (self.glyphs) |glyph| if (glyph.code == code) return glyph;
        return null;
    }

    pub fn clone(self: BdfFont, gpa: std.mem.Allocator) !BdfFont {
        const glyphs = try gpa.alloc(BdfGlyph, self.glyphs.len);
        errdefer gpa.free(glyphs);
        var filled: usize = 0;
        errdefer for (glyphs[0..filled]) |glyph| gpa.free(glyph.bits);
        for (self.glyphs) |glyph| {
            glyphs[filled] = .{
                .code = glyph.code,
                .width = glyph.width,
                .height = glyph.height,
                .bits = try gpa.dupe(u8, glyph.bits),
            };
            filled += 1;
        }
        return .{ .glyphs = glyphs };
    }
};

/// A loaded BDF face or an outline face. Outline bytes stay in the file's order.
pub const Face = union(enum) {
    bdf: BdfFont,
    outline: outline.Font,

    pub fn deinit(self: *Face, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .bdf => |*font| font.deinit(gpa),
            .outline => |*font| font.deinit(gpa),
        }
    }

    pub fn clone(self: Face, gpa: std.mem.Allocator) !Face {
        return switch (self) {
            .bdf => |font| .{ .bdf = try font.clone(gpa) },
            .outline => |font| .{ .outline = try font.clone(gpa) },
        };
    }
};

/// `builtin` is the bundled UI face. A path is a BDF, TrueType, or OpenType file.
pub const FontPick = union(enum) {
    builtin,
    path: []const u8,
};

/// A theme change that leaves out whatever the command did not set.
pub const ThemeEdit = struct {
    bar: ?u32 = null,
    selected: ?u32 = null,
    unselected: ?u32 = null,
    glyph: ?u32 = null,
    glyph_selected: ?u32 = null,
    bar_size: ?u32 = null,
    padding: ?u32 = null,
    gap: ?u32 = null,
    label_size: ?u32 = null,
    radius: ?u32 = null,
    border: ?u32 = null,
    border_color: ?u32 = null,
    hover: ?u32 = null,
    font: ?FontPick = null,

    pub fn applyTo(self: ThemeEdit, theme: *Theme) void {
        if (self.bar) |value| theme.bar = value;
        if (self.selected) |value| theme.selected = value;
        if (self.unselected) |value| theme.unselected = value;
        if (self.glyph) |value| theme.glyph = value;
        if (self.glyph_selected) |value| theme.glyph_selected = value;
        if (self.bar_size) |value| theme.bar_size = value;
        if (self.padding) |value| theme.padding = value;
        if (self.gap) |value| theme.gap = value;
        if (self.label_size) |value| theme.label_size = value;
        if (self.radius) |value| theme.radius = value;
        if (self.border) |value| theme.border = value;
        if (self.border_color) |value| theme.border_color = value;
        if (self.hover) |value| theme.hover = value;
    }
};

/// Full theme edit for a named preset.
pub fn themePresetEdit(preset: ThemePreset) ThemeEdit {
    return switch (preset) {
        .herdr => .{
            .bar = 0xFF181B20,
            .selected = 0xFFE7E4DC,
            .unselected = 0xFF2A2F38,
            .glyph = 0xFFE7E4DC,
            .glyph_selected = 0xFF101114,
            .hover = 0xFF3C4451,
            .label_size = 12,
            .font = .builtin,
        },
        .classic => .{
            .bar = 0xFF2C2C2C,
            .selected = 0xFFE6E6E6,
            .unselected = 0xFF3A3A3A,
            .glyph = 0xFFE6E6E6,
            .glyph_selected = 0xFF1A1A1A,
            .hover = 0xFF4A4A4A,
            .label_size = 7,
            .font = .builtin,
        },
    };
}

/// A picture the session has already read. Pixels are `0xAARRGGBB`.
pub const Wallpaper = struct {
    width: u32,
    height: u32,
    pixels: []u32,
};

/// What is painted behind the windows. `none` leaves the output black.
pub const DeskBackground = union(enum) {
    none,
    color: u32,
    image: Wallpaper,
};

/// `theme background`. The image is a path; the session reads it before the edit.
pub const BackgroundRequest = union(enum) {
    color: u32,
    image: []const u8,
};

pub const Target = union(enum) {
    focused,
    id: WindowId,
    title: []const u8,
};

pub const Command = union(enum) {
    new_window: struct {
        title: []const u8,
        icon: ?[]const u8 = null,
        /// Application id from river_window_v1.app_id. Null leaves the window alone.
        app_id: ?[]const u8 = null,
        parent: ?Target = null,
        /// Tab edge on the focused pane. Null keeps the focused tab's edge.
        edge: ?TabEdge = null,
        /// This window floats. It does not change the new-window rule.
        floating: bool = false,
    },
    close: Target,
    /// Close every tab in this pane (panel-bar trailing X). Float bars close that window.
    close_pane: NodeId,
    pin: Target,
    unpin: Target,
    collapse: Target,
    expand: Target,
    maximize: Target,
    unmaximize,
    place: struct {
        target: Target,
        rect: Rect,
    },
    retitle: struct {
        target: Target,
        title: []const u8,
    },
    set_icon: struct {
        target: Target,
        icon: []const u8,
    },
    /// PNG path for the icon label. Null clears it back to the small mark.
    set_icon_image: struct {
        target: Target,
        path: ?[]const u8,
    },
    split: struct {
        toward: SplitToward,
        ratio_bps: u16 = 5000,
        /// When set, that window leaves its pane for the new one.
        target: ?Target = null,
    },
    /// Set one split's first-child share. 100 basis points is one percent.
    set_ratio: struct {
        /// Null uses the split that contains the focused pane.
        node: ?NodeId = null,
        ratio_bps: u16,
    },
    /// Change the colors or the bar metrics. Omitted fields stay as they are.
    set_theme: ThemeEdit,
    /// Fill the output behind the windows. The image pixels are borrowed until applied.
    set_background: union(enum) {
        none,
        color: u32,
        image: struct {
            width: u32,
            height: u32,
            pixels: []const u32,
            path: []const u8 = "",
        },
    },
    change_edge: TabEdge,
    /// Move one tiled window onto an edge of its pane. Other edges stay.
    place_tab: struct {
        target: Target,
        edge: TabEdge,
    },
    focus_workspace: WorkspaceId,
    change_label_mode: LabelMode,
    /// Label the slots of one pane. The focused pane stays put.
    label_pane: struct {
        pane: NodeId,
        mode: LabelMode,
    },
    /// Move the bar of a parentless float. The window stays floating.
    float_edge: struct {
        target: Target,
        edge: TabEdge,
    },
    /// Label the bar of a parentless float.
    float_label: struct {
        target: Target,
        mode: LabelMode,
    },
    change_name_orientation: NameOrientation,
    set_new_window_rule: NewWindowRule,
    move_to_workspace: struct {
        target: Target,
        workspace: WorkspaceId,
    },
    /// Tile this window on another output. The workspace stays.
    move_to_output: struct {
        target: Target,
        output: OutputId,
    },
    /// A window that is already open becomes a dialog of this parent.
    reparent: struct {
        target: Target,
        parent: WindowId,
    },
    /// Override one output's factor. Layout then uses physical size divided by it.
    set_output_factor: struct {
        output: OutputId,
        factor: u32,
    },
    /// Store a hash of this passphrase. The text is not kept.
    set_passphrase: []const u8,
    /// Cover every output. Refused until a passphrase hash is stored.
    lock_screen,
    /// Check the hash and remove the cover.
    unlock: []const u8,
    /// Move one window into the focused pane. Split still opens an empty sibling.
    /// `at` is the slot the window takes. Null appends.
    move_to_pane: struct {
        target: Target,
        at: ?Target = null,
    },
    focus: Target,
    /// Zero-based index in the focused pane.
    select_tab: usize,
    /// Add a blank tab on this pane edge (Herdr `+`). A float bar is retiled first.
    add_tab: struct {
        pane: NodeId,
        edge: TabEdge,
    },
    /// Next or previous panel in the current workspace.
    cycle_panel: Step,
    /// Next or previous workspace, by id.
    cycle_workspace: Step,
    /// Move a window onto the current workspace and remember where it left.
    visit: Target,
    /// Send a visiting window back. The current workspace stays.
    visit_end: Target,
    /// Draw this tab smaller, hanging from its slot over the pane. The slot stays.
    flyout: Target,
    /// Put a flyout back as a normal tab filling the pane.
    dock: Target,
    /// Write the layout file now. This is not an undo step.
    save_layout,
    /// Remove the layout file. The live desk stays. This is not an undo step.
    clear_layout,
    undo,
};

pub const Step = enum { next, previous };

pub const Placement = struct {
    window: WindowId,
    rect: Rect,
    visible: bool,
    floating: bool,
    z: u32,
    collapsed: bool,
};

pub const PaneFrame = struct {
    pane: NodeId,
    outer: Rect,
    content: Rect,
    bar: Rect,
    edge: TabEdge,
    label_mode: LabelMode,
    name_orientation: NameOrientation,
    collapsed: bool,
    selected: ?WindowId,
    tabs: []const WindowId,
};

pub const Arrangement = struct {
    placements: []Placement,
    frames: []PaneFrame,
    tab_storage: []WindowId,
    gpa: std.mem.Allocator,

    pub fn deinit(self: *Arrangement) void {
        self.gpa.free(self.placements);
        self.gpa.free(self.frames);
        self.gpa.free(self.tab_storage);
    }

    pub fn placement(self: Arrangement, id: WindowId) ?Placement {
        for (self.placements) |item| if (item.window == id) return item;
        return null;
    }

    pub fn frame(self: Arrangement, pane: NodeId) ?PaneFrame {
        for (self.frames) |item| if (item.pane == pane) return item;
        return null;
    }
};

pub const GrantPower = enum { see, capture, type, folder, full, manage };

/// An app_id, or one window when River sent no app_id.
pub const GrantName = union(enum) {
    app: []u8,
    window: WindowId,
};

pub const GrantSubject = union(enum) {
    app: []u8,
    window: WindowId,
    path: []u8,
    desk,
};

pub const GrantBy = union(enum) {
    owner,
    name: GrantName,
};

pub const GrantRow = struct {
    id: u32,
    holder: GrantName,
    power: GrantPower,
    subject: GrantSubject,
    by: GrantBy,
};

pub const GrantAsk = union(enum) {
    add: struct {
        asker: ?GrantName,
        holder: GrantName,
        power: GrantPower,
        subject: GrantSubject,
    },
    revoke: struct {
        asker: ?GrantName,
        id: u32,
    },
};

const GrantGen = struct {
    key: []u8,
    generation: u32,
};

pub const GrantWatch = struct {
    fd: i32,
    key: []u8,
    sent: u32,
};

/// One desk-wide list. Workspaces do not keep their own.
pub const GrantBook = struct {
    rows: std.ArrayList(GrantRow) = .empty,
    asks: std.ArrayList(GrantAsk) = .empty,
    gens: std.ArrayList(GrantGen) = .empty,
    watches: std.ArrayList(GrantWatch) = .empty,
    next_id: u32 = 1,
};

const Window = struct {
    id: WindowId,
    title: []u8,
    icon: []u8,
    /// PNG path painted when the pane's label mode is icon. Null keeps the small mark.
    icon_image: ?[]u8 = null,
    /// River's app_id. Null when the window stands alone.
    app_id: ?[]u8 = null,
    pinned: bool,
    collapsed: bool,
    parent: ?WindowId,
    floating: bool,
    pane: ?NodeId,
    /// Pane this float returns to when it is collapsed. Set when it leaves a pane.
    home_pane: ?NodeId = null,
    /// Tab slot on `home_pane` so a drag lift can restore without reordering.
    home_tab_edge: TabEdge = .top,
    home_tab_index: usize = 0,
    /// Collapsed float sitting as a tab. Expand restores `place`.
    float_docked: bool = false,
    place: ?Rect,
    workspace: WorkspaceId,
    /// Null stays on output 1 when that monitor exists, otherwise the first one.
    output: ?OutputId = null,
    /// Set while this window is visiting. It is the workspace the window left.
    home: ?WorkspaceId = null,
    /// Drawn smaller over its pane. The slot stays, and this is not a float.
    flyout: bool = false,
    /// The desk's grant list. A client titled Grants is not this window.
    desk_grants: bool = false,
    /// Bar of this window while it is a parentless float.
    chrome_edge: TabEdge = .top,
    chrome_label: LabelMode = .name,
};

const Pane = struct {
    label_mode: LabelMode = .name,
    name_orientation: NameOrientation = .horizontal,
    collapsed: bool = false,
    /// Thin strip that holds collapsed floats which have no home pane.
    dock: bool = false,
    /// Edge used when the pane has no tab yet.
    preferred: TabEdge = .top,
    /// One list per edge, in enum order: top, bottom, left, right.
    bars: [4]std.ArrayList(WindowId) = .{ .empty, .empty, .empty, .empty },
    selected: ?WindowId = null,
};

const Split = struct {
    axis: SplitAxis,
    /// Share of the first child, in basis points. 5000 is half.
    ratio_bps: u16,
    first: NodeId,
    second: NodeId,
};

const Node = union(enum) {
    pane: Pane,
    split: Split,
};

const Workspace = struct {
    id: WorkspaceId,
    root: ?NodeId = null,
    focused_pane: ?NodeId = null,
    focused_window: ?WindowId = null,
    maximized: ?WindowId = null,
};

const OutputFactor = struct {
    id: OutputId,
    factor: u32,
};

const Snapshot = struct {
    windows: std.ArrayList(Window),
    nodes: std.ArrayList(?Node),
    workspaces: std.ArrayList(Workspace),
    focused_workspace: usize,
    next_window_id: WindowId,
    rule: NewWindowRule,
    split_toward: SplitToward,
    theme: Theme,
    background: DeskBackground,
    background_path: ?[]u8 = null,
    font_path: ?[]u8 = null,
    face: ?Face = null,
    factors: []OutputFactor,
};

const PreparedFace = union(enum) {
    keep,
    builtin,
    loaded: struct { path: []u8, face: Face },
};

const LayoutSlot = enum { root, first, second };

const LayoutKind = union(enum) {
    split: struct { axis: SplitAxis, ratio: u16 },
    pane: struct { collapsed: bool, preferred: TabEdge, dock: bool = false },
};

const LayoutNode = struct {
    key: u32,
    workspace: WorkspaceId,
    parent_key: u32,
    slot: LayoutSlot,
    kind: LayoutKind,
    live: NodeId = 0,
};

const LayoutRow = struct {
    title: []u8,
    workspace: WorkspaceId,
    output: ?OutputId = null,
    pinned: bool = false,
    collapsed: bool = false,
    flyout: bool = false,
    home: ?WorkspaceId = null,
    floating: bool = false,
    /// Collapsed float tabbed into a pane. Expand restores `place`.
    float_docked: bool = false,
    edge: TabEdge = .top,
    index: usize = 0,
    pane_key: u32 = 0,
    pane_live: NodeId = 0,
    parent_row: ?usize = null,
    place: ?Rect = null,
    chrome: TabEdge = .top,
    maximize: bool = false,
    icon: ?[]u8 = null,
    used: bool = false,
    placed: ?WindowId = null,
};

/// Rows and the split tree to apply when a window of the same title is admitted.
/// The undo stack is not part of this.
const LayoutPlan = struct {
    rule: NewWindowRule = .tab,
    toward: SplitToward = .right,
    focus: WorkspaceId = 1,
    saw_rule: bool = false,
    saw_toward: bool = false,
    desks: std.ArrayList(WorkspaceId) = .empty,
    nodes: std.ArrayList(LayoutNode) = .empty,
    rows: std.ArrayList(LayoutRow) = .empty,

    fn deinit(self: *LayoutPlan, gpa: std.mem.Allocator) void {
        for (self.rows.items) |row| {
            gpa.free(row.title);
            if (row.icon) |path| gpa.free(path);
        }
        self.rows.deinit(gpa);
        self.nodes.deinit(gpa);
        self.desks.deinit(gpa);
    }
};

const StoredRow = struct {
    workspace: WorkspaceId,
    output: ?OutputId,
    pinned: bool,
    collapsed: bool,
    flyout: bool,
    home: ?WorkspaceId,
    floating: bool,
    float_docked: bool = false,
    edge: TabEdge,
    index: usize,
    pane_key: u32,
    parent: ?usize = null,
    place: ?Rect,
    chrome: TabEdge,
    maximize: bool,
    icon: ?[]const u8 = null,
    title: []const u8,
    window: ?WindowId = null,
    plan_index: ?usize = null,
    parent_window: ?WindowId = null,
    parent_plan: ?usize = null,
};

const ParentSlot = enum { first, second };

const ParentSplit = struct {
    id: NodeId,
    slot: ParentSlot,
};

const BuiltFrame = struct {
    pane: NodeId,
    outer: Rect,
    content: Rect,
    bar: Rect,
    edge: TabEdge,
    label_mode: LabelMode,
    name_orientation: NameOrientation,
    collapsed: bool,
    selected: ?WindowId,
    tab_start: usize,
    tab_len: usize,
};

pub const Session = struct {
    gpa: std.mem.Allocator,
    windows: std.ArrayList(Window) = .empty,
    nodes: std.ArrayList(?Node) = .empty,
    workspaces: std.ArrayList(Workspace) = .empty,
    outputs: std.ArrayList(OutputInfo) = .empty,
    focused_workspace: usize = 0,
    next_window_id: WindowId = 1,
    rule: NewWindowRule = .tab,
    split_toward: SplitToward = .right,
    theme: Theme = .{},
    /// The four session keys. Not an undo step.
    binds: Binds = .{},
    background: DeskBackground = .none,
    /// Path of the picture behind the windows, when the background is an image.
    background_path: ?[]u8 = null,
    /// Config file for this session. Null in a session that does not persist.
    theme_path: ?[]u8 = null,
    /// Font path. Null is the bundled UI face.
    font_path: ?[]u8 = null,
    /// Parsed BDF or outline face. Null uses the bundled face for bar titles.
    face: ?Face = null,
    /// Owner file that holds the passphrase hash. Null until a store is named.
    lock_path: ?[]u8 = null,
    /// Owner file for the desk layout. Null until a store is named, and then
    /// a layout edit writes it. The theme file stays separate.
    layout_path: ?[]u8 = null,
    /// Saved rows waiting for a matching title. Not the undo stack.
    plan: ?LayoutPlan = null,
    /// Salted hash of the passphrase. The passphrase itself is not stored.
    pass_hash: ?[]u8 = null,
    locked: bool = false,
    /// Characters typed on the lock cover. Not the undo stack and not the file.
    lock_entry: [256]u8 = @splat(0),
    lock_len: usize = 0,
    /// Quiet seconds before the desk locks. Zero leaves idle lock off.
    idle_seconds: u32 = 0,
    /// Trailing panel-bar X asks before closing every tab. Not an undo step.
    ask_panel_close: bool = true,
    /// Super-key overview overlay. Null when closed. Not an undo step.
    overview: ?OverviewState = null,
    /// Monotonic seconds supplied by the caller. Tests move this instead of sleeping.
    idle_now: i64 = 0,
    /// Last pointer, keyboard, or unlock, on that same clock.
    idle_mark: ?i64 = null,
    /// The output offered to a portal. Not saved and not an undo step.
    share_output: ?OutputId = null,
    undo_stack: std.ArrayList(Snapshot) = .empty,
    grants: GrantBook = .{},

    pub fn init(gpa: std.mem.Allocator) error{OutOfMemory}!Session {
        var self = Session{ .gpa = gpa };
        try self.nodes.append(gpa, null);
        errdefer self.nodes.deinit(gpa);
        try self.workspaces.append(gpa, .{ .id = 1 });
        return self;
    }

    pub fn deinit(self: *Session) void {
        self.freeBackground(&self.background);
        self.freeBackgroundPath();
        self.clearFace();
        if (self.theme_path) |path| self.gpa.free(path);
        if (self.lock_path) |path| self.gpa.free(path);
        if (self.layout_path) |path| self.gpa.free(path);
        freePlan(self);
        if (self.pass_hash) |hash| self.gpa.free(hash);
        self.freeGrantBook();
        self.freeWindowList(&self.windows);
        self.freeNodeList(&self.nodes);
        self.workspaces.deinit(self.gpa);
        for (self.outputs.items) |output| if (output.name.len > 0) self.gpa.free(output.name);
        self.outputs.deinit(self.gpa);
        for (self.undo_stack.items) |*snap| self.destroySnapshot(snap);
        self.undo_stack.deinit(self.gpa);
    }

    pub fn undoDepth(self: *const Session) usize {
        return self.undo_stack.items.len;
    }

    pub fn themeText(self: *const Session, gpa: std.mem.Allocator) ![]u8 {
        var allocating: std.Io.Writer.Allocating = .init(gpa);
        errdefer allocating.deinit();
        try self.writeTheme(&allocating.writer);
        return try allocating.toOwnedSlice();
    }

    pub fn writeTheme(self: *const Session, writer: *std.Io.Writer) !void {
        try writer.print("bar {s}\n", .{hex6(self.theme.bar)});
        try writer.print("selected {s}\n", .{hex6(self.theme.selected)});
        try writer.print("unselected {s}\n", .{hex6(self.theme.unselected)});
        try writer.print("glyph {s}\n", .{hex6(self.theme.glyph)});
        try writer.print("glyph-selected {s}\n", .{hex6(self.theme.glyph_selected)});
        try writer.print("bar-size {d}\n", .{self.theme.bar_size});
        try writer.print("padding {d}\n", .{self.theme.padding});
        try writer.print("gap {d}\n", .{self.theme.gap});
        try writer.print("label-size {d}\n", .{self.theme.label_size});
        try writer.print("radius {d}\n", .{self.theme.radius});
        try writer.print("border {d}\n", .{self.theme.border});
        if (self.theme.border_color) |color| {
            try writer.print("border-color {s}\n", .{hex6(color)});
        } else {
            try writer.print("border-color glyph\n", .{});
        }
        if (self.theme.hover) |color| {
            try writer.print("hover {s}\n", .{hex6(color)});
        } else {
            try writer.print("hover unselected\n", .{});
        }
        if (self.font_path) |path| {
            try writer.print("font {s}\n", .{path});
        } else {
            try writer.print("font builtin\n", .{});
        }
    }

    /// Load a saved theme from the owner config file. A missing file keeps the
    /// defaults and remembers the path. A missing picture keeps the colors and
    /// leaves the output with no background.
    pub fn loadTheme(self: *Session, path: []const u8) !void {
        if (self.theme_path) |old| self.gpa.free(old);
        self.theme_path = try self.gpa.dupe(u8, path);
        const bytes = readWhole(self.gpa, path) catch |err| switch (err) {
            error.MissingImage => return,
            else => |left| return left,
        };
        defer self.gpa.free(bytes);
        self.applyStored(bytes) catch {};
    }

    /// Load a saved layout. A missing file keeps an empty desk and remembers
    /// the path. A file that is not a layout leaves the desk empty.
    pub fn loadLayout(self: *Session, path: []const u8) !void {
        try loadLayoutFile(self, path);
    }

    fn applyStored(self: *Session, text: []const u8) !void {
        var theme = Theme{};
        var saw = [_]bool{ false, false, false, false, false };
        var kind: enum { missing, none, color, image } = .missing;
        var color: u32 = 0;
        var image: []const u8 = "";
        var font_value: ?[]const u8 = null;
        var start: usize = 0;
        while (start < text.len) {
            const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
            const line = std.mem.trim(u8, text[start..end], " \t\r");
            start = if (end < text.len) end + 1 else text.len;
            if (line.len == 0) continue;
            const space = std.mem.indexOfScalar(u8, line, ' ') orelse return error.BadImage;
            const key = line[0..space];
            const value = std.mem.trim(u8, line[space + 1 ..], " ");
            if (std.mem.eql(u8, key, "bar")) {
                theme.bar = try parseRgb(value);
                saw[0] = true;
            } else if (std.mem.eql(u8, key, "selected")) {
                theme.selected = try parseRgb(value);
                saw[1] = true;
            } else if (std.mem.eql(u8, key, "unselected")) {
                theme.unselected = try parseRgb(value);
                saw[2] = true;
            } else if (std.mem.eql(u8, key, "glyph")) {
                theme.glyph = try parseRgb(value);
                saw[3] = true;
            } else if (std.mem.eql(u8, key, "glyph-selected")) {
                theme.glyph_selected = try parseRgb(value);
                saw[4] = true;
            } else if (std.mem.eql(u8, key, "bar-size")) {
                theme.bar_size = try parseCount(value, false);
            } else if (std.mem.eql(u8, key, "padding")) {
                theme.padding = try parseCount(value, false);
            } else if (std.mem.eql(u8, key, "gap")) {
                theme.gap = try parseCount(value, true);
            } else if (std.mem.eql(u8, key, "label-size")) {
                theme.label_size = try parseCount(value, false);
            } else if (std.mem.eql(u8, key, "radius")) {
                theme.radius = try parseCount(value, true);
            } else if (std.mem.eql(u8, key, "border")) {
                theme.border = try parseCount(value, true);
            } else if (std.mem.eql(u8, key, "border-color")) {
                theme.border_color = if (std.mem.eql(u8, value, "glyph")) null else try parseRgb(value);
            } else if (std.mem.eql(u8, key, "hover")) {
                theme.hover = if (std.mem.eql(u8, value, "unselected")) null else try parseRgb(value);
            } else if (std.mem.eql(u8, key, "font")) {
                font_value = value;
            } else if (std.mem.eql(u8, key, "background")) {
                if (std.mem.eql(u8, value, "none")) {
                    kind = .none;
                } else if (std.mem.startsWith(u8, value, "color ")) {
                    kind = .color;
                    color = try parseRgb(std.mem.trim(u8, value["color ".len..], " "));
                } else if (std.mem.startsWith(u8, value, "image ")) {
                    kind = .image;
                    image = std.mem.trim(u8, value["image ".len..], " ");
                    if (image.len == 0) return error.BadImage;
                } else return error.BadImage;
            } else return error.BadImage;
        }
        for (saw) |present| if (!present) return error.BadImage;
        if (kind == .missing) return error.BadImage;

        var loaded: ?Wallpaper = null;
        var kept: ?[]u8 = null;
        if (kind == .image) {
            if (loadWallpaper(self.gpa, image)) |paper| {
                errdefer self.gpa.free(paper.pixels);
                kept = try self.gpa.dupe(u8, image);
                loaded = paper;
            } else |_| {}
        }
        self.theme = theme;
        self.freeBackground(&self.background);
        self.freeBackgroundPath();
        switch (kind) {
            .missing => unreachable,
            .none => {},
            .color => self.background = .{ .color = color },
            .image => if (loaded) |paper| {
                self.background = .{ .image = paper };
                self.background_path = kept;
            },
        }
        self.clearFace();
        const wanted = font_value orelse return;
        if (std.mem.eql(u8, wanted, "builtin")) return;
        const loaded_face = loadFace(self.gpa, wanted) catch return;
        const stored = self.gpa.dupe(u8, wanted) catch |err| {
            var doomed = loaded_face;
            doomed.deinit(self.gpa);
            return err;
        };
        self.font_path = stored;
        self.face = loaded_face;
    }

    fn saveTheme(self: *Session) !void {
        const path = self.theme_path orelse return;
        try mkdirParents(path);
        var allocating: std.Io.Writer.Allocating = .init(self.gpa);
        defer allocating.deinit();
        try self.writeTheme(&allocating.writer);
        switch (self.background) {
            .none => try allocating.writer.writeAll("background none\n"),
            .color => |color| try allocating.writer.print("background color {s}\n", .{hex6(color)}),
            .image => {
                const picture = self.background_path orelse {
                    try allocating.writer.writeAll("background none\n");
                    try writeWhole(path, allocating.written());
                    return;
                };
                try allocating.writer.print("background image {s}\n", .{picture});
            },
        }
        try writeWhole(path, allocating.written());
    }

    fn freeBackgroundPath(self: *Session) void {
        if (self.background_path) |path| self.gpa.free(path);
        self.background_path = null;
    }

    fn clearFace(self: *Session) void {
        self.freeOwnedFace(&self.font_path, &self.face);
    }

    fn freeOwnedFace(self: *const Session, path: *?[]u8, face: *?Face) void {
        if (path.*) |text| self.gpa.free(text);
        path.* = null;
        if (face.*) |*font| font.deinit(self.gpa);
        face.* = null;
    }

    fn prepareFace(self: *Session, edit: ThemeEdit) !PreparedFace {
        const pick = edit.font orelse return .keep;
        switch (pick) {
            .builtin => return .builtin,
            .path => |path| {
                const loaded = try loadFace(self.gpa, path);
                const copy = self.gpa.dupe(u8, path) catch |err| {
                    var doomed = loaded;
                    doomed.deinit(self.gpa);
                    return err;
                };
                return .{ .loaded = .{ .path = copy, .face = loaded } };
            },
        }
    }

    /// Read a PNG, PPM, or baseline JPEG. A missing file is `MissingImage` and is not an edit.
    pub fn loadWallpaper(gpa: std.mem.Allocator, path: []const u8) !Wallpaper {
        const bytes = try readWhole(gpa, path);
        defer gpa.free(bytes);
        return parsePicture(gpa, bytes);
    }

    pub fn applyBackground(self: *Session, request: BackgroundRequest) !void {
        switch (request) {
            .color => |color| try self.apply(.{ .set_background = .{ .color = color } }),
            .image => |path| {
                const paper = try loadWallpaper(self.gpa, path);
                defer self.gpa.free(paper.pixels);
                try self.apply(.{ .set_background = .{ .image = .{
                    .width = paper.width,
                    .height = paper.height,
                    .pixels = paper.pixels,
                    .path = path,
                } } });
            },
        }
    }

    /// Apply a named color preset and its desk fill. Two undo steps: theme, then background.
    pub fn applyPreset(self: *Session, preset: ThemePreset) !void {
        try self.apply(.{ .set_theme = themePresetEdit(preset) });
        try self.apply(switch (preset) {
            .herdr => .{ .set_background = .{ .color = herdr_desk } },
            .classic => .{ .set_background = .none },
        });
    }

    pub fn findTitle(self: *const Session, title: []const u8) ?WindowId {
        const focused = self.focusedWindow();
        var found: ?WindowId = null;
        for (self.windows.items) |window| {
            if (!std.mem.eql(u8, window.title, title)) continue;
            if (focused != null and window.id == focused.?) return window.id;
            found = window.id;
        }
        return found;
    }

    pub fn apply(self: *Session, cmd: Command) !void {
        if (cmd == .unlock) return self.cmdUnlock(cmd.unlock);
        if (self.locked) return error.Locked;
        if (cmd == .set_passphrase) return self.cmdPassphrase(cmd.set_passphrase);
        if (cmd == .lock_screen) return self.cmdLock();
        if (cmd == .undo) return self.undo();
        if (cmd == .save_layout) return saveLayoutNow(self);
        if (cmd == .clear_layout) return clearLayout(self);
        try self.preflight(cmd);
        if (self.sameOutput(cmd) or self.sameFactor(cmd) or self.sameDialog(cmd) or self.sameMetrics(cmd)) return;
        try self.undo_stack.ensureUnusedCapacity(self.gpa, 1);
        const snap = try self.snapshot();
        self.applyLive(cmd) catch |err| {
            self.restoreFrom(snap);
            self.settleOutputs() catch {};
            return err;
        };
        self.undo_stack.appendAssumeCapacity(snap);
        while (self.undo_stack.items.len > max_undo) {
            var old = self.undo_stack.orderedRemove(0);
            self.destroySnapshot(&old);
        }
        if (layoutPersists(cmd)) saveLayout(self) catch {};
    }

    /// The focused window of the focused workspace.
    pub fn focusedId(self: *const Session) ?WindowId {
        return self.focusedWindow();
    }

    pub fn focusedWorkspace(self: *const Session) WorkspaceId {
        return self.workspaces.items[self.focused_workspace].id;
    }

    /// Remember a monitor. A new id starts with no windows. The same id keeps its windows and takes the new size.
    pub fn noteOutput(self: *Session, id: OutputId, width: u32, height: u32) !void {
        try self.rememberOutput(id, 0, 0, width, height, false);
    }

    /// Remember a monitor and where it sits in the global layout.
    pub fn noteOutputAt(self: *Session, id: OutputId, x: i32, y: i32, width: u32, height: u32) !void {
        try self.rememberOutput(id, x, y, width, height, true);
    }

    pub fn outputLen(self: *const Session) usize {
        return self.outputs.items.len;
    }

    pub fn outputInfo(self: *const Session, index: usize) OutputInfo {
        return self.outputs.items[index];
    }

    /// Remember the wl_output name for an output the compositor already reported.
    pub fn noteOutputName(self: *Session, id: OutputId, name: []const u8) !void {
        const index = self.outputIndex(id) orelse return error.UnknownOutput;
        const copy = try self.gpa.dupe(u8, name);
        if (self.outputs.items[index].name.len > 0) self.gpa.free(self.outputs.items[index].name);
        self.outputs.items[index].name = copy;
    }

    /// Offer this whole output. A later offer replaces it. This is not an undo step.
    pub fn shareOutput(self: *Session, id: OutputId) !void {
        if (self.locked) return error.Locked;
        if (self.outputIndex(id) == null) return error.UnknownOutput;
        self.share_output = id;
    }

    /// Offer the whole output the window is on, not a crop of the client.
    pub fn shareWindow(self: *Session, title: []const u8) !void {
        if (self.locked) return error.Locked;
        const id = self.findTitle(title) orelse return error.UnknownWindow;
        const output = self.outputOf(self.at(id).?);
        if (self.outputIndex(output) == null) return error.UnknownOutput;
        self.share_output = output;
    }

    pub fn shareStop(self: *Session) !void {
        if (self.locked) return error.Locked;
        self.share_output = null;
    }

    /// `none` when nothing is offered. Otherwise the output id and its wl_output name.
    pub fn shareText(self: *const Session, gpa: std.mem.Allocator) ![]u8 {
        if (self.locked) return error.Locked;
        const id = self.share_output orelse return gpa.dupe(u8, "none\n");
        const index = self.outputIndex(id) orelse return gpa.dupe(u8, "none\n");
        const name = self.outputs.items[index].name;
        if (name.len == 0) return std.fmt.allocPrint(gpa, "{d}\n", .{id});
        return std.fmt.allocPrint(gpa, "{d} {s}\n", .{ id, name });
    }

    /// The compositor dropped this output. Windows move to the lowest remaining
    /// output. This is not an undo step, and undo does not bring the output back.
    pub fn removeOutput(self: *Session, id: OutputId) !void {
        const index = self.outputIndex(id) orelse return;
        const was_primary = self.primaryOutputId() == id;
        var moving: std.ArrayList(WindowId) = .empty;
        defer moving.deinit(self.gpa);
        for (self.windows.items) |window| {
            const on = if (window.output) |out| out == id else was_primary;
            if (on) try moving.append(self.gpa, window.id);
        }
        if (self.outputs.items[index].name.len > 0) self.gpa.free(self.outputs.items[index].name);
        _ = self.outputs.orderedRemove(index);
        if (self.share_output == id) self.share_output = null;
        try self.rehome(moving.items, self.lowestOutputId());
    }

    fn lowestOutputId(self: *const Session) ?OutputId {
        var best: ?OutputId = null;
        for (self.outputs.items) |output| {
            if (best == null or output.id < best.?) best = output.id;
        }
        return best;
    }

    fn outputBounds(self: *const Session, id: OutputId) Rect {
        const index = self.outputIndex(id) orelse return .{ .x = 0, .y = 0, .width = 0, .height = 0 };
        const info = self.outputs.items[index];
        return .{ .x = 0, .y = 0, .width = info.logicalWidth(), .height = info.logicalHeight() };
    }

    /// Parked windows use output id 0. The next real output adopts them.
    fn adoptParked(self: *Session) void {
        const dest = self.lowestOutputId() orelse return;
        const bounds = self.outputBounds(dest);
        for (self.windows.items) |*window| {
            if (window.output != 0) continue;
            window.output = dest;
            if ((window.floating or window.parent != null) and window.place != null) {
                window.place = fitRect(window.place.?, bounds);
            }
        }
    }

    fn settleOutputs(self: *Session) !void {
        if (self.share_output) |shared| {
            if (self.outputIndex(shared) == null) self.share_output = null;
        }
        if (self.outputs.items.len == 0) {
            for (self.windows.items) |*window| window.output = 0;
            return;
        }
        var missing: std.ArrayList(OutputId) = .empty;
        defer missing.deinit(self.gpa);
        for (self.windows.items) |window| {
            const id = window.output orelse continue;
            if (id == 0 or self.outputIndex(id) != null) continue;
            var seen = false;
            for (missing.items) |have| if (have == id) {
                seen = true;
                break;
            };
            if (!seen) try missing.append(self.gpa, id);
        }
        for (missing.items) |id| {
            var moving: std.ArrayList(WindowId) = .empty;
            defer moving.deinit(self.gpa);
            for (self.windows.items) |window| {
                if (window.output == id) try moving.append(self.gpa, window.id);
            }
            try self.rehome(moving.items, self.lowestOutputId());
        }
        self.adoptParked();
    }

    fn rehome(self: *Session, ids: []const WindowId, dest: ?OutputId) !void {
        if (dest == null) {
            for (ids) |id| self.atMut(id).output = 0;
            return;
        }
        const dest_id = dest.?;
        const bounds = self.outputBounds(dest_id);
        var tiled: std.ArrayList(WindowId) = .empty;
        defer tiled.deinit(self.gpa);
        for (ids) |id| {
            const window = self.at(id) orelse continue;
            if (window.floating or window.parent != null) {
                const next = self.atMut(id);
                next.output = dest_id;
                if (next.place) |rect| next.place = fitRect(rect, bounds);
            } else {
                try tiled.append(self.gpa, id);
            }
        }
        for (self.workspaces.items, 0..) |_, ws_index| {
            var mine: std.ArrayList(WindowId) = .empty;
            defer mine.deinit(self.gpa);
            for (tiled.items) |id| {
                const window = self.at(id) orelse continue;
                const index = self.workspaceIndex(window.workspace) orelse continue;
                if (index == ws_index) try mine.append(self.gpa, id);
            }
            if (mine.items.len == 0) continue;
            if (self.paneOnOutput(ws_index, dest_id)) |pane| {
                for (mine.items) |id| try self.retile(id, pane, dest_id);
            } else {
                for (mine.items) |id| {
                    const window = self.at(id) orelse continue;
                    if (window.pane) |old| self.removeTab(old, id);
                    const next = self.atMut(id);
                    next.pane = null;
                    next.floating = false;
                    next.output = dest_id;
                }
                const ws = &self.workspaces.items[ws_index];
                if (ws.root == null) {
                    const pane = try self.allocNode(.{ .pane = .{} });
                    ws.root = pane;
                    ws.focused_pane = pane;
                    for (mine.items) |id| try self.addTab(pane, id, .top);
                } else if (self.firstPane(ws.root.?)) |anchor| {
                    const spawned = try self.splitPane(anchor, .right, 5000);
                    for (mine.items) |id| try self.addTab(spawned, id, .top);
                }
            }
        }
    }

    fn retile(self: *Session, id: WindowId, pane: NodeId, dest: OutputId) !void {
        const window = self.at(id) orelse return;
        if (window.pane == pane) {
            self.atMut(id).output = dest;
            return;
        }
        const edge = self.windowEdge(window) orelse .top;
        if (window.pane) |old| self.removeTab(old, id);
        const next = self.atMut(id);
        next.pane = null;
        next.floating = false;
        next.output = dest;
        try self.addTab(pane, id, edge);
    }

    fn paneOnOutput(self: *const Session, ws_index: usize, output_id: OutputId) ?NodeId {
        const ws = self.workspaces.items[ws_index];
        if (ws.focused_pane) |pane| {
            const node = self.nodes.items[pane];
            if (node != null and node.? == .pane and self.nodeShows(pane, output_id)) return pane;
        }
        const root = ws.root orelse return null;
        return self.firstOnOutput(root, output_id);
    }

    fn firstOnOutput(self: *const Session, id: NodeId, output_id: OutputId) ?NodeId {
        const node = self.nodes.items[id] orelse return null;
        return switch (node) {
            .pane => if (self.nodeShows(id, output_id)) id else null,
            .split => |split| self.firstOnOutput(split.first, output_id) orelse self.firstOnOutput(split.second, output_id),
        };
    }

    fn rememberOutput(self: *Session, id: OutputId, x: i32, y: i32, width: u32, height: u32, place: bool) !void {
        if (self.outputIndex(id)) |index| {
            if (place) {
                self.outputs.items[index].x = x;
                self.outputs.items[index].y = y;
            }
            self.outputs.items[index].width = width;
            self.outputs.items[index].height = height;
            self.adoptParked();
            return;
        }
        try self.outputs.append(self.gpa, .{
            .id = id,
            .x = x,
            .y = y,
            .width = width,
            .height = height,
        });
        self.adoptParked();
    }

    fn outputIndex(self: *const Session, id: OutputId) ?usize {
        for (self.outputs.items, 0..) |output, index| if (output.id == id) return index;
        return null;
    }

    fn primaryOutputId(self: *const Session) OutputId {
        for (self.outputs.items) |output| if (output.id == 1) return 1;
        if (self.outputs.items.len != 0) return self.outputs.items[0].id;
        return 1;
    }

    fn outputOf(self: *const Session, window: Window) OutputId {
        return window.output orelse self.primaryOutputId();
    }

    fn windowOn(self: *const Session, id: WindowId, output_id: OutputId) bool {
        const window = self.at(id) orelse return false;
        return self.outputOf(window) == output_id;
    }

    fn sameOutput(self: *const Session, cmd: Command) bool {
        if (cmd != .move_to_output) return false;
        const id = self.resolve(cmd.move_to_output.target) catch return false;
        const window = self.at(id) orelse return false;
        return self.outputOf(window) == cmd.move_to_output.output;
    }

    fn sameFactor(self: *const Session, cmd: Command) bool {
        if (cmd != .set_output_factor) return false;
        const index = self.outputIndex(cmd.set_output_factor.output) orelse return false;
        return self.outputs.items[index].factor == cmd.set_output_factor.factor;
    }

    fn sameMetrics(self: *const Session, cmd: Command) bool {
        if (cmd != .set_theme) return false;
        var next = self.theme;
        cmd.set_theme.applyTo(&next);
        if (!std.meta.eql(next, self.theme)) return false;
        const pick = cmd.set_theme.font orelse return true;
        return switch (pick) {
            .builtin => self.font_path == null,
            .path => |path| if (self.font_path) |have| std.mem.eql(u8, have, path) else false,
        };
    }

    fn sameDialog(self: *const Session, cmd: Command) bool {
        if (cmd != .reparent) return false;
        const id = self.resolve(cmd.reparent.target) catch return false;
        const window = self.at(id) orelse return false;
        const owner = self.at(cmd.reparent.parent) orelse return false;
        return window.parent == cmd.reparent.parent and
            window.floating and
            window.pane == null and
            window.output == owner.output and
            window.workspace == owner.workspace;
    }

    pub fn isVisiting(self: *const Session, id: WindowId) bool {
        const window = self.at(id) orelse return false;
        return window.home != null;
    }

    pub fn isFlyout(self: *const Session, id: WindowId) bool {
        const window = self.at(id) orelse return false;
        return window.flyout;
    }

    pub fn isPinned(self: *const Session, id: WindowId) bool {
        const window = self.at(id) orelse return false;
        return window.pinned;
    }

    /// A collapsed float tabbed into a pane. Expand restores its float.
    pub fn isFloatDocked(self: *const Session, id: WindowId) bool {
        const window = self.at(id) orelse return false;
        return window.float_docked;
    }

    /// True when this bar's controls should offer expand.
    /// A docked float does, and so does a collapsed pane or a collapsed float.
    /// A maximized float is not drawn collapsed.
    pub fn chromeCollapsed(self: *const Session, pane: NodeId) bool {
        if (self.chromeSelected(pane)) |id| {
            if (self.isFloatDocked(id)) return true;
        }
        if (floatBarWindow(pane)) |id| {
            if (self.isMaximized(id)) return false;
            const window = self.at(id) orelse return false;
            return window.collapsed;
        }
        if (pane >= self.nodes.items.len) return false;
        const node = self.nodes.items[pane] orelse return false;
        return switch (node) {
            .pane => |held| held.collapsed,
            .split => false,
        };
    }

    /// The window the bar's controls act on. A float bar is that float.
    pub fn chromeSelected(self: *const Session, pane: NodeId) ?WindowId {
        if (floatBarWindow(pane)) |id| {
            if (self.at(id) == null) return null;
            return id;
        }
        if (pane >= self.nodes.items.len) return null;
        const node = self.nodes.items[pane] orelse return null;
        return switch (node) {
            .pane => |held| held.selected,
            .split => null,
        };
    }

    pub fn isLocked(self: *const Session) bool {
        return self.locked;
    }

    /// How many password marks the cover should paint. Zero when the desk is open.
    pub fn lockDots(self: *const Session) usize {
        if (!self.locked) return 0;
        return self.lock_len;
    }

    /// One key press on the lock cover. A release does not call this.
    /// Return checks the salted hash the same way `session unlock` does.
    pub fn typeLock(self: *Session, keysym: u32) void {
        if (!self.locked) return;
        switch (keysym) {
            0xff08 => {
                if (self.lock_len == 0) return;
                self.lock_len -= 1;
                self.lock_entry[self.lock_len] = 0;
            },
            0xff1b => self.clearLockEntry(),
            0xff0d => {
                const phrase = self.lock_entry[0..self.lock_len];
                const hash = self.pass_hash orelse {
                    self.clearLockEntry();
                    return;
                };
                if (passphraseMatches(hash, phrase)) {
                    self.locked = false;
                    self.idle_mark = self.idle_now;
                }
                self.clearLockEntry();
            },
            0x20...0x7e => {
                if (self.lock_len >= self.lock_entry.len) return;
                self.lock_entry[self.lock_len] = @intCast(keysym);
                self.lock_len += 1;
            },
            else => {},
        }
    }

    pub fn overviewOpen(self: *Session) void {
        if (self.locked) return;
        self.overview = .{};
    }

    pub fn overviewClose(self: *Session) void {
        self.overview = null;
    }

    pub fn overviewToggle(self: *Session) void {
        if (self.overview != null) {
            self.overviewClose();
        } else {
            self.overviewOpen();
        }
    }

    pub fn isOverviewOpen(self: *const Session) bool {
        return self.overview != null;
    }

    /// Type into the overview search box. Escape closes. Return is handled by the caller.
    pub fn typeOverview(self: *Session, keysym: u32) void {
        const state = if (self.overview) |*held| held else return;
        switch (keysym) {
            0xff08 => {
                if (state.query_len == 0) return;
                state.query_len -= 1;
                state.query[state.query_len] = 0;
                state.selected = 0;
            },
            0xff1b => self.overviewClose(),
            0xff52 => if (state.selected > 0) {
                state.selected -= 1;
            },
            0xff54 => state.selected +|= 1,
            0x20...0x7e => {
                if (state.query_len >= state.query.len) return;
                state.query[state.query_len] = @intCast(keysym);
                state.query_len += 1;
                state.selected = 0;
            },
            else => {},
        }
    }

    /// Clamp selected into `len` entries (0 when empty).
    pub fn overviewClampSelected(self: *Session, len: usize) void {
        const state = if (self.overview) |*held| held else return;
        if (len == 0) {
            state.selected = 0;
            return;
        }
        if (state.selected >= len) state.selected = len - 1;
    }

    fn clearLockEntry(self: *Session) void {
        @memset(self.lock_entry[0..self.lock_len], 0);
        self.lock_len = 0;
    }

    /// Move the idle clock to `now` without counting this call as pointer or keyboard activity.
    pub fn setIdleClock(self: *Session, now: i64) void {
        self.idle_now = now;
        if (self.idle_mark == null) {
            self.idle_mark = now;
            return;
        }
        if (self.locked or self.idle_seconds == 0 or self.pass_hash == null) return;
        const elapsed = now - self.idle_mark.?;
        if (elapsed < @as(i64, self.idle_seconds)) return;
        self.cmdLock() catch return;
    }

    /// Stamp the clock before dispatching a wakeup, so activity uses this instant.
    pub fn rememberIdle(self: *Session, now: i64) void {
        self.idle_now = now;
        if (self.idle_mark == null) self.idle_mark = now;
    }

    /// Pointer or keyboard activity. The idle timer starts again from the current clock.
    pub fn noteActivity(self: *Session) void {
        self.idle_mark = self.idle_now;
    }

    /// Milliseconds until the next idle lock, or -1 when the timer is not running.
    pub fn idlePollTimeout(self: *const Session) i32 {
        if (self.locked or self.idle_seconds == 0 or self.pass_hash == null) return -1;
        const mark = self.idle_mark orelse return -1;
        const elapsed = self.idle_now - mark;
        if (elapsed < 0) return -1;
        if (elapsed >= @as(i64, self.idle_seconds)) return 0;
        const left: u32 = self.idle_seconds - @as(u32, @intCast(elapsed));
        const ms = std.math.mul(u32, left, 1000) catch return std.math.maxInt(i32);
        return std.math.cast(i32, ms) orelse std.math.maxInt(i32);
    }

    /// Remember where the passphrase hash lives and load it. A missing file
    /// means no passphrase yet. The file is outside the repo.
    pub fn loadLock(self: *Session, path: []const u8) !void {
        if (self.lock_path) |old| self.gpa.free(old);
        self.lock_path = try self.gpa.dupe(u8, path);
        if (self.pass_hash) |old| self.gpa.free(old);
        self.pass_hash = null;
        const bytes = readWhole(self.gpa, path) catch |err| switch (err) {
            error.MissingImage => return,
            else => |left| return left,
        };
        defer self.gpa.free(bytes);
        const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
        if (trimmed.len == 0) return;
        self.pass_hash = try self.gpa.dupe(u8, trimmed);
    }

    fn cmdPassphrase(self: *Session, phrase: []const u8) !void {
        if (phrase.len == 0) return error.BadPassword;
        if (self.lock_path == null) self.lock_path = try lockStoreFromEnv(self.gpa);
        const path = self.lock_path.?;
        const hashed = try hashPassphrase(self.gpa, phrase);
        errdefer self.gpa.free(hashed);
        try mkdirParents(path);
        try writePrivate(path, hashed);
        if (self.pass_hash) |old| self.gpa.free(old);
        self.pass_hash = hashed;
    }

    fn cmdLock(self: *Session) !void {
        if (self.pass_hash == null) return error.NoPassphrase;
        self.clearLockEntry();
        self.locked = true;
    }

    fn cmdUnlock(self: *Session, phrase: []const u8) !void {
        const hash = self.pass_hash orelse return error.NoPassphrase;
        if (!passphraseMatches(hash, phrase)) return error.BadPassword;
        self.locked = false;
        self.idle_mark = self.idle_now;
        self.clearLockEntry();
    }

    pub fn isMaximized(self: *const Session, id: WindowId) bool {
        const maximized = self.workspaces.items[self.focused_workspace].maximized orelse return false;
        return maximized == id;
    }

    /// True when any window on the focused workspace fills the output.
    pub fn hasMaximized(self: *const Session) bool {
        return self.workspaces.items[self.focused_workspace].maximized != null;
    }

    /// The one Grants panel, found by its flag rather than its title.
    pub fn findGrants(self: *const Session) ?WindowId {
        for (self.windows.items) |window| {
            if (window.desk_grants) return window.id;
        }
        return null;
    }

    pub fn setDeskGrants(self: *Session, id: WindowId) void {
        if (self.windowIndex(id) == null) return;
        self.atMut(id).desk_grants = true;
    }

    /// True when this window's pane also holds another window.
    pub fn sharesPane(self: *const Session, id: WindowId) bool {
        const window = self.at(id) orelse return false;
        const pane_id = window.pane orelse return false;
        const node = self.nodes.items[pane_id] orelse return false;
        if (node != .pane) return false;
        var count: usize = 0;
        for (node.pane.bars) |bar| count += bar.items.len;
        return count > 1;
    }

    /// Where the grant list is drawn. Null when that panel is hidden.
    pub fn grantsRect(self: *const Session, output: Rect, gpa: std.mem.Allocator) !?Rect {
        const id = self.findGrants() orelse return null;
        var arranged = try self.arrange(output, gpa);
        defer arranged.deinit();
        const placed = arranged.placement(id) orelse return null;
        if (!placed.visible or placed.collapsed) return null;
        if (placed.rect.width == 0 or placed.rect.height == 0) return null;
        return placed.rect;
    }

    /// The PNG path for this title, when one is set. A missing title is null.
    pub fn iconImagePath(self: *const Session, title: []const u8) ?[]const u8 {
        var found: ?[]const u8 = null;
        const focused = self.focusedWindow();
        for (self.windows.items) |window| {
            if (!std.mem.eql(u8, window.title, title)) continue;
            if (focused != null and window.id == focused.?) return window.icon_image;
            found = window.icon_image;
        }
        return found;
    }

    pub fn windowTitle(self: *const Session, id: WindowId) ?[]const u8 {
        const window = self.at(id) orelse return null;
        return window.title;
    }

    pub const WindowView = struct {
        id: WindowId,
        title: []const u8,
        app_id: ?[]const u8,
        workspace: WorkspaceId,
        pinned: bool,
    };

    pub fn windowCount(self: *const Session) usize {
        return self.windows.items.len;
    }

    pub fn windowView(self: *const Session, index: usize) WindowView {
        const window = self.windows.items[index];
        return .{
            .id = window.id,
            .title = window.title,
            .app_id = window.app_id,
            .workspace = window.workspace,
            .pinned = window.pinned,
        };
    }

    pub fn workspaceCount(self: *const Session) usize {
        return self.workspaces.items.len;
    }

    pub fn workspaceIdAt(self: *const Session, index: usize) WorkspaceId {
        return self.workspaces.items[index].id;
    }

    /// Stores the app_id River sent. An empty string clears it.
    pub fn setAppId(self: *Session, id: WindowId, app: ?[]const u8) !void {
        const index = self.windowIndex(id) orelse return error.UnknownWindow;
        const window = &self.windows.items[index];
        if (window.app_id) |old| self.gpa.free(old);
        window.app_id = null;
        if (app) |text| {
            if (text.len == 0) return;
            window.app_id = try self.gpa.dupe(u8, text);
        }
    }

    /// Move a float while a drag is in progress. The drag records one undo on release.
    /// A maximized float is restored to normal first so the drag keeps that size.
    pub fn movePlace(self: *Session, id: WindowId, rect: Rect) void {
        if (self.windowIndex(id) == null) return;
        self.clearMaximize(id);
        self.atMut(id).place = rect;
    }

    /// Lift a tiled window into a live float for drag. Keeps the source pane (even if
    /// empty) so cancel can restore and drop does not invent a duplicate client.
    /// Returns the source pane id.
    pub fn liftTileForDrag(self: *Session, id: WindowId, rect: Rect) ?NodeId {
        if (self.windowIndex(id) == null) return null;
        const pane_id = self.at(id).?.pane orelse return null;
        const slot = self.tabPlace(id) orelse return null;
        self.clearMaximize(id);
        self.removeFromBar(pane_id, id);
        const pane = self.paneMut(pane_id);
        if (pane.selected == id) pane.selected = self.firstTab(pane_id);
        const window = self.atMut(id);
        window.home_pane = pane_id;
        window.home_tab_edge = slot.edge;
        window.home_tab_index = slot.index;
        window.pane = null;
        window.floating = true;
        window.flyout = false;
        window.float_docked = false;
        window.place = rect;
        self.focusWindow(id);
        return pane_id;
    }

    /// Put a drag-lifted window back into its home pane. No-op when already tiled.
    pub fn restoreTileFromDrag(self: *Session, id: WindowId) !void {
        if (self.windowIndex(id) == null) return;
        const window = self.at(id).?;
        if (window.pane != null) return;
        const pane_id = window.home_pane orelse return;
        if (pane_id >= self.nodes.items.len or self.nodes.items[pane_id] == null) return;
        if (self.nodes.items[pane_id].? != .pane) return;
        const edge = window.home_tab_edge;
        const index = window.home_tab_index;
        self.atMut(id).floating = false;
        self.atMut(id).place = null;
        self.atMut(id).float_docked = false;
        try self.insertTab(pane_id, id, edge, index);
        self.atMut(id).home_pane = null;
    }

    /// Drop an empty pane left behind by a drag lift once the window settled elsewhere.
    pub fn pruneEmptyDragPane(self: *Session, pane_id: NodeId) void {
        if (pane_id >= self.nodes.items.len) return;
        if (self.nodes.items[pane_id] == null) return;
        if (self.nodes.items[pane_id].? != .pane) return;
        if (self.tabCount(pane_id) != 0) return;
        self.destroyPane(pane_id);
    }

    /// Restore a maximized parentless float to its normal size under the pointer.
    /// Returns the drag-home rectangle. Parts may leave the output. No-op when
    /// the window is not a maximized float; then `null`.
    pub fn restoreMaximizedFloat(self: *Session, id: WindowId, bar_x: i32, pointer_x: i32) ?Rect {
        if (!self.isMaximized(id)) return null;
        const window = self.at(id) orelse return null;
        if (window.pane != null or window.parent != null) return null;
        const normal = window.place orelse default_float;
        const max_off: i32 = if (normal.width <= 1) 0 else @intCast(normal.width - 1);
        const offset = if (pointer_x < 0) 0 else @min(pointer_x, max_off);
        const home = Rect{
            .x = bar_x + pointer_x - offset,
            .y = normal.y,
            .width = normal.width,
            .height = normal.height,
        };
        self.clearMaximize(id);
        self.atMut(id).place = home;
        return home;
    }

    /// Live ratio, with no undo entry. A drag writes this, then applies `set_ratio` once on release.
    pub fn setRatio(self: *Session, node: NodeId, ratio_bps: u16) void {
        if (node >= self.nodes.items.len) return;
        if (self.nodes.items[node]) |*held| {
            switch (held.*) {
                .split => |*split| split.ratio_bps = ratio_bps,
                .pane => {},
            }
        }
    }

    pub fn seams(self: *const Session, output: Rect, gpa: std.mem.Allocator) ![]Seam {
        var list: std.ArrayList(Seam) = .empty;
        errdefer list.deinit(gpa);
        const root = self.workspaces.items[self.focused_workspace].root orelse return try list.toOwnedSlice(gpa);
        try self.collectSeams(root, output, gpa, &list);
        return try list.toOwnedSlice(gpa);
    }

    /// True when this window, or a pinned dialog of it, refuses the window
    /// manager's own close request.
    pub fn closeRefused(self: *const Session, target: Target) !bool {
        return self.closeBlocked(try self.resolve(target));
    }

    /// The compositor already destroyed this surface. Pin refuses a close
    /// this window manager asked for. It does not keep a surface that is gone.
    /// No-op when the layout already dropped the window (e.g. close_pane).
    pub fn release(self: *Session, target: Target) !void {
        const id = self.resolve(target) catch |err| switch (err) {
            error.UnknownWindow, error.NoFocusedWindow => return,
            else => |left| return left,
        };
        self.atMut(id).pinned = false;
        for (self.windows.items) |*window| {
            if (self.isDescendant(window.id, id)) window.pinned = false;
        }
        try self.apply(.{ .close = .{ .id = id } });
    }

    pub fn arrange(self: *const Session, output: Rect, gpa: std.mem.Allocator) !Arrangement {
        return self.arrangeWorkspace(self.focused_workspace, output, gpa);
    }

    pub fn arrangeWorkspace(self: *const Session, ws_index: usize, output: Rect, gpa: std.mem.Allocator) !Arrangement {
        return self.arrangeLimited(ws_index, output, null, gpa);
    }

    /// Tile the focused workspace on one monitor. With two or more monitors, only that monitor's windows are included.
    pub fn arrangeOutput(self: *const Session, id: OutputId, gpa: std.mem.Allocator) !Arrangement {
        const found = self.outputs.items[self.outputIndex(id) orelse return error.UnknownOutput];
        const rect = Rect{ .x = 0, .y = 0, .width = found.logicalWidth(), .height = found.logicalHeight() };
        const limit: ?OutputId = if (self.outputs.items.len >= 2) id else null;
        return self.arrangeLimited(self.focused_workspace, rect, limit, gpa);
    }

    fn arrangeLimited(self: *const Session, ws_index: usize, output: Rect, limit: ?OutputId, gpa: std.mem.Allocator) !Arrangement {
        var placements: std.ArrayList(Placement) = .empty;
        errdefer placements.deinit(gpa);
        var built: std.ArrayList(BuiltFrame) = .empty;
        errdefer built.deinit(gpa);
        var tabs: std.ArrayList(WindowId) = .empty;
        errdefer tabs.deinit(gpa);

        const ws = self.workspaces.items[ws_index];
        if (ws.root) |root| {
            const area = rootArea(self.nodes.items[root].?, output, self.theme.bar_size);
            try self.layoutNode(root, area, &placements, &built, &tabs, gpa, limit);
        }
        try self.layoutFloats(ws, output, &placements, &built, &tabs, gpa, limit);
        if (ws.maximized) |maximized| {
            const applies = if (limit) |output_id| self.windowOn(maximized, output_id) else true;
            if (applies) try self.raiseMaximized(maximized, output, &placements, &built, tabs.items, gpa);
        }

        const tab_storage = try tabs.toOwnedSlice(gpa);
        errdefer gpa.free(tab_storage);
        const frames = try gpa.alloc(PaneFrame, built.items.len);
        errdefer gpa.free(frames);
        for (built.items, frames) |item, *frame| {
            frame.* = .{
                .pane = item.pane,
                .outer = item.outer,
                .content = item.content,
                .bar = item.bar,
                .edge = item.edge,
                .label_mode = item.label_mode,
                .name_orientation = item.name_orientation,
                .collapsed = item.collapsed,
                .selected = item.selected,
                .tabs = tab_storage[item.tab_start..][0..item.tab_len],
            };
        }
        built.deinit(gpa);
        return .{
            .placements = try placements.toOwnedSlice(gpa),
            .frames = frames,
            .tab_storage = tab_storage,
            .gpa = gpa,
        };
    }

    pub fn writeLayout(self: *const Session, output: Rect, writer: *std.Io.Writer) !void {
        var arranged = try self.arrange(output, self.gpa);
        defer arranged.deinit();

        try writer.print("output {}x{}\n", .{ output.width, output.height });
        try writer.print("rule {s} toward {s}\n", .{ @tagName(self.rule), @tagName(self.split_toward) });
        for (self.workspaces.items, 0..) |ws, index| {
            try writer.print("workspace {}", .{ws.id});
            if (index == self.focused_workspace) try writer.writeAll(" focused");
            if (ws.maximized) |maximized| {
                if (self.at(maximized)) |window| {
                    try writer.print(" maximized={s}", .{window.title});
                }
            }
            try writer.writeAll("\n");
            if (ws.root) |root| {
                try self.writeTree(root, index, 1, writer);
            } else if (self.floatCount(ws.id) == 0) {
                try writer.writeAll("  (empty)\n");
            }
            for (self.windows.items) |window| {
                if (window.workspace != ws.id or window.pane != null) continue;
                try writer.writeAll("  float ");
                try writer.writeAll(window.title);
                if (window.parent) |parent| {
                    const title = if (self.at(parent)) |owner| owner.title else "?";
                    try writer.print(" parent={s} dialog", .{title});
                }
                if (window.pinned) try writer.writeAll(" pinned");
                if (window.collapsed) try writer.writeAll(" collapsed");
                if (window.place) |rect| {
                    try writer.print(" at {},{} {}x{}", .{ rect.x, rect.y, rect.width, rect.height });
                } else {
                    try writer.writeAll(" auto");
                }
                try writer.writeAll("\n");
            }
        }
        const focused = self.workspaces.items[self.focused_workspace];
        try writer.print("arranged workspace {}\n", .{focused.id});
        for (arranged.placements) |item| {
            const window = self.at(item.window) orelse continue;
            const kind = if (window.parent != null) "dialog" else if (item.floating) "float" else "tiled";
            const vis = if (item.visible) "visible" else "hidden";
            try writer.print("  {s} {},{} {}x{} {s} {s} z={}", .{
                window.title,
                item.rect.x,
                item.rect.y,
                item.rect.width,
                item.rect.height,
                kind,
                vis,
                item.z,
            });
            if (item.collapsed) try writer.writeAll(" collapsed");
            if (window.flyout) try writer.writeAll(" flyout");
            if (window.pinned) try writer.writeAll(" pinned");
            try writer.writeAll("\n");
        }
    }

    /// Text scene for the panel demo. Rectangles come from `arrange`.
    ///
    /// `M focused undo tabs maximized collapsed pane bar workspace`. A missing
    /// id is -1. `pane` is 1 when a pane is focused. `bar` is the tab thickness.
    /// `workspace` is the current workspace id.
    /// Each pane is an `F` line: pane, outer, bar, content, edge, label,
    /// name orientation, collapsed, focused. Its tabs follow as `T` lines:
    /// pane, id, selected, focused, pinned, icon byte length, icon, title.
    /// Each placement is a `W` line: id, rectangle, visible, floating,
    /// collapsed, pinned, z, title. A maximized window fills the output.
    /// A newline inside a title or an icon is written as a space.
    pub fn writeScene(self: *const Session, output: Rect, writer: *std.Io.Writer) !void {
        var arranged = try self.arrange(output, self.gpa);
        defer arranged.deinit();

        const ws = self.workspaces.items[self.focused_workspace];
        const focused_i: i64 = if (ws.focused_window) |id| @intCast(id) else -1;
        const max_i: i64 = if (ws.maximized) |id| @intCast(id) else -1;
        const tabs: usize = if (ws.focused_pane) |id| self.tabCount(id) else 0;
        const collapsed: u8 = blk: {
            const id = ws.focused_pane orelse break :blk 0;
            const node = self.nodes.items[id] orelse break :blk 0;
            break :blk switch (node) {
                .pane => |item| @intFromBool(item.collapsed),
                .split => 0,
            };
        };
        try writer.print("M {} {} {} {} {} {} {} {}\n", .{
            focused_i,
            self.undoDepth(),
            tabs,
            max_i,
            collapsed,
            @intFromBool(ws.focused_pane != null),
            self.theme.bar_size,
            ws.id,
        });

        for (arranged.frames) |frame| {
            const focused_pane = ws.focused_pane != null and ws.focused_pane.? == frame.pane;
            try writer.print("F {} {} {} {} {} {} {} {} {} {} {} {} {} {s} {s} {s} {} {}\n", .{
                frame.pane,
                frame.outer.x,
                frame.outer.y,
                frame.outer.width,
                frame.outer.height,
                frame.bar.x,
                frame.bar.y,
                frame.bar.width,
                frame.bar.height,
                frame.content.x,
                frame.content.y,
                frame.content.width,
                frame.content.height,
                @tagName(frame.edge),
                labelName(frame.label_mode),
                @tagName(frame.name_orientation),
                @intFromBool(frame.collapsed),
                @intFromBool(focused_pane),
            });
            for (frame.tabs) |tab| {
                const win = self.at(tab) orelse continue;
                const icon = try plain(self.gpa, win.icon);
                defer self.gpa.free(icon);
                const title = try plain(self.gpa, win.title);
                defer self.gpa.free(title);
                const selected = frame.selected != null and frame.selected.? == win.id;
                const focused_tab = ws.focused_window != null and ws.focused_window.? == win.id;
                try writer.print("T {} {} {} {} {} {} ", .{
                    frame.pane,
                    win.id,
                    @intFromBool(selected),
                    @intFromBool(focused_tab),
                    @intFromBool(win.pinned),
                    icon.len,
                });
                try writer.writeAll(icon);
                try writer.writeByte(' ');
                try writer.writeAll(title);
                try writer.writeByte('\n');
            }
        }

        for (arranged.placements) |item| {
            const win = self.at(item.window) orelse continue;
            const title = try plain(self.gpa, win.title);
            defer self.gpa.free(title);
            try writer.print("W {} {} {} {} {} {} {} {} {} {} ", .{
                item.window,
                item.rect.x,
                item.rect.y,
                item.rect.width,
                item.rect.height,
                @intFromBool(item.visible),
                @intFromBool(item.floating),
                @intFromBool(item.collapsed),
                @intFromBool(win.pinned),
                item.z,
            });
            try writer.writeAll(title);
            try writer.writeByte('\n');
        }
    }

    pub fn dump(self: *const Session, output: Rect) ![]u8 {
        var allocating: std.Io.Writer.Allocating = .init(self.gpa);
        defer allocating.deinit();
        try self.writeLayout(output, &allocating.writer);
        return try allocating.toOwnedSlice();
    }

    /// Columns or one JSON array. `name` is the last column so it can hold spaces.
    pub fn writePanels(self: *const Session, output: Rect, json: bool, gpa: std.mem.Allocator) ![]u8 {
        const Spot = struct { rect: Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 } };
        const spots = try gpa.alloc(Spot, self.windows.items.len);
        defer gpa.free(spots);
        for (spots) |*spot| spot.* = .{};
        for (self.workspaces.items, 0..) |_, index| {
            if (self.outputs.items.len >= 2) {
                for (self.outputs.items) |desk| {
                    const rect = Rect{ .x = 0, .y = 0, .width = desk.logicalWidth(), .height = desk.logicalHeight() };
                    var arranged = try self.arrangeLimited(index, rect, desk.id, gpa);
                    defer arranged.deinit();
                    for (arranged.placements) |item| {
                        const slot = self.windowIndex(item.window) orelse continue;
                        spots[slot].rect = item.rect;
                    }
                }
            } else {
                var arranged = try self.arrangeWorkspace(index, output, gpa);
                defer arranged.deinit();
                for (arranged.placements) |item| {
                    const slot = self.windowIndex(item.window) orelse continue;
                    spots[slot].rect = item.rect;
                }
            }
        }

        var order = try gpa.alloc(usize, self.windows.items.len);
        defer gpa.free(order);
        for (order, 0..) |*slot, index| slot.* = index;
        var i: usize = 1;
        while (i < order.len) : (i += 1) {
            var j = i;
            while (j > 0 and self.windows.items[order[j - 1]].id > self.windows.items[order[j]].id) : (j -= 1) {
                const tmp = order[j - 1];
                order[j - 1] = order[j];
                order[j] = tmp;
            }
        }

        var allocating: std.Io.Writer.Allocating = .init(gpa);
        errdefer allocating.deinit();
        const writer = &allocating.writer;
        if (json) {
            try writer.writeByte('[');
        } else {
            try writer.writeAll("id workspace pane edge x y w h pinned collapsed floating focused name\n");
        }
        for (order, 0..) |index, row| {
            const window = self.windows.items[index];
            const rect = spots[index].rect;
            const edge = self.windowEdge(window);
            const pane = window.pane;
            const collapsed = self.windowCollapsed(window);
            const floating = window.pane == null;
            const ws_index = self.workspaceIndex(window.workspace) orelse 0;
            const focused = ws_index == self.focused_workspace and
                self.workspaces.items[ws_index].focused_window == window.id;
            if (json) {
                if (row != 0) try writer.writeByte(',');
                try writer.print("{{\"id\":{},\"workspace\":{},\"pane\":", .{ window.id, window.workspace });
                if (pane) |id| try writer.print("{}", .{id}) else try writer.writeAll("null");
                try writer.writeAll(",\"edge\":");
                if (edge) |value| try writer.print("\"{s}\"", .{@tagName(value)}) else try writer.writeAll("null");
                try writer.print(",\"x\":{},\"y\":{},\"w\":{},\"h\":{},\"pinned\":{s},\"collapsed\":{s},\"floating\":{s},\"focused\":{s},\"name\":", .{
                    rect.x,
                    rect.y,
                    rect.width,
                    rect.height,
                    if (window.pinned) "true" else "false",
                    if (collapsed) "true" else "false",
                    if (floating) "true" else "false",
                    if (focused) "true" else "false",
                });
                try writeJsonString(writer, window.title);
                try writer.writeByte('}');
            } else {
                try writer.print("{} {} ", .{ window.id, window.workspace });
                if (pane) |id| try writer.print("{} ", .{id}) else try writer.writeAll("0 ");
                if (edge) |value| try writer.print("{s} ", .{@tagName(value)}) else try writer.writeAll("- ");
                try writer.print("{} {} {} {} {} {} {} {} ", .{
                    rect.x,
                    rect.y,
                    rect.width,
                    rect.height,
                    @intFromBool(window.pinned),
                    @intFromBool(collapsed),
                    @intFromBool(floating),
                    @intFromBool(focused),
                });
                try writeColumnName(writer, window.title);
                try writer.writeByte('\n');
            }
        }
        if (json) try writer.writeAll("]\n");
        return try allocating.toOwnedSlice();
    }

    fn windowCollapsed(self: *const Session, window: Window) bool {
        if (window.float_docked) return true;
        if (window.pane) |pane_id| {
            const node = self.nodes.items[pane_id] orelse return window.collapsed;
            return switch (node) {
                .pane => |pane| pane.collapsed,
                .split => window.collapsed,
            };
        }
        return window.collapsed;
    }

    /// One row per workspace. An empty workspace stays in the list.
    pub fn writeWorkspaces(self: *const Session, json: bool, gpa: std.mem.Allocator) ![]u8 {
        var order = try gpa.alloc(usize, self.workspaces.items.len);
        defer gpa.free(order);
        for (order, 0..) |*slot, index| slot.* = index;
        var i: usize = 1;
        while (i < order.len) : (i += 1) {
            var j = i;
            while (j > 0 and self.workspaces.items[order[j - 1]].id > self.workspaces.items[order[j]].id) : (j -= 1) {
                const tmp = order[j - 1];
                order[j - 1] = order[j];
                order[j] = tmp;
            }
        }

        var allocating: std.Io.Writer.Allocating = .init(gpa);
        errdefer allocating.deinit();
        const writer = &allocating.writer;
        if (json) {
            try writer.writeByte('[');
        } else {
            try writer.writeAll("id current panels\n");
        }
        for (order, 0..) |index, row| {
            const ws = self.workspaces.items[index];
            const current = index == self.focused_workspace;
            const panels = self.workspaceWindowCount(ws.id);
            if (json) {
                if (row != 0) try writer.writeByte(',');
                try writer.print("{{\"id\":{},\"current\":{s},\"panels\":{}}}", .{
                    ws.id,
                    if (current) "true" else "false",
                    panels,
                });
            } else {
                try writer.print("{} {} {}\n", .{ ws.id, @intFromBool(current), panels });
            }
        }
        if (json) try writer.writeAll("]\n");
        return try allocating.toOwnedSlice();
    }

    /// One row per output. A monitor with no windows stays in the list.
    pub fn writeOutputs(self: *const Session, json: bool, gpa: std.mem.Allocator) ![]u8 {
        var order = try gpa.alloc(usize, self.outputs.items.len);
        defer gpa.free(order);
        for (order, 0..) |*slot, index| slot.* = index;
        var i: usize = 1;
        while (i < order.len) : (i += 1) {
            var j = i;
            while (j > 0 and self.outputs.items[order[j - 1]].id > self.outputs.items[order[j]].id) : (j -= 1) {
                const tmp = order[j - 1];
                order[j - 1] = order[j];
                order[j] = tmp;
            }
        }

        var allocating: std.Io.Writer.Allocating = .init(gpa);
        errdefer allocating.deinit();
        const writer = &allocating.writer;
        if (json) {
            try writer.writeByte('[');
        } else {
            try writer.writeAll("id width height factor panels\n");
        }
        for (order, 0..) |index, row| {
            const output = self.outputs.items[index];
            const panels = self.panelsOn(output.id);
            if (json) {
                if (row != 0) try writer.writeByte(',');
                try writer.print("{{\"id\":{},\"width\":{},\"height\":{},\"factor\":{},\"panels\":{}}}", .{
                    output.id,
                    output.width,
                    output.height,
                    output.factor,
                    panels,
                });
            } else {
                try writer.print("{} {} {} {} {}\n", .{ output.id, output.width, output.height, output.factor, panels });
            }
        }
        if (json) try writer.writeAll("]\n");
        return try allocating.toOwnedSlice();
    }

    fn panelsOn(self: *const Session, id: OutputId) usize {
        if (self.outputs.items.len < 2) return self.windows.items.len;
        var count: usize = 0;
        for (self.windows.items) |window| {
            if (self.outputOf(window) == id) count += 1;
        }
        return count;
    }

    fn workspaceWindowCount(self: *const Session, id: WorkspaceId) usize {
        var count: usize = 0;
        for (self.windows.items) |window| {
            if (window.workspace == id) count += 1;
        }
        return count;
    }

    fn windowEdge(self: *const Session, window: Window) ?TabEdge {
        const pane_id = window.pane orelse return null;
        const node = self.nodes.items[pane_id] orelse return null;
        return switch (node) {
            .pane => |pane| edgeOf(pane, window.id),
            .split => null,
        };
    }

    fn undo(self: *Session) !void {
        const snap = self.undo_stack.pop() orelse return error.NothingToUndo;
        self.restoreFrom(snap);
        try self.settleOutputs();
        refreshPlan(self);
        try self.saveTheme();
    }

    fn preflight(self: *const Session, cmd: Command) !void {
        switch (cmd) {
            .undo, .save_layout, .clear_layout => unreachable,
            .unmaximize, .set_new_window_rule => {},
            .new_window => |spec| {
                if (spec.parent) |parent| _ = try self.resolve(parent);
            },
            .close => |target| {
                const id = try self.resolve(target);
                if (self.closeBlocked(id)) return error.Pinned;
            },
            .close_pane => |pane| try self.preflightClosePane(pane),
            .pin, .unpin, .collapse, .expand, .maximize, .focus => |target| {
                _ = try self.resolve(target);
            },
            .place => |spec| _ = try self.resolve(spec.target),
            .place_tab => |spec| _ = try self.resolve(spec.target),
            .focus_workspace, .cycle_workspace => {},
            .cycle_panel => {
                if (!self.workspaceHasWindow(self.workspaces.items[self.focused_workspace].id)) {
                    return error.NoFocusedWindow;
                }
            },
            .retitle => |spec| _ = try self.resolve(spec.target),
            .set_icon => |spec| _ = try self.resolve(spec.target),
            .set_icon_image => |spec| _ = try self.resolve(spec.target),
            .split => |spec| {
                if (spec.target) |target| {
                    const id = try self.resolve(target);
                    if (self.at(id).?.pane == null) return error.NoFocusedPane;
                } else if (self.workspaces.items[self.focused_workspace].focused_pane == null) {
                    return error.NoFocusedPane;
                }
            },
            .set_ratio => |spec| {
                if (spec.ratio_bps < 100 or spec.ratio_bps > 9900 or spec.ratio_bps % 100 != 0) return error.BadCommand;
                _ = try self.ratioNode(spec.node);
            },
            .set_theme => |edit| {
                if (countZero(edit.bar_size) or countZero(edit.padding) or countZero(edit.gap) or countZero(edit.label_size)) {
                    return error.BadFlag;
                }
            },
            .set_background => {},
            .change_edge, .change_label_mode, .change_name_orientation => {
                if (self.workspaces.items[self.focused_workspace].focused_pane == null) {
                    return error.NoFocusedPane;
                }
            },
            .label_pane => |spec| {
                if (spec.pane >= self.nodes.items.len) return error.NoFocusedPane;
                const node = self.nodes.items[spec.pane] orelse return error.NoFocusedPane;
                if (node != .pane) return error.NoFocusedPane;
            },
            .float_edge => |spec| _ = try self.resolve(spec.target),
            .float_label => |spec| _ = try self.resolve(spec.target),
            .move_to_workspace => |spec| _ = try self.resolve(spec.target),
            .move_to_output => |spec| {
                _ = try self.resolve(spec.target);
                if (self.outputIndex(spec.output) == null) return error.UnknownOutput;
            },
            .reparent => |spec| {
                const id = try self.resolve(spec.target);
                if (self.at(spec.parent) == null or id == spec.parent) return error.UnknownWindow;
            },
            .set_output_factor => |spec| {
                if (spec.factor == 0) return error.BadFactor;
                if (self.outputIndex(spec.output) == null) return error.UnknownOutput;
            },
            .set_passphrase, .lock_screen, .unlock => {},
            .visit => |target| {
                const id = try self.resolve(target);
                if (self.at(id).?.home != null) return error.Visiting;
            },
            .visit_end => |target| {
                const id = try self.resolve(target);
                if (self.at(id).?.home == null) return error.NotVisiting;
            },
            .flyout => |target| {
                const id = try self.resolve(target);
                if (self.at(id).?.pane == null) return error.NoFocusedPane;
            },
            .dock => |target| _ = try self.resolve(target),
            .move_to_pane => |spec| {
                _ = try self.resolve(spec.target);
                if (spec.at) |anchor| _ = try self.resolve(anchor);
                const pane = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
                const node = self.nodes.items[pane] orelse return error.NoFocusedPane;
                if (node != .pane) return error.NoFocusedPane;
            },
            .select_tab => |index| {
                const pane = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
                if (index >= self.tabCount(pane)) return error.BadTab;
            },
            .add_tab => |spec| {
                if (floatBarWindow(spec.pane) == null) {
                    if (spec.pane >= self.nodes.items.len) return error.NoFocusedPane;
                    const node = self.nodes.items[spec.pane] orelse return error.NoFocusedPane;
                    if (node != .pane) return error.NoFocusedPane;
                }
            },
        }
    }

    fn applyLive(self: *Session, cmd: Command) !void {
        switch (cmd) {
            .undo, .save_layout, .clear_layout => unreachable,
            .new_window => |spec| try self.cmdNew(spec),
            .close => |target| try self.cmdClose(target),
            .close_pane => |pane| try self.cmdClosePane(pane),
            .pin => |target| self.setPinned(try self.resolve(target), true),
            .unpin => |target| self.setPinned(try self.resolve(target), false),
            .collapse => |target| try self.setCollapsed(try self.resolve(target), true),
            .expand => |target| try self.setCollapsed(try self.resolve(target), false),
            .maximize => |target| self.cmdMaximize(try self.resolve(target)),
            .unmaximize => self.workspaces.items[self.focused_workspace].maximized = null,
            .place => |spec| self.cmdPlace(try self.resolve(spec.target), spec.rect),
            .place_tab => |spec| try self.cmdPlaceTab(try self.resolve(spec.target), spec.edge),
            .focus_workspace => |id| try self.cmdFocusWorkspace(id),
            .retitle => |spec| try self.cmdRetitle(try self.resolve(spec.target), spec.title),
            .set_icon => |spec| try self.cmdIcon(try self.resolve(spec.target), spec.icon),
            .set_icon_image => |spec| try self.cmdIconImage(try self.resolve(spec.target), spec.path),
            .split => |spec| try self.cmdSplit(spec),
            .set_ratio => |spec| self.setRatio(try self.ratioNode(spec.node), spec.ratio_bps),
            .set_theme => |edit| {
                const prepared = try self.prepareFace(edit);
                edit.applyTo(&self.theme);
                switch (prepared) {
                    .keep => {},
                    .builtin => self.clearFace(),
                    .loaded => |got| {
                        self.clearFace();
                        self.font_path = got.path;
                        self.face = got.face;
                    },
                }
                try self.saveTheme();
            },
            .set_background => |spec| switch (spec) {
                .none => {
                    self.freeBackground(&self.background);
                    self.freeBackgroundPath();
                    self.background = .none;
                    try self.saveTheme();
                },
                .color => |color| {
                    self.freeBackground(&self.background);
                    self.freeBackgroundPath();
                    self.background = .{ .color = color };
                    try self.saveTheme();
                },
                .image => |paper| {
                    const pixels = try self.gpa.dupe(u32, paper.pixels);
                    errdefer self.gpa.free(pixels);
                    const stored: ?[]u8 = if (paper.path.len == 0) null else try self.gpa.dupe(u8, paper.path);
                    self.freeBackground(&self.background);
                    self.freeBackgroundPath();
                    self.background = .{ .image = .{
                        .width = paper.width,
                        .height = paper.height,
                        .pixels = pixels,
                    } };
                    self.background_path = stored;
                    try self.saveTheme();
                },
            },
            .change_edge => |edge| try self.cmdChangeEdge(edge),
            .change_label_mode => |mode| self.focusedPane().?.label_mode = mode,
            .label_pane => |spec| self.paneMut(spec.pane).label_mode = spec.mode,
            .float_edge => |spec| self.atMut(try self.resolve(spec.target)).chrome_edge = spec.edge,
            .float_label => |spec| self.atMut(try self.resolve(spec.target)).chrome_label = spec.mode,
            .change_name_orientation => |orientation| self.focusedPane().?.name_orientation = orientation,
            .set_new_window_rule => |rule| self.rule = rule,
            .move_to_workspace => |spec| try self.moveTo(try self.resolve(spec.target), spec.workspace),
            .move_to_output => |spec| self.cmdMoveOutput(try self.resolve(spec.target), spec.output),
            .reparent => |spec| {
                const id = try self.resolve(spec.target);
                self.detachFromPane(id);
                self.adoptDialog(id, spec.parent);
            },
            .set_output_factor => |spec| {
                const index = self.outputIndex(spec.output) orelse return error.UnknownOutput;
                self.outputs.items[index].factor = spec.factor;
            },
            .set_passphrase, .lock_screen, .unlock => {},
            .visit => |target| try self.cmdVisit(try self.resolve(target)),
            .visit_end => |target| try self.cmdVisitEnd(try self.resolve(target)),
            .flyout => |target| self.cmdFlyout(try self.resolve(target)),
            .dock => |target| self.cmdDock(try self.resolve(target)),
            .move_to_pane => |spec| {
                const anchor_id = if (spec.at) |anchor| try self.resolve(anchor) else null;
                try self.cmdMoveToPane(try self.resolve(spec.target), anchor_id);
            },
            .focus => |target| self.focusWindow(try self.resolve(target)),
            .select_tab => |index| self.cmdSelect(index),
            .add_tab => |spec| try self.cmdAddTab(spec.pane, spec.edge),
            .cycle_panel => |step| try self.cmdCyclePanel(step),
            .cycle_workspace => |step| try self.cmdCycleWorkspace(step),
        }
    }

    fn cmdNew(self: *Session, spec: @FieldType(Command, "new_window")) !void {
        const parent = if (spec.parent) |target| try self.resolve(target) else null;
        const icon = spec.icon orelse spec.title;
        const id = try self.createWindow(spec.title, icon, parent);
        if (spec.app_id) |app| try self.setAppId(id, app);
        if (try placeSaved(self, id, spec.title, parent)) return;
        if (parent) |owner| {
            self.adoptDialog(id, owner);
        } else if (spec.floating or self.rule == .float) {
            self.adoptFloat(id);
        } else {
            try self.insertTiled(id, spec.edge);
        }
    }

    fn cmdClose(self: *Session, target: Target) !void {
        const id = try self.resolve(target);
        var family: std.ArrayList(WindowId) = .empty;
        defer family.deinit(self.gpa);
        try self.collectFamily(id, &family);
        var index = family.items.len;
        while (index > 0) {
            index -= 1;
            self.eraseWindow(family.items[index]);
        }
        self.fixAllFocus();
    }

    fn preflightClosePane(self: *const Session, pane: NodeId) !void {
        if (floatBarWindow(pane)) |id| {
            _ = try self.resolve(.{ .id = id });
            if (self.closeBlocked(id)) return error.Pinned;
            return;
        }
        if (pane >= self.nodes.items.len) return error.NoFocusedPane;
        const node = self.nodes.items[pane] orelse return error.NoFocusedPane;
        if (node != .pane) return error.NoFocusedPane;
        const count = self.tabCount(pane);
        if (count == 0) return;
        var index: usize = 0;
        while (index < count) : (index += 1) {
            const id = self.tabAt(pane, index) orelse continue;
            if (self.closeBlocked(id)) return error.Pinned;
        }
    }

    /// Close every tab in the pane (and each tab's dialog family). One undo step.
    fn cmdClosePane(self: *Session, pane: NodeId) !void {
        if (floatBarWindow(pane)) |id| {
            try self.cmdClose(.{ .id = id });
            return;
        }
        var tabs: std.ArrayList(WindowId) = .empty;
        defer tabs.deinit(self.gpa);
        const count = self.tabCount(pane);
        var index: usize = 0;
        while (index < count) : (index += 1) {
            if (self.tabAt(pane, index)) |id| try tabs.append(self.gpa, id);
        }
        var family: std.ArrayList(WindowId) = .empty;
        defer family.deinit(self.gpa);
        for (tabs.items) |id| {
            if (self.windowIndex(id) == null) continue;
            family.clearRetainingCapacity();
            try self.collectFamily(id, &family);
            var member = family.items.len;
            while (member > 0) {
                member -= 1;
                self.eraseWindow(family.items[member]);
            }
        }
        self.fixAllFocus();
        // Closing the last tabs destroys the pane. Keep an empty root so the
        // desk still shows bar chrome and "drop here".
        try self.ensureWorkspaceRoot();
    }

    fn ensureWorkspaceRoot(self: *Session) !void {
        const ws = &self.workspaces.items[self.focused_workspace];
        if (ws.root != null) return;
        const pane = try self.allocNode(.{ .pane = .{} });
        ws.root = pane;
        ws.focused_pane = pane;
        ws.focused_window = null;
    }

    fn cmdMaximize(self: *Session, id: WindowId) void {
        self.focusWindow(id);
        self.workspaces.items[self.focused_workspace].maximized = id;
    }

    fn cmdFlyout(self: *Session, id: WindowId) void {
        self.focusWindow(id);
        self.atMut(id).flyout = true;
    }

    fn cmdDock(self: *Session, id: WindowId) void {
        self.focusWindow(id);
        self.atMut(id).flyout = false;
    }

    fn cmdPlace(self: *Session, id: WindowId, rect: Rect) void {
        self.clearMaximize(id);
        if (self.at(id).?.pane != null) self.detachFromPane(id);
        const window = self.atMut(id);
        window.place = rect;
        window.floating = true;
        window.flyout = false;
        window.collapsed = false;
        window.float_docked = false;
        self.focusWindow(id);
    }

    fn cmdRetitle(self: *Session, id: WindowId, title: []const u8) !void {
        const copy = try self.gpa.dupe(u8, title);
        const window = self.atMut(id);
        const old = window.title;
        window.title = copy;
        self.gpa.free(old);
    }

    fn cmdIcon(self: *Session, id: WindowId, icon: []const u8) !void {
        const copy = try self.gpa.dupe(u8, icon);
        const window = self.atMut(id);
        const old = window.icon;
        window.icon = copy;
        self.gpa.free(old);
    }

    fn cmdIconImage(self: *Session, id: WindowId, path: ?[]const u8) !void {
        const copy = if (path) |file| blk: {
            const picture = try readPng(self.gpa, file);
            self.gpa.free(picture.pixels);
            break :blk try self.gpa.dupe(u8, file);
        } else null;
        const window = self.atMut(id);
        if (window.icon_image) |old| self.gpa.free(old);
        window.icon_image = copy;
    }

    fn cmdSplit(self: *Session, spec: @FieldType(Command, "split")) !void {
        const moved = if (spec.target) |target| try self.resolve(target) else null;
        const pane_id = if (moved) |id|
            (self.at(id).?.pane orelse return error.NoFocusedPane)
        else
            (self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane);
        if (moved) |id| self.focusWindow(id);
        self.split_toward = spec.toward;
        const spawned = try self.splitPane(pane_id, spec.toward, clampRatio(spec.ratio_bps));
        if (moved) |id| {
            self.removeTab(pane_id, id);
            const window = self.atMut(id);
            window.pane = null;
            window.floating = false;
            try self.addTab(spawned, id, .top);
        } else {
            self.workspaces.items[self.focused_workspace].focused_pane = spawned;
            self.workspaces.items[self.focused_workspace].focused_window = null;
        }
    }

    fn cmdSelect(self: *Session, index: usize) void {
        const pane_id = self.workspaces.items[self.focused_workspace].focused_pane.?;
        const id = self.tabAt(pane_id, index) orelse return;
        self.focusWindow(id);
    }

    fn cmdAddTab(self: *Session, pane: NodeId, edge: TabEdge) !void {
        var buf: [32]u8 = undefined;
        const title = self.blankTabTitle(&buf);
        const dest = if (floatBarWindow(pane)) |wid| blk: {
            const home = self.usableHome(wid) orelse try self.ensureDockPane(wid);
            if (self.at(wid).?.pane == null) {
                self.clearMaximize(wid);
                try self.addTab(home, wid, edge);
                self.atMut(wid).floating = false;
                self.atMut(wid).float_docked = false;
                self.atMut(wid).place = null;
            }
            break :blk self.at(wid).?.pane orelse home;
        } else pane;
        const id = try self.createWindow(title, title, null);
        try self.addTab(dest, id, edge);
    }

    fn blankTabTitle(self: *const Session, buf: *[32]u8) []const u8 {
        var n: usize = 1;
        while (n < 1000) : (n += 1) {
            const name: []const u8 = if (n == 1)
                "Tab"
            else
                std.fmt.bufPrint(buf, "Tab {d}", .{n}) catch "Tab";
            if (self.findTitle(name) == null) return name;
        }
        return "Tab";
    }

    fn cmdChangeEdge(self: *Session, edge: TabEdge) !void {
        const pane_id = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
        var gathered: std.ArrayList(WindowId) = .empty;
        defer gathered.deinit(self.gpa);
        const pane = self.paneMut(pane_id);
        for (&pane.bars) |*bar| {
            try gathered.appendSlice(self.gpa, bar.items);
            bar.clearRetainingCapacity();
        }
        try pane.bars[edgeSlot(edge)].appendSlice(self.gpa, gathered.items);
        pane.preferred = edge;
    }

    fn cmdPlaceTab(self: *Session, id: WindowId, edge: TabEdge) !void {
        const pane_id = self.at(id).?.pane orelse return error.NoFocusedPane;
        if (edgeOf(self.paneMut(pane_id).*, id) == edge) {
            self.focusWindow(id);
            return;
        }
        self.removeFromBar(pane_id, id);
        try self.addTab(pane_id, id, edge);
    }

    fn cmdFocusWorkspace(self: *Session, id: WorkspaceId) !void {
        self.focused_workspace = try self.ensureWorkspace(id);
    }

    fn cmdMoveOutput(self: *Session, id: WindowId, output: OutputId) void {
        self.atMut(id).output = output;
        for (self.windows.items) |*window| {
            if (self.isDescendant(window.id, id)) window.output = output;
        }
    }

    fn cmdCyclePanel(self: *Session, step: Step) !void {
        const ws = self.workspaces.items[self.focused_workspace];
        var ids: std.ArrayList(WindowId) = .empty;
        defer ids.deinit(self.gpa);
        if (ws.root) |root| try self.collectTree(root, &ids);
        var float_ids: std.ArrayList(WindowId) = .empty;
        defer float_ids.deinit(self.gpa);
        for (self.windows.items) |window| {
            if (window.workspace == ws.id and window.pane == null) try float_ids.append(self.gpa, window.id);
        }
        var i: usize = 1;
        while (i < float_ids.items.len) : (i += 1) {
            var j = i;
            while (j > 0 and float_ids.items[j - 1] > float_ids.items[j]) : (j -= 1) {
                const tmp = float_ids.items[j - 1];
                float_ids.items[j - 1] = float_ids.items[j];
                float_ids.items[j] = tmp;
            }
        }
        try ids.appendSlice(self.gpa, float_ids.items);
        if (ids.items.len == 0) return error.NoFocusedWindow;

        var index: usize = if (step == .previous) ids.items.len - 1 else 0;
        if (ws.focused_window) |current| {
            for (ids.items, 0..) |id, slot| {
                if (id != current) continue;
                index = switch (step) {
                    .next => (slot + 1) % ids.items.len,
                    .previous => (slot + ids.items.len - 1) % ids.items.len,
                };
                break;
            }
        }
        self.focusWindow(ids.items[index]);
    }

    fn cmdCycleWorkspace(self: *Session, step: Step) !void {
        var order = try self.gpa.alloc(usize, self.workspaces.items.len);
        defer self.gpa.free(order);
        for (order, 0..) |*slot, index| slot.* = index;
        var i: usize = 1;
        while (i < order.len) : (i += 1) {
            var j = i;
            while (j > 0 and self.workspaces.items[order[j - 1]].id > self.workspaces.items[order[j]].id) : (j -= 1) {
                const tmp = order[j - 1];
                order[j - 1] = order[j];
                order[j] = tmp;
            }
        }
        var slot: usize = 0;
        for (order, 0..) |index, n| if (index == self.focused_workspace) {
            slot = n;
            break;
        };
        slot = switch (step) {
            .next => (slot + 1) % order.len,
            .previous => (slot + order.len - 1) % order.len,
        };
        try self.cmdFocusWorkspace(self.workspaces.items[order[slot]].id);
    }

    fn collectTree(self: *const Session, id: NodeId, into: *std.ArrayList(WindowId)) !void {
        const node = self.nodes.items[id] orelse return;
        switch (node) {
            .split => |split| {
                try self.collectTree(split.first, into);
                try self.collectTree(split.second, into);
            },
            .pane => |pane| {
                for (pane.bars) |bar| try into.appendSlice(self.gpa, bar.items);
            },
        }
    }

    fn workspaceHasWindow(self: *const Session, id: WorkspaceId) bool {
        for (self.windows.items) |window| {
            if (window.workspace == id) return true;
        }
        return false;
    }

    fn setPinned(self: *Session, id: WindowId, pinned: bool) void {
        self.atMut(id).pinned = pinned;
    }

    fn setCollapsed(self: *Session, id: WindowId, collapsed: bool) !void {
        self.focusWindow(id);
        if (collapsed) {
            // Maximize must not leave a buried or unrecoverable panel. Clear it
            // before docking or shrinking so expand / the dock strip can find it.
            self.clearMaximize(id);
            if (self.at(id).?.float_docked) return;
            const window = self.at(id).?;
            // A parentless float joins a pane. A dialog still shrinks in place.
            if (window.pane == null and window.parent == null) {
                try self.dockFloat(id);
                return;
            }
            if (window.pane) |pane| {
                self.paneMut(pane).collapsed = true;
            } else {
                self.atMut(id).collapsed = true;
            }
            return;
        }
        if (self.at(id).?.float_docked) {
            self.restoreFloat(id);
            return;
        }
        if (self.at(id).?.pane) |pane| {
            self.paneMut(pane).collapsed = false;
        } else {
            self.atMut(id).collapsed = false;
        }
    }

    /// Tab a parentless float into the pane it left, or a thin bottom dock.
    /// `place` is the geometry expand restores.
    fn dockFloat(self: *Session, id: WindowId) !void {
        self.clearMaximize(id);
        if (self.at(id).?.place == null) {
            const bounds = self.floatBounds(self.at(id).?);
            self.atMut(id).place = clampRect(default_float, bounds);
        }
        const dest = self.usableHome(id) orelse try self.ensureDockPane(id);
        const edge: TabEdge = if (self.paneIsDock(dest)) .bottom else self.defaultEdge(dest);
        try self.addTab(dest, id, edge);
        self.atMut(id).float_docked = true;
        self.atMut(id).collapsed = false;
        self.focusWindow(id);
    }

    fn restoreFloat(self: *Session, id: WindowId) void {
        const place = self.at(id).?.place orelse default_float;
        self.atMut(id).float_docked = false;
        self.atMut(id).collapsed = false;
        self.atMut(id).place = place;
        if (self.at(id).?.pane != null) self.detachFromPane(id);
        self.atMut(id).floating = true;
        self.atMut(id).flyout = false;
        self.clearMaximize(id);
        self.focusWindow(id);
    }

    fn floatBounds(self: *const Session, window: Window) Rect {
        const output_id = self.outputOf(window);
        if (self.outputIndex(output_id)) |index| {
            const info = self.outputs.items[index];
            return .{ .x = 0, .y = 0, .width = info.logicalWidth(), .height = info.logicalHeight() };
        }
        return .{ .x = 0, .y = 0, .width = 8192, .height = 8192 };
    }

    fn usableHome(self: *const Session, id: WindowId) ?NodeId {
        const window = self.at(id) orelse return null;
        const pane = window.home_pane orelse return null;
        if (pane >= self.nodes.items.len) return null;
        const node = self.nodes.items[pane] orelse return null;
        switch (node) {
            .split => return null,
            .pane => |item| {
                const ws = self.workspaceIndexOfPane(pane) orelse return null;
                if (self.workspaces.items[ws].id != window.workspace) return null;
                if (item.dock) return pane;
                if (self.tabCount(pane) == 0) return null;
                if (self.outputs.items.len >= 2 and !self.paneSharesOutput(item, window)) return null;
                return pane;
            },
        }
    }

    fn paneSharesOutput(self: *const Session, pane: Pane, window: Window) bool {
        const output_id = self.outputOf(window);
        for (pane.bars) |bar| {
            for (bar.items) |tab| if (self.windowOn(tab, output_id)) return true;
        }
        return false;
    }

    fn paneIsDock(self: *const Session, id: NodeId) bool {
        const node = self.nodes.items[id] orelse return false;
        return switch (node) {
            .pane => |pane| pane.dock,
            .split => false,
        };
    }

    fn ensureDockPane(self: *Session, id: WindowId) !NodeId {
        const window = self.at(id).?;
        const ws_index = self.workspaceIndex(window.workspace).?;
        if (self.findDock(ws_index)) |pane| return pane;
        const dock = try self.allocNode(.{ .pane = .{
            .collapsed = true,
            .preferred = .bottom,
            .dock = true,
        } });
        const root = self.workspaces.items[ws_index].root;
        if (root == null) {
            self.workspaces.items[ws_index].root = dock;
            return dock;
        }
        const split = try self.allocNode(.{ .split = .{
            .axis = .vertical,
            .ratio_bps = 5000,
            .first = root.?,
            .second = dock,
        } });
        self.workspaces.items[ws_index].root = split;
        return dock;
    }

    fn findDock(self: *const Session, ws_index: usize) ?NodeId {
        const root = self.workspaces.items[ws_index].root orelse return null;
        return self.findDockIn(root);
    }

    fn findDockIn(self: *const Session, id: NodeId) ?NodeId {
        const node = self.nodes.items[id] orelse return null;
        switch (node) {
            .pane => |pane| return if (pane.dock) id else null,
            .split => |split| return self.findDockIn(split.first) orelse self.findDockIn(split.second),
        }
    }

    fn createWindow(self: *Session, title: []const u8, icon: []const u8, parent: ?WindowId) !WindowId {
        const title_copy = try self.gpa.dupe(u8, title);
        errdefer self.gpa.free(title_copy);
        const icon_copy = try self.gpa.dupe(u8, icon);
        errdefer self.gpa.free(icon_copy);
        const id = self.next_window_id;
        try self.windows.append(self.gpa, .{
            .id = id,
            .title = title_copy,
            .icon = icon_copy,
            .pinned = false,
            .collapsed = false,
            .parent = parent,
            .floating = false,
            .pane = null,
            .place = null,
            .workspace = self.workspaces.items[self.focused_workspace].id,
        });
        self.next_window_id += 1;
        return id;
    }

    fn adoptDialog(self: *Session, id: WindowId, parent: WindowId) void {
        const owner = self.at(parent).?;
        const dest = owner.workspace;
        const parent_output = owner.output;
        const window = self.atMut(id);
        window.parent = parent;
        window.floating = true;
        window.pane = null;
        window.workspace = dest;
        window.output = parent_output;
        const index = self.workspaceIndex(dest).?;
        self.focused_workspace = index;
        self.workspaces.items[index].focused_window = id;
    }

    fn adoptFloat(self: *Session, id: WindowId) void {
        const index = self.focused_workspace;
        const window = self.atMut(id);
        window.floating = true;
        window.pane = null;
        window.workspace = self.workspaces.items[index].id;
        self.workspaces.items[index].focused_window = id;
    }

    /// An empty focused pane takes the window as its first tab. Otherwise the
    /// split rule cuts a sibling and puts the window there.
    fn insertTiled(self: *Session, id: WindowId, edge: ?TabEdge) !void {
        const ws_index = self.focused_workspace;
        if (self.workspaces.items[ws_index].focused_pane) |pane_id| {
            if (self.nodes.items[pane_id] != null and self.nodes.items[pane_id].? == .pane) {
                const empty = self.tabCount(pane_id) == 0;
                if (empty or self.rule != .split) {
                    try self.addTab(pane_id, id, edge orelse self.defaultEdge(pane_id));
                    return;
                }
                const spawned = try self.splitPane(pane_id, self.split_toward, 5000);
                try self.addTab(spawned, id, edge orelse .top);
                return;
            }
        }
        if (self.workspaces.items[ws_index].root == null) {
            const pane_id = try self.allocNode(.{ .pane = .{} });
            self.workspaces.items[ws_index].root = pane_id;
            self.workspaces.items[ws_index].focused_pane = pane_id;
            try self.addTab(pane_id, id, edge orelse .top);
            return;
        }
        const root = self.workspaces.items[ws_index].root.?;
        const pane_id = self.firstPane(root).?;
        if (self.rule == .split and self.tabCount(pane_id) > 0) {
            const spawned = try self.splitPane(pane_id, self.split_toward, 5000);
            try self.addTab(spawned, id, edge orelse .top);
        } else {
            try self.addTab(pane_id, id, edge orelse self.defaultEdge(pane_id));
        }
    }

    fn addTab(self: *Session, pane_id: NodeId, id: WindowId, edge: TabEdge) !void {
        const len = self.paneMut(pane_id).bars[edgeSlot(edge)].items.len;
        try self.insertTab(pane_id, id, edge, len);
    }

    fn insertTab(self: *Session, pane_id: NodeId, id: WindowId, edge: TabEdge, index: usize) !void {
        const ws_index = self.workspaceIndexOfPane(pane_id).?;
        const ws_id = self.workspaces.items[ws_index].id;
        const bar = &self.paneMut(pane_id).bars[edgeSlot(edge)];
        const slot = @min(index, bar.items.len);
        try bar.insert(self.gpa, slot, id);
        self.paneMut(pane_id).selected = id;
        const window = self.atMut(id);
        const stayed = window.pane == pane_id;
        window.pane = pane_id;
        window.floating = false;
        if (!stayed) window.flyout = false;
        window.workspace = ws_id;
        window.collapsed = false;
        window.float_docked = false;
        self.workspaces.items[ws_index].focused_pane = pane_id;
        self.workspaces.items[ws_index].focused_window = id;
        self.focused_workspace = ws_index;
    }

    fn splitPane(self: *Session, pane_id: NodeId, toward: SplitToward, ratio_bps: u16) !NodeId {
        const label_mode = self.paneMut(pane_id).label_mode;
        const name_orientation = self.paneMut(pane_id).name_orientation;
        const preferred = self.paneMut(pane_id).preferred;
        const new_pane = try self.allocNode(.{ .pane = .{
            .label_mode = label_mode,
            .name_orientation = name_orientation,
            .preferred = preferred,
        } });
        const axis: SplitAxis = switch (toward) {
            .left, .right => .horizontal,
            .above, .below => .vertical,
        };
        const new_is_first = switch (toward) {
            .left, .above => true,
            .right, .below => false,
        };
        const split_id = try self.allocNode(.{ .split = .{
            .axis = axis,
            .ratio_bps = ratio_bps,
            .first = if (new_is_first) new_pane else pane_id,
            .second = if (new_is_first) pane_id else new_pane,
        } });
        // The new split lists pane_id as a child. Leave that link alone.
        self.retarget(pane_id, split_id, split_id);
        return new_pane;
    }

    fn cmdMoveToPane(self: *Session, id: WindowId, anchor: ?WindowId) !void {
        const dest = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
        const node = self.nodes.items[dest] orelse return error.NoFocusedPane;
        if (node != .pane) return error.NoFocusedPane;
        if (self.at(id).?.pane == dest) {
            self.focusWindow(id);
            return;
        }
        const place = if (anchor) |held| self.tabPlace(held) else null;
        if (self.at(id).?.pane) |source| {
            self.removeTab(source, id);
            self.atMut(id).pane = null;
            self.atMut(id).floating = false;
        }
        if (place) |slot| {
            if (self.at(slot.window).?.pane == dest) {
                try self.insertTab(dest, id, slot.edge, slot.index);
                return;
            }
        }
        try self.addTab(dest, id, self.defaultEdge(dest));
    }

    fn tabPlace(self: *const Session, id: WindowId) ?struct { window: WindowId, edge: TabEdge, index: usize } {
        const pane_id = (self.at(id) orelse return null).pane orelse return null;
        const node = self.nodes.items[pane_id] orelse return null;
        const pane = switch (node) {
            .pane => |item| item,
            .split => return null,
        };
        for (pane.bars, 0..) |bar, slot| {
            for (bar.items, 0..) |tab, index| {
                if (tab == id) return .{ .window = id, .edge = slotEdge(slot), .index = index };
            }
        }
        return null;
    }

    fn moveTo(self: *Session, id: WindowId, dest: WorkspaceId) !void {
        var family: std.ArrayList(WindowId) = .empty;
        defer family.deinit(self.gpa);
        try self.collectFamily(id, &family);
        for (family.items) |member| {
            self.clearMaximize(member);
            if (self.at(member).?.pane != null) self.detachFromPane(member);
        }
        const dest_index = try self.ensureWorkspace(dest);
        self.focused_workspace = dest_index;
        const dialog = self.at(id).?.parent != null;
        if (dialog or self.rule == .float) {
            const window = self.atMut(id);
            window.workspace = dest;
            window.floating = true;
            window.pane = null;
            self.workspaces.items[dest_index].focused_window = id;
        } else {
            self.atMut(id).workspace = dest;
            try self.insertTiled(id, null);
        }
        for (family.items[1..]) |member| {
            const window = self.atMut(member);
            window.workspace = dest;
            window.floating = true;
            window.pane = null;
        }
    }

    fn cmdVisit(self: *Session, id: WindowId) !void {
        if (self.at(id).?.home != null) return error.Visiting;
        const home = self.at(id).?.workspace;
        const stayed = self.focused_workspace;
        const dest = self.workspaces.items[stayed].id;
        self.atMut(id).home = home;
        if (home == dest) return;
        try self.moveTo(id, dest);
        self.focused_workspace = stayed;
        self.clearGoneFocus(home, id);
    }

    fn cmdVisitEnd(self: *Session, id: WindowId) !void {
        const home = self.at(id).?.home orelse return error.NotVisiting;
        const stayed = self.focused_workspace;
        const left = self.workspaces.items[stayed].id;
        try self.moveTo(id, home);
        self.atMut(id).home = null;
        self.focused_workspace = stayed;
        self.clearGoneFocus(left, id);
    }

    fn clearGoneFocus(self: *Session, ws_id: WorkspaceId, id: WindowId) void {
        const index = self.workspaceIndex(ws_id) orelse return;
        if (self.at(id).?.workspace == ws_id) return;
        const ws = &self.workspaces.items[index];
        if (ws.focused_window != id) return;
        ws.focused_window = null;
        if (ws.focused_pane) |pane| {
            const alive = self.nodes.items[pane] != null and self.nodes.items[pane].? == .pane;
            if (alive) {
                ws.focused_window = self.selectedIn(pane);
                return;
            }
        }
        if (ws.root) |root| {
            if (self.firstPane(root)) |pane| {
                ws.focused_pane = pane;
                ws.focused_window = self.selectedIn(pane);
                return;
            }
        }
        ws.focused_pane = null;
    }

    fn detachFromPane(self: *Session, id: WindowId) void {
        const pane_id = self.at(id).?.pane orelse return;
        const window = self.atMut(id);
        window.home_pane = pane_id;
        window.pane = null;
        window.floating = true;
        window.flyout = false;
        window.float_docked = false;
        self.removeTab(pane_id, id);
    }

    fn removeFromBar(self: *Session, pane_id: NodeId, id: WindowId) void {
        const pane = self.paneMut(pane_id);
        for (&pane.bars) |*bar| {
            for (bar.items, 0..) |tab, index| {
                if (tab != id) continue;
                _ = bar.orderedRemove(index);
                return;
            }
        }
    }

    fn removeTab(self: *Session, pane_id: NodeId, id: WindowId) void {
        self.removeFromBar(pane_id, id);
        if (self.tabCount(pane_id) == 0) {
            self.destroyPane(pane_id);
            return;
        }
        const pane = self.paneMut(pane_id);
        if (pane.selected == id) pane.selected = self.firstTab(pane_id);
    }

    fn destroyPane(self: *Session, pane_id: NodeId) void {
        const ws_index = self.workspaceIndexOfPane(pane_id) orelse {
            self.freeNode(pane_id);
            return;
        };
        const was_focused = self.workspaces.items[ws_index].focused_pane == pane_id;
        if (self.parentSplit(pane_id)) |parent| {
            const split = switch (self.nodes.items[parent.id].?) {
                .split => |item| item,
                .pane => return,
            };
            const sibling = if (parent.slot == .first) split.second else split.first;
            self.retarget(parent.id, sibling, parent.id);
            self.freeNode(parent.id);
            self.freeNode(pane_id);
            if (was_focused) {
                self.workspaces.items[ws_index].focused_pane = self.firstPane(sibling);
            }
        } else {
            if (self.workspaces.items[ws_index].root == pane_id) {
                self.workspaces.items[ws_index].root = null;
            }
            self.freeNode(pane_id);
            if (was_focused) self.workspaces.items[ws_index].focused_pane = null;
        }
    }

    fn eraseWindow(self: *Session, id: WindowId) void {
        self.clearMaximize(id);
        if (self.at(id)) |window| {
            if (window.pane != null) self.detachFromPane(id);
        }
        const index = self.windowIndex(id) orelse return;
        const window = self.windows.orderedRemove(index);
        self.gpa.free(window.title);
        self.gpa.free(window.icon);
        if (window.icon_image) |path| self.gpa.free(path);
    }

    fn focusWindow(self: *Session, id: WindowId) void {
        const pane = self.at(id).?.pane;
        const ws_id = self.at(id).?.workspace;
        const index = self.workspaceIndex(ws_id).?;
        self.focused_workspace = index;
        self.workspaces.items[index].focused_window = id;
        if (pane) |pane_id| {
            self.workspaces.items[index].focused_pane = pane_id;
            self.paneMut(pane_id).selected = id;
        }
    }

    fn fixAllFocus(self: *Session) void {
        for (self.workspaces.items) |*ws| {
            if (ws.focused_window) |id| {
                if (self.windowIndex(id) == null) ws.focused_window = null;
            }
            if (ws.focused_pane) |pane| {
                const alive = self.nodes.items[pane] != null and self.nodes.items[pane].? == .pane;
                if (!alive) ws.focused_pane = if (ws.root) |root| self.firstPane(root) else null;
            }
            if (ws.maximized) |id| {
                if (self.windowIndex(id) == null) ws.maximized = null;
            }
            if (ws.focused_window == null) {
                if (ws.focused_pane) |pane| ws.focused_window = self.selectedIn(pane);
            }
        }
    }

    fn clearMaximize(self: *Session, id: WindowId) void {
        for (self.workspaces.items) |*ws| {
            if (ws.maximized == id) ws.maximized = null;
        }
    }

    fn ensureWorkspace(self: *Session, id: WorkspaceId) !usize {
        if (self.workspaceIndex(id)) |index| return index;
        try self.workspaces.append(self.gpa, .{ .id = id });
        return self.workspaces.items.len - 1;
    }

    fn allocNode(self: *Session, node: Node) !NodeId {
        for (self.nodes.items, 0..) |slot, index| {
            if (index == 0) continue;
            if (slot == null) {
                self.nodes.items[index] = node;
                return @intCast(index);
            }
        }
        const id: NodeId = @intCast(self.nodes.items.len);
        try self.nodes.append(self.gpa, node);
        return id;
    }

    fn freeNode(self: *Session, id: NodeId) void {
        for (self.windows.items) |*window| {
            if (window.home_pane == id) window.home_pane = null;
        }
        self.freeNodeContents(&self.nodes.items[id]);
    }

    fn retarget(self: *Session, old: NodeId, new: NodeId, except: NodeId) void {
        for (self.workspaces.items) |*ws| {
            if (ws.root == old) ws.root = new;
        }
        for (self.nodes.items, 0..) |*slot, index| {
            if (index == except) continue;
            if (slot.*) |*node| {
                switch (node.*) {
                    .split => |*split| {
                        if (split.first == old) split.first = new;
                        if (split.second == old) split.second = new;
                    },
                    .pane => {},
                }
            }
        }
    }

    fn focusedSplit(self: *const Session) ?NodeId {
        const pane = self.workspaces.items[self.focused_workspace].focused_pane orelse return null;
        const parent = self.parentSplit(pane) orelse return null;
        return parent.id;
    }

    fn ratioNode(self: *const Session, node: ?NodeId) !NodeId {
        const id = node orelse self.focusedSplit() orelse return error.NoFocusedPane;
        if (id >= self.nodes.items.len) return error.BadCommand;
        const held = self.nodes.items[id] orelse return error.BadCommand;
        if (held != .split) return error.BadCommand;
        return id;
    }

    fn collectSeams(self: *const Session, id: NodeId, rect: Rect, gpa: std.mem.Allocator, list: *std.ArrayList(Seam)) !void {
        const node = self.nodes.items[id] orelse return;
        switch (node) {
            .pane => {},
            .split => |split| {
                try list.append(gpa, .{
                    .node = id,
                    .axis = split.axis,
                    .ratio_bps = split.ratio_bps,
                    .bounds = rect,
                });
                const parts = splitRects(split, rect, self.fixedSpan(split.first, split.axis), self.fixedSpan(split.second, split.axis));
                try self.collectSeams(split.first, parts[0], gpa, list);
                try self.collectSeams(split.second, parts[1], gpa, list);
            },
        }
    }

    fn parentSplit(self: *const Session, child: NodeId) ?ParentSplit {
        for (self.nodes.items, 0..) |slot, index| {
            const node = slot orelse continue;
            switch (node) {
                .split => |split| {
                    if (split.first == child) return .{ .id = @intCast(index), .slot = .first };
                    if (split.second == child) return .{ .id = @intCast(index), .slot = .second };
                },
                .pane => {},
            }
        }
        return null;
    }

    fn firstPane(self: *const Session, id: NodeId) ?NodeId {
        const node = self.nodes.items[id] orelse return null;
        return switch (node) {
            .pane => id,
            .split => |split| self.firstPane(split.first) orelse self.firstPane(split.second),
        };
    }

    fn containsNode(self: *const Session, root: NodeId, target: NodeId) bool {
        if (root == target) return true;
        const node = self.nodes.items[root] orelse return false;
        return switch (node) {
            .pane => false,
            .split => |split| self.containsNode(split.first, target) or self.containsNode(split.second, target),
        };
    }

    fn workspaceIndexOfPane(self: *const Session, pane: NodeId) ?usize {
        for (self.workspaces.items, 0..) |ws, index| {
            if (ws.root) |root| if (self.containsNode(root, pane)) return index;
        }
        return null;
    }

    fn workspaceIndex(self: *const Session, id: WorkspaceId) ?usize {
        for (self.workspaces.items, 0..) |ws, index| if (ws.id == id) return index;
        return null;
    }

    pub fn tabCount(self: *const Session, pane: NodeId) usize {
        const node = self.nodes.items[pane] orelse return 0;
        return switch (node) {
            .pane => |item| tabTotal(item),
            .split => 0,
        };
    }

    fn selectedIn(self: *const Session, pane: NodeId) ?WindowId {
        const node = self.nodes.items[pane] orelse return null;
        switch (node) {
            .pane => |item| return item.selected,
            .split => return null,
        }
    }

    fn defaultEdge(self: *const Session, pane_id: NodeId) TabEdge {
        const node = self.nodes.items[pane_id] orelse return .top;
        switch (node) {
            .pane => |item| {
                if (item.selected) |id| {
                    if (edgeOf(item, id)) |edge| return edge;
                }
                return item.preferred;
            },
            .split => return .top,
        }
    }

    fn firstTab(self: *const Session, pane_id: NodeId) ?WindowId {
        const node = self.nodes.items[pane_id] orelse return null;
        switch (node) {
            .pane => |item| {
                for (item.bars) |bar| {
                    if (bar.items.len > 0) return bar.items[0];
                }
                return null;
            },
            .split => return null,
        }
    }

    fn tabAt(self: *const Session, pane_id: NodeId, index: usize) ?WindowId {
        const node = self.nodes.items[pane_id] orelse return null;
        switch (node) {
            .pane => |item| {
                var left = index;
                for (item.bars) |bar| {
                    if (left < bar.items.len) return bar.items[left];
                    left -= bar.items.len;
                }
                return null;
            },
            .split => return null,
        }
    }

    fn focusedWindow(self: *const Session) ?WindowId {
        return self.workspaces.items[self.focused_workspace].focused_window;
    }

    fn focusedPane(self: *Session) ?*Pane {
        const id = self.workspaces.items[self.focused_workspace].focused_pane orelse return null;
        if (self.nodes.items[id] == null) return null;
        return self.paneMut(id);
    }

    fn paneMut(self: *Session, id: NodeId) *Pane {
        switch (self.nodes.items[id].?) {
            .pane => |*pane| return pane,
            .split => unreachable,
        }
    }

    fn at(self: *const Session, id: WindowId) ?Window {
        const index = self.windowIndex(id) orelse return null;
        return self.windows.items[index];
    }

    fn atMut(self: *Session, id: WindowId) *Window {
        return &self.windows.items[self.windowIndex(id).?];
    }

    fn windowIndex(self: *const Session, id: WindowId) ?usize {
        for (self.windows.items, 0..) |window, index| if (window.id == id) return index;
        return null;
    }

    fn resolve(self: *const Session, target: Target) !WindowId {
        return switch (target) {
            .focused => self.focusedWindow() orelse error.NoFocusedWindow,
            .id => |id| if (self.windowIndex(id) == null) error.UnknownWindow else id,
            .title => |title| self.findTitle(title) orelse error.UnknownWindow,
        };
    }

    fn closeBlocked(self: *const Session, id: WindowId) bool {
        if (self.at(id).?.pinned) return true;
        for (self.windows.items) |window| {
            if (window.pinned and self.isDescendant(window.id, id)) return true;
        }
        return false;
    }

    fn isDescendant(self: *const Session, id: WindowId, ancestor: WindowId) bool {
        var current = id;
        var guard: u8 = 0;
        while (guard < 32) : (guard += 1) {
            const window = self.at(current) orelse return false;
            const parent = window.parent orelse return false;
            if (parent == ancestor) return true;
            current = parent;
        }
        return false;
    }

    fn collectFamily(self: *const Session, id: WindowId, out: *std.ArrayList(WindowId)) !void {
        try out.append(self.gpa, id);
        var index: usize = 0;
        while (index < out.items.len) : (index += 1) {
            const parent = out.items[index];
            for (self.windows.items) |window| {
                if (window.parent == parent) try out.append(self.gpa, window.id);
            }
        }
    }

    fn floatCount(self: *const Session, workspace: WorkspaceId) usize {
        var count: usize = 0;
        for (self.windows.items) |window| {
            if (window.workspace == workspace and window.pane == null) count += 1;
        }
        return count;
    }

    fn layoutNode(
        self: *const Session,
        id: NodeId,
        rect: Rect,
        placements: *std.ArrayList(Placement),
        frames: *std.ArrayList(BuiltFrame),
        tabs: *std.ArrayList(WindowId),
        gpa: std.mem.Allocator,
        limit: ?OutputId,
    ) !void {
        const node = self.nodes.items[id] orelse return;
        switch (node) {
            .pane => |pane| try self.layoutPane(id, pane, rect, placements, frames, tabs, gpa, limit),
            .split => |split| {
                if (limit) |output_id| {
                    const first = self.nodeShows(split.first, output_id);
                    const second = self.nodeShows(split.second, output_id);
                    if (!first and !second) return;
                    if (first and !second) {
                        try self.layoutNode(split.first, rect, placements, frames, tabs, gpa, limit);
                        return;
                    }
                    if (!first and second) {
                        try self.layoutNode(split.second, rect, placements, frames, tabs, gpa, limit);
                        return;
                    }
                }
                const pair = splitRects(split, rect, self.fixedSpan(split.first, split.axis), self.fixedSpan(split.second, split.axis));
                try self.layoutNode(split.first, pair[0], placements, frames, tabs, gpa, limit);
                try self.layoutNode(split.second, pair[1], placements, frames, tabs, gpa, limit);
            },
        }
    }

    fn nodeShows(self: *const Session, id: NodeId, output_id: OutputId) bool {
        const node = self.nodes.items[id] orelse return false;
        switch (node) {
            .pane => |pane| {
                for (pane.bars) |bar| for (bar.items) |wid| if (self.windowOn(wid, output_id)) return true;
                return false;
            },
            .split => |split| return self.nodeShows(split.first, output_id) or self.nodeShows(split.second, output_id),
        }
    }

    fn layoutPane(
        self: *const Session,
        id: NodeId,
        pane: Pane,
        rect: Rect,
        placements: *std.ArrayList(Placement),
        frames: *std.ArrayList(BuiltFrame),
        tabs: *std.ArrayList(WindowId),
        gpa: std.mem.Allocator,
        limit: ?OutputId,
    ) !void {
        var scratch: [4]std.ArrayList(WindowId) = .{ .empty, .empty, .empty, .empty };
        defer if (limit != null) for (&scratch) |*bar| bar.deinit(gpa);
        var shown = pane;
        if (limit) |output_id| {
            var any = false;
            for (pane.bars, 0..) |bar, index| {
                for (bar.items) |wid| {
                    if (!self.windowOn(wid, output_id)) continue;
                    try scratch[index].append(gpa, wid);
                    any = true;
                }
            }
            if (!any) return;
            if (shown.selected) |selected| {
                if (!self.windowOn(selected, output_id)) shown.selected = null;
            }
            shown.bars = scratch;
        }
        var present: [4]bool = @splat(false);
        for (shown.bars, 0..) |bar, index| present[index] = bar.items.len > 0;
        if (tabTotal(shown) == 0) present[edgeSlot(shown.preferred)] = true;

        if (shown.collapsed) {
            const edge = primaryEdge(shown);
            const tab_start = tabs.items.len;
            for (shown.bars) |bar| try tabs.appendSlice(gpa, bar.items);
            try frames.append(gpa, .{
                .pane = id,
                .outer = rect,
                .content = .{ .x = rect.x, .y = rect.y, .width = 0, .height = 0 },
                .bar = rect,
                .edge = edge,
                .label_mode = shown.label_mode,
                .name_orientation = shown.name_orientation,
                .collapsed = true,
                .selected = shown.selected,
                .tab_start = tab_start,
                .tab_len = tabs.items.len - tab_start,
            });
        } else {
            const bars = barRects(rect, present, self.theme.bar_size);
            for (shown.bars, 0..) |bar, index| {
                if (!present[index]) continue;
                const tab_start = tabs.items.len;
                try tabs.appendSlice(gpa, bar.items);
                try frames.append(gpa, .{
                    .pane = id,
                    .outer = rect,
                    .content = bars.content,
                    .bar = bars.rects[index],
                    .edge = slotEdge(index),
                    .label_mode = shown.label_mode,
                    .name_orientation = shown.name_orientation,
                    .collapsed = false,
                    .selected = shown.selected,
                    .tab_start = tab_start,
                    .tab_len = bar.items.len,
                });
            }
        }

        const laid = barRects(rect, present, self.theme.bar_size);
        const filler = self.paneFiller(shown);
        for (shown.bars, 0..) |bar, index| {
            for (bar.items, 0..) |wid, slot| {
                // A collapsed pane keeps its windows in the pane's rectangle.
                // The content size is zero; the surface stays hidden.
                // A flyout stays in its slot and hangs over the pane.
                const window = self.at(wid) orelse continue;
                const flown = !shown.collapsed and window.flyout;
                const hang = hangRect(slotEdge(index), laid.rects[index], laid.content, slot, bar.items.len, self.theme.gap);
                try placements.append(gpa, .{
                    .window = wid,
                    .rect = if (shown.collapsed) rect else if (flown) hang else laid.content,
                    .visible = !shown.collapsed and (flown or filler == wid),
                    .floating = false,
                    .z = if (flown) 1 else 0,
                    .collapsed = shown.collapsed,
                });
            }
        }
    }

    fn paneFiller(self: *const Session, pane: Pane) ?WindowId {
        if (pane.selected) |id| {
            if (self.at(id)) |window| if (!window.flyout) return id;
        }
        for (pane.bars) |bar| {
            for (bar.items) |id| {
                if (self.at(id)) |window| if (!window.flyout) return id;
            }
        }
        return null;
    }

    fn layoutFloats(
        self: *const Session,
        ws: Workspace,
        output: Rect,
        placements: *std.ArrayList(Placement),
        frames: *std.ArrayList(BuiltFrame),
        tabs: *std.ArrayList(WindowId),
        gpa: std.mem.Allocator,
        limit: ?OutputId,
    ) !void {
        for (self.windows.items) |window| {
            if (window.workspace != ws.id or window.pane != null) continue;
            if (limit) |output_id| if (self.outputOf(window) != output_id) continue;
            var rect = floatRect(window, output, placements.items);
            var collapsed = window.collapsed;
            if (ws.maximized != null and ws.maximized.? == window.id) {
                rect = output;
                collapsed = false;
            } else if (collapsed and window.parent != null) {
                rect.height = @min(self.theme.bar_size, rect.height);
            }
            const visible = self.floatVisible(window, ws.maximized);
            const depth = self.dialogDepth(window.id);
            var client = rect;
            // A parentless float keeps a bar. Collapse docks it, so this only
            // draws a float that was already collapsed. A dialog stays bare.
            if (window.parent == null and visible) {
                const outer = if (collapsed) barStrip(rect, window.chrome_edge, self.theme.bar_size) else rect;
                var present: [4]bool = @splat(false);
                present[edgeSlot(window.chrome_edge)] = true;
                const bars = barRects(outer, present, self.theme.bar_size);
                client = bars.content;
                const tab_start = tabs.items.len;
                try tabs.append(gpa, window.id);
                try frames.append(gpa, .{
                    .pane = floatBarPane(window.id),
                    .outer = outer,
                    .content = client,
                    .bar = bars.rects[edgeSlot(window.chrome_edge)],
                    .edge = window.chrome_edge,
                    .label_mode = window.chrome_label,
                    .name_orientation = .horizontal,
                    .collapsed = collapsed,
                    .selected = window.id,
                    .tab_start = tab_start,
                    .tab_len = 1,
                });
            }
            try placements.append(gpa, .{
                .window = window.id,
                .rect = client,
                .visible = visible and !(window.parent == null and collapsed),
                .floating = true,
                .z = if (depth > 0) 100 + depth else 10,
                .collapsed = collapsed,
            });
        }
    }

    fn floatRect(window: Window, output: Rect, placements: []const Placement) Rect {
        if (window.place) |rect| return rect;
        if (window.parent) |parent| {
            const anchor = parentRect(placements, parent) orelse output;
            const area = if (anchor.width == 0 or anchor.height == 0) output else anchor;
            return center(area, 400, 300);
        }
        return clampRect(default_float, output);
    }

    /// Keep only the maximized window's chrome, expand it to the output, raise its
    /// stacking order, and hide every other surface. Sibling pane bars must not
    /// cover a maximized panel (split + maximize used to bury it under the left bar).
    fn raiseMaximized(
        self: *const Session,
        maximized: WindowId,
        output: Rect,
        placements: *std.ArrayList(Placement),
        built: *std.ArrayList(BuiltFrame),
        tabs: []const WindowId,
        gpa: std.mem.Allocator,
    ) !void {
        var kept: std.ArrayList(BuiltFrame) = .empty;
        errdefer kept.deinit(gpa);
        const thick = self.theme.bar_size;
        var present: [4]bool = @splat(false);
        for (built.items) |frame| {
            if (!frameOwnsWindow(frame, tabs, maximized)) continue;
            present[edgeSlot(frame.edge)] = true;
        }
        if (!present[0] and !present[1] and !present[2] and !present[3]) {
            present[edgeSlot(.top)] = true;
        }
        const bars = barRects(output, present, thick);
        for (built.items) |frame| {
            if (!frameOwnsWindow(frame, tabs, maximized)) continue;
            var next = frame;
            next.outer = output;
            next.bar = bars.rects[edgeSlot(frame.edge)];
            next.content = bars.content;
            next.collapsed = false;
            try kept.append(gpa, next);
        }
        const content = bars.content;
        built.clearRetainingCapacity();
        try built.appendSlice(gpa, kept.items);
        kept.deinit(gpa);

        for (placements.items) |*item| {
            if (item.window == maximized) {
                item.rect = content;
                item.visible = true;
                item.collapsed = false;
                if (item.z < 50) item.z = 50;
            } else if (!self.isDescendant(item.window, maximized)) {
                item.visible = false;
            }
        }
    }

    fn frameOwnsWindow(frame: BuiltFrame, tabs: []const WindowId, id: WindowId) bool {
        if (floatBarWindow(frame.pane)) |wid| return wid == id;
        if (frame.tab_len == 0) return false;
        const slice = tabs[frame.tab_start..][0..frame.tab_len];
        for (slice) |tab| if (tab == id) return true;
        return false;
    }

    fn floatVisible(self: *const Session, window: Window, maximized: ?WindowId) bool {
        if (maximized) |id| {
            if (window.id == id) return true;
            return self.isDescendant(window.id, id);
        }
        if (window.parent) |parent| {
            if (self.at(parent)) |owner| {
                if (owner.workspace != window.workspace) return false;
                if (owner.pane) |pane| {
                    const selected = self.selectedIn(pane);
                    if (selected == null or selected.? != parent) return false;
                    const node = self.nodes.items[pane] orelse return false;
                    switch (node) {
                        .pane => |item| if (item.collapsed) return false,
                        .split => {},
                    }
                }
            }
        }
        return true;
    }

    fn dialogDepth(self: *const Session, id: WindowId) u32 {
        var depth: u32 = 0;
        var current = id;
        var guard: u8 = 0;
        while (guard < 32) : (guard += 1) {
            const window = self.at(current) orelse break;
            const parent = window.parent orelse break;
            depth += 1;
            current = parent;
        }
        return depth;
    }

    fn fixedSpan(self: *const Session, id: NodeId, axis: SplitAxis) ?u32 {
        const node = self.nodes.items[id] orelse return null;
        switch (node) {
            .pane => |pane| if (pane.collapsed) {
                _ = axis;
                return self.theme.bar_size;
            } else return null,
            .split => return null,
        }
    }

    fn writeTree(self: *const Session, id: NodeId, ws_index: usize, indent: usize, writer: *std.Io.Writer) !void {
        const node = self.nodes.items[id] orelse return;
        switch (node) {
            .split => |split| {
                try writeIndent(indent, writer);
                const axis: []const u8 = if (split.axis == .horizontal) "columns" else "rows";
                try writer.print("split {s} {}%\n", .{ axis, split.ratio_bps / 100 });
                try self.writeTree(split.first, ws_index, indent + 1, writer);
                try self.writeTree(split.second, ws_index, indent + 1, writer);
            },
            .pane => |pane| {
                try writeIndent(indent, writer);
                const focused = self.focused_workspace == ws_index and
                    self.workspaces.items[ws_index].focused_pane == id;
                try writer.print("pane {} label={s} names={s}", .{
                    id,
                    labelName(pane.label_mode),
                    @tagName(pane.name_orientation),
                });
                if (pane.collapsed) try writer.writeAll(" collapsed");
                if (focused) try writer.writeAll(" focused");
                try writer.writeAll("\n");
                if (tabTotal(pane) == 0) {
                    try writeIndent(indent + 1, writer);
                    try writer.writeAll("(empty)\n");
                }
                for (pane.bars, 0..) |bar, index| {
                    if (bar.items.len == 0) continue;
                    try writeIndent(indent + 1, writer);
                    try writer.print("edge={s}\n", .{@tagName(slotEdge(index))});
                    for (bar.items) |wid| {
                        const window = self.at(wid) orelse continue;
                        try writeIndent(indent + 2, writer);
                        if (pane.selected == wid) try writer.writeAll("* ") else try writer.writeAll("  ");
                        try writer.writeAll(window.title);
                        if (self.focusedWindow() != null and self.focusedWindow().? == wid) {
                            try writer.writeAll(" focused");
                        }
                        if (window.pinned) try writer.writeAll(" pinned");
                        try writer.writeAll("\n");
                    }
                }
            },
        }
    }

    fn snapshot(self: *const Session) !Snapshot {
        var windows: std.ArrayList(Window) = .empty;
        errdefer self.freeWindowList(&windows);
        var nodes: std.ArrayList(?Node) = .empty;
        errdefer self.freeNodeList(&nodes);
        var workspaces = try self.workspaces.clone(self.gpa);
        errdefer workspaces.deinit(self.gpa);

        for (self.windows.items) |window| {
            const title = try self.gpa.dupe(u8, window.title);
            errdefer self.gpa.free(title);
            const icon = try self.gpa.dupe(u8, window.icon);
            errdefer self.gpa.free(icon);
            const icon_image: ?[]u8 = if (window.icon_image) |path| try self.gpa.dupe(u8, path) else null;
            errdefer if (icon_image) |path| self.gpa.free(path);
            const app_copy: ?[]u8 = if (window.app_id) |app| try self.gpa.dupe(u8, app) else null;
            errdefer if (app_copy) |app| self.gpa.free(app);
            try windows.append(self.gpa, .{
                .id = window.id,
                .title = title,
                .icon = icon,
                .icon_image = icon_image,
                .app_id = app_copy,
                .pinned = window.pinned,
                .collapsed = window.collapsed,
                .parent = window.parent,
                .floating = window.floating,
                .pane = window.pane,
                .home_pane = window.home_pane,
                .home_tab_edge = window.home_tab_edge,
                .home_tab_index = window.home_tab_index,
                .float_docked = window.float_docked,
                .place = window.place,
                .workspace = window.workspace,
                .output = window.output,
                .home = window.home,
                .flyout = window.flyout,
                .desk_grants = window.desk_grants,
                .chrome_edge = window.chrome_edge,
                .chrome_label = window.chrome_label,
            });
        }
        for (self.nodes.items) |slot| {
            if (slot) |node| {
                try nodes.append(self.gpa, try self.copyNode(node));
            } else {
                try nodes.append(self.gpa, null);
            }
        }
        const background = try self.copyBackground();
        errdefer {
            var copy = background;
            self.freeBackground(&copy);
        }
        const background_path = if (self.background_path) |path| try self.gpa.dupe(u8, path) else null;
        errdefer if (background_path) |path| self.gpa.free(path);
        const font_path = if (self.font_path) |path| try self.gpa.dupe(u8, path) else null;
        errdefer if (font_path) |path| self.gpa.free(path);
        const face = if (self.face) |font| try font.clone(self.gpa) else null;
        errdefer if (face) |font| {
            var copy = font;
            copy.deinit(self.gpa);
        };
        const factors = try self.gpa.alloc(OutputFactor, self.outputs.items.len);
        errdefer self.gpa.free(factors);
        for (self.outputs.items, 0..) |output, index| {
            factors[index] = .{ .id = output.id, .factor = output.factor };
        }
        return .{
            .windows = windows,
            .nodes = nodes,
            .workspaces = workspaces,
            .focused_workspace = self.focused_workspace,
            .next_window_id = self.next_window_id,
            .rule = self.rule,
            .split_toward = self.split_toward,
            .theme = self.theme,
            .background = background,
            .background_path = background_path,
            .font_path = font_path,
            .face = face,
            .factors = factors,
        };
    }

    fn copyBackground(self: *const Session) !DeskBackground {
        return switch (self.background) {
            .none => .none,
            .color => |color| .{ .color = color },
            .image => |paper| .{ .image = .{
                .width = paper.width,
                .height = paper.height,
                .pixels = try self.gpa.dupe(u32, paper.pixels),
            } },
        };
    }

    fn freeBackground(self: *const Session, background: *DeskBackground) void {
        switch (background.*) {
            .image => |paper| self.gpa.free(paper.pixels),
            .none, .color => {},
        }
        background.* = .none;
    }

    fn copyNode(self: *const Session, node: Node) !Node {
        switch (node) {
            .split => |split| return .{ .split = split },
            .pane => |pane| {
                var bars: [4]std.ArrayList(WindowId) = .{ .empty, .empty, .empty, .empty };
                var cloned: usize = 0;
                errdefer for (bars[0..cloned]) |*bar| bar.deinit(self.gpa);
                for (pane.bars) |bar| {
                    bars[cloned] = try bar.clone(self.gpa);
                    cloned += 1;
                }
                return .{ .pane = .{
                    .label_mode = pane.label_mode,
                    .name_orientation = pane.name_orientation,
                    .collapsed = pane.collapsed,
                    .dock = pane.dock,
                    .preferred = pane.preferred,
                    .bars = bars,
                    .selected = pane.selected,
                } };
            },
        }
    }

    fn restoreFrom(self: *Session, snap: Snapshot) void {
        self.freeWindowList(&self.windows);
        self.freeNodeList(&self.nodes);
        self.workspaces.deinit(self.gpa);
        self.windows = snap.windows;
        self.nodes = snap.nodes;
        self.workspaces = snap.workspaces;
        self.focused_workspace = snap.focused_workspace;
        self.next_window_id = snap.next_window_id;
        self.rule = snap.rule;
        self.split_toward = snap.split_toward;
        self.theme = snap.theme;
        self.freeBackground(&self.background);
        self.background = snap.background;
        self.freeBackgroundPath();
        self.background_path = snap.background_path;
        self.clearFace();
        self.font_path = snap.font_path;
        self.face = snap.face;
        for (snap.factors) |saved| {
            if (self.outputIndex(saved.id)) |index| self.outputs.items[index].factor = saved.factor;
        }
        self.gpa.free(snap.factors);
    }

    fn destroySnapshot(self: *const Session, snap: *Snapshot) void {
        self.freeWindowList(&snap.windows);
        self.freeNodeList(&snap.nodes);
        snap.workspaces.deinit(self.gpa);
        self.freeBackground(&snap.background);
        if (snap.background_path) |path| self.gpa.free(path);
        self.freeOwnedFace(&snap.font_path, &snap.face);
        self.gpa.free(snap.factors);
    }

    fn freeWindowList(self: *const Session, list: *std.ArrayList(Window)) void {
        for (list.items) |window| {
            self.gpa.free(window.title);
            self.gpa.free(window.icon);
            if (window.icon_image) |path| self.gpa.free(path);
            if (window.app_id) |app| self.gpa.free(app);
        }
        list.deinit(self.gpa);
    }

    fn freeGrantName(gpa: std.mem.Allocator, name: GrantName) void {
        switch (name) {
            .app => |text| gpa.free(text),
            .window => {},
        }
    }

    fn freeGrantSubject(gpa: std.mem.Allocator, subject: GrantSubject) void {
        switch (subject) {
            .app, .path => |text| gpa.free(text),
            .window, .desk => {},
        }
    }

    fn freeGrantBy(gpa: std.mem.Allocator, by: GrantBy) void {
        switch (by) {
            .owner => {},
            .name => |name| freeGrantName(gpa, name),
        }
    }

    fn freeGrantRow(gpa: std.mem.Allocator, row: GrantRow) void {
        freeGrantName(gpa, row.holder);
        freeGrantSubject(gpa, row.subject);
        freeGrantBy(gpa, row.by);
    }

    fn freeGrantAsk(gpa: std.mem.Allocator, ask: GrantAsk) void {
        switch (ask) {
            .add => |spec| {
                if (spec.asker) |who| freeGrantName(gpa, who);
                freeGrantName(gpa, spec.holder);
                freeGrantSubject(gpa, spec.subject);
            },
            .revoke => |spec| if (spec.asker) |who| freeGrantName(gpa, who),
        }
    }

    fn freeGrantBook(self: *Session) void {
        const builtin = @import("builtin");
        for (self.grants.rows.items) |row| freeGrantRow(self.gpa, row);
        self.grants.rows.deinit(self.gpa);
        for (self.grants.asks.items) |ask| freeGrantAsk(self.gpa, ask);
        self.grants.asks.deinit(self.gpa);
        for (self.grants.gens.items) |gen| self.gpa.free(gen.key);
        self.grants.gens.deinit(self.gpa);
        for (self.grants.watches.items) |watch| {
            self.gpa.free(watch.key);
            if (builtin.os.tag == .linux and watch.fd >= 0) _ = std.os.linux.close(watch.fd);
        }
        self.grants.watches.deinit(self.gpa);
    }

    fn freeNodeList(self: *const Session, list: *std.ArrayList(?Node)) void {
        for (list.items) |*slot| self.freeNodeContents(slot);
        list.deinit(self.gpa);
    }

    fn freeNodeContents(self: *const Session, slot: *?Node) void {
        if (slot.*) |*node| {
            switch (node.*) {
                .pane => |*pane| for (&pane.bars) |*bar| bar.deinit(self.gpa),
                .split => {},
            }
        }
        slot.* = null;
    }
};

const default_float = Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };

fn clampRatio(ratio_bps: u16) u16 {
    if (ratio_bps == 0 or ratio_bps >= 10000) return 5000;
    return ratio_bps;
}

fn labelName(mode: LabelMode) []const u8 {
    return switch (mode) {
        .icon => "icon",
        .name => "name",
        .vertical_text => "vertical-text",
        .id => "id",
    };
}

fn writeJsonString(writer: *std.Io.Writer, text: []const u8) !void {
    try writer.writeByte('"');
    for (text) |c| switch (c) {
        '"' => try writer.writeAll("\\\""),
        '\\' => try writer.writeAll("\\\\"),
        '\n' => try writer.writeAll("\\n"),
        '\r' => try writer.writeAll("\\r"),
        else => try writer.writeByte(c),
    };
    try writer.writeByte('"');
}

fn writeColumnName(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |c| try writer.writeByte(if (c == '\n' or c == '\r') ' ' else c);
}

fn plain(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    const copy = try gpa.dupe(u8, text);
    for (copy) |*c| {
        if (c.* == '\n' or c.* == '\r') c.* = ' ';
    }
    return copy;
}

fn writeIndent(indent: usize, writer: *std.Io.Writer) !void {
    var left = indent;
    while (left > 0) : (left -= 1) try writer.writeAll("  ");
}

fn rootArea(node: Node, output: Rect, thick: u32) Rect {
    switch (node) {
        .split => return output,
        .pane => |pane| {
            if (!pane.collapsed) return output;
            return switch (primaryEdge(pane)) {
                .top => .{ .x = output.x, .y = output.y, .width = output.width, .height = @min(thick, output.height) },
                .bottom => .{
                    .x = output.x,
                    .y = output.y + @as(i32, @intCast(output.height - @min(thick, output.height))),
                    .width = output.width,
                    .height = @min(thick, output.height),
                },
                .left => .{ .x = output.x, .y = output.y, .width = @min(thick, output.width), .height = output.height },
                .right => .{
                    .x = output.x + @as(i32, @intCast(output.width - @min(thick, output.width))),
                    .y = output.y,
                    .width = @min(thick, output.width),
                    .height = output.height,
                },
            };
        },
    }
}

fn edgeSlot(edge: TabEdge) usize {
    return @backingInt(edge);
}

fn slotEdge(slot: usize) TabEdge {
    return @fromBackingInt(@intCast(slot));
}

fn tabTotal(pane: Pane) usize {
    var count: usize = 0;
    for (pane.bars) |bar| count += bar.items.len;
    return count;
}

fn edgeOf(pane: Pane, id: WindowId) ?TabEdge {
    for (pane.bars, 0..) |bar, index| {
        for (bar.items) |tab| if (tab == id) return slotEdge(index);
    }
    return null;
}

fn primaryEdge(pane: Pane) TabEdge {
    if (pane.selected) |id| {
        if (edgeOf(pane, id)) |edge| return edge;
    }
    for (pane.bars, 0..) |bar, index| {
        if (bar.items.len > 0) return slotEdge(index);
    }
    return pane.preferred;
}

const BarLayout = struct {
    rects: [4]Rect,
    content: Rect,
};

fn barStrip(rect: Rect, edge: TabEdge, thick: u32) Rect {
    const across = @min(thick, rect.height);
    const down = @min(thick, rect.width);
    return switch (edge) {
        .top => .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = across },
        .bottom => .{
            .x = rect.x,
            .y = rect.y + @as(i32, @intCast(rect.height - across)),
            .width = rect.width,
            .height = across,
        },
        .left => .{ .x = rect.x, .y = rect.y, .width = down, .height = rect.height },
        .right => .{
            .x = rect.x + @as(i32, @intCast(rect.width - down)),
            .y = rect.y,
            .width = down,
            .height = rect.height,
        },
    };
}

fn hangRect(edge: TabEdge, bar: Rect, content: Rect, slot: usize, count: usize, gap: u32) Rect {
    const along: u32 = switch (edge) {
        .top, .bottom => bar.width,
        .left, .right => bar.height,
    };
    const start = slotStart(along, count, slot, gap);
    const len = slotLen(along, count, slot, gap);
    const depth: u32 = switch (edge) {
        .top, .bottom => if (content.height > 1) content.height / 2 else content.height,
        .left, .right => if (content.width > 1) content.width / 2 else content.width,
    };
    return switch (edge) {
        .top => .{
            .x = bar.x + @as(i32, @intCast(start)),
            .y = content.y,
            .width = len,
            .height = depth,
        },
        .bottom => .{
            .x = bar.x + @as(i32, @intCast(start)),
            .y = content.y + @as(i32, @intCast(content.height - depth)),
            .width = len,
            .height = depth,
        },
        .left => .{
            .x = content.x,
            .y = bar.y + @as(i32, @intCast(start)),
            .width = depth,
            .height = len,
        },
        .right => .{
            .x = content.x + @as(i32, @intCast(content.width - depth)),
            .y = bar.y + @as(i32, @intCast(start)),
            .width = depth,
            .height = len,
        },
    };
}

pub fn slotStart(total: u32, count: usize, slot: usize, gap: u32) u32 {
    var start: u32 = 0;
    for (0..slot) |index| {
        start += slotLen(total, count, index, gap);
        if (index + 1 < count) start +|= gap;
    }
    return start;
}

pub fn slotLen(total: u32, count: usize, slot: usize, gap: u32) u32 {
    if (count == 0 or total == 0) return 0;
    const n: u32 = @intCast(count);
    const gaps: u32 = if (n <= 1) 0 else std.math.mul(u32, n - 1, gap) catch return 0;
    const usable = if (total > gaps) total - gaps else 0;
    if (usable == 0) return 0;
    const base = usable / n;
    const extra = usable % n;
    return base + @intFromBool(slot < extra);
}

fn barRects(outer: Rect, present: [4]bool, thick: u32) BarLayout {
    var rest = outer;
    var rects: [4]Rect = @splat(.{ .x = 0, .y = 0, .width = 0, .height = 0 });
    if (present[0] and rest.height > 0) {
        const h = @min(thick, rest.height);
        rects[0] = .{ .x = rest.x, .y = rest.y, .width = rest.width, .height = h };
        rest.y += @intCast(h);
        rest.height -= h;
    }
    if (present[1] and rest.height > 0) {
        const h = @min(thick, rest.height);
        rects[1] = .{
            .x = rest.x,
            .y = rest.y + @as(i32, @intCast(rest.height - h)),
            .width = rest.width,
            .height = h,
        };
        rest.height -= h;
    }
    if (present[2] and rest.width > 0) {
        const w = @min(thick, rest.width);
        rects[2] = .{ .x = rest.x, .y = rest.y, .width = w, .height = rest.height };
        rest.x += @intCast(w);
        rest.width -= w;
    }
    if (present[3] and rest.width > 0) {
        const w = @min(thick, rest.width);
        rects[3] = .{
            .x = rest.x + @as(i32, @intCast(rest.width - w)),
            .y = rest.y,
            .width = w,
            .height = rest.height,
        };
        rest.width -= w;
    }
    return .{ .rects = rects, .content = rest };
}

/// Final drop preview for a 50/50 split toward `toward` inside `area`.
pub fn rubberbandSplit(area: Rect, toward: SplitToward) Rect {
    return rubberbandRect(area, toward, 10_000);
}

/// How deep the pointer is into an edge band, 0 at the outer edge through 10_000
/// at the inner edge. Drives the rubberband growth animation.
pub fn rubberbandProgress(inset: i32, band: i32) u16 {
    if (band <= 0) return 10_000;
    if (inset <= 0) return 10_000;
    if (inset >= band) return 0;
    const traveled = band - inset;
    const scaled = @as(u32, @intCast(traveled)) * 10_000 / @as(u32, @intCast(band));
    return @intCast(@min(scaled, 10_000));
}

/// Grow a rubberband from a thin edge strip to the half-pane split preview.
/// `progress_bps` is 0..10_000 (0 = just entering the band, 10_000 = full half).
pub fn rubberbandRect(area: Rect, toward: SplitToward, progress_bps: u16) Rect {
    if (area.width == 0 or area.height == 0) return area;
    const progress: u32 = @min(progress_bps, 10_000);
    const half_w = @max(area.width / 2, @as(u32, 1));
    const half_h = @max(area.height / 2, @as(u32, 1));
    const strip_w = @max(@min(area.width, @as(u32, 8)), @as(u32, 1));
    const strip_h = @max(@min(area.height, @as(u32, 8)), @as(u32, 1));
    const span_w = if (half_w > strip_w) half_w - strip_w else 0;
    const span_h = if (half_h > strip_h) half_h - strip_h else 0;
    const grow_w = strip_w + span_w * progress / 10_000;
    const grow_h = strip_h + span_h * progress / 10_000;
    return switch (toward) {
        .left => .{ .x = area.x, .y = area.y, .width = grow_w, .height = area.height },
        .right => .{
            .x = area.x + @as(i32, @intCast(area.width - grow_w)),
            .y = area.y,
            .width = grow_w,
            .height = area.height,
        },
        .above => .{ .x = area.x, .y = area.y, .width = area.width, .height = grow_h },
        .below => .{
            .x = area.x,
            .y = area.y + @as(i32, @intCast(area.height - grow_h)),
            .width = area.width,
            .height = grow_h,
        },
    };
}

/// Pointer position along a split, as a whole percent. Each side keeps at least 80px when the span allows it.
pub fn ratioAlong(axis: SplitAxis, bounds: Rect, x: i32, y: i32) u16 {
    const total: u32 = if (axis == .horizontal) bounds.width else bounds.height;
    if (total == 0) return 5000;
    const origin: i32 = if (axis == .horizontal) bounds.x else bounds.y;
    const along: i32 = if (axis == .horizontal) x else y;
    const room: i32 = @intCast(total);
    const margin: i32 = 80;
    const lo: i32 = if (room > margin * 2) margin else 1;
    const hi: i32 = if (room > margin * 2) room - margin else room - 1;
    const clamped = std.math.clamp(along - origin, lo, hi);
    var percent: u32 = @as(u32, @intCast(clamped)) * 100 / total;
    if (percent < 1) percent = 1;
    if (percent > 99) percent = 99;
    return @intCast(percent * 100);
}

const png_signature = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };

/// Read one PNG. A missing file is `MissingImage`. Anything else is `BadImage`.
pub fn readPng(gpa: std.mem.Allocator, path: []const u8) !Wallpaper {
    const bytes = try readWhole(gpa, path);
    defer gpa.free(bytes);
    if (bytes.len < png_signature.len or !std.mem.eql(u8, bytes[0..png_signature.len], &png_signature)) return error.BadImage;
    return parsePng(gpa, bytes);
}

fn parsePicture(gpa: std.mem.Allocator, bytes: []const u8) !Wallpaper {
    if (bytes.len >= png_signature.len and std.mem.eql(u8, bytes[0..png_signature.len], &png_signature)) {
        return parsePng(gpa, bytes);
    }
    if (bytes.len >= 2 and bytes[0] == 'P' and bytes[1] == '6') return parsePpm(gpa, bytes);
    if (bytes.len >= 2 and bytes[0] == 0xFF and bytes[1] == 0xD8) {
        const picture = try jpeg.decode(gpa, bytes);
        return .{ .width = picture.width, .height = picture.height, .pixels = picture.pixels };
    }
    return error.BadImage;
}

fn parsePng(gpa: std.mem.Allocator, bytes: []const u8) !Wallpaper {
    var index: usize = png_signature.len;
    var width: u32 = 0;
    var height: u32 = 0;
    var color_type: u8 = 0;
    var saw_header = false;
    var saw_end = false;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    var palette: []u8 = &.{};
    var transparency: []u8 = &.{};
    defer if (palette.len > 0) gpa.free(palette);
    defer if (transparency.len > 0) gpa.free(transparency);

    while (index + 12 <= bytes.len) {
        const length = readU32(bytes[index..]);
        const data_at = index + 8;
        if (length > bytes.len - data_at - 4) return error.BadImage;
        const tag = bytes[index + 4 ..][0..4];
        const data = bytes[data_at .. data_at + length];
        var crc = std.hash.Crc32.init();
        crc.update(tag);
        crc.update(data);
        if (crc.final() != readU32(bytes[data_at + length ..])) return error.BadImage;
        index = data_at + length + 4;
        if (saw_end) return error.BadImage;
        if (!saw_header) {
            if (!std.mem.eql(u8, tag, "IHDR")) return error.BadImage;
            if (data.len != 13) return error.BadImage;
            width = readU32(data[0..4]);
            height = readU32(data[4..8]);
            const depth = data[8];
            color_type = data[9];
            if (data[10] != 0 or data[11] != 0 or data[12] != 0) return error.BadImage;
            if (depth != 8 or width == 0 or height == 0 or width > 8192 or height > 8192) return error.BadImage;
            if (sampleBytes(color_type) == 0) return error.BadImage;
            saw_header = true;
            continue;
        }
        if (std.mem.eql(u8, tag, "IHDR")) return error.BadImage;
        if (std.mem.eql(u8, tag, "PLTE")) {
            if (data.len < 3 or data.len > 256 * 3 or data.len % 3 != 0) return error.BadImage;
            if (palette.len > 0) gpa.free(palette);
            palette = try gpa.dupe(u8, data);
            continue;
        }
        if (std.mem.eql(u8, tag, "tRNS")) {
            if (transparency.len > 0) gpa.free(transparency);
            transparency = try gpa.dupe(u8, data);
            continue;
        }
        if (std.mem.eql(u8, tag, "IDAT")) {
            try idat.appendSlice(gpa, data);
            continue;
        }
        if (std.mem.eql(u8, tag, "IEND")) {
            if (data.len != 0) return error.BadImage;
            saw_end = true;
            continue;
        }
        if (tag[0] & 0x20 == 0) return error.BadImage;
    }
    if (!saw_header or !saw_end or idat.items.len == 0) return error.BadImage;
    if (color_type == 3 and palette.len < 3) return error.BadImage;
    const channels = sampleBytes(color_type);
    const row_bytes = std.math.mul(usize, width, channels) catch return error.BadImage;
    const need = std.math.mul(usize, height, row_bytes + 1) catch return error.BadImage;

    var input: std.Io.Reader = .fixed(idat.items);
    var inflate: std.compress.flate.Decompress = .init(&input, .zlib, &.{});
    const raw = inflate.reader.allocRemaining(gpa, .limited(need)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadImage,
    };
    defer gpa.free(raw);
    if (raw.len != need) return error.BadImage;
    const samples = try unfilterPng(gpa, raw, width, height, channels);
    defer gpa.free(samples);
    return pngPixels(gpa, samples, width, height, color_type, palette, transparency);
}

fn sampleBytes(color_type: u8) u32 {
    return switch (color_type) {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        else => 0,
    };
}

fn unfilterPng(gpa: std.mem.Allocator, raw: []const u8, width: u32, height: u32, channels: u32) ![]u8 {
    const row_bytes = width * channels;
    const samples = try gpa.alloc(u8, height * row_bytes);
    errdefer gpa.free(samples);
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        const stride = row_bytes + 1;
        const filter = raw[y * stride];
        const src = raw[y * stride + 1 ..][0..row_bytes];
        const dst = samples[y * row_bytes ..][0..row_bytes];
        const above: ?[]const u8 = if (y == 0) null else samples[(y - 1) * row_bytes ..][0..row_bytes];
        switch (filter) {
            0 => @memcpy(dst, src),
            1, 2, 3, 4 => {
                var x: u32 = 0;
                while (x < row_bytes) : (x += 1) {
                    const left: u8 = if (x >= channels) dst[x - channels] else 0;
                    const up: u8 = if (above) |row| row[x] else 0;
                    const diag: u8 = if (above != null and x >= channels) above.?[x - channels] else 0;
                    const predicted: u8 = switch (filter) {
                        1 => left,
                        2 => up,
                        3 => @intCast((@as(u16, left) + up) / 2),
                        4 => paeth(left, up, diag),
                        else => unreachable,
                    };
                    dst[x] = src[x] +% predicted;
                }
            },
            else => return error.BadImage,
        }
    }
    return samples;
}

fn paeth(left: u8, up: u8, diag: u8) u8 {
    const a: i16 = left;
    const b: i16 = up;
    const c: i16 = diag;
    const estimate = a + b - c;
    const da = @abs(estimate - a);
    const db = @abs(estimate - b);
    const dc = @abs(estimate - c);
    if (da <= db and da <= dc) return left;
    if (db <= dc) return up;
    return diag;
}

fn pngPixels(
    gpa: std.mem.Allocator,
    samples: []const u8,
    width: u32,
    height: u32,
    color_type: u8,
    palette: []const u8,
    transparency: []const u8,
) !Wallpaper {
    const count = std.math.mul(usize, width, height) catch return error.BadImage;
    const pixels = try gpa.alloc(u32, count);
    errdefer gpa.free(pixels);
    var index: usize = 0;
    while (index < count) : (index += 1) {
        pixels[index] = switch (color_type) {
            0 => grayPixel(samples[index], transparency),
            2 => rgbPixel(samples[index * 3 ..][0..3], transparency),
            3 => palettePixel(samples[index], palette, transparency),
            4 => blk: {
                const gray = samples[index * 2];
                break :blk (@as(u32, samples[index * 2 + 1]) << 24) | (@as(u32, gray) << 16) | (@as(u32, gray) << 8) | gray;
            },
            6 => blk: {
                const px = samples[index * 4 ..][0..4];
                break :blk (@as(u32, px[3]) << 24) | (@as(u32, px[0]) << 16) | (@as(u32, px[1]) << 8) | px[2];
            },
            else => return error.BadImage,
        };
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn grayPixel(gray: u8, transparency: []const u8) u32 {
    const alpha: u32 = if (transparency.len >= 2 and transparency[0] == 0 and transparency[1] == gray) 0 else 0xFF;
    return (alpha << 24) | (@as(u32, gray) << 16) | (@as(u32, gray) << 8) | gray;
}

fn rgbPixel(px: *const [3]u8, transparency: []const u8) u32 {
    const clear = transparency.len >= 6 and transparency[0] == 0 and transparency[2] == 0 and transparency[4] == 0 and transparency[1] == px[0] and transparency[3] == px[1] and transparency[5] == px[2];
    const alpha: u32 = if (clear) 0 else 0xFF;
    return (alpha << 24) | (@as(u32, px[0]) << 16) | (@as(u32, px[1]) << 8) | px[2];
}

fn palettePixel(index: u8, palette: []const u8, transparency: []const u8) u32 {
    const at = @as(usize, index) * 3;
    if (at + 2 >= palette.len) return 0xFF000000;
    const alpha: u32 = if (index < transparency.len) transparency[index] else 0xFF;
    return (alpha << 24) | (@as(u32, palette[at]) << 16) | (@as(u32, palette[at + 1]) << 8) | palette[at + 2];
}

fn readU32(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .big);
}

fn parsePpm(gpa: std.mem.Allocator, bytes: []const u8) !Wallpaper {
    if (bytes.len < 3 or bytes[0] != 'P' or bytes[1] != '6') return error.BadImage;
    var index: usize = 2;
    const width = try ppmInt(bytes, &index);
    const height = try ppmInt(bytes, &index);
    const maxv = try ppmInt(bytes, &index);
    if (maxv != 255 or width == 0 or height == 0 or width > 8192 or height > 8192) return error.BadImage;
    if (index >= bytes.len) return error.BadImage;
    const mark = bytes[index];
    if (mark != ' ' and mark != '\n' and mark != '\t' and mark != '\r') return error.BadImage;
    index += 1;
    const count = std.math.mul(usize, width, height) catch return error.BadImage;
    const need = std.math.mul(usize, count, 3) catch return error.BadImage;
    if (bytes.len < index + need) return error.BadImage;
    const pixels = try gpa.alloc(u32, count);
    var pixel: usize = 0;
    while (pixel < count) : (pixel += 1) {
        const at = index + pixel * 3;
        pixels[pixel] = 0xFF000000 |
            (@as(u32, bytes[at]) << 16) |
            (@as(u32, bytes[at + 1]) << 8) |
            @as(u32, bytes[at + 2]);
    }
    return .{ .width = @intCast(width), .height = @intCast(height), .pixels = pixels };
}

fn ppmInt(bytes: []const u8, index: *usize) !u32 {
    while (index.* < bytes.len) {
        const byte = bytes[index.*];
        if (byte == '#') {
            while (index.* < bytes.len and bytes[index.*] != '\n') index.* += 1;
            continue;
        }
        if (byte == ' ' or byte == '\n' or byte == '\t' or byte == '\r') {
            index.* += 1;
            continue;
        }
        break;
    }
    if (index.* >= bytes.len or bytes[index.*] < '0' or bytes[index.*] > '9') return error.BadImage;
    var value: u32 = 0;
    while (index.* < bytes.len and bytes[index.*] >= '0' and bytes[index.*] <= '9') {
        value = value * 10 + (bytes[index.*] - '0');
        index.* += 1;
    }
    return value;
}

/// `$XDG_CONFIG_HOME/river-panels/theme`, or `$HOME/.config/river-panels/theme`.
pub fn themeStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/theme", .{root});
}

/// `$XDG_CONFIG_HOME/river-panels/lock`, or `$HOME/.config/river-panels/lock`.
pub fn lockStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/lock", .{root});
}

/// `$XDG_CONFIG_HOME/river-panels/layout`, or `$HOME/.config/river-panels/layout`.
pub fn layoutStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/layout", .{root});
}

/// A session key that can be rebound. Grant confirm stays Alt+Return.
/// Lock is unbound until set.
pub const BindAction = enum {
    panel_next,
    panel_previous,
    workspace_next,
    workspace_previous,
    overview,
    lock,

    fn label(self: BindAction) []const u8 {
        return switch (self) {
            .panel_next => "panel-next",
            .panel_previous => "panel-previous",
            .workspace_next => "workspace-next",
            .workspace_previous => "workspace-previous",
            .overview => "overview",
            .lock => "lock",
        };
    }
};

pub const KeyBind = struct {
    keysym: u32,
    modifiers: u32,
};

/// Alt+Tab, Shift+Alt+Tab, Alt+Down, Alt+Up, and Super (overview). Lock starts unset.
pub const Binds = struct {
    panel_next: KeyBind = .{ .keysym = 0xff09, .modifiers = 8 },
    panel_previous: KeyBind = .{ .keysym = 0xff09, .modifiers = 9 },
    workspace_next: KeyBind = .{ .keysym = 0xff54, .modifiers = 8 },
    workspace_previous: KeyBind = .{ .keysym = 0xff52, .modifiers = 8 },
    /// Super_L opens the Windows-key overview.
    overview: KeyBind = .{ .keysym = 0xffeb, .modifiers = 0 },
    /// Null sends no seat key and prints `lock none`.
    lock: ?KeyBind = null,

    pub fn get(self: *const Binds, action: BindAction) KeyBind {
        return switch (action) {
            .panel_next => self.panel_next,
            .panel_previous => self.panel_previous,
            .workspace_next => self.workspace_next,
            .workspace_previous => self.workspace_previous,
            .overview => self.overview,
            .lock => self.lock orelse .{ .keysym = 0, .modifiers = 0 },
        };
    }

    pub fn put(self: *Binds, action: BindAction, key: KeyBind) void {
        switch (action) {
            .panel_next => self.panel_next = key,
            .panel_previous => self.panel_previous = key,
            .workspace_next => self.workspace_next = key,
            .workspace_previous => self.workspace_previous = key,
            .overview => self.overview = key,
            .lock => self.lock = key,
        }
    }
};

pub const BindCommand = union(enum) {
    set: struct {
        action: BindAction,
        keysym: u32,
        modifiers: u32,
    },
    list,
    reset,
};

/// `$XDG_CONFIG_HOME/river-panels/binds`, or `$HOME/.config/river-panels/binds`.
pub fn bindsStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/binds", .{root});
}

/// `$XDG_CONFIG_HOME/river-panels/idle`, or `$HOME/.config/river-panels/idle`.
pub fn idleStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/idle", .{root});
}

/// `$XDG_CONFIG_HOME/river-panels/panel-close-ask`, or `$HOME/.config/river-panels/panel-close-ask`.
pub fn panelCloseAskStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/panel-close-ask", .{root});
}

/// A missing or unreadable file keeps asking. `0` / `false` / `no` turns the prompt off.
pub fn loadPanelCloseAsk(session: *Session, path: []const u8) void {
    const bytes = readWhole(session.gpa, path) catch return;
    defer session.gpa.free(bytes);
    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    if (trimmed.len == 0) return;
    if (std.mem.eql(u8, trimmed, "0") or std.mem.eql(u8, trimmed, "false") or std.mem.eql(u8, trimmed, "no")) {
        session.ask_panel_close = false;
        return;
    }
    if (std.mem.eql(u8, trimmed, "1") or std.mem.eql(u8, trimmed, "true") or std.mem.eql(u8, trimmed, "yes")) {
        session.ask_panel_close = true;
    }
}

pub fn savePanelCloseAsk(path: []const u8, ask: bool) !void {
    try mkdirParents(path);
    try writePrivate(path, if (ask) "1\n" else "0\n");
}

pub fn setPanelCloseAsk(session: *Session, path: []const u8, ask: bool) !void {
    try savePanelCloseAsk(path, ask);
    session.ask_panel_close = ask;
}

pub const IdleCommand = union(enum) {
    seconds: u32,
    show,
};

/// A missing or unreadable file keeps the current delay. The default is 0.
pub fn loadIdle(session: *Session, path: []const u8) void {
    const bytes = readWhole(session.gpa, path) catch return;
    defer session.gpa.free(bytes);
    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    const seconds = std.fmt.parseInt(u32, trimmed, 10) catch return;
    session.idle_seconds = seconds;
}

pub fn applyIdle(session: *Session, path: []const u8, cmd: IdleCommand, writer: *std.Io.Writer) !void {
    switch (cmd) {
        .show => try writer.print("{d}\n", .{session.idle_seconds}),
        .seconds => |seconds| {
            try saveIdle(path, seconds);
            session.idle_seconds = seconds;
        },
    }
}

fn saveIdle(path: []const u8, seconds: u32) !void {
    try mkdirParents(path);
    var buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}\n", .{seconds}) catch return error.BadFlag;
    try writePrivate(path, text);
}

/// A missing file, or a file that is not the session keys, leaves the current keys.
/// A lock line is optional. `lock none` stays unbound. Older four-key files keep defaults for overview.
pub fn loadBinds(session: *Session, path: []const u8) void {
    const bytes = readWhole(session.gpa, path) catch return;
    defer session.gpa.free(bytes);
    const parsed = parseBindsText(bytes) catch return;
    session.binds = parsed;
}

pub fn applyBinds(session: *Session, path: []const u8, cmd: BindCommand, writer: *std.Io.Writer) !void {
    switch (cmd) {
        .list => try writeBinds(session.binds, writer),
        .reset => {
            const next: Binds = .{};
            try saveBinds(session.gpa, path, next);
            session.binds = next;
        },
        .set => |spec| {
            loadBinds(session, path);
            var next = session.binds;
            next.put(spec.action, .{ .keysym = spec.keysym, .modifiers = spec.modifiers });
            try saveBinds(session.gpa, path, next);
            session.binds = next;
        },
    }
}

pub fn bindActionOf(name: []const u8) ?BindAction {
    if (std.mem.eql(u8, name, "panel-next")) return .panel_next;
    if (std.mem.eql(u8, name, "panel-previous")) return .panel_previous;
    if (std.mem.eql(u8, name, "workspace-next")) return .workspace_next;
    if (std.mem.eql(u8, name, "workspace-previous")) return .workspace_previous;
    if (std.mem.eql(u8, name, "overview")) return .overview;
    if (std.mem.eql(u8, name, "lock")) return .lock;
    return null;
}

pub fn keysymOf(name: []const u8) ?u32 {
    if (name.len == 1) {
        const byte = name[0];
        if ((byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9')) return byte;
        return null;
    }
    const named = [_]struct { []const u8, u32 }{
        .{ "Tab", 0xff09 },
        .{ "Return", 0xff0d },
        .{ "Escape", 0xff1b },
        .{ "space", 0x20 },
        .{ "BackSpace", 0xff08 },
        .{ "Delete", 0xffff },
        .{ "Home", 0xff50 },
        .{ "Left", 0xff51 },
        .{ "Up", 0xff52 },
        .{ "Right", 0xff53 },
        .{ "Down", 0xff54 },
        .{ "Page_Up", 0xff55 },
        .{ "Page_Down", 0xff56 },
        .{ "End", 0xff57 },
        .{ "Super_L", 0xffeb },
        .{ "Super_R", 0xffec },
    };
    for (named) |item| if (std.mem.eql(u8, item[0], name)) return item[1];
    if (name.len >= 2 and name[0] == 'F') {
        const number = std.fmt.parseInt(u32, name[1..], 10) catch return null;
        if (number < 1 or number > 12) return null;
        return 0xffbe + (number - 1);
    }
    return null;
}

fn keysymName(sym: u32) ?[]const u8 {
    return switch (sym) {
        0xff09 => "Tab",
        0xff0d => "Return",
        0xff1b => "Escape",
        0x20 => "space",
        0xff08 => "BackSpace",
        0xffff => "Delete",
        0xff50 => "Home",
        0xff51 => "Left",
        0xff52 => "Up",
        0xff53 => "Right",
        0xff54 => "Down",
        0xff55 => "Page_Up",
        0xff56 => "Page_Down",
        0xff57 => "End",
        0xffeb => "Super_L",
        0xffec => "Super_R",
        else => null,
    };
}

fn writeBinds(binds: Binds, writer: *std.Io.Writer) !void {
    const actions = [_]BindAction{ .panel_next, .panel_previous, .workspace_next, .workspace_previous, .overview };
    for (actions) |action| try writeBindLine(writer, action, binds.get(action));
    if (binds.lock) |key| {
        try writeBindLine(writer, .lock, key);
    } else {
        try writer.writeAll("lock none\n");
    }
}

fn writeBindLine(writer: *std.Io.Writer, action: BindAction, key: KeyBind) !void {
    try writer.writeAll(action.label());
    if (key.modifiers & 1 != 0) try writer.writeAll(" shift");
    if (key.modifiers & 4 != 0) try writer.writeAll(" ctrl");
    if (key.modifiers & 8 != 0) try writer.writeAll(" mod1");
    if (key.modifiers & 64 != 0) try writer.writeAll(" logo");
    try writer.writeByte(' ');
    try writeKeyName(writer, key.keysym);
    try writer.writeByte('\n');
}

fn writeKeyName(writer: *std.Io.Writer, sym: u32) !void {
    if ((sym >= 'a' and sym <= 'z') or (sym >= 'A' and sym <= 'Z') or (sym >= '0' and sym <= '9')) {
        try writer.writeByte(@intCast(sym));
        return;
    }
    if (keysymName(sym)) |name| {
        try writer.writeAll(name);
        return;
    }
    if (sym >= 0xffbe and sym <= 0xffc9) {
        const names = [_][]const u8{ "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12" };
        try writer.writeAll(names[sym - 0xffbe]);
        return;
    }
    try writer.writeByte('?');
}

fn saveBinds(gpa: std.mem.Allocator, path: []const u8, binds: Binds) !void {
    try mkdirParents(path);
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();
    try writeBinds(binds, &allocating.writer);
    try writePrivate(path, allocating.written());
}

fn parseBindsText(text: []const u8) !Binds {
    var binds: Binds = .{};
    var seen = [5]bool{ false, false, false, false, false };
    var saw_lock = false;
    var start: usize = 0;
    while (start < text.len) {
        const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[start..end], " \t\r");
        start = if (end < text.len) end + 1 else text.len;
        if (line.len == 0) continue;
        var tokens: [8][]const u8 = undefined;
        var n: usize = 0;
        var parts = std.mem.tokenizeScalar(u8, line, ' ');
        while (parts.next()) |part| {
            if (n >= tokens.len) return error.BadImage;
            tokens[n] = part;
            n += 1;
        }
        if (n < 2) return error.BadImage;
        const action = bindActionOf(tokens[0]) orelse return error.BadImage;
        if (action == .lock) {
            if (saw_lock) return error.BadImage;
            saw_lock = true;
            if (std.mem.eql(u8, tokens[n - 1], "none")) {
                if (n != 2) return error.BadImage;
                binds.lock = null;
                continue;
            }
            const keysym = keysymOf(tokens[n - 1]) orelse return error.BadImage;
            var modifiers: u32 = 0;
            for (tokens[1 .. n - 1]) |token| {
                if (std.mem.eql(u8, token, "shift")) modifiers |= 1 else if (std.mem.eql(u8, token, "ctrl")) modifiers |= 4 else if (std.mem.eql(u8, token, "mod1")) modifiers |= 8 else if (std.mem.eql(u8, token, "logo")) modifiers |= 64 else return error.BadImage;
            }
            binds.lock = .{ .keysym = keysym, .modifiers = modifiers };
            continue;
        }
        const index = @backingInt(action);
        if (index >= seen.len or seen[index]) return error.BadImage;
        seen[index] = true;
        const keysym = keysymOf(tokens[n - 1]) orelse return error.BadImage;
        var modifiers: u32 = 0;
        for (tokens[1 .. n - 1]) |token| {
            if (std.mem.eql(u8, token, "shift")) modifiers |= 1 else if (std.mem.eql(u8, token, "ctrl")) modifiers |= 4 else if (std.mem.eql(u8, token, "mod1")) modifiers |= 8 else if (std.mem.eql(u8, token, "logo")) modifiers |= 64 else return error.BadImage;
        }
        binds.put(action, .{ .keysym = keysym, .modifiers = modifiers });
    }
    for (seen) |have| if (!have) return error.BadImage;
    return binds;
}

/// One startup command. This is not an undo step, and `layout clear` does not touch it.
pub const Startup = union(enum) {
    /// The rest of the command line, already trimmed.
    add: []const u8,
    list,
    /// 1-based index.
    remove: u32,
};

/// `$XDG_CONFIG_HOME/river-panels/startup`, or `$HOME/.config/river-panels/startup`.
pub fn startupStoreFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const root = try configRootFromEnv(gpa);
    defer gpa.free(root);
    return std.fmt.allocPrint(gpa, "{s}/startup", .{root});
}

/// Apply one startup command to the owner file. A missing file is an empty list.
pub fn applyStartup(gpa: std.mem.Allocator, path: []const u8, cmd: Startup, writer: *std.Io.Writer) !void {
    switch (cmd) {
        .add => |raw| {
            const command = std.mem.trim(u8, raw, " \t\r");
            if (command.len == 0 or std.mem.indexOfAny(u8, command, "\r\n") != null) return error.BadFlag;
            const lines = try readStartupLines(gpa, path);
            defer freeStartupLines(gpa, lines);
            var next: std.ArrayList([]const u8) = .empty;
            defer next.deinit(gpa);
            try next.appendSlice(gpa, lines);
            try next.append(gpa, command);
            try writeStartupLines(gpa, path, next.items);
        },
        .remove => |index| {
            const lines = try readStartupLines(gpa, path);
            defer freeStartupLines(gpa, lines);
            if (index == 0 or @as(usize, index) > lines.len) return error.BadIndex;
            var next: std.ArrayList([]const u8) = .empty;
            defer next.deinit(gpa);
            for (lines, 1..) |line, at| {
                if (at == @as(usize, index)) continue;
                try next.append(gpa, line);
            }
            try writeStartupLines(gpa, path, next.items);
        },
        .list => {
            const lines = try readStartupLines(gpa, path);
            defer freeStartupLines(gpa, lines);
            for (lines, 1..) |line, index| try writer.print("{d} {s}\n", .{ index, line });
        },
    }
}

/// A still of one output. Not an undo step and not a saved setting.
pub const Screenshot = struct {
    output: OutputId,
    path: []const u8,
};

/// Run `grim -o NAME PATH` for the wl_output name share-pick already uses.
/// `run` is the process starter. Tests pass a stub. A locked desk, an unknown
/// output, an output with no name, or an empty path never calls it.
pub fn takeScreenshot(session: *const Session, shot: Screenshot, ctx: *anyopaque, run: *const fn (*anyopaque, []const []const u8) anyerror!void) !void {
    if (session.locked) return error.Locked;
    if (shot.path.len == 0) return error.BadFlag;
    const index = session.outputIndex(shot.output) orelse return error.UnknownOutput;
    const name = session.outputs.items[index].name;
    if (name.len == 0) return error.UnnamedOutput;
    const argv = [_][]const u8{ "grim", "-o", name, shot.path };
    try run(ctx, &argv);
}

/// Start grim and wait. A missing program or a nonzero status is `Screenshot`.
pub fn runGrim(_: *anyopaque, argv: []const []const u8) !void {
    if (@import("builtin").os.tag != .linux) return error.Screenshot;
    if (argv.len != 4) return error.Screenshot;
    const linux = std.os.linux;
    var previous = std.mem.zeroes(linux.Sigaction);
    var next = std.mem.zeroes(linux.Sigaction);
    next.handler = .{ .handler = linux.SIG.DFL };
    _ = linux.sigaction(linux.SIG.CHLD, &next, &previous);
    const forked = linux.fork();
    if (linux.errno(forked) != .SUCCESS) {
        _ = linux.sigaction(linux.SIG.CHLD, &previous, null);
        return error.Screenshot;
    }
    if (forked == 0) grimChild(argv);
    var status: i32 = 0;
    const waited = linux.waitpid(@intCast(forked), &status, 0);
    _ = linux.sigaction(linux.SIG.CHLD, &previous, null);
    if (linux.errno(waited) != .SUCCESS) return error.Screenshot;
    const bits: u32 = @bitCast(status);
    if (!linux.W.IFEXITED(bits) or linux.W.EXITSTATUS(bits) != 0) return error.Screenshot;
}

fn grimChild(argv: []const []const u8) noreturn {
    const linux = std.os.linux;
    var args: [4][512]u8 = undefined;
    var ptrs: [4:null]?[*:0]const u8 = undefined;
    for (argv, 0..) |arg, index| {
        if (arg.len == 0 or arg.len >= args[index].len) linux.exit(127);
        @memcpy(args[index][0..arg.len], arg);
        args[index][arg.len] = 0;
        ptrs[index] = args[index][0..arg.len :0];
    }
    var env_buf: [1 << 16]u8 = undefined;
    var envp: [256]?[*:0]const u8 = undefined;
    const env_len = readEnviron(&env_buf);
    var count: usize = 0;
    var at: usize = 0;
    while (at < env_len and count + 1 < envp.len) {
        const end = std.mem.indexOfScalarPos(u8, env_buf[0..env_len], at, 0) orelse env_len;
        if (end == env_len or end == at) break;
        envp[count] = @ptrCast(env_buf[at..end :0].ptr);
        count += 1;
        at = end + 1;
    }
    envp[count] = null;
    const env = envp[0..count :null];
    if (std.mem.indexOfScalar(u8, argv[0], '/') != null) {
        _ = linux.execve(ptrs[0].?, &ptrs, env.ptr);
    } else if (pathOf(env_buf[0..env_len])) |dirs| {
        var start: usize = 0;
        var full: [1024]u8 = undefined;
        while (start <= dirs.len) {
            const end = std.mem.findScalarPos(u8, dirs, start, ':') orelse dirs.len;
            const dir = dirs[start..end];
            if (dir.len != 0 and dir.len + 1 + argv[0].len < full.len) {
                @memcpy(full[0..dir.len], dir);
                full[dir.len] = '/';
                @memcpy(full[dir.len + 1 .. dir.len + 1 + argv[0].len], argv[0]);
                full[dir.len + 1 + argv[0].len] = 0;
                _ = linux.execve(full[0 .. dir.len + 1 + argv[0].len :0], &ptrs, env.ptr);
            }
            if (end == dirs.len) break;
            start = end + 1;
        }
    }
    _ = linux.execve("/usr/bin/grim", &ptrs, env.ptr);
    _ = linux.execve("/bin/grim", &ptrs, env.ptr);
    linux.exit(127);
}

fn readEnviron(buf: []u8) usize {
    const linux = std.os.linux;
    const opened = linux.open("/proc/self/environ", .{}, 0);
    if (linux.errno(opened) != .SUCCESS) return 0;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    var got: usize = 0;
    while (got < buf.len) {
        const n = linux.read(fd, buf[got..].ptr, buf.len - got);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        got += n;
    }
    if (got == buf.len) return 0;
    return got;
}

fn pathOf(env: []const u8) ?[]const u8 {
    var at: usize = 0;
    while (at < env.len) {
        const end = std.mem.indexOfScalarPos(u8, env, at, 0) orelse env.len;
        const entry = env[at..end];
        if (std.mem.startsWith(u8, entry, "PATH=")) return entry["PATH=".len..];
        if (end == env.len) break;
        at = end + 1;
    }
    return null;
}

pub fn runStartup(gpa: std.mem.Allocator, cmd: Startup, writer: *std.Io.Writer) !void {
    const path = try startupStoreFromEnv(gpa);
    defer gpa.free(path);
    try applyStartup(gpa, path, cmd, writer);
}

/// Start each saved command. `spawn` is called in file order. A failure does not stop the rest.
/// A missing file starts nothing.
pub fn launchStartup(gpa: std.mem.Allocator, path: []const u8, ctx: *anyopaque, spawn: *const fn (*anyopaque, []const u8) anyerror!void) void {
    const lines = readStartupLines(gpa, path) catch return;
    defer freeStartupLines(gpa, lines);
    for (lines) |line| spawn(ctx, line) catch {};
}

/// Start one command in its own process and do not wait for it.
pub fn spawnStartupLine(_: *anyopaque, line: []const u8) anyerror!void {
    if (@import("builtin").os.tag != .linux) return error.Spawn;
    if (line.len == 0 or line.len >= 4096) return error.Spawn;
    var cmd: [4096]u8 = undefined;
    @memcpy(cmd[0..line.len], line);
    cmd[line.len] = 0;
    const linux = std.os.linux;
    var act = std.mem.zeroes(linux.Sigaction);
    act.handler = .{ .handler = linux.SIG.IGN };
    act.flags = linux.SA.NOCLDWAIT;
    _ = linux.sigaction(linux.SIG.CHLD, &act, null);
    const forked = linux.fork();
    if (linux.errno(forked) != .SUCCESS) return error.Spawn;
    if (forked != 0) return;
    var storage: [1 << 17]u8 = undefined;
    var envp: [512]?[*:0]const u8 = undefined;
    const opened = linux.open("/proc/self/environ", .{}, 0);
    if (linux.errno(opened) != .SUCCESS) linux.exit(127);
    const fd: linux.fd_t = @intCast(opened);
    var got: usize = 0;
    while (got < storage.len) {
        const n = linux.read(fd, storage[got..].ptr, storage.len - got);
        if (linux.errno(n) != .SUCCESS) {
            _ = linux.close(fd);
            linux.exit(127);
        }
        if (n == 0) break;
        got += n;
    }
    _ = linux.close(fd);
    if (got == storage.len) linux.exit(127);
    var count: usize = 0;
    var at: usize = 0;
    while (at < got) {
        if (count + 1 >= envp.len) linux.exit(127);
        const end = std.mem.indexOfScalarPos(u8, storage[0..got], at, 0) orelse got;
        if (end == got or end == at) break;
        envp[count] = @ptrCast(storage[at..end :0].ptr);
        count += 1;
        at = end + 1;
    }
    envp[count] = null;
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        cmd[0..line.len :0],
    };
    _ = linux.execve("/bin/sh", &argv, envp[0..count :null].ptr);
    linux.exit(127);
}

pub fn readStartupLinesPublic(gpa: std.mem.Allocator, path: []const u8) ![][]u8 {
    return readStartupLines(gpa, path);
}

pub fn freeStartupLinesPublic(gpa: std.mem.Allocator, lines: [][]u8) void {
    freeStartupLines(gpa, lines);
}

fn readStartupLines(gpa: std.mem.Allocator, path: []const u8) ![][]u8 {
    const bytes = readWhole(gpa, path) catch |err| switch (err) {
        error.MissingImage => return try gpa.alloc([]u8, 0),
        else => |left| return left,
    };
    defer gpa.free(bytes);
    var lines: std.ArrayList([]u8) = .empty;
    errdefer {
        for (lines.items) |line| gpa.free(line);
        lines.deinit(gpa);
    }
    var start: usize = 0;
    while (start < bytes.len) {
        const end = std.mem.findScalarPos(u8, bytes, start, '\n') orelse bytes.len;
        const line = std.mem.trim(u8, bytes[start..end], " \t\r");
        start = if (end < bytes.len) end + 1 else bytes.len;
        if (line.len == 0) continue;
        try lines.append(gpa, try gpa.dupe(u8, line));
    }
    return try lines.toOwnedSlice(gpa);
}

fn freeStartupLines(gpa: std.mem.Allocator, lines: [][]u8) void {
    for (lines) |line| gpa.free(line);
    gpa.free(lines);
}

fn writeStartupLines(gpa: std.mem.Allocator, path: []const u8, lines: []const []const u8) !void {
    try mkdirParents(path);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    for (lines) |line| {
        try bytes.appendSlice(gpa, line);
        try bytes.append(gpa, '\n');
    }
    try writePrivate(path, bytes.items);
}

fn layoutPersists(cmd: Command) bool {
    return switch (cmd) {
        .new_window, .close, .close_pane, .pin, .unpin, .collapse, .expand, .maximize, .unmaximize, .place, .place_tab, .retitle, .set_icon_image, .split, .set_ratio, .change_edge, .float_edge, .set_new_window_rule, .move_to_workspace, .move_to_output, .reparent, .visit, .visit_end, .flyout, .dock, .move_to_pane, .focus_workspace, .cycle_workspace, .add_tab => true,
        else => false,
    };
}

fn freePlan(self: *Session) void {
    if (self.plan) |*plan| plan.deinit(self.gpa);
    self.plan = null;
}

fn loadLayoutFile(self: *Session, path: []const u8) !void {
    const copy = try self.gpa.dupe(u8, path);
    if (self.layout_path) |old| self.gpa.free(old);
    self.layout_path = copy;
    const bytes = readWhole(self.gpa, path) catch |err| switch (err) {
        error.MissingImage => return,
        else => |left| return left,
    };
    defer self.gpa.free(bytes);
    freePlan(self);
    var parsed = parseLayout(self.gpa, bytes) catch return;
    materializePlan(self, &parsed) catch {
        parsed.deinit(self.gpa);
        resetEmptyDesk(self);
        return;
    };
    linkPlanPanes(&parsed);
    self.plan = parsed;
}

fn resetEmptyDesk(self: *Session) void {
    if (self.windows.items.len != 0) return;
    for (self.nodes.items) |*slot| self.freeNodeContents(slot);
    self.nodes.clearRetainingCapacity();
    self.nodes.append(self.gpa, null) catch return;
    self.workspaces.clearRetainingCapacity();
    self.workspaces.append(self.gpa, .{ .id = 1 }) catch return;
    self.focused_workspace = 0;
    self.rule = .tab;
    self.split_toward = .right;
}

fn refreshPlan(self: *Session) void {
    const plan = &(self.plan orelse return);
    for (plan.rows.items) |*row| {
        const id = row.placed orelse continue;
        if (self.at(id) == null) {
            row.used = false;
            row.placed = null;
        }
    }
}

fn saveLayoutNow(self: *Session) !void {
    if (self.layout_path == null) self.layout_path = try layoutStoreFromEnv(self.gpa);
    try saveLayout(self);
}

fn clearLayout(self: *Session) !void {
    if (self.layout_path == null) self.layout_path = layoutStoreFromEnv(self.gpa) catch null;
    if (self.layout_path) |path| unlinkPath(path);
    freePlan(self);
}

fn saveLayout(self: *Session) !void {
    const path = self.layout_path orelse return;
    try mkdirParents(path);
    var allocating: std.Io.Writer.Allocating = .init(self.gpa);
    defer allocating.deinit();
    try writeLayoutFile(self, &allocating.writer);
    try writePrivate(path, allocating.written());
}

fn unlinkPath(path: []const u8) void {
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    _ = std.os.linux.unlink(buf[0..path.len :0]);
}

fn materializePlan(self: *Session, plan: *LayoutPlan) !void {
    if (plan.saw_rule) self.rule = plan.rule;
    if (plan.saw_toward) self.split_toward = plan.toward;
    _ = try self.ensureWorkspace(plan.focus);
    for (plan.desks.items) |id| _ = try self.ensureWorkspace(id);
    for (plan.nodes.items) |node| _ = try self.ensureWorkspace(node.workspace);
    for (plan.rows.items) |row| {
        _ = try self.ensureWorkspace(row.workspace);
        if (row.home) |home| _ = try self.ensureWorkspace(home);
    }

    var left: usize = plan.nodes.items.len;
    var guard: usize = 0;
    while (left > 0) {
        guard += 1;
        if (guard > plan.nodes.items.len + 1) return error.BadImage;
        var progressed = false;
        var index: usize = 0;
        while (index < plan.nodes.items.len) : (index += 1) {
            if (plan.nodes.items[index].live != 0) continue;
            const key = plan.nodes.items[index].key;
            const parent_key = plan.nodes.items[index].parent_key;
            const ws_id = plan.nodes.items[index].workspace;
            const kind = plan.nodes.items[index].kind;
            switch (kind) {
                .pane => |pane| {
                    const id = try self.allocNode(.{ .pane = .{
                        .collapsed = pane.collapsed,
                        .preferred = pane.preferred,
                        .dock = pane.dock,
                    } });
                    plan.nodes.items[index].live = id;
                    if (parent_key == 0) {
                        const ws = self.workspaceIndex(ws_id).?;
                        if (self.workspaces.items[ws].root != null) return error.BadImage;
                        self.workspaces.items[ws].root = id;
                        self.workspaces.items[ws].focused_pane = id;
                    }
                    left -= 1;
                    progressed = true;
                },
                .split => |split| {
                    const first = childLive(plan.nodes.items, key, .first) orelse continue;
                    const second = childLive(plan.nodes.items, key, .second) orelse continue;
                    const id = try self.allocNode(.{ .split = .{
                        .axis = split.axis,
                        .ratio_bps = clampRatio(split.ratio),
                        .first = first,
                        .second = second,
                    } });
                    plan.nodes.items[index].live = id;
                    if (parent_key == 0) {
                        const ws = self.workspaceIndex(ws_id).?;
                        self.workspaces.items[ws].root = id;
                        if (self.firstPane(id)) |pane| self.workspaces.items[ws].focused_pane = pane;
                    }
                    left -= 1;
                    progressed = true;
                },
            }
        }
        if (!progressed) return error.BadImage;
    }
    if (self.workspaceIndex(plan.focus)) |index| self.focused_workspace = index;
}

fn childLive(nodes: []const LayoutNode, parent_key: u32, slot: LayoutSlot) ?NodeId {
    for (nodes) |node| {
        if (node.parent_key == parent_key and node.slot == slot and node.live != 0) return node.live;
    }
    return null;
}

fn liveByKey(nodes: []const LayoutNode, key: u32) NodeId {
    for (nodes) |node| if (node.key == key) return node.live;
    return 0;
}

fn linkPlanPanes(plan: *LayoutPlan) void {
    var index: usize = 0;
    while (index < plan.rows.items.len) : (index += 1) {
        const key = plan.rows.items[index].pane_key;
        if (key == 0) continue;
        plan.rows.items[index].pane_live = liveByKey(plan.nodes.items, key);
    }
}

fn matchRow(self: *const Session, title: []const u8, parent: ?WindowId) ?usize {
    const plan = &(self.plan orelse return null);
    for (plan.rows.items, 0..) |row, index| {
        if (row.used) continue;
        if (!std.mem.eql(u8, row.title, title)) continue;
        if (parent) |owner| {
            const parent_index = row.parent_row orelse continue;
            if (parent_index >= plan.rows.items.len) continue;
            const parent_row = plan.rows.items[parent_index];
            const owner_window = self.at(owner) orelse continue;
            if (!std.mem.eql(u8, parent_row.title, owner_window.title)) continue;
            if (parent_row.placed) |placed| if (placed != owner) continue;
        } else if (row.parent_row != null) {
            continue;
        }
        return index;
    }
    return null;
}

fn planPane(self: *const Session, key: u32) ?NodeId {
    if (key == 0) return null;
    const plan = &(self.plan orelse return null);
    const live = liveByKey(plan.nodes.items, key);
    if (live == 0 or live >= self.nodes.items.len) return null;
    const held = self.nodes.items[live] orelse return null;
    if (held != .pane) return null;
    return live;
}

fn placeSaved(self: *Session, id: WindowId, title: []const u8, parent: ?WindowId) !bool {
    const index = matchRow(self, title, parent) orelse return false;
    const row = self.plan.?.rows.items[index];
    if (parent) |owner| {
        const ws = try self.ensureWorkspace(row.workspace);
        self.focused_workspace = ws;
        self.adoptDialog(id, owner);
        if (row.place) |rect| self.atMut(id).place = rect;
        self.atMut(id).collapsed = row.collapsed;
        if (row.output) |output| self.atMut(id).output = output;
    } else if (row.floating) {
        const ws = try self.ensureWorkspace(row.workspace);
        self.focused_workspace = ws;
        self.adoptFloat(id);
        if (row.place) |rect| self.atMut(id).place = rect;
        self.atMut(id).collapsed = row.collapsed;
        self.atMut(id).output = row.output;
    } else if (planPane(self, row.pane_key)) |pane| {
        try self.insertTab(pane, id, row.edge, row.index);
        self.atMut(id).output = row.output;
    } else return false;
    self.atMut(id).pinned = row.pinned;
    self.atMut(id).home = row.home;
    self.atMut(id).flyout = row.flyout;
    self.atMut(id).chrome_edge = row.chrome;
    if (row.place) |rect| self.atMut(id).place = rect;
    self.atMut(id).float_docked = row.float_docked and self.at(id).?.pane != null;
    if (row.icon) |path| {
        const copy = try self.gpa.dupe(u8, path);
        const window = self.atMut(id);
        if (window.icon_image) |old| self.gpa.free(old);
        window.icon_image = copy;
    }
    if (row.maximize) {
        const ws_index = self.workspaceIndex(self.at(id).?.workspace).?;
        self.workspaces.items[ws_index].maximized = id;
    }
    self.plan.?.rows.items[index].used = true;
    self.plan.?.rows.items[index].placed = id;
    return true;
}

fn writeLayoutFile(self: *Session, writer: *std.Io.Writer) !void {
    try writer.print("rule {s}\n", .{@tagName(self.rule)});
    try writer.print("toward {s}\n", .{@tagName(self.split_toward)});
    try writer.print("focus {d}\n", .{self.workspaces.items[self.focused_workspace].id});
    for (self.workspaces.items) |ws| try writer.print("workspace {d}\n", .{ws.id});

    const key_of = try self.gpa.alloc(u32, self.nodes.items.len);
    defer self.gpa.free(key_of);
    @memset(key_of, 0);
    var next_key: u32 = 0;
    for (self.workspaces.items) |ws| {
        if (ws.root) |root| assignKeys(self, key_of, &next_key, root);
    }
    for (self.workspaces.items) |ws| {
        if (ws.root) |root| try writeStoredNode(self, writer, key_of, root, ws.id, 0, .root);
    }

    var rows: std.ArrayList(StoredRow) = .empty;
    defer rows.deinit(self.gpa);
    for (self.workspaces.items) |ws| {
        if (ws.root) |root| try collectTreeRows(self, &rows, key_of, root);
    }
    for (self.windows.items) |window| {
        if (window.pane != null or window.parent != null) continue;
        try rows.append(self.gpa, storedFromWindow(self, window, 0, window.chrome_edge, 0));
    }
    for (self.windows.items) |window| {
        if (window.parent == null) continue;
        try rows.append(self.gpa, storedFromWindow(self, window, 0, window.chrome_edge, 0));
    }
    try appendUnusedRows(self, &rows, key_of);
    resolveParents(rows.items);
    for (rows.items) |row| try writeStoredRow(writer, row);
}

fn assignKeys(self: *const Session, key_of: []u32, next_key: *u32, id: NodeId) void {
    if (id == 0 or id >= key_of.len or key_of[id] != 0) return;
    const node = self.nodes.items[id] orelse return;
    next_key.* += 1;
    key_of[id] = next_key.*;
    switch (node) {
        .pane => {},
        .split => |split| {
            assignKeys(self, key_of, next_key, split.first);
            assignKeys(self, key_of, next_key, split.second);
        },
    }
}

fn writeStoredNode(
    self: *const Session,
    writer: *std.Io.Writer,
    key_of: []const u32,
    id: NodeId,
    ws: WorkspaceId,
    parent_key: u32,
    slot: LayoutSlot,
) !void {
    const node = self.nodes.items[id] orelse return;
    const key = key_of[id];
    switch (node) {
        .split => |split| {
            try writer.print("split {d} {d} {s} {d} {d} {s}\n", .{
                key, ws, @tagName(split.axis), split.ratio_bps, parent_key, @tagName(slot),
            });
            try writeStoredNode(self, writer, key_of, split.first, ws, key, .first);
            try writeStoredNode(self, writer, key_of, split.second, ws, key, .second);
        },
        .pane => |pane| {
            try writer.print("pane {d} {d} {d} {s} {d} {s} {d}\n", .{
                key, ws, parent_key, @tagName(slot), @intFromBool(pane.collapsed), @tagName(pane.preferred), @intFromBool(pane.dock),
            });
        },
    }
}

fn collectTreeRows(self: *const Session, rows: *std.ArrayList(StoredRow), key_of: []const u32, id: NodeId) !void {
    const node = self.nodes.items[id] orelse return;
    switch (node) {
        .split => |split| {
            try collectTreeRows(self, rows, key_of, split.first);
            try collectTreeRows(self, rows, key_of, split.second);
        },
        .pane => |pane| {
            for (pane.bars, 0..) |bar, slot| {
                for (bar.items, 0..) |wid, index| {
                    const window = self.at(wid) orelse continue;
                    try rows.append(self.gpa, storedFromWindow(self, window, key_of[id], slotEdge(slot), index));
                }
            }
        },
    }
}

fn storedFromWindow(self: *const Session, window: Window, pane_key: u32, edge: TabEdge, index: usize) StoredRow {
    var plan_index: ?usize = null;
    if (self.plan) |plan| {
        for (plan.rows.items, 0..) |row, i| {
            if (row.placed != null and row.placed.? == window.id) plan_index = i;
        }
    }
    const maximized = if (self.workspaceIndex(window.workspace)) |ws|
        self.workspaces.items[ws].maximized == window.id
    else
        false;
    return .{
        .workspace = window.workspace,
        .output = window.output,
        .pinned = window.pinned,
        .collapsed = window.collapsed,
        .flyout = window.flyout,
        .home = window.home,
        .floating = window.pane == null,
        .float_docked = window.float_docked,
        .edge = edge,
        .index = index,
        .pane_key = if (window.pane == null) 0 else pane_key,
        .place = window.place,
        .chrome = window.chrome_edge,
        .maximize = maximized,
        .icon = window.icon_image,
        .title = window.title,
        .window = window.id,
        .plan_index = plan_index,
        .parent_window = window.parent,
    };
}

fn appendUnusedRows(self: *const Session, rows: *std.ArrayList(StoredRow), key_of: []const u32) !void {
    const plan = &(self.plan orelse return);
    for (plan.rows.items, 0..) |row, index| {
        if (row.used) continue;
        var pane_key: u32 = 0;
        if (row.pane_live != 0 and row.pane_live < key_of.len and self.nodes.items[row.pane_live] != null) {
            pane_key = key_of[row.pane_live];
        }
        const dialog = row.parent_row != null;
        if (!row.floating and !dialog and pane_key == 0) continue;
        try rows.append(self.gpa, .{
            .workspace = row.workspace,
            .output = row.output,
            .pinned = row.pinned,
            .collapsed = row.collapsed,
            .flyout = row.flyout,
            .home = row.home,
            .floating = row.floating,
            .float_docked = row.float_docked,
            .edge = row.edge,
            .index = row.index,
            .pane_key = pane_key,
            .place = row.place,
            .chrome = row.chrome,
            .maximize = row.maximize,
            .icon = row.icon,
            .title = row.title,
            .plan_index = index,
            .parent_plan = row.parent_row,
        });
    }
}

fn resolveParents(rows: []StoredRow) void {
    var index: usize = 0;
    while (index < rows.len) : (index += 1) {
        const parent_window = rows[index].parent_window;
        const parent_plan = rows[index].parent_plan;
        var found: ?usize = null;
        if (parent_window) |parent| {
            for (rows, 0..) |other, other_index| {
                if (other.window != null and other.window.? == parent) {
                    found = other_index;
                    break;
                }
            }
        } else if (parent_plan) |parent| {
            for (rows, 0..) |other, other_index| {
                if (other.plan_index != null and other.plan_index.? == parent) {
                    found = other_index;
                    break;
                }
            }
        }
        rows[index].parent = found;
    }
}

fn writeStoredRow(writer: *std.Io.Writer, row: StoredRow) !void {
    try writer.print("row {d} ", .{row.workspace});
    if (row.output) |id| try writer.print("{d} ", .{id}) else try writer.writeAll("none ");
    try writer.print("{d} {d} {d} ", .{
        @intFromBool(row.pinned),
        @intFromBool(row.collapsed),
        @intFromBool(row.flyout),
    });
    if (row.home) |id| try writer.print("{d} ", .{id}) else try writer.writeAll("none ");
    try writer.print("{d} {s} {d} ", .{ @intFromBool(row.floating), @tagName(row.edge), row.index });
    if (row.pane_key == 0) try writer.writeAll("none ") else try writer.print("{d} ", .{row.pane_key});
    if (row.parent) |index| try writer.print("{d} ", .{index}) else try writer.writeAll("none ");
    if (row.place) |rect| {
        try writer.print("{d} {d} {d} {d} ", .{ rect.x, rect.y, rect.width, rect.height });
    } else {
        try writer.writeAll("none ");
    }
    try writer.print("{s} {d} {d}", .{ @tagName(row.chrome), @intFromBool(row.maximize), @intFromBool(row.float_docked) });
    if (row.icon) |path| {
        try writer.writeAll(" icon ");
        try writeLayoutTitle(writer, path);
    } else {
        try writer.writeAll(" icon none");
    }
    try writer.writeAll(" title ");
    try writeLayoutTitle(writer, row.title);
    try writer.writeByte('\n');
}

fn writeLayoutTitle(writer: *std.Io.Writer, title: []const u8) !void {
    for (title) |byte| {
        if (byte == '\n' or byte == '\r') try writer.writeByte(' ') else try writer.writeByte(byte);
    }
}

fn parseLayout(gpa: std.mem.Allocator, text: []const u8) !LayoutPlan {
    var plan = LayoutPlan{};
    errdefer plan.deinit(gpa);
    var start: usize = 0;
    while (start < text.len) {
        const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[start..end], " \t\r");
        start = if (end < text.len) end + 1 else text.len;
        if (line.len == 0) continue;
        try parseLayoutLine(gpa, &plan, line);
    }
    for (plan.rows.items, 0..) |row, index| {
        if (row.parent_row) |parent| {
            if (parent >= plan.rows.items.len or parent == index) return error.BadImage;
        }
    }
    return plan;
}

fn parseLayoutLine(gpa: std.mem.Allocator, plan: *LayoutPlan, line: []const u8) !void {
    if (std.mem.startsWith(u8, line, "row ")) return parseLayoutRow(gpa, plan, line);
    var tokens: [8][]const u8 = undefined;
    var n: usize = 0;
    var parts = std.mem.tokenizeScalar(u8, line, ' ');
    while (parts.next()) |part| {
        if (n >= tokens.len) return error.BadImage;
        tokens[n] = part;
        n += 1;
    }
    if (n == 0) return;
    if (std.mem.eql(u8, tokens[0], "rule")) {
        if (n != 2) return error.BadImage;
        plan.rule = parseRule(tokens[1]) orelse return error.BadImage;
        plan.saw_rule = true;
    } else if (std.mem.eql(u8, tokens[0], "toward")) {
        if (n != 2) return error.BadImage;
        plan.toward = parseToward(tokens[1]) orelse return error.BadImage;
        plan.saw_toward = true;
    } else if (std.mem.eql(u8, tokens[0], "focus")) {
        if (n != 2) return error.BadImage;
        plan.focus = try parseU32(tokens[1]);
    } else if (std.mem.eql(u8, tokens[0], "workspace")) {
        if (n != 2) return error.BadImage;
        try rememberWorkspace(gpa, plan, try parseU32(tokens[1]));
    } else if (std.mem.eql(u8, tokens[0], "split")) {
        if (n != 7) return error.BadImage;
        try appendLayoutNode(gpa, plan, .{
            .key = try parseKey(tokens[1]),
            .workspace = try parseU32(tokens[2]),
            .parent_key = try parseU32(tokens[5]),
            .slot = parseSlot(tokens[6]) orelse return error.BadImage,
            .kind = .{ .split = .{
                .axis = parseAxis(tokens[3]) orelse return error.BadImage,
                .ratio = try parseU16(tokens[4]),
            } },
        });
    } else if (std.mem.eql(u8, tokens[0], "pane")) {
        if (n != 7 and n != 8) return error.BadImage;
        const dock = if (n == 8) try parseBool01(tokens[7]) else false;
        try appendLayoutNode(gpa, plan, .{
            .key = try parseKey(tokens[1]),
            .workspace = try parseU32(tokens[2]),
            .parent_key = try parseU32(tokens[3]),
            .slot = parseSlot(tokens[4]) orelse return error.BadImage,
            .kind = .{ .pane = .{
                .collapsed = try parseBool01(tokens[5]),
                .preferred = parseEdgeName(tokens[6]) orelse return error.BadImage,
                .dock = dock,
            } },
        });
    } else return error.BadImage;
}

fn parseLayoutRow(gpa: std.mem.Allocator, plan: *LayoutPlan, line: []const u8) !void {
    const mark = " title ";
    const at = std.mem.indexOf(u8, line, mark) orelse return error.BadImage;
    const title = line[at + mark.len ..];
    if (title.len == 0) return error.BadImage;
    var head = line[0..at];
    var icon_text: ?[]const u8 = null;
    const icon_mark = " icon ";
    if (std.mem.lastIndexOf(u8, head, icon_mark)) |icon_at| {
        const path = head[icon_at + icon_mark.len ..];
        head = head[0..icon_at];
        if (path.len != 0 and !std.mem.eql(u8, path, "none")) icon_text = path;
    }
    var tokens: [20][]const u8 = undefined;
    var n: usize = 0;
    var parts = std.mem.tokenizeScalar(u8, head, ' ');
    while (parts.next()) |part| {
        if (n >= tokens.len) return error.BadImage;
        tokens[n] = part;
        n += 1;
    }
    if (n < 15 or !std.mem.eql(u8, tokens[0], "row")) return error.BadImage;
    var cursor: usize = 12;
    var place: ?Rect = null;
    if (std.mem.eql(u8, tokens[12], "none")) {
        cursor = 13;
    } else {
        if (n < 18) return error.BadImage;
        place = .{
            .x = try parseI32(tokens[12]),
            .y = try parseI32(tokens[13]),
            .width = try parseU32(tokens[14]),
            .height = try parseU32(tokens[15]),
        };
        cursor = 16;
    }
    var parked = false;
    if (cursor + 2 == n) {
        // Older layout files stop at the chrome edge and the maximize bit.
    } else if (cursor + 3 == n) {
        parked = try parseBool01(tokens[cursor + 2]);
    } else return error.BadImage;
    const chrome = parseEdgeName(tokens[cursor]) orelse return error.BadImage;
    const maximize = try parseBool01(tokens[cursor + 1]);
    const copy = try gpa.dupe(u8, title);
    errdefer gpa.free(copy);
    const icon_copy: ?[]u8 = if (icon_text) |path| try gpa.dupe(u8, path) else null;
    errdefer if (icon_copy) |path| gpa.free(path);
    const pane_key: u32 = if (std.mem.eql(u8, tokens[10], "none")) 0 else try parseKey(tokens[10]);
    const parent_row: ?usize = if (std.mem.eql(u8, tokens[11], "none")) null else try parseUsize(tokens[11]);
    try plan.rows.append(gpa, .{
        .title = copy,
        .icon = icon_copy,
        .workspace = try parseU32(tokens[1]),
        .output = try parseOptionalU32(tokens[2]),
        .pinned = try parseBool01(tokens[3]),
        .collapsed = try parseBool01(tokens[4]),
        .flyout = try parseBool01(tokens[5]),
        .home = try parseOptionalU32(tokens[6]),
        .floating = try parseBool01(tokens[7]),
        .edge = parseEdgeName(tokens[8]) orelse return error.BadImage,
        .index = try parseUsize(tokens[9]),
        .pane_key = pane_key,
        .parent_row = parent_row,
        .place = place,
        .chrome = chrome,
        .maximize = maximize,
        .float_docked = parked,
    });
}

fn rememberWorkspace(gpa: std.mem.Allocator, plan: *LayoutPlan, id: WorkspaceId) !void {
    for (plan.desks.items) |have| if (have == id) return;
    try plan.desks.append(gpa, id);
}

fn appendLayoutNode(gpa: std.mem.Allocator, plan: *LayoutPlan, node: LayoutNode) !void {
    for (plan.nodes.items) |have| if (have.key == node.key) return error.BadImage;
    if ((node.parent_key == 0) != (node.slot == .root)) return error.BadImage;
    if (node.parent_key == 0) {
        for (plan.nodes.items) |have| {
            if (have.workspace == node.workspace and have.parent_key == 0) return error.BadImage;
        }
    }
    try plan.nodes.append(gpa, node);
}

fn parseU32(text: []const u8) !u32 {
    return std.fmt.parseInt(u32, text, 10) catch return error.BadImage;
}

fn parseU16(text: []const u8) !u16 {
    return std.fmt.parseInt(u16, text, 10) catch return error.BadImage;
}

fn parseI32(text: []const u8) !i32 {
    return std.fmt.parseInt(i32, text, 10) catch return error.BadImage;
}

fn parseUsize(text: []const u8) !usize {
    return std.fmt.parseInt(usize, text, 10) catch return error.BadImage;
}

fn parseKey(text: []const u8) !u32 {
    const key = try parseU32(text);
    if (key == 0) return error.BadImage;
    return key;
}

fn parseOptionalU32(text: []const u8) !?u32 {
    if (std.mem.eql(u8, text, "none")) return null;
    return try parseU32(text);
}

fn parseBool01(text: []const u8) !bool {
    if (std.mem.eql(u8, text, "0")) return false;
    if (std.mem.eql(u8, text, "1")) return true;
    return error.BadImage;
}

fn parseEdgeName(text: []const u8) ?TabEdge {
    if (std.mem.eql(u8, text, "top")) return .top;
    if (std.mem.eql(u8, text, "bottom")) return .bottom;
    if (std.mem.eql(u8, text, "left")) return .left;
    if (std.mem.eql(u8, text, "right")) return .right;
    return null;
}

fn parseRule(text: []const u8) ?NewWindowRule {
    if (std.mem.eql(u8, text, "tab")) return .tab;
    if (std.mem.eql(u8, text, "split")) return .split;
    if (std.mem.eql(u8, text, "float")) return .float;
    return null;
}

fn parseToward(text: []const u8) ?SplitToward {
    if (std.mem.eql(u8, text, "left")) return .left;
    if (std.mem.eql(u8, text, "right")) return .right;
    if (std.mem.eql(u8, text, "above")) return .above;
    if (std.mem.eql(u8, text, "below")) return .below;
    return null;
}

fn parseAxis(text: []const u8) ?SplitAxis {
    if (std.mem.eql(u8, text, "horizontal")) return .horizontal;
    if (std.mem.eql(u8, text, "vertical")) return .vertical;
    return null;
}

fn parseSlot(text: []const u8) ?LayoutSlot {
    if (std.mem.eql(u8, text, "root")) return .root;
    if (std.mem.eql(u8, text, "first")) return .first;
    if (std.mem.eql(u8, text, "second")) return .second;
    return null;
}

fn configRootFromEnv(gpa: std.mem.Allocator) ![]u8 {
    const text = readWhole(gpa, "/proc/self/environ") catch return error.NoConfig;
    defer gpa.free(text);
    const config = envIn(text, "XDG_CONFIG_HOME");
    if (config.len > 0) return std.fmt.allocPrint(gpa, "{s}/river-panels", .{config});
    const home = envIn(text, "HOME");
    if (home.len == 0) return error.NoConfig;
    return std.fmt.allocPrint(gpa, "{s}/.config/river-panels", .{home});
}

fn hashPassphrase(gpa: std.mem.Allocator, phrase: []const u8) ![]u8 {
    var salt: [16]u8 = undefined;
    try readRandom(&salt);
    var digest: [32]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(&salt);
    hasher.update(phrase);
    hasher.final(&digest);
    const text = try gpa.alloc(u8, 32 + 1 + 64);
    errdefer gpa.free(text);
    writeHex(text[0..32], &salt);
    text[32] = ' ';
    writeHex(text[33..97], &digest);
    return text;
}

fn passphraseMatches(stored: []const u8, phrase: []const u8) bool {
    if (stored.len != 97 or stored[32] != ' ') return false;
    var salt: [16]u8 = undefined;
    var expect: [32]u8 = undefined;
    if (!readHex(stored[0..32], &salt)) return false;
    if (!readHex(stored[33..97], &expect)) return false;
    var digest: [32]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(&salt);
    hasher.update(phrase);
    hasher.final(&digest);
    var diff: u8 = 0;
    for (digest, expect) |got, want| diff |= got ^ want;
    return diff == 0;
}

fn writeHex(out: []u8, bytes: []const u8) void {
    const digits = "0123456789abcdef";
    for (bytes, 0..) |byte, index| {
        out[index * 2] = digits[byte >> 4];
        out[index * 2 + 1] = digits[byte & 0x0f];
    }
}

fn readHex(text: []const u8, out: []u8) bool {
    if (text.len != out.len * 2) return false;
    for (out, 0..) |*slot, index| {
        const hi = hexDigit(text[index * 2]) orelse return false;
        const lo = hexDigit(text[index * 2 + 1]) orelse return false;
        slot.* = (hi << 4) | lo;
    }
    return true;
}

fn hexDigit(byte: u8) ?u8 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        'A'...'F' => byte - 'A' + 10,
        else => null,
    };
}

fn readRandom(buf: []u8) !void {
    const linux = std.os.linux;
    const opened = linux.open("/dev/urandom", .{}, 0);
    if (linux.errno(opened) != .SUCCESS) return error.NoConfig;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    var filled: usize = 0;
    while (filled < buf.len) {
        const n = linux.read(fd, buf[filled..].ptr, buf.len - filled);
        if (linux.errno(n) != .SUCCESS or n == 0) return error.NoConfig;
        filled += n;
    }
}

fn envIn(text: []const u8, name: []const u8) []const u8 {
    var start: usize = 0;
    while (start < text.len) {
        const end = std.mem.indexOfScalarPos(u8, text, start, 0) orelse text.len;
        const entry = text[start..end];
        start = if (end < text.len) end + 1 else text.len;
        if (entry.len > name.len and std.mem.startsWith(u8, entry, name) and entry[name.len] == '=') {
            return entry[name.len + 1 ..];
        }
    }
    return "";
}

fn loadFace(gpa: std.mem.Allocator, path: []const u8) !Face {
    const bytes = readWhole(gpa, path) catch return error.BadFont;
    defer gpa.free(bytes);
    if (outline.isOutline(bytes)) return .{ .outline = try outline.load(gpa, bytes) };
    return .{ .bdf = parseBdf(gpa, bytes) catch return error.BadFont };
}

fn parseBdf(gpa: std.mem.Allocator, text: []const u8) !BdfFont {
    var glyphs: std.ArrayList(BdfGlyph) = .empty;
    errdefer {
        for (glyphs.items) |glyph| gpa.free(glyph.bits);
        glyphs.deinit(gpa);
    }
    var saw_start = false;
    var saw_end = false;
    var cursor: usize = 0;
    while (cursor < text.len and !saw_end) {
        const row = nextBdfLine(text, &cursor);
        if (row.len == 0) continue;
        if (!saw_start) {
            if (std.mem.startsWith(u8, row, "STARTFONT")) saw_start = true;
            continue;
        }
        if (std.mem.startsWith(u8, row, "STARTCHAR")) {
            if (glyphs.items.len == 256) return error.BadFont;
            if (try parseBdfChar(gpa, text, &cursor)) |glyph| try glyphs.append(gpa, glyph);
        } else if (std.mem.eql(u8, row, "ENDFONT")) {
            saw_end = true;
        }
    }
    if (!saw_start or !saw_end) return error.BadFont;
    return .{ .glyphs = try glyphs.toOwnedSlice(gpa) };
}

fn parseBdfChar(gpa: std.mem.Allocator, text: []const u8, cursor: *usize) !?BdfGlyph {
    var encoding: ?i32 = null;
    var width: ?u32 = null;
    var height: ?u32 = null;
    var rows: std.ArrayList(u8) = .empty;
    errdefer rows.deinit(gpa);
    var in_bitmap = false;
    while (cursor.* < text.len) {
        const row = nextBdfLine(text, cursor);
        if (row.len == 0) continue;
        if (std.mem.eql(u8, row, "ENDCHAR")) {
            const code = encoding orelse return error.BadFont;
            const w = width orelse return error.BadFont;
            const h = height orelse return error.BadFont;
            if (w == 0 or h == 0 or w > 64 or h > 64) return error.BadFont;
            const stride = (w + 7) / 8;
            if (rows.items.len != stride * h) return error.BadFont;
            if (code < 0 or code > 255) {
                rows.deinit(gpa);
                return null;
            }
            return .{
                .code = @intCast(code),
                .width = w,
                .height = h,
                .bits = try rows.toOwnedSlice(gpa),
            };
        }
        if (in_bitmap) {
            const w = width orelse return error.BadFont;
            try appendBdfRow(gpa, &rows, row, (w + 7) / 8);
            continue;
        }
        if (std.mem.startsWith(u8, row, "ENCODING ")) {
            encoding = std.fmt.parseInt(i32, std.mem.trim(u8, row["ENCODING ".len..], " "), 10) catch return error.BadFont;
        } else if (std.mem.startsWith(u8, row, "BBX ")) {
            var parts = std.mem.tokenizeScalar(u8, row["BBX ".len..], ' ');
            const w = std.fmt.parseInt(u32, parts.next() orelse return error.BadFont, 10) catch return error.BadFont;
            const h = std.fmt.parseInt(u32, parts.next() orelse return error.BadFont, 10) catch return error.BadFont;
            width = w;
            height = h;
        } else if (std.mem.eql(u8, row, "BITMAP")) {
            if (width == null or height == null) return error.BadFont;
            in_bitmap = true;
        }
    }
    return error.BadFont;
}

fn appendBdfRow(gpa: std.mem.Allocator, rows: *std.ArrayList(u8), text: []const u8, stride: u32) !void {
    if (text.len < stride * 2 or text.len % 2 != 0) return error.BadFont;
    var index: u32 = 0;
    while (index < stride) : (index += 1) {
        const hi = bdfNibble(text[index * 2]) orelse return error.BadFont;
        const lo = bdfNibble(text[index * 2 + 1]) orelse return error.BadFont;
        try rows.append(gpa, @intCast((hi << 4) | lo));
    }
}

fn bdfNibble(byte: u8) ?u8 {
    return switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        'A'...'F' => byte - 'A' + 10,
        else => null,
    };
}

fn nextBdfLine(text: []const u8, cursor: *usize) []const u8 {
    const at = cursor.*;
    var end = at;
    while (end < text.len and text[end] != '\n') : (end += 1) {}
    cursor.* = if (end < text.len) end + 1 else text.len;
    return std.mem.trim(u8, text[at..end], " \t\r");
}

fn readWhole(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const linux = std.os.linux;
    const zpath = try gpa.allocSentinel(u8, path.len, 0);
    defer gpa.free(zpath);
    @memcpy(zpath[0..path.len], path);
    const opened = linux.open(zpath, .{}, 0);
    if (linux.errno(opened) != .SUCCESS) return error.MissingImage;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return error.BadImage;
        if (n == 0) break;
        if (bytes.items.len + n > (8 << 20)) return error.BadImage;
        try bytes.appendSlice(gpa, buf[0..n]);
    }
    return try bytes.toOwnedSlice(gpa);
}

fn writeWhole(path: []const u8, bytes: []const u8) !void {
    try writeFile(path, bytes, 0o644);
}

fn writePrivate(path: []const u8, bytes: []const u8) !void {
    try writeFile(path, bytes, 0o600);
}

fn writeFile(path: []const u8, bytes: []const u8, mode: linuxMode) !void {
    const linux = std.os.linux;
    var zpath: [4096]u8 = undefined;
    if (path.len >= zpath.len) return error.BadImage;
    @memcpy(zpath[0..path.len], path);
    zpath[path.len] = 0;
    const opened = linux.open(zpath[0..path.len :0], .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, mode);
    if (linux.errno(opened) != .SUCCESS) return error.BadImage;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    const n = linux.write(fd, bytes.ptr, bytes.len);
    if (linux.errno(n) != .SUCCESS or n != bytes.len) return error.BadImage;
}

const linuxMode = std.os.linux.mode_t;

fn mkdirParents(path: []const u8) !void {
    const linux = std.os.linux;
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return error.BadImage;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    var index: usize = 1;
    while (index < path.len) : (index += 1) {
        if (buf[index] != '/') continue;
        buf[index] = 0;
        const made = linux.mkdir(buf[0..index :0], 0o755);
        const err = linux.errno(made);
        buf[index] = '/';
        if (err != .SUCCESS and err != .EXIST) return error.BadImage;
    }
}

fn parseRgb(text: []const u8) !u32 {
    if (text.len != 6) return error.BadImage;
    var value: u32 = 0;
    for (text) |byte| {
        const digit: u32 = switch (byte) {
            '0'...'9' => byte - '0',
            'a'...'f' => byte - 'a' + 10,
            'A'...'F' => byte - 'A' + 10,
            else => return error.BadImage,
        };
        value = (value << 4) | digit;
    }
    return 0xFF000000 | value;
}

fn parseCount(text: []const u8, allow_zero: bool) !u32 {
    const n = std.fmt.parseInt(u32, text, 10) catch return error.BadImage;
    if (n == 0 and !allow_zero) return error.BadImage;
    return n;
}

fn countZero(value: ?u32) bool {
    const n = value orelse return false;
    return n == 0;
}

fn hex6(color: u32) [6]u8 {
    const digits = "0123456789ABCDEF";
    var buf: [6]u8 = undefined;
    var value = color & 0xFFFFFF;
    var index: usize = 6;
    while (index > 0) {
        index -= 1;
        buf[index] = digits[value & 0xF];
        value >>= 4;
    }
    return buf;
}

fn splitRects(split: Split, rect: Rect, first_fixed: ?u32, second_fixed: ?u32) [2]Rect {
    switch (split.axis) {
        .horizontal => {
            const widths = spans(rect.width, split.ratio_bps, first_fixed, second_fixed);
            return .{
                .{ .x = rect.x, .y = rect.y, .width = widths[0], .height = rect.height },
                .{
                    .x = rect.x + @as(i32, @intCast(widths[0])),
                    .y = rect.y,
                    .width = widths[1],
                    .height = rect.height,
                },
            };
        },
        .vertical => {
            const heights = spans(rect.height, split.ratio_bps, first_fixed, second_fixed);
            return .{
                .{ .x = rect.x, .y = rect.y, .width = rect.width, .height = heights[0] },
                .{
                    .x = rect.x,
                    .y = rect.y + @as(i32, @intCast(heights[0])),
                    .width = rect.width,
                    .height = heights[1],
                },
            };
        },
    }
}

fn spans(total: u32, ratio_bps: u16, first_fixed: ?u32, second_fixed: ?u32) [2]u32 {
    if (first_fixed) |first| {
        const used = @min(first, total);
        if (second_fixed) |second| {
            return .{ used, @min(second, total - used) };
        }
        return .{ used, total - used };
    }
    if (second_fixed) |second| {
        const used = @min(second, total);
        return .{ total - used, used };
    }
    const first: u32 = @intCast((@as(u64, total) * ratio_bps) / 10000);
    return .{ first, total - first };
}

fn parentRect(placements: []const Placement, id: WindowId) ?Rect {
    for (placements) |item| if (item.window == id) return item.rect;
    return null;
}

fn center(area: Rect, want_w: u32, want_h: u32) Rect {
    const width = @min(want_w, area.width);
    const height = @min(want_h, area.height);
    return .{
        .x = area.x + @as(i32, @intCast((area.width - width) / 2)),
        .y = area.y + @as(i32, @intCast((area.height - height) / 2)),
        .width = width,
        .height = height,
    };
}

fn clampRect(rect: Rect, output: Rect) Rect {
    const width = @min(rect.width, output.width);
    const height = @min(rect.height, output.height);
    return .{ .x = rect.x, .y = rect.y, .width = width, .height = height };
}

fn fitRect(rect: Rect, bounds: Rect) Rect {
    const width = @min(rect.width, bounds.width);
    const height = @min(rect.height, bounds.height);
    var x = rect.x;
    var y = rect.y;
    if (x < bounds.x) x = bounds.x;
    if (y < bounds.y) y = bounds.y;
    if (bounds.width > 0) {
        const limit = bounds.x + @as(i32, @intCast(bounds.width - width));
        if (x > limit) x = limit;
    }
    if (bounds.height > 0) {
        const limit = bounds.y + @as(i32, @intCast(bounds.height - height));
        if (y > limit) y = limit;
    }
    return .{ .x = x, .y = y, .width = width, .height = height };
}

const screen = Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

test "rubberband grows from the edge strip to a half-pane split" {
    try std.testing.expectEqual(Rect{ .x = 400, .y = 0, .width = 400, .height = 600 }, rubberbandSplit(screen, .right));
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 400, .height = 600 }, rubberbandSplit(screen, .left));
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 800, .height = 300 }, rubberbandSplit(screen, .above));
    try std.testing.expectEqual(Rect{ .x = 0, .y = 300, .width = 800, .height = 300 }, rubberbandSplit(screen, .below));

    try std.testing.expectEqual(@as(u16, 0), rubberbandProgress(28, 28));
    try std.testing.expectEqual(@as(u16, 10_000), rubberbandProgress(0, 28));
    try std.testing.expectEqual(@as(u16, 5_000), rubberbandProgress(14, 28));

    const thin = rubberbandRect(screen, .right, 0);
    try std.testing.expectEqual(@as(u32, 8), thin.width);
    try std.testing.expectEqual(@as(i32, 792), thin.x);
    const mid = rubberbandRect(screen, .right, 5_000);
    try std.testing.expect(mid.width > thin.width);
    try std.testing.expect(mid.width < 400);
    try std.testing.expectEqual(rubberbandSplit(screen, .right), rubberbandRect(screen, .right, 10_000));
}

fn fresh() !Session {
    return Session.init(std.testing.allocator);
}

fn titled(session: *Session, title: []const u8) WindowId {
    return session.findTitle(title).?;
}

test "focusing a tab leaves its slot and shows that window across the content" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    var before = try session.arrange(screen, session.gpa);
    const first = before.frame(1).?.tabs[0];
    const second = before.frame(1).?.tabs[1];
    const content = before.frame(1).?.content;
    before.deinit();

    try session.apply(.{ .focus = .{ .id = second } });
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const frame = arranged.frame(1).?;
    try std.testing.expectEqual(@as(usize, 2), frame.tabs.len);
    try std.testing.expectEqual(first, frame.tabs[0]);
    try std.testing.expectEqual(second, frame.tabs[1]);
    try std.testing.expectEqual(second, frame.selected.?);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, content);
    try std.testing.expectEqual(content, frame.content);
    const shown = arranged.placement(second).?;
    const hidden = arranged.placement(first).?;
    try std.testing.expect(shown.visible);
    try std.testing.expect(!hidden.visible);
    try std.testing.expectEqual(frame.content, shown.rect);
    try std.testing.expectEqual(frame.content, hidden.rect);
}

test "a flyout hangs from its slot and dock fills the pane again" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const firefox = titled(&session, "Firefox");
    const terminal = titled(&session, "Terminal");
    try session.apply(.{ .flyout = .{ .title = "Firefox" } });

    var flown = try session.arrange(screen, session.gpa);
    defer flown.deinit();
    const frame = flown.frame(1).?;
    const content = Rect{ .x = 0, .y = 28, .width = 800, .height = 572 };
    try std.testing.expectEqual(@as(usize, 1), flown.frames.len);
    try std.testing.expectEqual(@as(usize, 2), frame.tabs.len);
    try std.testing.expectEqual(firefox, frame.tabs[0]);
    try std.testing.expectEqual(terminal, frame.tabs[1]);
    try std.testing.expectEqual(content, frame.content);
    try std.testing.expectEqual(firefox, frame.selected.?);
    const over = flown.placement(firefox).?;
    const under = flown.placement(terminal).?;
    try std.testing.expect(over.visible);
    try std.testing.expect(under.visible);
    try std.testing.expect(!over.floating);
    try std.testing.expect(!under.floating);
    try std.testing.expect(over.z > under.z);
    try std.testing.expectEqual(content, under.rect);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 400, .height = 286 }, over.rect);
    try std.testing.expect(over.rect.width < content.width);
    try std.testing.expect(over.rect.height < content.height);

    try session.apply(.{ .dock = .{ .title = "Firefox" } });
    var docked = try session.arrange(screen, session.gpa);
    defer docked.deinit();
    const back = docked.frame(1).?;
    try std.testing.expectEqual(firefox, back.tabs[0]);
    try std.testing.expectEqual(terminal, back.tabs[1]);
    try std.testing.expectEqual(firefox, back.selected.?);
    try std.testing.expect(docked.placement(firefox).?.visible);
    try std.testing.expect(!docked.placement(terminal).?.visible);
    try std.testing.expectEqual(content, docked.placement(firefox).?.rect);
    try std.testing.expect(!docked.placement(firefox).?.floating);

    try session.apply(.{ .flyout = .{ .title = "Firefox" } });
    try session.apply(.{ .place = .{
        .target = .{ .title = "Firefox" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    var lifted = try session.arrange(screen, session.gpa);
    defer lifted.deinit();
    try std.testing.expect(lifted.placement(firefox).?.floating);
    try std.testing.expectEqual(@as(usize, 1), lifted.frame(1).?.tabs.len);
    try std.testing.expectEqual(terminal, lifted.frame(1).?.tabs[0]);
    try std.testing.expect(lifted.placement(terminal).?.visible);
    try std.testing.expectEqual(content, lifted.placement(terminal).?.rect);
}

test "new windows tab into the focused pane and hide the other tab" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try std.testing.expectEqual(@as(usize, 2), session.tabCount(1));
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    try std.testing.expect(!firefox.visible);
    try std.testing.expect(terminal.visible);
    try std.testing.expectEqual(firefox.rect, terminal.rect);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, terminal.rect);
    const frame = arranged.frame(1).?;
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 800, .height = 28 }, frame.bar);
}

test "split rule puts the next window in a sibling pane" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    try std.testing.expect(firefox.visible);
    try std.testing.expect(terminal.visible);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 400, .height = 572 }, firefox.rect);
    try std.testing.expectEqual(Rect{ .x = 400, .y = 28, .width = 400, .height = 572 }, terminal.rect);
}

test "a parentless float keeps its own bar and the tiled bar" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const outer = Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    try session.apply(.{ .place = .{ .target = .{ .title = "Terminal" }, .rect = outer } });

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const tiled = arranged.frame(1).?;
    try std.testing.expectEqual(TabEdge.top, tiled.edge);
    try std.testing.expectEqual(@as(usize, 1), tiled.tabs.len);
    try std.testing.expectEqual(titled(&session, "Firefox"), tiled.tabs[0]);

    var floated: ?PaneFrame = null;
    for (arranged.frames) |frame| {
        if (frame.pane == tiled.pane) continue;
        floated = frame;
    }
    const bar = floated orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(TabEdge.top, bar.edge);
    try std.testing.expectEqual(LabelMode.name, bar.label_mode);
    try std.testing.expectEqual(Rect{ .x = 80, .y = 60, .width = 480, .height = 28 }, bar.bar);
    try std.testing.expectEqual(Rect{ .x = 80, .y = 88, .width = 480, .height = 292 }, bar.content);
    try std.testing.expectEqual(@as(usize, 1), bar.tabs.len);
    try std.testing.expectEqual(titled(&session, "Terminal"), bar.tabs[0]);
    const client = arranged.placement(titled(&session, "Terminal")).?;
    try std.testing.expect(client.floating);
    try std.testing.expect(client.visible);
    try std.testing.expectEqual(bar.content, client.rect);
    const stayed = arranged.placement(titled(&session, "Firefox")).?;
    try std.testing.expect(!stayed.floating);
    try std.testing.expectEqual(tiled.content, stayed.rect);

    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    var again = try session.arrange(screen, session.gpa);
    defer again.deinit();
    const save = again.placement(titled(&session, "Save")).?;
    try std.testing.expect(save.floating);
    try std.testing.expectEqual(Rect{ .x = 200, .y = 164, .width = 400, .height = 300 }, save.rect);
    for (again.frames) |frame| {
        for (frame.tabs) |tab| try std.testing.expect(tab != titled(&session, "Save"));
    }
}

test "float rule stays out of the pane tree" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .set_new_window_rule = .float });
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try std.testing.expect(session.workspaces.items[0].root == null);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    try std.testing.expect(firefox.floating);
    try std.testing.expect(firefox.visible);
    try std.testing.expectEqual(Rect{ .x = 80, .y = 88, .width = 480, .height = 292 }, firefox.rect);
    try std.testing.expectEqual(Rect{ .x = 80, .y = 60, .width = 480, .height = 28 }, arranged.frames[0].bar);
}

test "a dialog floats over its parent even when new windows tab" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    try std.testing.expect(session.at(titled(&session, "Save")).?.floating);
    try std.testing.expect(session.at(titled(&session, "Save")).?.pane == null);
    try std.testing.expectEqual(@as(usize, 1), session.tabCount(1));

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const save = arranged.placement(titled(&session, "Save")).?;
    try std.testing.expect(save.floating);
    try std.testing.expect(save.visible);
    try std.testing.expect(save.z > arranged.placement(titled(&session, "Firefox")).?.z);
    // Parent content is 800x572 at y=28. A 400x300 dialog sits in the middle.
    try std.testing.expectEqual(Rect{ .x = 200, .y = 164, .width = 400, .height = 300 }, save.rect);
}

test "tab bars sit on each edge and labels remember their mode" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });

    const edges = [_]TabEdge{ .top, .bottom, .left, .right };
    const bars = [_]Rect{
        .{ .x = 0, .y = 0, .width = 800, .height = 28 },
        .{ .x = 0, .y = 572, .width = 800, .height = 28 },
        .{ .x = 0, .y = 0, .width = 28, .height = 600 },
        .{ .x = 772, .y = 0, .width = 28, .height = 600 },
    };
    const contents = [_]Rect{
        .{ .x = 0, .y = 28, .width = 800, .height = 572 },
        .{ .x = 0, .y = 0, .width = 800, .height = 572 },
        .{ .x = 28, .y = 0, .width = 772, .height = 600 },
        .{ .x = 0, .y = 0, .width = 772, .height = 600 },
    };
    for (edges, bars, contents) |edge, bar, content| {
        try session.apply(.{ .change_edge = edge });
        var arranged = try session.arrange(screen, session.gpa);
        defer arranged.deinit();
        const frame = arranged.frame(1).?;
        try std.testing.expectEqual(edge, frame.edge);
        try std.testing.expectEqual(bar, frame.bar);
        try std.testing.expectEqual(content, frame.content);
    }

    try session.apply(.{ .change_label_mode = .icon });
    try session.apply(.{ .change_label_mode = .vertical_text });
    try session.apply(.{ .change_name_orientation = .vertical });
    try std.testing.expectEqual(LabelMode.vertical_text, session.paneMut(1).label_mode);
    try std.testing.expectEqual(NameOrientation.vertical, session.paneMut(1).name_orientation);
    try session.apply(.{ .change_name_orientation = .horizontal });
    try std.testing.expectEqual(NameOrientation.horizontal, session.paneMut(1).name_orientation);
    try session.apply(.{ .change_label_mode = .name });
    try std.testing.expectEqual(LabelMode.name, session.paneMut(1).label_mode);
}

test "labeling one pane leaves the other pane's slots" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    const empty = session.workspaces.items[0].focused_pane.?;
    try session.apply(.{ .label_pane = .{ .pane = 1, .mode = .icon } });
    try std.testing.expectEqual(LabelMode.icon, session.paneMut(1).label_mode);
    try std.testing.expectEqual(LabelMode.name, session.paneMut(empty).label_mode);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const frame = arranged.frame(1).?;
    try std.testing.expectEqual(@as(usize, 2), frame.tabs.len);
    try std.testing.expectEqualStrings("Firefox", session.windowTitle(frame.tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", session.windowTitle(frame.tabs[1]).?);
}

test "pin refuses close and does not become an undo entry" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .pin = .focused });
    const depth = session.undoDepth();
    const before = try session.dump(screen);
    defer session.gpa.free(before);

    try std.testing.expectError(error.Pinned, session.apply(.{ .close = .focused }));
    try std.testing.expectEqual(depth, session.undoDepth());
    const after = try session.dump(screen);
    defer session.gpa.free(after);
    try std.testing.expectEqualStrings(before, after);
    try std.testing.expect(session.at(titled(&session, "Firefox")).?.pinned);

    try session.apply(.{ .unpin = .focused });
    try session.apply(.{ .close = .focused });
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expect(session.workspaces.items[0].root == null);
}

test "close_pane removes every tab in the pane" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const pane = session.workspaces.items[0].focused_pane.?;
    try std.testing.expectEqual(@as(usize, 2), session.tabCount(pane));
    const depth = session.undoDepth();
    try session.apply(.{ .close_pane = pane });
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expect(session.findTitle("Terminal") == null);
    try std.testing.expectEqual(@as(usize, 0), session.tabCount(pane));
    try std.testing.expect(session.workspaces.items[0].root != null);
    try std.testing.expectEqual(depth + 1, session.undoDepth());
    try session.apply(.undo);
    try std.testing.expect(session.findTitle("Firefox") != null);
    try std.testing.expect(session.findTitle("Terminal") != null);
}

test "close_pane refuses when a tab is pinned" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const pane = session.workspaces.items[0].focused_pane.?;
    try session.apply(.{ .pin = .{ .title = "Terminal" } });
    try std.testing.expectError(error.Pinned, session.apply(.{ .close_pane = pane }));
    try std.testing.expect(session.findTitle("Firefox") != null);
    try std.testing.expect(session.findTitle("Terminal") != null);
}

test "release after close_pane is a no-op" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const id = titled(&session, "Firefox");
    const pane = session.workspaces.items[0].focused_pane.?;
    try session.apply(.{ .close_pane = pane });
    try session.release(.{ .id = id });
    try std.testing.expect(session.findTitle("Firefox") == null);
}

test "overview groups windows by pane and filters by query" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .move_to_pane = .{ .target = .{ .title = "Firefox" } } });
    const area = Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };
    const apps = [_][]const u8{ "weston-terminal", "kitty" };
    const all = try buildOverview(&session, area, std.testing.allocator, "", &apps);
    defer std.testing.allocator.free(all);
    try std.testing.expectEqual(@as(usize, 4), all.len);
    try std.testing.expectEqual(OverviewKind.app, all[0].kind);
    try std.testing.expectEqualStrings("weston-terminal", all[0].titleSlice());
    try std.testing.expectEqual(OverviewKind.app, all[1].kind);
    // Window rows keep pane mates adjacent.
    try std.testing.expectEqual(OverviewKind.window, all[2].kind);
    try std.testing.expectEqual(OverviewKind.window, all[3].kind);
    try std.testing.expect(all[2].pane != null);
    try std.testing.expect(all[3].pane != null);
    try std.testing.expect(all[2].pane.? != all[3].pane.?);

    const filtered = try buildOverview(&session, area, std.testing.allocator, "term", &apps);
    defer std.testing.allocator.free(filtered);
    try std.testing.expectEqual(@as(usize, 2), filtered.len);
    try std.testing.expectEqualStrings("weston-terminal", filtered[0].titleSlice());
    try std.testing.expectEqualStrings("Terminal", filtered[1].titleSlice());

    session.overviewToggle();
    try std.testing.expect(session.isOverviewOpen());
    session.typeOverview('f');
    try std.testing.expectEqualStrings("f", session.overview.?.querySlice());
    session.typeOverview(0xff1b);
    try std.testing.expect(!session.isOverviewOpen());
}

test "panel close ask stores 0 and 1" {
    const store = "/tmp/river-panels-panel-close-ask/panel-close-ask";
    _ = std.os.linux.unlink(store);

    if (panelCloseAskStoreFromEnv(std.testing.allocator)) |path| {
        defer std.testing.allocator.free(path);
        try std.testing.expect(std.mem.endsWith(u8, path, "/river-panels/panel-close-ask"));
    } else |_| {}

    var session = try fresh();
    defer session.deinit();
    try std.testing.expect(session.ask_panel_close);
    try setPanelCloseAsk(&session, store, false);
    try std.testing.expect(!session.ask_panel_close);
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqualStrings("0\n", filed);

    var restored = try fresh();
    defer restored.deinit();
    loadPanelCloseAsk(&restored, store);
    try std.testing.expect(!restored.ask_panel_close);

    try setPanelCloseAsk(&restored, store, true);
    try std.testing.expect(restored.ask_panel_close);
    const again = try readStore(store);
    defer std.testing.allocator.free(again);
    try std.testing.expectEqualStrings("1\n", again);
}

test "close ask hit regions cover checkbox and buttons" {
    const local = closeAskCard(.{});
    try std.testing.expectEqual(CloseAskHit.checkbox, closeAskHit(local, local.checkbox.x + 1, local.checkbox.y + 1));
    try std.testing.expectEqual(CloseAskHit.cancel, closeAskHit(local, local.cancel.x + 4, local.cancel.y + 4));
    try std.testing.expectEqual(CloseAskHit.accept, closeAskHit(local, local.accept.x + 4, local.accept.y + 4));
    try std.testing.expectEqual(CloseAskHit.elsewhere, closeAskHit(local, 8, 8));

    const box = closeAskBox(.{ .x = 0, .y = 0, .width = 800, .height = 600 }, .{});
    try std.testing.expectEqual(CloseAskHit.accept, closeAskHit(box, box.accept.x + 4, box.accept.y + 4));
    try std.testing.expect(box.x > 0);
    try std.testing.expect(box.y > 0);
}

test "bar controls sit on the trailing end" {
    const top = barControls(.top, 800, 28);
    try std.testing.expectEqual(BarControl.gear, top[0].kind);
    try std.testing.expectEqual(BarControl.collapse, top[1].kind);
    try std.testing.expectEqual(BarControl.maximize, top[2].kind);
    try std.testing.expectEqual(BarControl.close, top[3].kind);
    try std.testing.expectEqual(@as(i32, 680), top[0].x);
    try std.testing.expectEqual(@as(i32, 710), top[1].x);
    try std.testing.expectEqual(@as(i32, 740), top[2].x);
    try std.testing.expectEqual(@as(i32, 770), top[3].x);
    try std.testing.expectEqual(@as(i32, 28), top[0].width);
    try std.testing.expectEqual(@as(i32, 28), top[0].height);
    try std.testing.expectEqual(@as(i32, 798), top[3].x + top[3].width);
    try std.testing.expect(top[0].x > 0);
    try std.testing.expect(top[0].x + top[0].width + 2 == top[1].x);
    try std.testing.expect(top[1].x + top[1].width + 2 == top[2].x);
    try std.testing.expect(top[2].x + top[2].width + 2 == top[3].x);
    // Hit targets stay bar-thick, with a gap between each button and a 2px end pad.
    try std.testing.expect(top[3].x + top[3].width < 800);

    const grip = barGrip(.top, 800, 28);
    try std.testing.expectEqual(@as(i32, 8), grip.x);
    try std.testing.expectEqual(@as(i32, 22), grip.width);
    try std.testing.expectEqual(@as(i32, 28), grip.height);
    try std.testing.expect(grip.x + grip.width + 8 <= top[0].x);

    const side = barControls(.left, 28, 600);
    try std.testing.expectEqual(BarControl.close, side[3].kind);
    try std.testing.expectEqual(@as(i32, 0), side[3].x);
    try std.testing.expectEqual(@as(i32, 28), side[3].width);
    try std.testing.expectEqual(@as(i32, 480), side[0].y);
    try std.testing.expectEqual(@as(i32, 598), side[3].y + side[3].height);

    const tight = barControls(.bottom, 10, 10);
    try std.testing.expect(tight[0].width > 0);
    try std.testing.expectEqual(@as(i32, 8), tight[3].x + tight[3].width);
    try std.testing.expect(tight[0].x + tight[0].width <= tight[1].x);

    const none = barControls(.right, 0, 28);
    try std.testing.expectEqual(@as(i32, 0), none[3].height);
}

test "grip lead and compact tab room leave space before trailing" {
    const grip = barGrip(.top, 800, 28);
    const trail = barControls(.top, 800, 28);
    try std.testing.expectEqual(@as(i32, 8), grip.x);
    try std.testing.expectEqual(@as(i32, 22), grip.width);
    try std.testing.expectEqual(@as(i32, 38), barLeadEnd(.top, 800, 28));
    try std.testing.expectEqual(@as(i32, 680), barTrailStart(.top, 800, 28));
    // Tabbed room ends before a reserved add slot in front of gear.
    try std.testing.expectEqual(@as(i32, 650), barTabRoom(.top, 800, 28, true).end);
    try std.testing.expectEqual(@as(u32, 612), barTabAlong(.top, 800, 28, true));
    // Single-window panel chrome uses the full stretch to the trailing strip.
    try std.testing.expectEqual(@as(i32, 680), barTabRoom(.top, 800, 28, false).end);
    try std.testing.expect(!showTabbedChrome(1));
    try std.testing.expect(showTabbedChrome(2));

    const after_tabs: i32 = 200;
    const add = barAddAfter(.top, 800, 28, after_tabs);
    try std.testing.expectEqual(@as(i32, 28), add.width);
    try std.testing.expectEqual(@as(i32, 202), add.x);
    try std.testing.expect(add.x + add.width < trail[0].x);

    const side_room = barTabRoom(.left, 28, 600, true);
    try std.testing.expectEqual(@as(i32, 38), side_room.start);
    try std.testing.expectEqual(@as(i32, 450), side_room.end);

    const close = tabCloseBox(.top, 0, 0, 120, 28, true);
    try std.testing.expectEqual(@as(i32, 98), close.x);
    try std.testing.expectEqual(@as(i32, 18), close.width);
    try std.testing.expect(showTabClose(.top, false, 2));
    try std.testing.expect(!showTabClose(.top, false, 1));
    try std.testing.expect(!showTabClose(.left, true, 2));
    try std.testing.expect(showTabClose(.left, false, 2));

    // Firefox Liberation advances @7 ≈ 31 → pad10+31+gap6+close18+pad4 = 69.
    try std.testing.expectEqual(@as(u32, 69), tabNaturalAlong(31, .name, 7, 4, 28, true));
    // Flower @12 ≈ 50 → compact Herdr-sized face.
    try std.testing.expectEqual(@as(u32, 88), tabNaturalAlong(50, .name, 12, 4, 28, true));
}

test "herdr compact tabs leave empty room before trailing" {
    const faces = 88 + 50 + 135; // simple-shm/Flower/Wayland Terminal faces @12
    const room = barTabAlong(.top, 1024, 28, true);
    try std.testing.expect(faces + 3 * 38 < room); // pads+close budget
    try std.testing.expectEqual(@as(i32, 38), barLeadEnd(.top, 1024, 28));
}

test "lift tile drag moves the window and prune drops the empty pane" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .move_to_pane = .{ .target = .{ .title = "Firefox" } } });
    const firefox = titled(&session, "Firefox");
    const terminal = titled(&session, "Terminal");
    const left = session.at(terminal).?.pane.?;
    const right = session.at(firefox).?.pane.?;
    try std.testing.expect(left != right);

    const home = session.liftTileForDrag(terminal, .{ .x = 100, .y = 80, .width = 200, .height = 150 }).?;
    try std.testing.expectEqual(left, home);
    try std.testing.expect(session.at(terminal).?.floating);
    try std.testing.expect(session.at(terminal).?.pane == null);
    try std.testing.expectEqual(@as(usize, 0), session.tabCount(left));
    try std.testing.expectEqual(@as(usize, 1), session.tabCount(right));

    session.workspaces.items[0].focused_pane = right;
    try session.apply(.{ .move_to_pane = .{ .target = .{ .title = "Terminal" } } });
    try std.testing.expectEqual(right, session.at(terminal).?.pane.?);
    try std.testing.expectEqual(@as(usize, 2), session.tabCount(right));
    session.pruneEmptyDragPane(left);
    try std.testing.expect(session.nodes.items[left] == null);
    try std.testing.expectEqual(right, session.workspaces.items[0].root.?);
}

test "lift restore puts the tab back at its old index" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    const firefox = titled(&session, "Firefox");
    const terminal = titled(&session, "Terminal");
    const notes = titled(&session, "Notes");
    const pane = session.at(terminal).?.pane.?;
    try std.testing.expectEqual(@as(usize, 1), session.tabPlace(terminal).?.index);

    _ = session.liftTileForDrag(terminal, .{ .x = 40, .y = 40, .width = 200, .height = 150 }).?;
    try session.restoreTileFromDrag(terminal);
    try std.testing.expectEqual(pane, session.at(terminal).?.pane.?);
    try std.testing.expectEqual(@as(usize, 1), session.tabPlace(terminal).?.index);
    try std.testing.expectEqual(firefox, session.tabAt(pane, 0).?);
    try std.testing.expectEqual(terminal, session.tabAt(pane, 1).?);
    try std.testing.expectEqual(notes, session.tabAt(pane, 2).?);
}

test "add tab puts a blank window on that edge" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const pane = session.at(titled(&session, "Firefox")).?.pane.?;
    try session.apply(.{ .add_tab = .{ .pane = pane, .edge = .top } });
    try std.testing.expect(session.findTitle("Tab") != null);
    try std.testing.expectEqual(@as(usize, 2), session.tabCount(pane));
    try std.testing.expectEqualStrings("Tab", session.windowTitle(session.paneMut(pane).selected.?).?);

    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .add_tab = .{ .pane = pane, .edge = .top } });
    try std.testing.expectEqual(@as(usize, 3), session.tabCount(pane));
    try std.testing.expect(session.findTitle("Tab 2") != null);
}

test "a pinned dialog refuses to let its parent close" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    try session.apply(.{ .pin = .{ .title = "Save" } });
    try std.testing.expectError(error.Pinned, session.apply(.{ .close = .{ .title = "Firefox" } }));
    try std.testing.expect(session.findTitle("Firefox") != null);
    try std.testing.expect(session.findTitle("Save") != null);

    try session.apply(.{ .unpin = .{ .title = "Save" } });
    try session.apply(.{ .close = .{ .title = "Firefox" } });
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expect(session.findTitle("Save") == null);
}

test "collapse shrinks a pane to the bar and the sibling takes the rest" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try session.apply(.{ .collapse = .{ .title = "Notes" } });

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const notes_pane = session.at(titled(&session, "Notes")).?.pane.?;
    const firefox_pane = session.at(titled(&session, "Firefox")).?.pane.?;
    try std.testing.expectEqual(Rect{ .x = 772, .y = 0, .width = 28, .height = 600 }, arranged.frame(notes_pane).?.outer);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 772, .height = 600 }, arranged.frame(firefox_pane).?.outer);
    try std.testing.expect(!arranged.placement(titled(&session, "Notes")).?.visible);
    try std.testing.expect(arranged.placement(titled(&session, "Notes")).?.collapsed);
    try std.testing.expectEqual(arranged.frame(notes_pane).?.outer, arranged.placement(titled(&session, "Notes")).?.rect);

    try session.apply(.{ .expand = .{ .title = "Notes" } });
    var opened = try session.arrange(screen, session.gpa);
    defer opened.deinit();
    try std.testing.expectEqual(@as(u32, 400), opened.frame(notes_pane).?.outer.width);
    try std.testing.expect(opened.placement(titled(&session, "Notes")).?.visible);
}

test "collapsing a float docks it in its home pane and expand restores the geometry" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const home = session.at(titled(&session, "Terminal")).?.pane.?;
    const outer = Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    try session.apply(.{ .place = .{ .target = .{ .title = "Terminal" }, .rect = outer } });
    const terminal = titled(&session, "Terminal");
    try std.testing.expectEqual(home, session.at(terminal).?.home_pane.?);
    try std.testing.expect(session.at(terminal).?.pane == null);

    try session.apply(.{ .collapse = .{ .title = "Terminal" } });
    try std.testing.expect(session.at(terminal).?.float_docked);
    try std.testing.expectEqual(home, session.at(terminal).?.pane.?);
    try std.testing.expect(!session.at(terminal).?.floating);
    try std.testing.expectEqual(outer, session.at(terminal).?.place.?);
    try std.testing.expectEqual(@as(usize, 2), session.tabCount(home));
    var docked = try session.arrange(screen, session.gpa);
    defer docked.deinit();
    try std.testing.expect(docked.frame(floatBarPane(terminal)) == null);
    try std.testing.expect(!docked.placement(terminal).?.floating);
    try std.testing.expect(docked.placement(terminal).?.visible);
    try std.testing.expect(!docked.placement(titled(&session, "Firefox")).?.visible);
    for (docked.frames) |frame| try std.testing.expect(floatBarWindow(frame.pane) == null);

    try session.apply(.{ .expand = .{ .title = "Terminal" } });
    try std.testing.expect(!session.at(terminal).?.float_docked);
    try std.testing.expect(session.at(terminal).?.pane == null);
    var restored = try session.arrange(screen, session.gpa);
    defer restored.deinit();
    try std.testing.expectEqual(outer, restored.frame(floatBarPane(terminal)).?.outer);
    try std.testing.expect(restored.placement(terminal).?.floating);
    try std.testing.expect(restored.placement(terminal).?.visible);
    try std.testing.expect(!restored.placement(terminal).?.collapsed);

    try session.apply(.undo);
    try std.testing.expect(session.at(terminal).?.float_docked);
    try std.testing.expectEqual(home, session.at(terminal).?.pane.?);
    var undocked = try session.arrange(screen, session.gpa);
    defer undocked.deinit();
    try std.testing.expect(undocked.frame(floatBarPane(terminal)) == null);
    try session.apply(.undo);
    try std.testing.expect(!session.at(terminal).?.float_docked);
    try std.testing.expect(session.at(terminal).?.pane == null);
    var back = try session.arrange(screen, session.gpa);
    defer back.deinit();
    try std.testing.expectEqual(outer, back.frame(floatBarPane(terminal)).?.outer);

    // The remembered pane is gone, so the next collapse uses the bottom dock.
    try session.apply(.{ .close = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try session.apply(.{ .collapse = .{ .title = "Terminal" } });
    const notes = session.at(titled(&session, "Notes")).?.pane.?;
    const dock = session.at(terminal).?.pane.?;
    try std.testing.expect(dock != notes);
    try std.testing.expect(session.nodes.items[dock].?.pane.dock);
    try std.testing.expect(session.at(terminal).?.float_docked);
}

test "a float with no home pane docks in a thin bottom pane that the next float reuses" {
    var session = try fresh();
    defer session.deinit();
    const alpha = Rect{ .x = 40, .y = 50, .width = 300, .height = 200 };
    const beta = Rect{ .x = 120, .y = 90, .width = 360, .height = 240 };
    try session.apply(.{ .new_window = .{ .title = "Alpha", .floating = true } });
    try session.apply(.{ .place = .{ .target = .{ .title = "Alpha" }, .rect = alpha } });
    try session.apply(.{ .new_window = .{ .title = "Beta", .floating = true } });
    try session.apply(.{ .place = .{ .target = .{ .title = "Beta" }, .rect = beta } });
    try std.testing.expect(session.at(titled(&session, "Alpha")).?.home_pane == null);

    try session.apply(.{ .collapse = .{ .title = "Alpha" } });
    try session.apply(.{ .collapse = .{ .title = "Beta" } });
    const dock = session.at(titled(&session, "Alpha")).?.pane.?;
    try std.testing.expectEqual(dock, session.at(titled(&session, "Beta")).?.pane.?);
    try std.testing.expect(session.nodes.items[dock].?.pane.dock);
    try std.testing.expect(session.nodes.items[dock].?.pane.collapsed);
    try std.testing.expect(session.at(titled(&session, "Alpha")).?.float_docked);
    try std.testing.expect(session.at(titled(&session, "Beta")).?.float_docked);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    try std.testing.expectEqual(Rect{ .x = 0, .y = 572, .width = 800, .height = 28 }, arranged.frame(dock).?.outer);
    try std.testing.expectEqual(@as(usize, 2), arranged.frame(dock).?.tabs.len);
    for (arranged.frames) |frame| try std.testing.expect(floatBarWindow(frame.pane) == null);
    try std.testing.expect(!arranged.placement(titled(&session, "Alpha")).?.floating);
    try std.testing.expect(!arranged.placement(titled(&session, "Beta")).?.visible);

    try session.apply(.{ .expand = .{ .title = "Beta" } });
    try std.testing.expect(session.at(titled(&session, "Beta")).?.pane == null);
    try std.testing.expectEqual(dock, session.at(titled(&session, "Alpha")).?.pane.?);
    var lifted = try session.arrange(screen, session.gpa);
    defer lifted.deinit();
    try std.testing.expectEqual(beta, lifted.frame(floatBarPane(titled(&session, "Beta"))).?.outer);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 572, .width = 800, .height = 28 }, lifted.frame(dock).?.outer);

    try session.apply(.undo);
    try std.testing.expectEqual(dock, session.at(titled(&session, "Beta")).?.pane.?);
    try std.testing.expect(session.at(titled(&session, "Beta")).?.float_docked);
}

test "a dialog collapse stays a float over its parent" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    try session.apply(.{ .collapse = .{ .title = "Save" } });
    const save = titled(&session, "Save");
    try std.testing.expect(session.at(save).?.floating);
    try std.testing.expect(session.at(save).?.collapsed);
    try std.testing.expect(!session.at(save).?.float_docked);
    try std.testing.expect(session.at(save).?.pane == null);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    try std.testing.expect(arranged.placement(save).?.floating);
    try std.testing.expect(arranged.placement(save).?.collapsed);
    try std.testing.expectEqual(@as(u32, 28), arranged.placement(save).?.rect.height);
    try std.testing.expect(arranged.placement(titled(&session, "Firefox")).?.visible);
}

test "maximize fills the output and undo restores the split" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const before = try session.dump(screen);
    defer session.gpa.free(before);

    try session.apply(.{ .maximize = .{ .title = "Firefox" } });
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    const content = Rect{ .x = 0, .y = 28, .width = 800, .height = 572 };
    try std.testing.expectEqual(content, firefox.rect);
    try std.testing.expect(firefox.visible);
    try std.testing.expect(firefox.z >= 50);
    try std.testing.expect(!terminal.visible);

    try session.apply(.undo);
    const after = try session.dump(screen);
    defer session.gpa.free(after);
    try std.testing.expectEqualStrings(before, after);
}

test "maximized chrome drops sibling pane bars and raises above them" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const firefox_pane = session.at(titled(&session, "Firefox")).?.pane.?;
    const terminal_pane = session.at(titled(&session, "Terminal")).?.pane.?;
    try session.apply(.{ .maximize = .{ .title = "Terminal" } });

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    try std.testing.expect(arranged.frame(firefox_pane) == null);
    const term_frame = arranged.frame(terminal_pane).?;
    try std.testing.expectEqual(screen, term_frame.outer);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 800, .height = 28 }, term_frame.bar);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, term_frame.content);
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    try std.testing.expect(terminal.visible);
    try std.testing.expect(terminal.z >= 50);
    try std.testing.expectEqual(term_frame.content, terminal.rect);
    try std.testing.expect(!arranged.placement(titled(&session, "Firefox")).?.visible);
}

test "dragging a maximized float restores normal size then moves" {
    var session = try fresh();
    defer session.deinit();
    const home = Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    try session.apply(.{ .new_window = .{ .title = "Terminal", .floating = true } });
    try session.apply(.{ .place = .{ .target = .{ .title = "Terminal" }, .rect = home } });
    const terminal = titled(&session, "Terminal");
    try session.apply(.{ .maximize = .{ .title = "Terminal" } });
    try std.testing.expect(session.isMaximized(terminal));
    var maxed = try session.arrange(screen, session.gpa);
    defer maxed.deinit();
    try std.testing.expectEqual(screen, maxed.frame(floatBarPane(terminal)).?.outer);

    const restored = session.restoreMaximizedFloat(terminal, 0, 400).?;
    try std.testing.expect(!session.isMaximized(terminal));
    try std.testing.expectEqual(@as(u32, 480), restored.width);
    try std.testing.expectEqual(@as(u32, 320), restored.height);
    try std.testing.expectEqual(home.y, restored.y);
    // Press x=400 clamps into the 480-wide bar, so the restored float starts at 0.
    try std.testing.expectEqual(@as(i32, 0), restored.x);

    session.movePlace(terminal, .{
        .x = restored.x + 40,
        .y = restored.y + 30,
        .width = restored.width,
        .height = restored.height,
    });
    var moved = try session.arrange(screen, session.gpa);
    defer moved.deinit();
    try std.testing.expectEqual(Rect{
        .x = restored.x + 40,
        .y = restored.y + 30,
        .width = 480,
        .height = 320,
    }, moved.frame(floatBarPane(terminal)).?.outer);
    try std.testing.expect(!session.isMaximized(terminal));
}

test "collapse after maximize docks or shrinks and stays recoverable" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .set_new_window_rule = .split });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .maximize = .{ .title = "Terminal" } });
    try session.apply(.{ .collapse = .{ .title = "Terminal" } });

    const terminal = titled(&session, "Terminal");
    try std.testing.expect(!session.isMaximized(terminal));
    try std.testing.expect(session.at(terminal) != null);
    const pane = session.at(terminal).?.pane.?;
    try std.testing.expect(session.nodes.items[pane].?.pane.collapsed);
    var collapsed = try session.arrange(screen, session.gpa);
    defer collapsed.deinit();
    try std.testing.expect(collapsed.frame(pane) != null);
    try std.testing.expect(collapsed.frame(pane).?.collapsed);

    try session.apply(.{ .expand = .{ .title = "Terminal" } });
    try std.testing.expect(!session.nodes.items[pane].?.pane.collapsed);
    var opened = try session.arrange(screen, session.gpa);
    defer opened.deinit();
    try std.testing.expect(opened.placement(terminal).?.visible);

    const float_home = Rect{ .x = 100, .y = 80, .width = 400, .height = 280 };
    try session.apply(.{ .place = .{ .target = .{ .title = "Terminal" }, .rect = float_home } });
    try session.apply(.{ .maximize = .{ .title = "Terminal" } });
    try session.apply(.{ .collapse = .{ .title = "Terminal" } });
    try std.testing.expect(!session.isMaximized(terminal));
    try std.testing.expect(session.at(terminal).?.float_docked);
    try std.testing.expect(session.at(terminal).?.pane != null);
    try session.apply(.{ .expand = .{ .title = "Terminal" } });
    try std.testing.expect(session.at(terminal).?.pane == null);
    try std.testing.expectEqual(float_home, session.at(terminal).?.place.?);
}

test "undo restores a closed window and a move between workspaces" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const tabbed = try session.dump(screen);
    defer session.gpa.free(tabbed);

    try session.apply(.{ .close = .{ .title = "Terminal" } });
    try std.testing.expect(session.findTitle("Terminal") == null);
    try session.apply(.undo);
    const restored = try session.dump(screen);
    defer session.gpa.free(restored);
    try std.testing.expectEqualStrings(tabbed, restored);

    try session.apply(.{ .move_to_workspace = .{ .target = .{ .title = "Terminal" }, .workspace = 2 } });
    try std.testing.expectEqual(@as(WorkspaceId, 2), session.at(titled(&session, "Terminal")).?.workspace);
    try std.testing.expectEqual(@as(usize, 1), session.tabCount(session.at(titled(&session, "Firefox")).?.pane.?));
    try session.apply(.undo);
    const home = try session.dump(screen);
    defer session.gpa.free(home);
    try std.testing.expectEqualStrings(tabbed, home);
}

test "a visit brings a window here and end sends it home" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .move_to_workspace = .{ .target = .{ .title = "Terminal" }, .workspace = 2 } });
    try session.apply(.{ .focus_workspace = 1 });

    try session.apply(.{ .visit = .{ .title = "Terminal" } });
    const terminal = titled(&session, "Terminal");
    const firefox = titled(&session, "Firefox");
    try std.testing.expectEqual(@as(WorkspaceId, 1), session.focusedWorkspace());
    try std.testing.expectEqual(@as(WorkspaceId, 1), session.at(terminal).?.workspace);
    try std.testing.expectEqual(@as(?WorkspaceId, 2), session.at(terminal).?.home);
    var here = try session.arrange(screen, session.gpa);
    defer here.deinit();
    try std.testing.expect(here.placement(terminal) != null);
    try std.testing.expect(here.placement(firefox) != null);
    try std.testing.expect(here.placement(terminal).?.visible or here.placement(firefox).?.visible);

    try session.apply(.{ .focus_workspace = 2 });
    var away = try session.arrange(screen, session.gpa);
    defer away.deinit();
    try std.testing.expect(away.placement(terminal) == null);
    try session.apply(.{ .focus_workspace = 1 });

    try std.testing.expectError(error.Visiting, session.apply(.{ .visit = .{ .title = "Terminal" } }));
    try session.apply(.{ .visit_end = .{ .title = "Terminal" } });
    try std.testing.expectEqual(@as(WorkspaceId, 1), session.focusedWorkspace());
    try std.testing.expectEqual(@as(WorkspaceId, 2), session.at(terminal).?.workspace);
    try std.testing.expect(session.at(terminal).?.home == null);
    var stayed = try session.arrange(screen, session.gpa);
    defer stayed.deinit();
    try std.testing.expect(stayed.placement(terminal) == null);
    try std.testing.expect(stayed.placement(firefox) != null);
    try std.testing.expectError(error.NotVisiting, session.apply(.{ .visit_end = .{ .title = "Terminal" } }));
}

test "undo on an empty history is an error" {
    var session = try fresh();
    defer session.deinit();
    try std.testing.expectError(error.NothingToUndo, session.apply(.undo));
}

test "place drags a tab out to a float and retitle keeps the icon" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox", .icon = "firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const dropped = Rect{ .x = 40, .y = 50, .width = 300, .height = 200 };
    try session.apply(.{ .place = .{ .target = .{ .title = "Terminal" }, .rect = dropped } });
    try std.testing.expect(session.at(titled(&session, "Terminal")).?.pane == null);
    try std.testing.expectEqual(@as(usize, 1), session.tabCount(1));

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    try std.testing.expectEqual(Rect{ .x = 40, .y = 78, .width = 300, .height = 172 }, arranged.placement(titled(&session, "Terminal")).?.rect);
    try std.testing.expect(arranged.placement(titled(&session, "Terminal")).?.floating);

    try session.apply(.{ .retitle = .{ .target = .{ .title = "Firefox" }, .title = "Browser" } });
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expectEqualStrings("firefox", session.at(titled(&session, "Browser")).?.icon);
}

test "split command opens an empty sibling and the next window fills it" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .below } });
    const empty = session.workspaces.items[0].focused_pane.?;
    try std.testing.expectEqual(@as(usize, 0), session.tabCount(empty));
    try std.testing.expectEqual(SplitToward.below, session.split_toward);

    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try std.testing.expectEqual(empty, session.at(titled(&session, "Notes")).?.pane.?);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const notes = arranged.placement(titled(&session, "Notes")).?;
    try std.testing.expect(notes.rect.y >= 300);
    try std.testing.expect(notes.visible);
}

test "a named window moves into the empty sibling" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    const empty = session.workspaces.items[0].focused_pane.?;
    try std.testing.expectEqual(@as(usize, 0), session.tabCount(empty));

    try session.apply(.{ .move_to_pane = .{ .target = .{ .title = "Terminal" } } });

    try std.testing.expectEqual(empty, session.at(titled(&session, "Terminal")).?.pane.?);
    try std.testing.expect(session.at(titled(&session, "Firefox")).?.pane.? != empty);
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    try std.testing.expect(terminal.visible);
    try std.testing.expect(firefox.visible);
    try std.testing.expect(terminal.rect.x >= 400);
    try std.testing.expectEqual(@as(i32, 0), firefox.rect.x);
}

test "split ratio sets one split and undo restores it" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .move_to_pane = .{ .target = .{ .title = "Terminal" } } });
    const node = session.focusedSplit().?;
    const before = session.undoDepth();

    try session.apply(.{ .set_ratio = .{ .ratio_bps = 7000 } });
    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    const firefox = arranged.placement(titled(&session, "Firefox")).?;
    const terminal = arranged.placement(titled(&session, "Terminal")).?;
    try std.testing.expect(firefox.visible);
    try std.testing.expect(terminal.visible);
    try std.testing.expectEqual(@as(u32, 560), firefox.rect.width);
    try std.testing.expectEqual(@as(i32, 560), terminal.rect.x);
    try std.testing.expectEqual(before + 1, session.undoDepth());

    try session.apply(.{ .set_ratio = .{ .node = node, .ratio_bps = 3000 } });
    var again = try session.arrange(screen, session.gpa);
    defer again.deinit();
    try std.testing.expectEqual(@as(u32, 240), again.placement(titled(&session, "Firefox")).?.rect.width);
    try std.testing.expectError(error.BadCommand, session.apply(.{ .set_ratio = .{ .node = node, .ratio_bps = 0 } }));
    try std.testing.expectError(error.BadCommand, session.apply(.{ .set_ratio = .{ .node = node, .ratio_bps = 7050 } }));
    var stayed = try session.arrange(screen, session.gpa);
    defer stayed.deinit();
    try std.testing.expectEqual(@as(u32, 240), stayed.placement(titled(&session, "Firefox")).?.rect.width);

    try session.apply(.undo);
    var back = try session.arrange(screen, session.gpa);
    defer back.deinit();
    try std.testing.expectEqual(@as(u32, 560), back.placement(titled(&session, "Firefox")).?.rect.width);
    try session.apply(.undo);
    var half = try session.arrange(screen, session.gpa);
    defer half.deinit();
    try std.testing.expectEqual(@as(u32, 400), half.placement(titled(&session, "Firefox")).?.rect.width);
}

test "theme preset herdr paints Herdr colors and the desk" {
    var session = try fresh();
    defer session.deinit();
    const before = session.undoDepth();
    try session.applyPreset(.herdr);
    try std.testing.expectEqual(@as(u32, 0xFF181B20), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFFE7E4DC), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 0xFF2A2F38), session.theme.unselected);
    try std.testing.expectEqual(@as(u32, 0xFFE7E4DC), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 0xFF101114), session.theme.glyph_selected);
    try std.testing.expectEqual(@as(?u32, 0xFF3C4451), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 12), session.theme.label_size);
    try std.testing.expectEqual(DeskBackground{ .color = herdr_desk }, session.background);
    try std.testing.expectEqual(before + 2, session.undoDepth());

    try session.applyPreset(.classic);
    try std.testing.expectEqual(Theme{}, session.theme);
    try std.testing.expect(session.background == .none);
    try session.apply(.undo);
    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0xFF181B20), session.theme.bar);
    try std.testing.expectEqual(DeskBackground{ .color = herdr_desk }, session.background);
}

test "theme set replaces the colors and undo restores them" {
    var session = try fresh();
    defer session.deinit();
    const before = session.undoDepth();
    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expectEqualStrings(
        \\bar 2C2C2C
        \\selected E6E6E6
        \\unselected 3A3A3A
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\bar-size 28
        \\padding 4
        \\gap 0
        \\label-size 7
        \\radius 0
        \\border 0
        \\border-color glyph
        \\hover 4A4A4A
        \\font builtin
        \\
    , shown);

    const next = Theme{
        .bar = 0xFF112233,
        .selected = 0xFF00AA00,
        .unselected = 0xFFCC0000,
        .glyph = 0xFF0000FF,
        .glyph_selected = 0xFFFFFF00,
    };
    try session.apply(.{ .set_theme = .{
        .bar = next.bar,
        .selected = next.selected,
        .unselected = next.unselected,
        .glyph = next.glyph,
        .glyph_selected = next.glyph_selected,
    } });
    try std.testing.expectEqual(next, session.theme);
    try std.testing.expectEqual(before + 1, session.undoDepth());
    const painted = try session.themeText(session.gpa);
    defer session.gpa.free(painted);
    try std.testing.expectEqualStrings(
        \\bar 112233
        \\selected 00AA00
        \\unselected CC0000
        \\glyph 0000FF
        \\glyph-selected FFFF00
        \\bar-size 28
        \\padding 4
        \\gap 0
        \\label-size 7
        \\radius 0
        \\border 0
        \\border-color glyph
        \\hover 4A4A4A
        \\font builtin
        \\
    , painted);

    try session.apply(.undo);
    try std.testing.expectEqual(Theme{}, session.theme);
    try std.testing.expectEqual(before, session.undoDepth());
}

fn writeBytes(path: [*:0]const u8, bytes: []const u8) !void {
    const linux = std.os.linux;
    const opened = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    if (linux.errno(opened) != .SUCCESS) return error.BadImage;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    const n = linux.write(fd, bytes.ptr, bytes.len);
    if (linux.errno(n) != .SUCCESS or n != bytes.len) return error.BadImage;
}

test "a background color and image undo, and a missing image is refused" {
    var session = try fresh();
    defer session.deinit();
    const before = session.undoDepth();
    try session.applyBackground(.{ .color = 0xFFFF00FF });
    try std.testing.expect(session.background == .color);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), session.background.color);
    try std.testing.expectEqual(before + 1, session.undoDepth());

    try std.testing.expectError(error.MissingImage, session.applyBackground(.{ .image = "/tmp/river-panels-no-such-wallpaper.ppm" }));
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), session.background.color);
    try std.testing.expectEqual(before + 1, session.undoDepth());

    const ppm = "P6\n2 1\n255\n" ++ "\xff\x00\xff" ++ "\x00\xff\x00";
    try writeBytes("/tmp/river-panels-wallpaper-test.ppm", ppm);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-test.ppm" });
    try std.testing.expectEqual(@as(u32, 2), session.background.image.width);
    try std.testing.expectEqual(@as(u32, 1), session.background.image.height);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), session.background.image.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.background.image.pixels[1]);

    try writeBytes("/tmp/river-panels-wallpaper-bad.ppm", "hello");
    try std.testing.expectError(error.BadImage, session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-bad.ppm" }));
    try std.testing.expectEqual(@as(u32, 2), session.background.image.width);
    try std.testing.expectEqual(before + 2, session.undoDepth());

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), session.background.color);
    try session.apply(.undo);
    try std.testing.expect(session.background == .none);
    try std.testing.expectEqual(before, session.undoDepth());
}

test "a png background loads and a file that is neither png nor ppm is refused" {
    var session = try fresh();
    defer session.deinit();
    try session.applyBackground(.{ .color = 0xFF112233 });
    const before = session.undoDepth();

    // A real deflate PNG, 2x1 RGB: orange then blue. Not a renamed PPM.
    const png =
        "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x02\x00\x00\x00\x01\x08\x02\x00\x00\x00\x7b\x40\xe8\xdd\x00\x00\x00\x0f\x49\x44\x41\x54\x78\x9c\x63\xf8\xdf\xc0\xc0\xd0\xf0\x1f\x00\x0a\x80\x02\xff\x94\x37\xd4\xae\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
    try writeBytes("/tmp/river-panels-wallpaper-test.png", png);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-test.png" });
    try std.testing.expectEqual(@as(u32, 2), session.background.image.width);
    try std.testing.expectEqual(@as(u32, 1), session.background.image.height);
    try std.testing.expectEqual(@as(u32, 0xFFFF8000), session.background.image.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF0080FF), session.background.image.pixels[1]);

    // Sub filter, same two pixels.
    const sub =
        "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x02\x00\x00\x00\x01\x08\x02\x00\x00\x00\x7b\x40\xe8\xdd\x00\x00\x00\x0f\x49\x44\x41\x54\x78\xda\x63\xfc\xdf\xc0\xc0\xc8\xf0\x1f\x00\x09\x8a\x02\x81\x29\x8b\x0f\x0b\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
    try writeBytes("/tmp/river-panels-wallpaper-sub.png", sub);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-sub.png" });
    try std.testing.expectEqual(@as(u32, 0xFFFF8000), session.background.image.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF0080FF), session.background.image.pixels[1]);

    // Up filter on the second row: red, then green.
    const up =
        "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x02\x08\x02\x00\x00\x00\x16\xe3\x21\x70\x00\x00\x00\x10\x49\x44\x41\x54\x78\xda\x63\xf8\xcf\xc0\xc0\xc4\xf8\x9f\x01\x00\x09\x0a\x02\x02\xfd\x8c\x6b\x2e\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
    try writeBytes("/tmp/river-panels-wallpaper-up.png", up);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-up.png" });
    try std.testing.expectEqual(@as(u32, 2), session.background.image.height);
    try std.testing.expectEqual(@as(u32, 0xFFFF0000), session.background.image.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.background.image.pixels[1]);

    // 1x1 RGBA keeps the alpha byte.
    const rgba =
        "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\x0d\x49\x44\x41\x54\x78\x9c\x63\x60\x38\xa1\xd1\x00\x00\x03\x2d\x01\x71\x31\x87\x5d\x58\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";
    try writeBytes("/tmp/river-panels-wallpaper-rgba.png", rgba);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-rgba.png" });
    try std.testing.expectEqual(@as(u32, 0x8000C828), session.background.image.pixels[0]);

    try writeBytes("/tmp/river-panels-wallpaper-jpeg.bin", "\xff\xd8\xff\xe0");
    try std.testing.expectError(error.BadImage, session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-jpeg.bin" }));
    try std.testing.expectEqual(@as(u32, 0x8000C828), session.background.image.pixels[0]);
    try std.testing.expectEqual(before + 4, session.undoDepth());

    try std.testing.expectError(error.MissingImage, session.applyBackground(.{ .image = "/tmp/river-panels-no-such-wallpaper.png" }));
    try std.testing.expectEqual(before + 4, session.undoDepth());

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.background.image.pixels[1]);
    try session.apply(.undo);
    try session.apply(.undo);
    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.background.color);
    try std.testing.expectEqual(before, session.undoDepth());
}

test "a theme is saved in the config store and a new session loads it" {
    var session = try fresh();
    defer session.deinit();
    const store = "/tmp/river-panels-theme-store/theme";
    _ = std.os.linux.unlink(store);
    try session.loadTheme(store);

    const painted = Theme{
        .bar = 0xFF00AA44,
        .selected = 0xFFCC2200,
        .unselected = 0xFF0033AA,
        .glyph = 0xFFFFFFFF,
        .glyph_selected = 0xFFFFFF00,
    };
    try session.apply(.{ .set_theme = .{
        .bar = painted.bar,
        .selected = painted.selected,
        .unselected = painted.unselected,
        .glyph = painted.glyph,
        .glyph_selected = painted.glyph_selected,
    } });
    try session.applyBackground(.{ .color = 0xFF112233 });
    const ppm = "P6\n1 1\n255\n" ++ "\xff\x60\x00";
    try writeBytes("/tmp/river-panels-theme-orange.ppm", ppm);
    try session.applyBackground(.{ .image = "/tmp/river-panels-theme-orange.ppm" });

    var loaded = try fresh();
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expectEqual(painted, loaded.theme);
    try std.testing.expectEqual(@as(u32, 0xFFFF6000), loaded.background.image.pixels[0]);

    try session.apply(.undo);
    var after_image = try fresh();
    defer after_image.deinit();
    try after_image.loadTheme(store);
    try std.testing.expectEqual(painted, after_image.theme);
    try std.testing.expectEqual(@as(u32, 0xFF112233), after_image.background.color);

    try session.apply(.undo);
    try session.apply(.undo);
    var cleared = try fresh();
    defer cleared.deinit();
    try cleared.loadTheme(store);
    try std.testing.expectEqual(Theme{}, cleared.theme);
    try std.testing.expect(cleared.background == .none);

    const missing =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 3A3A3A
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background image /tmp/river-panels-no-such-wallpaper.png
        \\
    ;
    try writeBytes("/tmp/river-panels-theme-store/missing", missing);
    var faded = try fresh();
    defer faded.deinit();
    try faded.loadTheme("/tmp/river-panels-theme-store/missing");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), faded.theme.bar);
    try std.testing.expectEqual(Theme{ .bar = 0xFFAA0000 }, faded.theme);
    try std.testing.expect(faded.background == .none);
}

test "a baseline jpeg background loads and a progressive one is refused" {
    var session = try fresh();
    defer session.deinit();
    try session.loadTheme("/tmp/river-panels-theme-jpeg/theme");
    try session.applyBackground(.{ .color = 0xFF112233 });
    const before = session.undoDepth();

    // ImageMagick baseline JPEG, 16x16 solid rgb(0, 64, 255), 4:2:0. Not a renamed PNG.
    const jpeg_bytes =
        "\xff\xd8\xff\xe0\x00\x10\x4a\x46\x49\x46\x00\x01\x01\x00\x00\x00\x00\x00\x00\x00\xff\xdb\x00\x43\x00\x03\x02\x02\x03\x02\x02\x03\x03\x03\x03\x04\x03\x03\x04\x05\x08\x05\x05\x04\x04\x05\x0a\x07\x07\x06\x08\x0c\x0a\x0c\x0c\x0b\x0a\x0b\x0b\x0d\x0e\x12\x10\x0d\x0e\x11\x0e\x0b\x0b\x10\x16\x10\x11\x13\x14\x15\x15\x15\x0c\x0f\x17\x18\x16\x14\x18\x12\x14\x15\x14\xff\xdb\x00\x43\x01\x03\x04\x04\x05\x04\x05\x09\x05\x05\x09\x14\x0d\x0b\x0d\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\xff\xc0\x00\x11\x08\x00\x10\x00\x10\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01\xff\xc4\x00\x15\x00\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x08\xff\xc4\x00\x14\x10\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xc4\x00\x15\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x08\x09\xff\xc4\x00\x14\x11\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00\x97\x00\x51\xb1\xfd\xff\xd9";
    try writeBytes("/tmp/river-panels-wallpaper-blue.jpg", jpeg_bytes);
    try session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-blue.jpg" });
    try std.testing.expectEqual(@as(u32, 16), session.background.image.width);
    try std.testing.expectEqual(@as(u32, 16), session.background.image.height);
    try std.testing.expectEqual(@as(u32, 0xFF0041FF), session.background.image.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF0041FF), session.background.image.pixels[16 * 16 - 1]);

    var again = try fresh();
    defer again.deinit();
    try again.loadTheme("/tmp/river-panels-theme-jpeg/theme");
    try std.testing.expectEqual(@as(u32, 0xFF0041FF), again.background.image.pixels[8 * 16 + 8]);

    const progressive = "\xff\xd8\xff\xc2\x00\x0b\x08\x00\x08\x00\x08\x01\x01\x11\x00\xff\xd9";
    try writeBytes("/tmp/river-panels-wallpaper-progressive.jpg", progressive);
    try std.testing.expectError(error.BadImage, session.applyBackground(.{ .image = "/tmp/river-panels-wallpaper-progressive.jpg" }));
    try std.testing.expectEqual(@as(u32, 0xFF0041FF), session.background.image.pixels[0]);
    try std.testing.expectEqual(before + 1, session.undoDepth());

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.background.color);
}

test "one pane can show tab bars on two edges" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Terminal" }, .edge = .left } });

    var arranged = try session.arrange(screen, session.gpa);
    defer arranged.deinit();
    var top: ?PaneFrame = null;
    var left: ?PaneFrame = null;
    for (arranged.frames) |frame| {
        if (frame.pane != 1) continue;
        if (frame.edge == .top) top = frame;
        if (frame.edge == .left) left = frame;
    }
    try std.testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 800, .height = 28 }, top.?.bar);
    try std.testing.expectEqual(Rect{ .x = 0, .y = 28, .width = 28, .height = 572 }, left.?.bar);
    try std.testing.expectEqual(Rect{ .x = 28, .y = 28, .width = 772, .height = 572 }, top.?.content);
    try std.testing.expectEqual(top.?.content, left.?.content);
    try std.testing.expectEqual(titled(&session, "Firefox"), top.?.tabs[0]);
    try std.testing.expectEqual(titled(&session, "Terminal"), left.?.tabs[0]);
    try std.testing.expectEqual(top.?.content, arranged.placement(titled(&session, "Terminal")).?.rect);
}

test "scene lists the chrome and the maximized rectangle" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try session.apply(.{ .change_edge = .left });
    try session.apply(.{ .change_label_mode = .vertical_text });

    var allocating: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer allocating.deinit();
    try session.writeScene(screen, &allocating.writer);
    const text = allocating.written();
    try std.testing.expect(std.mem.startsWith(u8, text, "M "));
    try std.testing.expect(std.mem.endsWith(u8, text[0..std.mem.findScalar(u8, text, '\n').?], " 28 1"));
    try std.testing.expect(std.mem.indexOf(u8, text, "left vertical-text") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Notes") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "800 600") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "1 1\n") == null);

    try session.apply(.{ .collapse = .focused });
    allocating.clearRetainingCapacity();
    try session.writeScene(screen, &allocating.writer);
    try std.testing.expect(std.mem.indexOf(u8, allocating.written(), "1 1\n") != null);

    try session.apply(.undo);
    try session.apply(.{ .maximize = .focused });
    allocating.clearRetainingCapacity();
    try session.writeScene(screen, &allocating.writer);
    var needle: [64]u8 = undefined;
    // Notes pane uses a left bar, so maximized content is inset from the left.
    const want = try std.fmt.bufPrint(&needle, "W {} 28 0 772 600 1 ", .{titled(&session, "Notes")});
    try std.testing.expect(std.mem.indexOf(u8, allocating.written(), want) != null);
}

test "the scene names the current workspace" {
    var session = try fresh();
    defer session.deinit();
    try session.apply(.{ .focus_workspace = 2 });
    var allocating: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer allocating.deinit();
    try session.writeScene(screen, &allocating.writer);
    const text = allocating.written();
    const end = std.mem.findScalar(u8, text, '\n').?;
    try std.testing.expect(std.mem.endsWith(u8, text[0..end], " 28 2"));
}

fn readStore(path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, std.testing.allocator, .limited(1 << 20));
}

fn fileMissing(path: [*:0]const u8) bool {
    const opened = std.os.linux.open(path, .{}, 0);
    if (std.os.linux.errno(opened) != .SUCCESS) return true;
    _ = std.os.linux.close(@intCast(opened));
    return false;
}

fn fileMode(path: [*:0]const u8) !u16 {
    const linux = std.os.linux;
    var stx = std.mem.zeroes(linux.Statx);
    const statted = linux.statx(linux.AT.FDCWD, path, 0, .{ .MODE = true }, &stx);
    if (linux.errno(statted) != .SUCCESS) return error.BadImage;
    return stx.mode & 0o777;
}

fn paneTotal(session: *const Session) usize {
    var count: usize = 0;
    for (session.nodes.items) |node| {
        const item = node orelse continue;
        if (item == .pane) count += 1;
    }
    return count;
}

test "a layout file restores the desk after a restart" {
    const cli = @import("cli.zig");
    const store = "/tmp/river-panels-layout-persist/layout";
    const theme_store = "/tmp/river-panels-layout-persist/theme";
    const undo_store = "/tmp/river-panels-layout-undo/layout";
    const bad_store = "/tmp/river-panels-layout-bad/layout";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink(theme_store);
    _ = std.os.linux.unlink(undo_store);
    _ = std.os.linux.unlink(bad_store);

    if (layoutStoreFromEnv(std.testing.allocator)) |path| {
        defer std.testing.allocator.free(path);
        try std.testing.expect(std.mem.endsWith(u8, path, "/river-panels/layout"));
    } else |_| {}

    var buf: [32]u8 = undefined;
    try std.testing.expect((try cli.parseLine("layout save", &buf)).layout == .save_layout);
    try std.testing.expect((try cli.parseLine("layout clear", &buf)).layout == .clear_layout);

    var undo_session = try fresh();
    defer undo_session.deinit();
    try undo_session.loadLayout(undo_store);
    try std.testing.expectEqual(@as(usize, 0), undo_session.windows.items.len);
    try undo_session.noteOutput(1, 800, 600);
    const before_undo_cmds = undo_session.undoDepth();
    try undo_session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try undo_session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const tabbed = try readStore(undo_store);
    defer std.testing.allocator.free(tabbed);
    try undo_session.apply(.{ .split = .{ .toward = .right } });
    const split_bytes = try readStore(undo_store);
    defer std.testing.allocator.free(split_bytes);
    try std.testing.expect(!std.mem.eql(u8, tabbed, split_bytes));
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(undo_store));
    try std.testing.expect(std.mem.indexOf(u8, split_bytes, "undo") == null);
    const depth_after_split = undo_session.undoDepth();
    try undo_session.apply(.undo);
    const after_undo = try readStore(undo_store);
    defer std.testing.allocator.free(after_undo);
    try std.testing.expectEqualStrings(split_bytes, after_undo);
    try std.testing.expectEqual(depth_after_split - 1, undo_session.undoDepth());
    try std.testing.expectEqual(@as(usize, 1), paneTotal(&undo_session));
    try std.testing.expect(undo_session.findTitle("Firefox") != null);
    try std.testing.expect(undo_session.findTitle("Terminal") != null);

    try undo_session.apply(.clear_layout);
    try std.testing.expect(fileMissing(undo_store));
    try std.testing.expectEqual(depth_after_split - 1, undo_session.undoDepth());
    try std.testing.expect(undo_session.findTitle("Firefox") != null);
    try std.testing.expect(undo_session.findTitle("Terminal") != null);
    try undo_session.apply(.undo);
    try std.testing.expect(fileMissing(undo_store));
    try std.testing.expect(undo_session.findTitle("Firefox") != null);
    try std.testing.expect(undo_session.findTitle("Terminal") == null);
    try undo_session.apply(.save_layout);
    try std.testing.expectEqual(before_undo_cmds + 1, undo_session.undoDepth());
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(undo_store));
    const saved_now = try readStore(undo_store);
    defer std.testing.allocator.free(saved_now);
    try std.testing.expect(std.mem.indexOf(u8, saved_now, "title Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved_now, "title Terminal") == null);
    try std.testing.expect(std.mem.indexOf(u8, saved_now, "undo") == null);

    var session = try fresh();
    defer session.deinit();
    try session.loadTheme(theme_store);
    try session.loadLayout(store);
    try std.testing.expectEqual(@as(usize, 0), session.windows.items.len);
    try session.apply(.{ .set_theme = .{ .bar = 0xFFABCDEF } });
    const theme_before = try readStore(theme_store);
    defer std.testing.allocator.free(theme_before);
    try std.testing.expect(std.mem.indexOf(u8, theme_before, "ABCDEF") != null);

    try session.noteOutput(1, 800, 600);
    try session.noteOutput(2, 1280, 720);
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .pin = .{ .title = "Firefox" } });
    try session.apply(.{ .place_tab = .{ .target = .{ .title = "Firefox" }, .edge = .left } });
    try session.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    try session.apply(.{ .collapse = .{ .title = "Terminal" } });
    try session.apply(.{ .flyout = .{ .title = "Terminal" } });
    try session.apply(.{ .maximize = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "My Notes" } });
    const notes_rect = Rect{ .x = 40, .y = 50, .width = 300, .height = 200 };
    try session.apply(.{ .place = .{ .target = .{ .title = "My Notes" }, .rect = notes_rect } });
    try session.apply(.{ .float_edge = .{ .target = .{ .title = "My Notes" }, .edge = .bottom } });
    try session.apply(.{ .focus_workspace = 2 });
    try session.apply(.{ .new_window = .{ .title = "Mail" } });
    try session.apply(.{ .focus_workspace = 1 });
    try session.apply(.{ .visit = .{ .title = "Mail" } });
    try session.apply(.{ .new_window = .{ .title = "Logs" } });
    try session.apply(.{ .set_new_window_rule = .split });

    const theme_after = try readStore(theme_store);
    defer std.testing.allocator.free(theme_after);
    try std.testing.expectEqualStrings(theme_before, theme_after);

    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(store));
    try std.testing.expect(std.mem.indexOf(u8, filed, "rule split") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "toward right") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "horizontal") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "5000") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "title Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "title Terminal") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "title My Notes") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "title Mail") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "title Logs") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "40 50 300 200") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "undo") == null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "ABCDEF") == null);
    try std.testing.expect(std.mem.indexOf(u8, theme_after, "rule split") == null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, filed, "rule "));

    var next = try fresh();
    defer next.deinit();
    try next.loadTheme(theme_store);
    try std.testing.expectEqual(@as(u32, 0xFFABCDEF), next.theme.bar);
    try std.testing.expectEqual(@as(usize, 0), next.windows.items.len);
    try next.loadLayout(store);
    try std.testing.expectEqual(@as(usize, 0), next.windows.items.len);
    try std.testing.expectEqual(@as(u32, 0xFFABCDEF), next.theme.bar);
    try std.testing.expectEqual(NewWindowRule.split, next.rule);
    try std.testing.expectEqual(SplitToward.right, next.split_toward);
    try std.testing.expect(next.workspaceIndex(2) != null);
    try next.noteOutput(1, 800, 600);
    try next.noteOutput(2, 1280, 720);

    try next.apply(.{ .new_window = .{ .title = "Terminal" } });
    try next.apply(.{ .new_window = .{ .title = "My Notes" } });
    try next.apply(.{ .new_window = .{ .title = "Mail" } });
    try next.apply(.{ .new_window = .{ .title = "Firefox" } });
    try std.testing.expect(next.findTitle("Logs") == null);

    const firefox = next.findTitle("Firefox").?;
    const terminal = next.findTitle("Terminal").?;
    const mail = next.findTitle("Mail").?;
    const notes = next.findTitle("My Notes").?;
    try std.testing.expect(next.isPinned(firefox));
    try std.testing.expectEqual(@as(?OutputId, 2), next.at(firefox).?.output);
    try std.testing.expect(next.isFlyout(terminal));
    try std.testing.expectEqual(@as(?WorkspaceId, 2), next.at(mail).?.home);
    try std.testing.expectEqual(@as(WorkspaceId, 1), next.at(mail).?.workspace);
    try std.testing.expect(next.isVisiting(mail));
    try std.testing.expect(next.at(notes).?.floating);
    try std.testing.expect(next.at(notes).?.pane == null);
    try std.testing.expectEqual(notes_rect, next.at(notes).?.place.?);
    try std.testing.expectEqual(TabEdge.bottom, next.at(notes).?.chrome_edge);

    const left = next.at(firefox).?.pane.?;
    const right = next.at(terminal).?.pane.?;
    try std.testing.expect(left != right);
    try std.testing.expectEqual(firefox, next.nodes.items[left].?.pane.bars[edgeSlot(.left)].items[0]);
    try std.testing.expectEqual(mail, next.nodes.items[left].?.pane.bars[edgeSlot(.left)].items[1]);
    try std.testing.expectEqual(@as(usize, 2), next.nodes.items[left].?.pane.bars[edgeSlot(.left)].items.len);
    try std.testing.expect(next.nodes.items[right].?.pane.collapsed);
    const seam = next.parentSplit(left).?;
    try std.testing.expectEqual(SplitAxis.horizontal, next.nodes.items[seam.id].?.split.axis);
    try std.testing.expectEqual(@as(u16, 5000), next.nodes.items[seam.id].?.split.ratio_bps);
    const ws = next.workspaceIndex(1).?;
    try std.testing.expectEqual(firefox, next.workspaces.items[ws].maximized.?);

    var on_two = try next.arrangeOutput(2, next.gpa);
    defer on_two.deinit();
    try std.testing.expect(on_two.placement(firefox) != null);
    try std.testing.expect(on_two.placement(terminal) == null);

    const panes = paneTotal(&next);
    try next.apply(.{ .new_window = .{ .title = "Calculator" } });
    try std.testing.expectEqual(panes + 1, paneTotal(&next));
    try std.testing.expect(next.at(next.findTitle("Calculator").?).?.pane != null);
    try std.testing.expect(!next.at(next.findTitle("Calculator").?).?.floating);
    try std.testing.expect(next.findTitle("Logs") == null);
    const rewritten = try readStore(store);
    defer std.testing.allocator.free(rewritten);
    try std.testing.expect(std.mem.indexOf(u8, rewritten, "title Logs") != null);
    try std.testing.expect(std.mem.indexOf(u8, rewritten, "undo") == null);
    try std.testing.expect(std.mem.indexOf(u8, rewritten, "ABCDEF") == null);

    _ = std.os.linux.mkdir("/tmp/river-panels-layout-bad", 0o755);
    try writeBytes(bad_store, "nope\n");
    var broken = try fresh();
    defer broken.deinit();
    try broken.loadLayout(bad_store);
    try std.testing.expectEqual(@as(usize, 0), broken.windows.items.len);
    try std.testing.expectEqual(NewWindowRule.tab, broken.rule);
    try broken.noteOutput(1, 800, 600);
    try broken.apply(.{ .new_window = .{ .title = "Firefox" } });
    try broken.apply(.{ .new_window = .{ .title = "Terminal" } });
    try std.testing.expectEqual(@as(usize, 1), paneTotal(&broken));
    try std.testing.expectEqual(broken.findTitle("Firefox").?, broken.nodes.items[broken.at(broken.findTitle("Terminal").?).?.pane.?].?.pane.bars[edgeSlot(.top)].items[0]);
}

const StartupRec = struct {
    gpa: std.mem.Allocator,
    lines: std.ArrayList([]u8) = .empty,

    fn run(ctx: *anyopaque, line: []const u8) anyerror!void {
        const self: *StartupRec = @ptrCast(@alignCast(ctx));
        const copy = try self.gpa.dupe(u8, line);
        self.lines.append(self.gpa, copy) catch |err| {
            self.gpa.free(copy);
            return err;
        };
        if (self.lines.items.len == 1) return error.Spawn;
    }

    fn deinit(self: *StartupRec) void {
        for (self.lines.items) |line| self.gpa.free(line);
        self.lines.deinit(self.gpa);
    }
};

test "a startup list is started in order and layout clear leaves it" {
    const cli = @import("cli.zig");
    const store = "/tmp/river-panels-startup/startup";
    const layout_store = "/tmp/river-panels-startup/layout";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink(layout_store);

    if (startupStoreFromEnv(std.testing.allocator)) |path| {
        defer std.testing.allocator.free(path);
        try std.testing.expect(std.mem.endsWith(u8, path, "/river-panels/startup"));
    } else |_| {}

    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("firefox", (try cli.parseLine("session startup --add firefox", &buf)).startup.add);
    try std.testing.expectEqualStrings("foot --title Terminal", (try cli.parseLine("session startup --add foot --title Terminal", &buf)).startup.add);
    try std.testing.expectError(error.BadFlag, cli.parseLine("session startup --add", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("session startup --add   ", &buf));
    try std.testing.expect((try cli.parseLine("session startup --list", &buf)).startup == .list);
    try std.testing.expectEqual(@as(u32, 2), (try cli.parseLine("session startup --remove 2", &buf)).startup.remove);
    try std.testing.expectError(error.BadFlag, cli.parseLine("session startup --remove 0", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("session startup --remove no", &buf));
    try std.testing.expectError(error.BadCommand, cli.parseLine("session startup", &buf));

    var empty: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer empty.deinit();
    try applyStartup(std.testing.allocator, store, .list, &empty.writer);
    try std.testing.expectEqualStrings("", empty.written());
    try std.testing.expect(fileMissing(store));

    var ignored: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer ignored.deinit();
    try applyStartup(std.testing.allocator, store, .{ .add = "firefox" }, &ignored.writer);
    try applyStartup(std.testing.allocator, store, .{ .add = "foot --title Terminal" }, &ignored.writer);
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(store));
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqualStrings("firefox\nfoot --title Terminal\n", filed);

    var listed: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer listed.deinit();
    try applyStartup(std.testing.allocator, store, .list, &listed.writer);
    try std.testing.expectEqualStrings("1 firefox\n2 foot --title Terminal\n", listed.written());

    var rec = StartupRec{ .gpa = std.testing.allocator };
    defer rec.deinit();
    launchStartup(std.testing.allocator, store, &rec, StartupRec.run);
    try std.testing.expectEqual(@as(usize, 2), rec.lines.items.len);
    try std.testing.expectEqualStrings("firefox", rec.lines.items[0]);
    try std.testing.expectEqualStrings("foot --title Terminal", rec.lines.items[1]);

    var session = try fresh();
    defer session.deinit();
    try session.loadLayout(layout_store);
    try session.noteOutput(1, 800, 600);
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const depth = session.undoDepth();
    try applyStartup(std.testing.allocator, store, .{ .add = "extra" }, &ignored.writer);
    try std.testing.expectEqual(depth, session.undoDepth());
    const kept = try readStore(store);
    defer std.testing.allocator.free(kept);
    try session.apply(.undo);
    try std.testing.expect(session.findTitle("Firefox") == null);
    const after_undo = try readStore(store);
    defer std.testing.allocator.free(after_undo);
    try std.testing.expectEqualStrings(kept, after_undo);

    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.clear_layout);
    try std.testing.expect(fileMissing(layout_store));
    try std.testing.expect(session.findTitle("Firefox") != null);
    const after_clear = try readStore(store);
    defer std.testing.allocator.free(after_clear);
    try std.testing.expectEqualStrings(kept, after_clear);

    try std.testing.expectError(error.BadIndex, applyStartup(std.testing.allocator, store, .{ .remove = 9 }, &ignored.writer));
    const still = try readStore(store);
    defer std.testing.allocator.free(still);
    try std.testing.expectEqualStrings(kept, still);
    try applyStartup(std.testing.allocator, store, .{ .remove = 1 }, &ignored.writer);
    var after_remove: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer after_remove.deinit();
    try applyStartup(std.testing.allocator, store, .list, &after_remove.writer);
    try std.testing.expectEqualStrings("1 foot --title Terminal\n2 extra\n", after_remove.written());
}

test "a png icon is saved, restored, and undone" {
    const cli = @import("cli.zig");
    const store = "/tmp/river-panels-icon/layout";
    _ = std.os.linux.unlink(store);
    const picture = "examples/tiny-icon.png";

    var buf: [128]u8 = undefined;
    const focused = try cli.parseLine("panel icon --image examples/tiny-icon.png", &buf);
    try std.testing.expectEqualStrings(picture, focused.layout.set_icon_image.path.?);
    try std.testing.expect(focused.layout.set_icon_image.target == .focused);
    const named = try cli.parseLine("panel icon --image examples/tiny-icon.png --name Firefox", &buf);
    try std.testing.expectEqualStrings("Firefox", named.layout.set_icon_image.target.title);
    const cleared = try cli.parseLine("panel icon --image none --name Firefox", &buf);
    try std.testing.expect(cleared.layout.set_icon_image.path == null);
    try std.testing.expectError(error.MissingFlag, cli.parseLine("panel icon", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("panel icon --image", &buf));

    var session = try fresh();
    defer session.deinit();
    try session.loadLayout(store);
    try session.noteOutput(1, 800, 600);
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const firefox = titled(&session, "Firefox");
    const terminal = titled(&session, "Terminal");
    try std.testing.expect(session.at(firefox).?.icon_image == null);
    try std.testing.expectEqualStrings("Firefox", session.at(firefox).?.icon);

    const before = session.undoDepth();
    try std.testing.expectError(error.MissingImage, session.apply(.{ .set_icon_image = .{
        .target = .{ .title = "Firefox" },
        .path = "/tmp/river-panels-no-such-icon.png",
    } }));
    try writeBytes("/tmp/river-panels-bad-icon.png", "not a png");
    try std.testing.expectError(error.BadImage, session.apply(.{ .set_icon_image = .{
        .target = .{ .title = "Firefox" },
        .path = "/tmp/river-panels-bad-icon.png",
    } }));
    try writeBytes("/tmp/river-panels-icon.ppm", "P6\n1 1\n255\n\xff\x00\x00");
    try std.testing.expectError(error.BadImage, session.apply(.{ .set_icon_image = .{
        .target = .{ .title = "Firefox" },
        .path = "/tmp/river-panels-icon.ppm",
    } }));
    try std.testing.expectEqual(before, session.undoDepth());
    try std.testing.expect(session.at(firefox).?.icon_image == null);

    var line: [80]u8 = undefined;
    const on_focused = try cli.parseLine("panel icon --image examples/tiny-icon.png", &line);
    try session.apply(on_focused.layout);
    try std.testing.expectEqualStrings(picture, session.at(terminal).?.icon_image.?);
    try std.testing.expect(session.at(firefox).?.icon_image == null);

    try session.apply(.{ .set_icon_image = .{ .target = .{ .title = "Firefox" }, .path = picture } });
    try std.testing.expectEqualStrings(picture, session.at(firefox).?.icon_image.?);
    try std.testing.expectEqualStrings("Firefox", session.at(firefox).?.icon);
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expect(std.mem.indexOf(u8, filed, "icon examples/tiny-icon.png title Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "icon examples/tiny-icon.png title Terminal") != null);

    try std.testing.expectError(error.MissingImage, session.apply(.{ .set_icon_image = .{
        .target = .{ .title = "Firefox" },
        .path = "/tmp/river-panels-no-such-icon.png",
    } }));
    try std.testing.expectError(error.BadImage, session.apply(.{ .set_icon_image = .{
        .target = .{ .title = "Firefox" },
        .path = "/tmp/river-panels-bad-icon.png",
    } }));
    try std.testing.expectEqualStrings(picture, session.at(firefox).?.icon_image.?);

    var restored = try fresh();
    defer restored.deinit();
    try restored.loadLayout(store);
    try restored.noteOutput(1, 800, 600);
    try restored.apply(.{ .new_window = .{ .title = "Firefox" } });
    try restored.apply(.{ .new_window = .{ .title = "Terminal" } });
    try std.testing.expectEqualStrings(picture, restored.at(titled(&restored, "Firefox")).?.icon_image.?);
    try std.testing.expectEqualStrings(picture, restored.at(titled(&restored, "Terminal")).?.icon_image.?);

    const depth = session.undoDepth();
    try session.apply(.{ .set_icon_image = .{ .target = .{ .title = "Firefox" }, .path = null } });
    try std.testing.expect(session.at(firefox).?.icon_image == null);
    try std.testing.expectEqualStrings(picture, session.at(terminal).?.icon_image.?);
    try session.apply(.undo);
    try std.testing.expectEqual(depth, session.undoDepth());
    try std.testing.expectEqualStrings(picture, session.at(firefox).?.icon_image.?);
}

const default_binds =
    \\panel-next mod1 Tab
    \\panel-previous shift mod1 Tab
    \\workspace-next mod1 Down
    \\workspace-previous mod1 Up
    \\overview Super_L
    \\lock none
    \\
;

test "bind set replaces one key and undo leaves the file" {
    const cli = @import("cli.zig");
    const store = "/tmp/river-panels-binds/binds";
    _ = std.os.linux.unlink(store);

    if (bindsStoreFromEnv(std.testing.allocator)) |path| {
        defer std.testing.allocator.free(path);
        try std.testing.expect(std.mem.endsWith(u8, path, "/river-panels/binds"));
    } else |_| {}

    var buf: [160]u8 = undefined;
    const listed = try cli.parseLine("bind list", &buf);
    try std.testing.expect(listed.bind == .list);
    const reset = try cli.parseLine("bind reset", &buf);
    try std.testing.expect(reset.bind == .reset);
    const changed = try cli.parseLine("bind set --action panel-next --key a --shift --ctrl", &buf);
    try std.testing.expectEqual(BindAction.panel_next, changed.bind.set.action);
    try std.testing.expectEqual(@as(u32, 'a'), changed.bind.set.keysym);
    try std.testing.expectEqual(@as(u32, 1 | 4), changed.bind.set.modifiers);
    const letter = try cli.parseLine("bind set --action workspace-next --key Down --logo", &buf);
    try std.testing.expectEqual(BindAction.workspace_next, letter.bind.set.action);
    try std.testing.expectEqual(@as(u32, 0xff54), letter.bind.set.keysym);
    try std.testing.expectEqual(@as(u32, 64), letter.bind.set.modifiers);
    try std.testing.expectError(error.BadFlag, cli.parseLine("bind set --action fly --key Tab --mod1", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("bind set --action panel-next --key NotAKey --mod1", &buf));
    try std.testing.expectError(error.MissingFlag, cli.parseLine("bind set --action panel-next", &buf));
    try std.testing.expectError(error.BadCommand, cli.parseLine("bind", &buf));

    var session = try fresh();
    defer session.deinit();
    var empty: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer empty.deinit();
    try applyBinds(&session, store, .list, &empty.writer);
    try std.testing.expectEqualStrings(default_binds, empty.written());
    try std.testing.expect(fileMissing(store));

    try applyBinds(&session, store, changed.bind, &empty.writer);
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(store));
    var shown: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer shown.deinit();
    try applyBinds(&session, store, .list, &shown.writer);
    try std.testing.expectEqualStrings(
        \\panel-next shift ctrl a
        \\panel-previous shift mod1 Tab
        \\workspace-next mod1 Down
        \\workspace-previous mod1 Up
        \\overview Super_L
        \\lock none
        \\
    , shown.written());
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqualStrings(shown.written(), filed);

    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const depth = session.undoDepth();
    try session.apply(.undo);
    try std.testing.expectEqual(depth - 1, session.undoDepth());
    try std.testing.expect(session.findTitle("Firefox") == null);
    const after_undo = try readStore(store);
    defer std.testing.allocator.free(after_undo);
    try std.testing.expectEqualStrings(filed, after_undo);
    shown.clearRetainingCapacity();
    try applyBinds(&session, store, .list, &shown.writer);
    try std.testing.expectEqualStrings(filed, shown.written());

    var restored = try fresh();
    defer restored.deinit();
    loadBinds(&restored, store);
    var again: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer again.deinit();
    try applyBinds(&restored, store, .list, &again.writer);
    try std.testing.expectEqualStrings(filed, again.written());

    try writeBytes("/tmp/river-panels-binds-bad", "nope\n");
    loadBinds(&restored, "/tmp/river-panels-binds-bad");
    again.clearRetainingCapacity();
    try applyBinds(&restored, store, .list, &again.writer);
    try std.testing.expectEqualStrings(filed, again.written());

    var missing = try fresh();
    defer missing.deinit();
    loadBinds(&missing, "/tmp/river-panels-binds-missing");
    var defaults_text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer defaults_text.deinit();
    try applyBinds(&missing, store, .list, &defaults_text.writer);
    try std.testing.expectEqualStrings(default_binds, defaults_text.written());

    var spoiled = try fresh();
    defer spoiled.deinit();
    loadBinds(&spoiled, "/tmp/river-panels-binds-bad");
    var spoiled_text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer spoiled_text.deinit();
    try applyBinds(&spoiled, store, .list, &spoiled_text.writer);
    try std.testing.expectEqualStrings(default_binds, spoiled_text.written());

    try applyBinds(&session, store, .reset, &empty.writer);
    shown.clearRetainingCapacity();
    try applyBinds(&session, store, .list, &shown.writer);
    try std.testing.expectEqualStrings(default_binds, shown.written());
    const reset_bytes = try readStore(store);
    defer std.testing.allocator.free(reset_bytes);
    try std.testing.expectEqualStrings(default_binds, reset_bytes);
}

test "a lock bind is unset until set and a press locks" {
    const cli = @import("cli.zig");
    const chrome = @import("chrome.zig");
    const store = "/tmp/river-panels-bind-lock/binds";
    const pass = "/tmp/river-panels-bind-lock/lock";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink(pass);

    var buf: [160]u8 = undefined;
    const set = try cli.parseLine("bind set --action lock --key l --mod1", &buf);
    try std.testing.expectEqual(BindAction.lock, set.bind.set.action);
    try std.testing.expectEqual(@as(u32, 'l'), set.bind.set.keysym);
    try std.testing.expectEqual(@as(u32, 8), set.bind.set.modifiers);
    const marked = try cli.parseLine("bind set --action lock --key l --shift --ctrl --logo", &buf);
    try std.testing.expectEqual(@as(u32, 1 | 4 | 64), marked.bind.set.modifiers);

    var session = try fresh();
    defer session.deinit();
    try session.loadLock(pass);
    try std.testing.expect(session.binds.lock == null);
    var listed: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer listed.deinit();
    try applyBinds(&session, store, .list, &listed.writer);
    try std.testing.expect(std.mem.endsWith(u8, listed.written(), "lock none\n"));
    const open = try chrome.bindingText(std.testing.allocator, session.binds);
    defer std.testing.allocator.free(open);
    try std.testing.expect(std.mem.indexOf(u8, open, "session lock") == null);

    try applyBinds(&session, store, set.bind, &listed.writer);
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(store));
    try std.testing.expect(session.binds.lock != null);
    try std.testing.expectEqual(@as(u32, 'l'), session.binds.lock.?.keysym);
    try std.testing.expectEqual(@as(u32, 8), session.binds.lock.?.modifiers);
    listed.clearRetainingCapacity();
    try applyBinds(&session, store, .list, &listed.writer);
    try std.testing.expect(std.mem.indexOf(u8, listed.written(), "lock mod1 l\n") != null);
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqualStrings(listed.written(), filed);
    const bound = try chrome.bindingText(std.testing.allocator, session.binds);
    defer std.testing.allocator.free(bound);
    try std.testing.expect(std.mem.indexOf(u8, bound, "binding 108 8 session lock\n") != null);

    try std.testing.expectError(error.NoPassphrase, chrome.press(&session, 'l', 8));
    try std.testing.expect(!session.isLocked());
    try chrome.release(&session, 'l', 8);
    try std.testing.expect(!session.isLocked());

    try session.apply(.{ .set_passphrase = "river-panels-secret" });
    try chrome.release(&session, 'l', 8);
    try std.testing.expect(!session.isLocked());
    try chrome.press(&session, 'l', 8);
    try std.testing.expect(session.isLocked());
    try std.testing.expectError(error.Locked, chrome.press(&session, 'l', 8));
    try std.testing.expect(session.isLocked());
    try chrome.release(&session, 'l', 8);
    try std.testing.expect(session.isLocked());
    try session.apply(.{ .unlock = "river-panels-secret" });
    try std.testing.expect(!session.isLocked());

    try applyBinds(&session, store, .{ .set = .{ .action = .panel_next, .keysym = 'a', .modifiers = 0 } }, &listed.writer);
    try applyBinds(&session, store, .reset, &listed.writer);
    try std.testing.expect(session.binds.lock == null);
    try std.testing.expectEqual(@as(u32, 0xff09), session.binds.panel_next.keysym);
    try std.testing.expectEqual(@as(u32, 8), session.binds.panel_next.modifiers);
    listed.clearRetainingCapacity();
    try applyBinds(&session, store, .list, &listed.writer);
    try std.testing.expect(std.mem.endsWith(u8, listed.written(), "lock none\n"));
    try std.testing.expect(std.mem.indexOf(u8, listed.written(), "panel-next mod1 Tab\n") != null);

    try writeBytes("/tmp/river-panels-bind-lock-old",
        \\panel-next mod1 Tab
        \\panel-previous shift mod1 Tab
        \\workspace-next mod1 Down
        \\workspace-previous mod1 Up
        \\
    );
    var older = try fresh();
    defer older.deinit();
    loadBinds(&older, "/tmp/river-panels-bind-lock-old");
    try std.testing.expect(older.binds.lock == null);
    try std.testing.expectEqual(@as(u32, 0xff09), older.binds.panel_next.keysym);
}

const ShotLog = struct {
    gpa: std.mem.Allocator,
    calls: usize = 0,
    fail: bool = false,
    args: [4][]u8 = .{ &.{}, &.{}, &.{}, &.{} },
    count: usize = 0,

    fn deinit(self: *ShotLog) void {
        for (self.args[0..self.count]) |arg| self.gpa.free(arg);
    }

    fn onShot(ctx: *anyopaque, argv: []const []const u8) anyerror!void {
        const self: *ShotLog = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        if (self.fail) return error.Screenshot;
        for (self.args[0..self.count]) |arg| self.gpa.free(arg);
        self.count = 0;
        if (argv.len != 4) return error.Screenshot;
        for (argv, 0..) |arg, index| {
            self.args[index] = try self.gpa.dupe(u8, arg);
            self.count += 1;
        }
    }
};

test "a screenshot runs grim for the output name and undo does not" {
    const cli = @import("cli.zig");
    var buf: [160]u8 = undefined;
    try std.testing.expectError(error.BadFlag, cli.parseLine("session screenshot --output 2 --file \"\"", &buf));
    try std.testing.expectError(error.MissingFlag, cli.parseLine("session screenshot --output 2", &buf));
    try std.testing.expectError(error.MissingFlag, cli.parseLine("session screenshot --file /tmp/river-panels-shot.png", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("session screenshot --output no --file /tmp/river-panels-shot.png", &buf));
    try std.testing.expectError(error.BadCommand, cli.parseLine("session screenshot", &buf));
    const spaced = try cli.parseLine("session screenshot --file \"/tmp/river panels.png\" --output 1", &buf);
    try std.testing.expectEqual(@as(OutputId, 1), spaced.screenshot.output);
    try std.testing.expectEqualStrings("/tmp/river panels.png", spaced.screenshot.path);

    const shot = try cli.parseLine("session screenshot --output 2 --file /tmp/river-panels-shot.png", &buf);
    try std.testing.expectEqual(@as(OutputId, 2), shot.screenshot.output);
    try std.testing.expectEqualStrings("/tmp/river-panels-shot.png", shot.screenshot.path);

    var session = try fresh();
    defer session.deinit();
    _ = std.os.linux.unlink("/tmp/river-panels-shot.png");
    try session.noteOutput(1, 800, 600);
    try session.noteOutput(2, 1280, 720);
    try session.noteOutputName(1, "eDP-1");
    try session.noteOutputName(2, "DP-1");
    try session.noteOutput(3, 640, 480);
    var log = ShotLog{ .gpa = std.testing.allocator };
    defer log.deinit();

    const depth = session.undoDepth();
    try takeScreenshot(&session, shot.screenshot, &log, ShotLog.onShot);
    try std.testing.expectEqual(depth, session.undoDepth());
    try std.testing.expectEqual(@as(usize, 1), log.calls);
    try std.testing.expectEqualStrings("grim", log.args[0]);
    try std.testing.expectEqualStrings("-o", log.args[1]);
    try std.testing.expectEqualStrings("DP-1", log.args[2]);
    try std.testing.expectEqualStrings("/tmp/river-panels-shot.png", log.args[3]);
    try std.testing.expect(session.share_output == null);
    try std.testing.expect(fileMissing("/tmp/river-panels-shot.png"));

    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.undo);
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expectEqual(@as(usize, 1), log.calls);
    try std.testing.expectEqual(depth, session.undoDepth());

    try std.testing.expectError(error.UnknownOutput, takeScreenshot(&session, .{ .output = 9, .path = "/tmp/river-panels-shot.png" }, &log, ShotLog.onShot));
    try std.testing.expectEqual(@as(usize, 1), log.calls);
    try std.testing.expectError(error.UnnamedOutput, takeScreenshot(&session, .{ .output = 3, .path = "/tmp/river-panels-shot.png" }, &log, ShotLog.onShot));
    try std.testing.expectEqual(@as(usize, 1), log.calls);
    try std.testing.expectError(error.BadFlag, takeScreenshot(&session, .{ .output = 2, .path = "" }, &log, ShotLog.onShot));
    try std.testing.expectEqual(@as(usize, 1), log.calls);

    session.locked = true;
    try std.testing.expectError(error.Locked, takeScreenshot(&session, shot.screenshot, &log, ShotLog.onShot));
    try std.testing.expectEqual(@as(usize, 1), log.calls);
    session.locked = false;

    log.fail = true;
    try std.testing.expectError(error.Screenshot, takeScreenshot(&session, shot.screenshot, &log, ShotLog.onShot));
    try std.testing.expectEqual(@as(usize, 2), log.calls);
    try std.testing.expect(fileMissing("/tmp/river-panels-shot.png"));
}

test "idle lock waits on an injected clock and undo leaves it" {
    const cli = @import("cli.zig");
    const store = "/tmp/river-panels-idle/idle";
    const lock_store = "/tmp/river-panels-idle/lock";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink(lock_store);

    if (idleStoreFromEnv(std.testing.allocator)) |path| {
        defer std.testing.allocator.free(path);
        try std.testing.expect(std.mem.endsWith(u8, path, "/river-panels/idle"));
    } else |_| {}

    var buf: [80]u8 = undefined;
    const set = try cli.parseLine("session idle --seconds 30", &buf);
    try std.testing.expectEqual(@as(u32, 30), set.idle.seconds);
    const zero = try cli.parseLine("session idle --seconds 0", &buf);
    try std.testing.expectEqual(@as(u32, 0), zero.idle.seconds);
    const shown = try cli.parseLine("session idle --show", &buf);
    try std.testing.expect(shown.idle == .show);
    try std.testing.expectError(error.MissingFlag, cli.parseLine("session idle --seconds", &buf));
    try std.testing.expectError(error.BadCommand, cli.parseLine("session idle", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("session idle --seconds -1", &buf));
    try std.testing.expectError(error.BadFlag, cli.parseLine("session idle --seconds 1 --show", &buf));

    var session = try fresh();
    defer session.deinit();
    var empty: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer empty.deinit();
    try applyIdle(&session, store, .show, &empty.writer);
    try std.testing.expectEqualStrings("0\n", empty.written());
    try std.testing.expect(fileMissing(store));
    try std.testing.expectEqual(@as(i32, -1), session.idlePollTimeout());

    const depth = session.undoDepth();
    try applyIdle(&session, store, .{ .seconds = 30 }, &empty.writer);
    try std.testing.expectEqual(depth, session.undoDepth());
    try std.testing.expectEqual(@as(u16, 0o600), try fileMode(store));
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expectEqualStrings("30\n", filed);

    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try applyIdle(&session, store, .show, &text.writer);
    try std.testing.expectEqualStrings("30\n", text.written());

    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.undo);
    try std.testing.expect(session.findTitle("Firefox") == null);
    const after_undo = try readStore(store);
    defer std.testing.allocator.free(after_undo);
    try std.testing.expectEqualStrings("30\n", after_undo);
    text.clearRetainingCapacity();
    try applyIdle(&session, store, .show, &text.writer);
    try std.testing.expectEqualStrings("30\n", text.written());

    var restored = try fresh();
    defer restored.deinit();
    loadIdle(&restored, store);
    text.clearRetainingCapacity();
    try applyIdle(&restored, store, .show, &text.writer);
    try std.testing.expectEqualStrings("30\n", text.written());

    try writeBytes("/tmp/river-panels-idle-bad", "nope\n");
    loadIdle(&restored, "/tmp/river-panels-idle-bad");
    text.clearRetainingCapacity();
    try applyIdle(&restored, store, .show, &text.writer);
    try std.testing.expectEqualStrings("30\n", text.written());

    var quiet = try fresh();
    defer quiet.deinit();
    try quiet.loadLock(lock_store);
    try applyIdle(&quiet, store, .{ .seconds = 10 }, &text.writer);
    quiet.setIdleClock(1000);
    quiet.setIdleClock(2000);
    try std.testing.expect(!quiet.isLocked());
    try std.testing.expectEqual(@as(i32, -1), quiet.idlePollTimeout());

    var armed = try fresh();
    defer armed.deinit();
    try armed.loadLock(lock_store);
    try armed.apply(.{ .set_passphrase = "river-panels-secret" });
    try applyIdle(&armed, store, .{ .seconds = 10 }, &text.writer);
    armed.setIdleClock(3000);
    try std.testing.expectEqual(@as(i32, 10000), armed.idlePollTimeout());
    armed.setIdleClock(3009);
    try std.testing.expect(!armed.isLocked());
    try std.testing.expectEqual(@as(i32, 1000), armed.idlePollTimeout());
    armed.noteActivity();
    armed.setIdleClock(3018);
    try std.testing.expect(!armed.isLocked());
    armed.setIdleClock(3019);
    try std.testing.expect(armed.isLocked());
    try std.testing.expectEqual(@as(i32, -1), armed.idlePollTimeout());
    armed.typeLock('a');
    armed.setIdleClock(4000);
    try std.testing.expect(armed.isLocked());
    try std.testing.expectEqual(@as(usize, 1), armed.lockDots());

    try armed.apply(.{ .unlock = "river-panels-secret" });
    try std.testing.expect(!armed.isLocked());
    try std.testing.expectEqual(@as(usize, 0), armed.lockDots());
    armed.setIdleClock(4009);
    try std.testing.expect(!armed.isLocked());
    armed.setIdleClock(4010);
    try std.testing.expect(armed.isLocked());

    try armed.apply(.{ .unlock = "river-panels-secret" });
    try applyIdle(&armed, store, .{ .seconds = 0 }, &text.writer);
    armed.setIdleClock(5000);
    armed.setIdleClock(9000);
    try std.testing.expect(!armed.isLocked());
    try std.testing.expectEqual(@as(i32, -1), armed.idlePollTimeout());
    const off = try readStore(store);
    defer std.testing.allocator.free(off);
    try std.testing.expectEqualStrings("0\n", off);
}

test "an empty pane is not a window and is not saved" {
    const store = "/tmp/river-panels-drop/layout";
    _ = std.os.linux.unlink(store);
    var session = try fresh();
    defer session.deinit();
    try session.loadLayout(store);
    try session.noteOutput(1, 800, 600);
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    const windows = session.windows.items.len;
    try session.apply(.{ .split = .{ .toward = .right } });
    try std.testing.expectEqual(windows, session.windows.items.len);
    try session.apply(.save_layout);
    const filed = try readStore(store);
    defer std.testing.allocator.free(filed);
    try std.testing.expect(std.mem.indexOf(u8, filed, "drop here") == null);
    try std.testing.expect(std.mem.indexOf(u8, filed, "Firefox") != null);

    const output = Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };
    var open = try session.arrange(output, std.testing.allocator);
    defer open.deinit();
    const pane = session.workspaces.items[session.focused_workspace].focused_pane.?;
    const empty = open.frame(pane).?;
    try std.testing.expectEqual(@as(usize, 0), empty.tabs.len);
    try std.testing.expect(empty.content.width > 0 and empty.content.height > 0);

    session.paneMut(pane).collapsed = true;
    var closed = try session.arrange(output, std.testing.allocator);
    defer closed.deinit();
    const collapsed = closed.frame(pane).?;
    try std.testing.expectEqual(@as(usize, 0), collapsed.tabs.len);
    try std.testing.expectEqual(@as(u32, 0), collapsed.content.width);
    try std.testing.expectEqual(@as(u32, 0), collapsed.content.height);
}

test "a removed output moves its windows and undo does not restore it" {
    var session = try fresh();
    defer session.deinit();
    try session.noteOutputAt(1, 0, 0, 800, 600);
    try session.noteOutputAt(2, 800, 0, 400, 300);
    try session.noteOutputName(1, "eDP-1");
    try session.noteOutputName(2, "DP-1");
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .split = .{ .toward = .right } });
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    try session.apply(.{ .move_to_output = .{ .target = .{ .title = "Terminal" }, .output = 2 } });
    try session.apply(.{ .new_window = .{ .title = "Notes" } });
    try session.apply(.{ .move_to_output = .{ .target = .{ .title = "Notes" }, .output = 2 } });
    try session.apply(.{ .place = .{
        .target = .{ .title = "Notes" },
        .rect = .{ .x = -40, .y = 700, .width = 900, .height = 500 },
    } });
    try session.shareOutput(2);
    const depth = session.undoDepth();

    try session.removeOutput(2);

    try std.testing.expectEqual(depth, session.undoDepth());
    try std.testing.expectEqual(@as(usize, 1), session.outputLen());
    try std.testing.expect(session.outputIndex(2) == null);
    try std.testing.expectEqual(@as(OutputId, 1), session.outputInfo(0).id);
    try std.testing.expect(session.share_output == null);
    const firefox = session.at(session.findTitle("Firefox").?).?;
    const terminal = session.at(session.findTitle("Terminal").?).?;
    const notes = session.at(session.findTitle("Notes").?).?;
    try std.testing.expect(firefox.pane != null);
    try std.testing.expectEqual(firefox.pane, terminal.pane);
    try std.testing.expect(!terminal.floating);
    try std.testing.expectEqual(@as(?OutputId, 1), terminal.output);
    try std.testing.expect(notes.floating);
    try std.testing.expect(notes.pane == null);
    try std.testing.expectEqual(@as(?OutputId, 1), notes.output);
    const place = notes.place.?;
    try std.testing.expectEqual(Rect{ .x = 0, .y = 100, .width = 800, .height = 500 }, place);
    try std.testing.expectEqual(@as(usize, 1), paneTotal(&session));

    try session.apply(.undo);
    try std.testing.expect(session.outputIndex(2) == null);
    try std.testing.expectEqual(@as(usize, 1), session.outputLen());
    try std.testing.expect(session.share_output == null);
    for (session.windows.items) |window| try std.testing.expect(window.output != 2);

    var kept = try fresh();
    defer kept.deinit();
    try kept.noteOutput(1, 800, 600);
    try kept.noteOutput(2, 1280, 720);
    try kept.apply(.{ .new_window = .{ .title = "Firefox" } });
    try kept.shareOutput(1);
    try kept.removeOutput(2);
    try std.testing.expectEqual(@as(?OutputId, 1), kept.share_output);
    try std.testing.expect(kept.outputIndex(2) == null);

    var low = try fresh();
    defer low.deinit();
    try low.noteOutput(5, 900, 700);
    try low.noteOutput(2, 640, 480);
    try low.apply(.{ .new_window = .{ .title = "Only" } });
    try low.apply(.{ .move_to_output = .{ .target = .{ .title = "Only" }, .output = 5 } });
    try low.removeOutput(5);
    try std.testing.expectEqual(@as(?OutputId, 2), low.at(low.findTitle("Only").?).?.output);
    try std.testing.expect(low.outputIndex(5) == null);
    try std.testing.expect(low.workspaces.items[0].root != null);

    var high = try fresh();
    defer high.deinit();
    try high.noteOutput(2, 640, 480);
    try high.noteOutput(5, 900, 700);
    try high.apply(.{ .new_window = .{ .title = "Only" } });
    try high.apply(.{ .move_to_output = .{ .target = .{ .title = "Only" }, .output = 2 } });
    try high.removeOutput(2);
    try std.testing.expectEqual(@as(?OutputId, 5), high.at(high.findTitle("Only").?).?.output);
    try std.testing.expectEqual(@as(usize, 1), high.outputLen());

    var born = try fresh();
    defer born.deinit();
    try born.noteOutput(1, 800, 600);
    try born.noteOutput(2, 1280, 720);
    try born.apply(.{ .new_window = .{ .title = "Firefox" } });
    try born.apply(.{ .split = .{ .toward = .right } });
    try born.apply(.{ .new_window = .{ .title = "Terminal" } });
    try born.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    try born.apply(.{ .move_to_output = .{ .target = .{ .title = "Terminal" }, .output = 2 } });
    try born.removeOutput(2);
    try std.testing.expectEqual(@as(usize, 1), paneTotal(&born));
    const left = born.at(born.findTitle("Firefox").?).?;
    const right = born.at(born.findTitle("Terminal").?).?;
    try std.testing.expectEqual(left.pane, right.pane);
    try std.testing.expect(left.pane != null);
    try std.testing.expectEqual(born.workspaces.items[0].root, left.pane);
    try std.testing.expect(!left.floating);
    try std.testing.expect(!right.floating);
    try std.testing.expectEqual(@as(?OutputId, 1), left.output);
    try std.testing.expectEqual(@as(?OutputId, 1), right.output);

    var third = try fresh();
    defer third.deinit();
    try third.noteOutput(1, 800, 600);
    try third.noteOutput(2, 640, 480);
    try third.noteOutput(5, 900, 700);
    try third.apply(.{ .new_window = .{ .title = "Firefox" } });
    try third.apply(.{ .new_window = .{ .title = "Mail" } });
    try third.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    try third.apply(.{ .move_to_output = .{ .target = .{ .title = "Mail" }, .output = 5 } });
    try third.removeOutput(5);
    const stayed = third.at(third.findTitle("Firefox").?).?;
    const moved = third.at(third.findTitle("Mail").?).?;
    try std.testing.expectEqual(@as(?OutputId, 2), stayed.output);
    try std.testing.expectEqual(@as(?OutputId, 1), moved.output);
    try std.testing.expect(stayed.pane != null and moved.pane != null and stayed.pane != moved.pane);
    try std.testing.expect(!moved.floating);
    var on_one = try third.arrangeOutput(1, std.testing.allocator);
    defer on_one.deinit();
    var on_two = try third.arrangeOutput(2, std.testing.allocator);
    defer on_two.deinit();
    try std.testing.expect(on_one.placement(third.findTitle("Mail").?) != null);
    try std.testing.expect(on_one.placement(third.findTitle("Firefox").?) == null);
    try std.testing.expect(on_two.placement(third.findTitle("Firefox").?) != null);
    try std.testing.expect(on_two.placement(third.findTitle("Mail").?) == null);

    var none = try fresh();
    defer none.deinit();
    try none.noteOutput(1, 800, 600);
    try none.apply(.{ .new_window = .{ .title = "Firefox" } });
    try none.apply(.{ .new_window = .{ .title = "Notes" } });
    try none.apply(.{ .place = .{
        .target = .{ .title = "Notes" },
        .rect = .{ .x = 40, .y = 50, .width = 200, .height = 100 },
    } });
    try none.shareOutput(1);
    try none.removeOutput(1);
    try std.testing.expectEqual(@as(usize, 0), none.outputLen());
    try std.testing.expect(none.share_output == null);
    try std.testing.expectEqual(@as(?OutputId, 0), none.at(none.findTitle("Firefox").?).?.output);
    const parked = none.at(none.findTitle("Notes").?).?;
    try std.testing.expect(parked.floating);
    try std.testing.expectEqual(@as(?OutputId, 0), parked.output);
    var arranged = try none.arrange(screen, std.testing.allocator);
    arranged.deinit();
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try none.writeLayout(screen, &text.writer);
    try none.apply(.undo);
    try std.testing.expectEqual(@as(usize, 0), none.outputLen());
    try std.testing.expect(none.share_output == null);
    try std.testing.expectEqual(@as(?OutputId, 0), none.at(none.findTitle("Firefox").?).?.output);
    try none.noteOutput(4, 1024, 768);
    try std.testing.expectEqual(@as(?OutputId, 4), none.at(none.findTitle("Firefox").?).?.output);
    try std.testing.expectEqual(@as(?OutputId, 4), none.at(none.findTitle("Notes").?).?.output);
}
