//! Wayland wire for river-window-management-v1.
//!
//! `Conn` reads compositor events and writes the requests the layout,
//! the adapter, and the key bindings already decided. Tests feed it bytes.
//! `runWayland` is the socket hook `river-panels session` uses when
//! `WAYLAND_DISPLAY` is set. The same process listens on the unix socket
//! `$XDG_RUNTIME_DIR/river-panels.sock`. `river-panels --live` writes one
//! layout command there. The session applies it and sends `manage_dirty`
//! so the next manage sequence proposes the new layout.
//!
//! A bar is one `wl_surface` with the `river_shell_surface_v1` role. Its
//! node is `set_position`ed to the shell rectangle, and the buffer is that
//! rectangle. Tab slots are painted into the buffer. The Grants panel paints
//! its rows into a shell surface on that window's rectangle. The fixture path
//! still prints the shell geometry.

const std = @import("std");
const linux = std.os.linux;
const river = @import("river.zig");
const chrome = @import("chrome.zig");
const cli = @import("cli.zig");
const layout = @import("layout.zig");
const outline = @import("outline.zig");
const grants = @import("grants.zig");

/// Liberation Sans Regular, SIL OFL 1.1. See share/fonts/LICENSE.LiberationSans.
const builtin_face = @import("builtin_face").bytes;

const display_id: u32 = 1;
const op_sync: u16 = 0;
const op_get_registry: u16 = 1;
const op_bind: u16 = 0;
const op_manage_finish: u16 = 2;
const op_manage_dirty: u16 = 3;
const op_render_finish: u16 = 4;
const op_get_shell: u16 = 5;
const op_window_event: u16 = 6;
const op_output_event: u16 = 7;
const op_seat_event: u16 = 8;
const op_manage_start: u16 = 2;
const op_render_start: u16 = 3;
const op_get_node: u16 = 2;
const op_propose: u16 = 3;
const op_hide: u16 = 4;
const op_show: u16 = 5;
const op_close: u16 = 1;
const op_set_position: u16 = 1;
const op_place_top: u16 = 2;
const op_place_bottom: u16 = 3;
const op_place_above: u16 = 4;
const op_focus: u16 = 1;
const op_clear_focus: u16 = 3;
const op_use_ssd: u16 = 7;
const op_set_tiled: u16 = 9;
const op_content_clip: u16 = 22;
const op_get_pointer: u16 = 0;
const op_get_keyboard: u16 = 1;
const op_create_region: u16 = 1;
const op_region_add: u16 = 1;
const op_set_input_region: u16 = 5;
const op_shape_pointer: u16 = 1;
const op_set_shape: u16 = 1;
const shape_default: u32 = 1;
const op_get_xkb: u16 = 1;
const op_enable: u16 = 2;
const manager_version: u32 = 7;
const xkb_version: u32 = 3;
const op_create_surface: u16 = 0;
const op_create_pool: u16 = 0;
const op_create_buffer: u16 = 0;
const op_shell_node: u16 = 1;
const op_attach: u16 = 1;
const op_damage: u16 = 2;
const op_shell_sync: u16 = 2;
const op_commit: u16 = 6;
const shm_argb8888: u32 = 0;
const color_idle: u32 = 0xFF2C2C2C;
const color_unselected: u32 = 0xFF3A3A3A;
const color_selected: u32 = 0xFFE6E6E6;
const color_ink: u32 = 0xFF1A1A1A;
const color_icon: u32 = 0xFF3D7A5A;
/// Rubberband fill base (teal). Alpha is applied from drag progress.
const color_rubber_rgb: u32 = 0x003D7A5A;
const color_rubber_border: u32 = 0xCCE6E6E6;
const btn_left: u32 = 0x110;
const btn_right: u32 = 0x111;
const list_row_w: u32 = 64;
const list_row_h: u32 = 16;
const list_rows = [_][]const u8{ "top", "left", "bottom", "right", "name", "icon", "id", "float" };
const row_collapse = list_rows.len;
const row_flyout = list_rows.len + 1;
const row_pin = list_rows.len + 2;
const row_close = list_rows.len + 3;
const row_maximize = list_rows.len + 4;
const row_undo = list_rows.len + 5;

const NodeSlot = struct { window: u32, node: u32 };
const OutFd = struct { at: usize, len: usize, fd: i32 };
const Map = struct { ptr: [*]u8, len: usize, fd: i32 };
const Slot = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    selected: bool,
    name: [64]u8 = @splat(0),
    name_len: u8 = 0,
    paint: [16]u8 = @splat(0),
    paint_len: u8 = 0,
    /// Layout window that owns this painted slot. Zero when the slot has no window.
    window: u64 = 0,
};
const BarSpec = struct {
    pane: u32 = 0,
    edge: [8]u8 = @splat(0),
    edge_len: u8 = 0,
    label: [16]u8 = @splat(0),
    label_len: u8 = 0,
    orient: [16]u8 = @splat(0),
    orient_len: u8 = 0,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    slots: std.ArrayList(Slot) = .empty,
    output: u32 = 0,
};
const ContentSpec = struct {
    pane: u32 = 0,
    output: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
};
const Cover = struct {
    output: u32,
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    seen: bool = false,
    /// Password marks painted into the buffer. A change redraws the cover.
    typed: usize = 0,
    pixels: []u32,
};

const Bar = struct {
    pane: u32,
    output: u32 = 0,
    edge: [8]u8 = @splat(0),
    edge_len: u8 = 0,
    label: [16]u8 = @splat(0),
    label_len: u8 = 0,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    surface: u32,
    shell: u32,
    node: u32,
    pixels: []u32,
    slots: std.ArrayList(Slot) = .empty,
    placed: bool = false,
    seen: bool = false,
};
const Drop = struct {
    pane: u32,
    output: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    surface: u32,
    shell: u32,
    node: u32,
    pixels: []u32,
    placed: bool = false,
    seen: bool = false,
};
const Drag = struct {
    title: [64]u8 = @splat(0),
    title_len: u8 = 0,
    window: u64 = 0,
    pane: u32 = 0,
    origin_x: i32 = 0,
    origin_y: i32 = 0,
    press_x: i32 = 0,
    press_y: i32 = 0,
    home_x: i32 = 0,
    home_y: i32 = 0,
    home_w: u32 = 0,
    home_h: u32 = 0,
    /// A parentless float. Its rectangle follows the pointer.
    floating: bool = false,
    /// Tiled drag has lifted the window into a live float (moving-window animation).
    lifted: bool = false,
    /// Pane the lifted window came from (kept empty until drop/cancel).
    home_pane: ?u32 = null,
    /// The split under the pointer. Motion sets its ratio with no undo entry.
    ratio_node: ?layout.NodeId = null,
    ratio_bps: u16 = 5000,
    ratio_axis: layout.SplitAxis = .horizontal,
    ratio_bounds: layout.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// An outer edge of a parentless float. Motion resizes; the bar still moves.
    resize_window: ?layout.WindowId = null,
    resize_side: layout.TabEdge = .right,
    resize_home: layout.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
};

const Rubberband = struct {
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    progress: u16 = 0,
    pixels: []u32,
};

/// Desired rubberband while a drag is live. Painted only inside manage/render.
const RubberWant = struct {
    rect: layout.Rect,
    progress: u16,
};

const EdgeOffer = struct {
    toward: layout.SplitToward,
    inset: i32,
};

const GripKind = union(enum) {
    split: layout.NodeId,
    edge: struct {
        window: layout.WindowId,
        side: layout.TabEdge,
    },
};

const Desk = struct {
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    pixels: []u32,
};

const Grip = struct {
    kind: GripKind,
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    seen: bool = false,
    pixels: []u32,
};
const Point = struct { x: i32, y: i32 };
const ListPick = union(enum) {
    edge: layout.TabEdge,
    label: layout.LabelMode,
    float: void,
    collapse: void,
    flyout: void,
    pin: void,
    close: void,
    maximize: void,
    undo: void,
    visit_end: void,
};
const EdgeList = struct {
    surface: u32,
    shell: u32,
    node: u32,
    row_x: i32,
    row_y: i32,
    width: u32,
    height: u32,
    pane: u32,
    edge: [8]u8 = @splat(0),
    edge_len: u8 = 0,
    /// The tab under the pointer when the list opened.
    name: [64]u8 = @splat(0),
    name_len: u8 = 0,
    /// The pane was collapsed when the list opened, so the last row says expand.
    collapsed: bool = false,
    /// The selected window is a flyout, so that row says dock.
    flown: bool = false,
    /// The focused window in the pane is pinned, so that row says unpin.
    pinned: bool = false,
    /// That window is maximized, so that row says restore.
    maximized: bool = false,
    /// The selected window is visiting, so the list has a visit end row.
    visiting: bool = false,
    pixels: []u32,
};
const Hit = struct {
    pane: u32,
    name: [64]u8 = @splat(0),
    name_len: u8 = 0,
    window: u64 = 0,
};
const HoverAt = struct { surface: u32, x: i32, y: i32 };
const KeySlot = struct { id: u32, keysym: u32, modifiers: u32 };
const OutputSlot = struct {
    id: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    have_position: bool = false,
    have_dimensions: bool = false,
    sent: bool = false,
    /// Registry name of the corresponding wl_output, from river_output_v1.wl_output.
    wl_global: ?u32 = null,
    display: [64]u8 = @splat(0),
    display_len: u8 = 0,
};
const WlOutput = struct {
    global: u32,
    id: u32,
    display: [64]u8 = @splat(0),
    display_len: u8 = 0,
};

const GrantSheet = struct {
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    pixels: []u32,
};

/// Confirm card for trailing panel-bar X close-all.
const CloseAsk = struct {
    surface: u32,
    shell: u32,
    node: u32,
    pane: u32,
    tab_count: usize,
    ask_checked: bool = true,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    pixels: []u32,
};

/// Full-output Super-key overview overlay (RP-85).
const OverviewUi = struct {
    surface: u32,
    shell: u32,
    node: u32,
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    placed: bool = false,
    pixels: []u32,
    entries: []layout.OverviewEntry = &.{},
};

pub const Conn = struct {
    gpa: std.mem.Allocator,
    adapter: river.Adapter,
    inbox: std.ArrayList(u8) = .empty,
    read_at: usize = 0,
    out: std.ArrayList(u8) = .empty,
    next_id: u32 = 2,
    registry: u32 = 0,
    callback: u32 = 0,
    manager: u32 = 0,
    xkb: u32 = 0,
    seat: u32 = 0,
    wl_seat: u32 = 0,
    pointer: u32 = 0,
    keyboard: u32 = 0,
    keyboard_mods: u32 = 0,
    pointer_surface: u32 = 0,
    pointer_serial: u32 = 0,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,
    hover_at: ?HoverAt = null,
    cursor_manager: u32 = 0,
    cursor_device: u32 = 0,
    drag: ?Drag = null,
    list: ?EdgeList = null,
    sheet: ?GrantSheet = null,
    close_ask: ?CloseAsk = null,
    overview_ui: ?OverviewUi = null,
    /// Seat bindings currently include overview type-to-search keys.
    overview_keys_bound: bool = false,
    nodes: std.ArrayList(NodeSlot) = .empty,
    keys: std.ArrayList(KeySlot) = .empty,
    outputs: std.ArrayList(OutputSlot) = .empty,
    wl_outputs: std.ArrayList(WlOutput) = .empty,
    bindings_sent: bool = false,
    finished: bool = false,
    /// Set when a grant watch keeps the control socket open.
    hold_fd: ?i32 = null,
    compositor: u32 = 0,
    shm: u32 = 0,
    bars: std.ArrayList(Bar) = .empty,
    drops: std.ArrayList(Drop) = .empty,
    covers: std.ArrayList(Cover) = .empty,
    grips: std.ArrayList(Grip) = .empty,
    rubberband: ?Rubberband = null,
    /// Pending preview from pointer motion; `syncRubberband` applies it in manage/render.
    rubber_want: ?RubberWant = null,
    desk: ?Desk = null,
    maps: std.ArrayList(Map) = .empty,
    out_fds: std.ArrayList(OutFd) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Conn {
        return .{
            .gpa = gpa,
            .adapter = try river.Adapter.init(gpa),
        };
    }

    pub fn deinit(self: *Conn) void {
        for (self.bars.items) |*bar| {
            bar.slots.deinit(self.gpa);
            self.gpa.free(bar.pixels);
        }
        self.bars.deinit(self.gpa);
        for (self.drops.items) |drop| self.gpa.free(drop.pixels);
        self.drops.deinit(self.gpa);
        for (self.covers.items) |cover| self.gpa.free(cover.pixels);
        self.covers.deinit(self.gpa);
        for (self.grips.items) |grip| self.gpa.free(grip.pixels);
        self.grips.deinit(self.gpa);
        if (self.rubberband) |band| self.gpa.free(band.pixels);
        if (self.desk) |desk| self.gpa.free(desk.pixels);
        if (self.list) |list| self.gpa.free(list.pixels);
        if (self.sheet) |sheet| self.gpa.free(sheet.pixels);
        if (self.close_ask) |ask| self.gpa.free(ask.pixels);
        if (self.overview_ui) |ui| {
            self.gpa.free(ui.pixels);
            self.gpa.free(ui.entries);
        }
        for (self.maps.items) |map| {
            _ = linux.munmap(map.ptr, map.len);
            _ = linux.close(map.fd);
        }
        self.maps.deinit(self.gpa);
        self.out_fds.deinit(self.gpa);
        self.inbox.deinit(self.gpa);
        self.out.deinit(self.gpa);
        self.nodes.deinit(self.gpa);
        self.keys.deinit(self.gpa);
        self.outputs.deinit(self.gpa);
        self.wl_outputs.deinit(self.gpa);
        self.adapter.deinit();
    }

    pub fn start(self: *Conn) !void {
        self.registry = self.allocId();
        self.callback = self.allocId();
        const registry = try begin(&self.out, self.gpa, display_id, op_get_registry);
        try putU32(&self.out, self.gpa, self.registry);
        end(&self.out, registry);
        const sync = try begin(&self.out, self.gpa, display_id, op_sync);
        try putU32(&self.out, self.gpa, self.callback);
        end(&self.out, sync);
    }

    pub fn push(self: *Conn, bytes: []const u8) !void {
        try self.inbox.appendSlice(self.gpa, bytes);
        try self.drain();
    }

    fn drain(self: *Conn) !void {
        while (self.inbox.items.len - self.read_at >= 8) {
            const header = self.inbox.items[self.read_at..];
            const word = std.mem.readInt(u32, header[4..8], .little);
            const size: usize = word >> 16;
            if (size < 8 or size % 4 != 0) return error.Protocol;
            if (header.len < size) return;
            try self.dispatch(header[0..size]);
            self.read_at += size;
        }
        if (self.read_at > 0 and self.read_at == self.inbox.items.len) {
            self.inbox.clearRetainingCapacity();
            self.read_at = 0;
        }
    }

    fn dispatch(self: *Conn, msg: []const u8) !void {
        const object = std.mem.readInt(u32, msg[0..4], .little);
        const opcode: u16 = @truncate(std.mem.readInt(u32, msg[4..8], .little));
        var rest = msg[8..];
        if (object == display_id) {
            if (opcode == 0) {
                // wl_display.error: object, code, message. Log then fail so a
                // bad request is visible in the nested desk log.
                const bad = takeU32(&rest) catch 0;
                const code = takeU32(&rest) catch 0;
                const note = takeString(&rest) catch "";
                std.debug.print("wl_display.error object={d} code={d} {s}\n", .{ bad, code, note });
                return error.Protocol;
            }
            return;
        }
        if (object == self.registry) {
            if (opcode == 0) try self.onGlobal(&rest);
            return;
        }
        if (object == self.manager) {
            try self.onManager(opcode, &rest);
            return;
        }
        if (self.nodeOf(object) != null) {
            switch (opcode) {
                4 => try self.onTitle(object, &rest),
                3 => try self.onAppId(object, &rest),
                2 => try self.onDimensions(object, &rest),
                5 => try self.onParent(object, &rest),
                6 => try self.onDecorationHint(object, &rest),
                0 => try self.forgetClosed(object),
                else => {},
            }
            return;
        }
        // Seat keys before outputs: fixture servers use low ids (output 20)
        // while allocId walks the same range, so an extra bind can share an id.
        if (self.keyOf(object) != null) {
            try self.onKey(object, opcode);
            return;
        }
        if (self.outputIndex(object)) |index| {
            try self.onOutput(index, opcode, &rest);
            return;
        }
        if (self.wlOutputIndex(object)) |index| {
            try self.onWlOutput(index, opcode, &rest);
            return;
        }
        if (self.keyboard != 0 and object == self.keyboard) try self.onKeyboard(opcode, &rest);
        if (self.pointer != 0 and object == self.pointer) try self.onPointer(opcode, &rest);
    }

    fn onKeyboard(self: *Conn, opcode: u16, rest: *[]const u8) !void {
        self.adapter.session.noteActivity();
        switch (opcode) {
            4 => {
                if (rest.len < 8) return;
                _ = try takeU32(rest);
                self.keyboard_mods = try takeU32(rest);
            },
            3 => {
                if (rest.len < 16) return;
                _ = try takeU32(rest);
                _ = try takeU32(rest);
                const key = try takeU32(rest);
                const state = try takeU32(rest);
                if (state != 1) return;
                const sym = evdevKeysym(key, self.keyboard_mods) orelse return;
                if (self.adapter.session.isLocked()) {
                    self.adapter.session.typeLock(sym);
                    try self.paintCovers();
                    return;
                }
                if (self.adapter.session.isOverviewOpen()) {
                    if (sym == 0xff0d) {
                        self.activateOverviewSelected();
                        return;
                    }
                    self.adapter.session.typeOverview(sym);
                    self.markDirty();
                }
            },
            else => {},
        }
    }

    fn onGlobal(self: *Conn, rest: *[]const u8) !void {
        const name = try takeU32(rest);
        const interface = try takeString(rest);
        const version = try takeU32(rest);
        if (std.mem.eql(u8, interface, "river_window_manager_v1")) {
            const use = @min(version, manager_version);
            self.manager = try self.bind(name, interface, use);
        } else if (std.mem.eql(u8, interface, "river_xkb_bindings_v1")) {
            const use = @min(version, xkb_version);
            self.xkb = try self.bind(name, interface, use);
        } else if (std.mem.eql(u8, interface, "wl_compositor")) {
            self.compositor = try self.bind(name, interface, @min(version, 4));
        } else if (std.mem.eql(u8, interface, "wl_shm")) {
            self.shm = try self.bind(name, interface, @min(version, 1));
        } else if (std.mem.eql(u8, interface, "wl_seat") and self.wl_seat == 0) {
            self.wl_seat = try self.bind(name, interface, @min(version, 7));
            self.pointer = self.allocId();
            const at = try begin(&self.out, self.gpa, self.wl_seat, op_get_pointer);
            try putU32(&self.out, self.gpa, self.pointer);
            end(&self.out, at);
            self.keyboard = self.allocId();
            const keys = try begin(&self.out, self.gpa, self.wl_seat, op_get_keyboard);
            try putU32(&self.out, self.gpa, self.keyboard);
            end(&self.out, keys);
            try self.ensureCursor();
        } else if (std.mem.eql(u8, interface, "wp_cursor_shape_manager_v1") and self.cursor_manager == 0) {
            self.cursor_manager = try self.bind(name, interface, @min(version, 1));
            try self.ensureCursor();
        } else if (std.mem.eql(u8, interface, "wl_output")) {
            const id = try self.bind(name, interface, @min(version, 4));
            try self.wl_outputs.append(self.gpa, .{ .global = name, .id = id });
        }
    }

    fn ensureCursor(self: *Conn) !void {
        if (self.cursor_device != 0 or self.cursor_manager == 0 or self.pointer == 0) return;
        self.cursor_device = self.allocId();
        const at = try begin(&self.out, self.gpa, self.cursor_manager, op_shape_pointer);
        try putU32(&self.out, self.gpa, self.cursor_device);
        try putU32(&self.out, self.gpa, self.pointer);
        end(&self.out, at);
    }

    fn onManager(self: *Conn, opcode: u16, rest: *[]const u8) !void {
        switch (opcode) {
            0 => return error.Unavailable,
            1 => self.finished = true,
            op_manage_start => try self.answer(true),
            op_render_start => try self.answer(false),
            op_window_event => {
                const id = try takeU32(rest);
                try self.adapter.push(.{ .window = id });
                const node = self.allocId();
                try self.nodes.append(self.gpa, .{ .window = id, .node = node });
                const at = try begin(&self.out, self.gpa, id, op_get_node);
                try putU32(&self.out, self.gpa, node);
                end(&self.out, at);
            },
            op_output_event => {
                const id = try takeU32(rest);
                if (self.outputIndex(id) == null) try self.outputs.append(self.gpa, .{ .id = id });
            },
            op_seat_event => self.seat = try takeU32(rest),
            else => {},
        }
    }

    fn outputIndex(self: *const Conn, object: u32) ?usize {
        for (self.outputs.items, 0..) |slot, index| if (slot.id == object) return index;
        return null;
    }

    fn wlOutputIndex(self: *const Conn, object: u32) ?usize {
        for (self.wl_outputs.items, 0..) |slot, index| if (slot.id == object) return index;
        return null;
    }

    fn rememberDisplay(slot: *OutputSlot, text: []const u8) void {
        const len: u8 = @intCast(@min(text.len, slot.display.len));
        @memcpy(slot.display[0..len], text[0..len]);
        slot.display_len = len;
    }

    fn noteDisplay(self: *Conn, slot: *const OutputSlot) !void {
        if (!slot.sent or slot.display_len == 0) return;
        try self.adapter.session.noteOutputName(slot.id, slot.display[0..slot.display_len]);
    }

    fn onWlOutput(self: *Conn, index: usize, opcode: u16, rest: *[]const u8) !void {
        // wl_output.name is event 4. The other events are not the chooser's line.
        if (opcode != 4) return;
        const text = takeString(rest) catch return;
        const len: u8 = @intCast(@min(text.len, self.wl_outputs.items[index].display.len));
        @memcpy(self.wl_outputs.items[index].display[0..len], text[0..len]);
        self.wl_outputs.items[index].display_len = len;
        const global = self.wl_outputs.items[index].global;
        for (self.outputs.items) |*slot| {
            if (slot.wl_global != global) continue;
            rememberDisplay(slot, text);
            try self.noteDisplay(slot);
        }
    }

    fn onOutput(self: *Conn, index: usize, opcode: u16, rest: *[]const u8) !void {
        var slot = self.outputs.items[index];
        var changed = false;
        switch (opcode) {
            0 => {
                // river_output_v1.removed. The object is gone; destroy it after
                // the windows have moved and its shell surfaces are dropped.
                const id = slot.id;
                try self.adapter.session.removeOutput(id);
                self.forgetOutputChrome(id);
                self.destroyObject(id) catch {};
                _ = self.outputs.orderedRemove(index);
                if (self.adapter.output_id == null or self.adapter.output_id.? == id) {
                    if (lowestOutput(&self.adapter.session)) |info| {
                        self.adapter.output_id = info.id;
                        self.adapter.origin_x = info.x;
                        self.adapter.origin_y = info.y;
                        self.adapter.output = .{
                            .x = 0,
                            .y = 0,
                            .width = info.logicalWidth(),
                            .height = info.logicalHeight(),
                        };
                    } else {
                        self.adapter.output_id = null;
                        self.adapter.output = null;
                        self.adapter.origin_x = 0;
                        self.adapter.origin_y = 0;
                    }
                }
                return;
            },
            1 => {
                const global = try takeU32(rest);
                slot.wl_global = global;
                for (self.wl_outputs.items) |known| {
                    if (known.global != global or known.display_len == 0) continue;
                    rememberDisplay(&slot, known.display[0..known.display_len]);
                    break;
                }
                self.outputs.items[index] = slot;
                try self.noteDisplay(&slot);
                return;
            },
            2 => {
                const x = try takeI32(rest);
                const y = try takeI32(rest);
                changed = !slot.have_position or slot.x != x or slot.y != y;
                slot.x = x;
                slot.y = y;
                slot.have_position = true;
            },
            3 => {
                const width = try takeI32(rest);
                const height = try takeI32(rest);
                if (width < 0 or height < 0) {
                    self.outputs.items[index] = slot;
                    return;
                }
                const next_w: u32 = @intCast(width);
                const next_h: u32 = @intCast(height);
                changed = !slot.have_dimensions or slot.width != next_w or slot.height != next_h;
                slot.width = next_w;
                slot.height = next_h;
                slot.have_dimensions = true;
            },
            else => return,
        }
        self.outputs.items[index] = slot;
        if (!slot.have_position or !slot.have_dimensions) return;
        if (slot.sent and !changed) return;
        slot.sent = true;
        self.outputs.items[index] = slot;
        try self.adapter.push(.{ .output = .{
            .id = slot.id,
            .x = slot.x,
            .y = slot.y,
            .width = slot.width,
            .height = slot.height,
        } });
        try self.noteDisplay(&self.outputs.items[index]);
    }

    fn onAppId(self: *Conn, window: u32, rest: *[]const u8) !void {
        const text = takeString(rest) catch return;
        const app: ?[]const u8 = if (text.len == 0) null else text;
        self.adapter.push(.{ .app_id = .{ .window = window, .text = app } }) catch {};
    }

    fn onTitle(self: *Conn, window: u32, rest: *[]const u8) !void {
        const title = try takeString(rest);
        self.adapter.push(.{ .title = .{ .window = window, .text = title } }) catch {};
    }

    fn onDimensions(self: *Conn, window: u32, rest: *[]const u8) !void {
        const width = try takeI32(rest);
        const height = try takeI32(rest);
        if (width < 0 or height < 0) return;
        self.adapter.push(.{ .dimensions = .{
            .window = window,
            .width = @intCast(width),
            .height = @intCast(height),
        } }) catch {};
    }

    fn onParent(self: *Conn, window: u32, rest: *[]const u8) !void {
        const parent_id = try takeU32(rest);
        const parent: ?u32 = if (parent_id == 0) null else parent_id;
        self.adapter.push(.{ .parent = .{ .window = window, .parent = parent } }) catch {};
    }

    fn onDecorationHint(self: *Conn, window: u32, rest: *[]const u8) !void {
        const hint = try takeU32(rest);
        self.adapter.push(.{ .decoration_hint = .{ .window = window, .hint = hint } }) catch {};
    }

    fn onPointer(self: *Conn, opcode: u16, rest: *[]const u8) !void {
        self.adapter.session.noteActivity();
        switch (opcode) {
            0 => {
                self.pointer_serial = try takeU32(rest);
                self.pointer_surface = try takeU32(rest);
                self.pointer_x = fixedToInt(try takeI32(rest));
                self.pointer_y = fixedToInt(try takeI32(rest));
                if (self.overChrome()) try self.setCursorDefault();
                try self.syncHover();
            },
            1 => {
                _ = try takeU32(rest);
                const surface = try takeU32(rest);
                if (surface == self.pointer_surface) self.pointer_surface = 0;
                try self.syncHover();
            },
            2 => {
                _ = try takeU32(rest);
                self.pointer_x = fixedToInt(try takeI32(rest));
                self.pointer_y = fixedToInt(try takeI32(rest));
                if (self.drag) |drag| {
                    if (drag.resize_window != null) self.shiftResize(drag) else if (drag.ratio_node != null) self.shiftRatio(drag) else if (drag.floating) {
                        self.shiftFloat(drag);
                        self.shiftDropPreview(drag);
                    } else self.shiftTabDrag(drag);
                }
                if (self.overChrome()) try self.setCursorDefault();
                try self.syncHover();
            },
            3 => {
                _ = try takeU32(rest);
                _ = try takeU32(rest);
                const button = try takeU32(rest);
                const state = try takeU32(rest);
                if (state == 1) self.pressPointer(button) else self.releaseTab();
            },
            else => {},
        }
    }

    fn setCursorDefault(self: *Conn) !void {
        if (self.cursor_device == 0) return;
        const at = try begin(&self.out, self.gpa, self.cursor_device, op_set_shape);
        try putU32(&self.out, self.gpa, self.pointer_serial);
        try putU32(&self.out, self.gpa, shape_default);
        end(&self.out, at);
    }

    fn pointerGlobal(self: *const Conn) ?Point {
        if (self.drag) |drag| {
            return .{ .x = drag.origin_x + self.pointer_x, .y = drag.origin_y + self.pointer_y };
        }
        if (self.barBySurface(self.pointer_surface)) |bar| {
            return .{ .x = bar.x + self.pointer_x, .y = bar.y + self.pointer_y };
        }
        if (self.gripBySurface(self.pointer_surface)) |grip| {
            return .{ .x = grip.x + self.pointer_x, .y = grip.y + self.pointer_y };
        }
        return null;
    }

    fn slotAt(self: *const Conn, point: ?Point) ?Hit {
        const at = point orelse return null;
        const radius = self.adapter.session.theme.radius;
        for (self.bars.items) |*bar| {
            for (bar.slots.items) |tab| {
                if (!insideSlot(tab, at, radius)) continue;
                var hit = Hit{ .pane = bar.pane, .window = tab.window };
                hit.name_len = tab.name_len;
                @memcpy(hit.name[0..tab.name_len], tab.name[0..tab.name_len]);
                return hit;
            }
        }
        return null;
    }

    fn overChrome(self: *const Conn) bool {
        if (self.overList() or self.overSheet()) return true;
        const point = self.pointerGlobal();
        return self.slotAt(point) != null or self.gripAt(point) != null or self.addAt(point) != null or self.controlAt(point) != null;
    }

    fn barAt(self: *const Conn, point: Point) ?*const Bar {
        for (self.bars.items) |*bar| {
            if (bar.width == 0 or bar.height == 0) continue;
            // Whole bar, including the add button and trailing controls after the tabs.
            const right = bar.x + @as(i32, @intCast(bar.width));
            const bottom = bar.y + @as(i32, @intCast(bar.height));
            if (point.x < bar.x or point.y < bar.y) continue;
            if (point.x >= right or point.y >= bottom) continue;
            return bar;
        }
        return null;
    }

    fn pressPointer(self: *Conn, button: u32) void {
        if (self.adapter.session.isLocked()) return;
        if (button == btn_right) {
            self.openList();
            return;
        }
        if (button != btn_left) return;
        if (self.gripBySurface(self.pointer_surface)) |grip| {
            switch (grip.kind) {
                .split => self.beginRatio(grip),
                .edge => self.beginResize(grip),
            }
            return;
        }
        if (self.close_ask != null) {
            self.pressCloseAsk();
            return;
        }
        if (self.adapter.session.isOverviewOpen()) {
            self.pressOverview();
            return;
        }
        if (self.list != null) {
            if (self.listRow()) |pick| switch (pick) {
                .edge => |edge| self.chooseEdge(edge),
                .label => |mode| self.chooseLabel(mode),
                .float => self.chooseFloat(),
                .collapse => self.chooseCollapse(),
                .flyout => self.chooseFlyout(),
                .pin => self.choosePin(),
                .close => self.chooseClose(),
                .maximize => self.chooseMaximize(),
                .undo => self.chooseUndo(),
                .visit_end => self.chooseVisitEnd(),
            } else self.closeList();
            return;
        }
        if (self.overSheet()) {
            self.pickGrant();
            return;
        }
        if (self.controlAt(self.pointerGlobal())) |hit| {
            self.pressControl(hit.pane, hit.kind);
            return;
        }
        if (self.addAt(self.pointerGlobal())) |hit| {
            self.pressAdd(hit.pane, hit.edge);
            return;
        }
        if (self.tabCloseAt(self.pointerGlobal())) |hit| {
            self.adapter.apply(.{ .close = .{ .id = hit.window } }) catch {};
            self.markDirty();
            return;
        }
        if (self.gripAt(self.pointerGlobal())) |pane| {
            self.pressGrip(pane);
            return;
        }
        self.pressTab();
    }

    const ControlHit = struct { pane: u32, kind: layout.BarControl };
    const AddHit = struct { pane: u32, edge: layout.TabEdge };

    fn gripAt(self: *const Conn, point: ?Point) ?u32 {
        const at = point orelse return null;
        for (self.bars.items) |*bar| {
            if (bar.slots.items.len == 0 or bar.width == 0 or bar.height == 0) continue;
            const edge = tabEdge(bar.edge[0..bar.edge_len]);
            const grip = layout.barGrip(edge, @intCast(bar.width), @intCast(bar.height));
            if (grip.width <= 0 or grip.height <= 0) continue;
            const left = bar.x + grip.x;
            const top = bar.y + grip.y;
            if (at.x < left or at.y < top) continue;
            if (at.x >= left + grip.width or at.y >= top + grip.height) continue;
            return bar.pane;
        }
        return null;
    }

    /// Grip drags the pane's selected window (Herdr panel handle), not tab 1's face.
    fn pressGrip(self: *Conn, pane: u32) void {
        const bar = self.barForPane(pane) orelse return;
        const id = self.selectedIn(pane) orelse return;
        const title = self.adapter.session.windowTitle(id) orelse return;
        self.focusHit(id, title);
        var drag = Drag{
            .pane = pane,
            .window = id,
            .origin_x = bar.x,
            .origin_y = bar.y,
            .press_x = self.pointer_x,
            .press_y = self.pointer_y,
        };
        if (self.floatOuter(pane)) |outer| {
            drag.floating = true;
            if (self.adapter.session.restoreMaximizedFloat(id, bar.x, self.pointer_x)) |home| {
                drag.home_x = home.x;
                drag.home_y = home.y;
                drag.home_w = home.width;
                drag.home_h = home.height;
                drag.press_x = bar.x + self.pointer_x - home.x;
                drag.press_y = bar.y + self.pointer_y - home.y;
            } else {
                drag.home_x = outer.x;
                drag.home_y = outer.y;
                drag.home_w = outer.width;
                drag.home_h = outer.height;
            }
        }
        drag.title_len = @intCast(@min(title.len, drag.title.len));
        @memcpy(drag.title[0..drag.title_len], title[0..drag.title_len]);
        self.drag = drag;
    }

    fn controlAt(self: *const Conn, point: ?Point) ?ControlHit {
        const at = point orelse return null;
        for (self.bars.items) |*bar| {
            if (bar.slots.items.len == 0 or bar.width == 0 or bar.height == 0) continue;
            const boxes = layout.barControls(tabEdge(bar.edge[0..bar.edge_len]), @intCast(bar.width), @intCast(bar.height));
            for (boxes) |box| {
                if (box.width <= 0 or box.height <= 0) continue;
                const left = bar.x + box.x;
                const top = bar.y + box.y;
                if (at.x < left or at.y < top) continue;
                if (at.x >= left + box.width or at.y >= top + box.height) continue;
                return .{ .pane = bar.pane, .kind = box.kind };
            }
        }
        return null;
    }

    fn addAt(self: *const Conn, point: ?Point) ?AddHit {
        const at = point orelse return null;
        for (self.bars.items) |*bar| {
            if (bar.slots.items.len == 0 or bar.width == 0 or bar.height == 0) continue;
            const edge = tabEdge(bar.edge[0..bar.edge_len]);
            const pane_tabs = self.paneTabCount(bar.pane, bar.slots.items.len);
            const box = addBoxForSlotsCounted(edge, bar.x, bar.y, @intCast(bar.width), @intCast(bar.height), bar.slots.items, pane_tabs);
            if (box.width <= 0 or box.height <= 0) continue;
            const left = bar.x + box.x;
            const top = bar.y + box.y;
            if (at.x < left or at.y < top) continue;
            if (at.x >= left + box.width or at.y >= top + box.height) continue;
            return .{ .pane = bar.pane, .edge = edge };
        }
        return null;
    }

    fn tabCloseAt(self: *const Conn, point: ?Point) ?Hit {
        const at = point orelse return null;
        for (self.bars.items) |*bar| {
            if (bar.slots.items.len == 0 or bar.width == 0 or bar.height == 0) continue;
            const edge = tabEdge(bar.edge[0..bar.edge_len]);
            const pane_tabs = self.paneTabCount(bar.pane, bar.slots.items.len);
            const show = layout.showTabClose(edge, self.barIsIconRail(bar), pane_tabs);
            for (bar.slots.items) |tab| {
                if (tab.window == 0) continue;
                const local_x = tab.x - bar.x;
                const local_y = tab.y - bar.y;
                const box = layout.tabCloseBox(edge, local_x, local_y, tab.width, tab.height, show);
                if (box.width <= 0 or box.height <= 0) continue;
                const left = bar.x + box.x;
                const top = bar.y + box.y;
                if (at.x < left or at.y < top) continue;
                if (at.x >= left + box.width or at.y >= top + box.height) continue;
                var hit = Hit{ .pane = bar.pane, .window = tab.window };
                hit.name_len = tab.name_len;
                @memcpy(hit.name[0..tab.name_len], tab.name[0..tab.name_len]);
                return hit;
            }
        }
        return null;
    }

    fn barIsIconRail(_: *const Conn, bar: *const Bar) bool {
        // Side bars in icon mode hide the per-tab X (Herdr rail).
        const edge = tabEdge(bar.edge[0..bar.edge_len]);
        if (edge != .left and edge != .right) return false;
        return std.mem.eql(u8, bar.label[0..bar.label_len], "icon");
    }

    fn paneTabCount(self: *const Conn, pane: u32, slot_fallback: usize) usize {
        if (layout.floatBarWindow(pane) != null) return slot_fallback;
        return self.adapter.session.tabCount(pane);
    }

    fn pressAdd(self: *Conn, pane: u32, edge: layout.TabEdge) void {
        self.adapter.apply(.{ .add_tab = .{ .pane = pane, .edge = edge } }) catch {};
        self.markDirty();
    }

    fn pressControl(self: *Conn, pane: u32, kind: layout.BarControl) void {
        const id = self.selectedIn(pane) orelse return;
        switch (kind) {
            .gear => {
                self.openListForPane(pane, id);
                return;
            },
            .collapse => {
                if (self.controlCollapsed(pane)) {
                    self.adapter.apply(.{ .expand = .{ .id = id } }) catch {};
                } else {
                    self.adapter.apply(.{ .collapse = .{ .id = id } }) catch {};
                }
            },
            .maximize => {
                if (self.windowMaximized(id)) {
                    self.adapter.apply(.unmaximize) catch {};
                } else {
                    self.adapter.apply(.{ .maximize = .{ .id = id } }) catch {};
                }
            },
            .close => {
                self.requestClosePane(pane);
                return;
            },
        }
        self.markDirty();
    }

    fn requestClosePane(self: *Conn, pane: u32) void {
        // Float chrome has no session tab list; treat it as one window to close.
        if (self.paneTabCount(pane, 1) == 0) return;
        if (self.adapter.session.ask_panel_close) {
            self.openCloseAsk(pane);
            return;
        }
        self.closePaneNow(pane);
    }

    /// Ask River to close each client, then drop them from the layout in one undo step.
    fn closePaneNow(self: *Conn, pane: u32) void {
        self.queuePaneCloses(pane);
        self.adapter.apply(.{ .close_pane = pane }) catch {};
        self.markDirty();
    }

    fn queuePaneCloses(self: *Conn, pane: u32) void {
        if (layout.floatBarWindow(pane)) |id| {
            self.queueLayoutClose(id);
            return;
        }
        for (self.bars.items) |bar| {
            if (bar.pane != pane) continue;
            for (bar.slots.items) |tab| {
                if (tab.window != 0) self.queueLayoutClose(tab.window);
            }
        }
    }

    fn queueLayoutClose(self: *Conn, layout_id: layout.WindowId) void {
        for (self.adapter.windows.items) |item| {
            if (item.layout_id) |held| {
                if (held == layout_id) {
                    self.adapter.requestClose(item.protocol) catch {};
                    return;
                }
            }
        }
    }

    fn openCloseAsk(self: *Conn, pane: u32) void {
        const output = self.adapter.output orelse return;
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        self.closeList();
        const card = layout.closeAskCard(self.adapter.session.theme);
        const placed = layout.closeAskBox(output, self.adapter.session.theme);
        if (self.close_ask == null) self.createCloseAsk() catch return;
        const ask = &self.close_ask.?;
        ask.pane = pane;
        ask.tab_count = self.paneTabCount(pane, 1);
        ask.ask_checked = true;
        ask.x = placed.x;
        ask.y = placed.y;
        ask.width = @intCast(card.width);
        ask.height = @intCast(card.height);
        ask.placed = false;
        self.paintCloseAsk() catch return;
        self.placeCloseAsk() catch return;
        self.setCursorDefault() catch {};
    }

    fn createCloseAsk(self: *Conn) !void {
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        self.close_ask = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .pane = 0,
            .tab_count = 0,
            .pixels = try self.gpa.alloc(u32, 0),
        };
    }

    fn placeCloseAsk(self: *Conn) !void {
        const ask = self.close_ask orelse return;
        const x = ask.x + self.adapter.origin_x;
        const y = ask.y + self.adapter.origin_y;
        const mark = try begin(&self.out, self.gpa, ask.node, op_set_position);
        try putI32(&self.out, self.gpa, x);
        try putI32(&self.out, self.gpa, y);
        end(&self.out, mark);
        try self.raiseCloseAsk();
    }

    fn raiseCloseAsk(self: *Conn) !void {
        const ask = self.close_ask orelse return;
        const raised = try begin(&self.out, self.gpa, ask.node, op_place_top);
        end(&self.out, raised);
    }

    fn dropCloseAsk(self: *Conn) void {
        const ask = self.close_ask orelse return;
        self.forgetSurface(ask.surface);
        self.destroyObject(ask.node) catch {};
        self.destroyObject(ask.shell) catch {};
        self.destroyObject(ask.surface) catch {};
        self.gpa.free(ask.pixels);
        self.close_ask = null;
    }

    fn pressCloseAsk(self: *Conn) void {
        const ask = self.close_ask orelse return;
        if (self.pointer_surface != ask.surface) {
            self.dropCloseAsk();
            self.markDirty();
            return;
        }
        const card = layout.closeAskCard(self.adapter.session.theme);
        switch (layout.closeAskHit(card, self.pointer_x, self.pointer_y)) {
            .checkbox => {
                const next = &self.close_ask.?;
                next.ask_checked = !next.ask_checked;
                self.paintCloseAsk() catch {};
            },
            .cancel => {
                self.dropCloseAsk();
                self.markDirty();
            },
            .accept => {
                const pane = ask.pane;
                const keep_asking = ask.ask_checked;
                self.dropCloseAsk();
                self.adapter.session.ask_panel_close = keep_asking;
                if (layout.panelCloseAskStoreFromEnv(self.gpa)) |path| {
                    defer self.gpa.free(path);
                    layout.savePanelCloseAsk(path, keep_asking) catch {};
                } else |_| {}
                self.closePaneNow(pane);
            },
            .elsewhere => {},
        }
    }

    fn paintCloseAsk(self: *Conn) !void {
        const ask = &self.close_ask.?;
        const theme = self.adapter.session.theme;
        const card = layout.closeAskCard(theme);
        const width: u32 = @intCast(card.width);
        const height: u32 = @intCast(card.height);
        const count = try std.math.mul(u32, width, height);
        const pixels = try self.gpa.alloc(u32, count);
        errdefer self.gpa.free(pixels);
        @memset(pixels, 0);
        fillRaw(pixels, width, height, 0, 0, width, height, theme.unselected);
        paintBorder(pixels, width, height, 0, 0, width, height, theme.radius, theme.border, borderInk(theme));
        const box = glyphBox(theme.label_size);
        const pad: i32 = @intCast(@max(theme.padding, 8));
        try paintWord(self.gpa, pixels, width, height, "Close all tabs?", pad, pad, theme.glyph, box, self.activeFace());
        var line: [48]u8 = undefined;
        const detail = if (ask.tab_count == 1)
            try std.fmt.bufPrint(&line, "1 window will close.", .{})
        else
            try std.fmt.bufPrint(&line, "{d} windows will close.", .{ask.tab_count});
        try paintWord(self.gpa, pixels, width, height, detail, pad, pad + @as(i32, @intCast(box.h + 6)), theme.glyph, box, self.activeFace());

        const check = card.checkbox;
        // Empty plate on the bar color so a checked mark stays visible on Herdr
        // (selected and glyph are both light there).
        fillRaw(pixels, width, height, check.x, check.y, @intCast(check.width), @intCast(check.height), theme.bar);
        paintBorder(pixels, width, height, check.x, check.y, @intCast(check.width), @intCast(check.height), 0, 1, borderInk(theme));
        if (ask.ask_checked) {
            fillRaw(pixels, width, height, check.x + 3, check.y + 3, @intCast(check.width - 6), @intCast(check.height - 6), theme.glyph);
        }
        try paintWord(self.gpa, pixels, width, height, "Ask me each time", check.x + check.width + 8, check.y - 1, theme.glyph, box, self.activeFace());

        fillRaw(pixels, width, height, card.cancel.x, card.cancel.y, @intCast(card.cancel.width), @intCast(card.cancel.height), theme.bar);
        paintBorder(pixels, width, height, card.cancel.x, card.cancel.y, @intCast(card.cancel.width), @intCast(card.cancel.height), theme.radius, theme.border, borderInk(theme));
        try paintWord(self.gpa, pixels, width, height, "Cancel", card.cancel.x + 16, card.cancel.y + glyphInset(@intCast(card.cancel.height), box.h), theme.glyph, box, self.activeFace());

        fillRaw(pixels, width, height, card.accept.x, card.accept.y, @intCast(card.accept.width), @intCast(card.accept.height), theme.selected);
        paintBorder(pixels, width, height, card.accept.x, card.accept.y, @intCast(card.accept.width), @intCast(card.accept.height), theme.radius, theme.border, borderInk(theme));
        try paintWord(self.gpa, pixels, width, height, "Close", card.accept.x + 22, card.accept.y + glyphInset(@intCast(card.accept.height), box.h), theme.glyph_selected, box, self.activeFace());

        try self.commitCloseAsk(pixels);
    }

    fn commitCloseAsk(self: *Conn, painted: []u32) !void {
        const ask = &self.close_ask.?;
        errdefer self.gpa.free(painted);
        const width = ask.width;
        const height = ask.height;
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-close-ask", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, ask.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, ask.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        // Full input region so Cancel / Close / checkbox stay clickable.
        const region = self.allocId();
        const made_region = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, made_region);
        const added = try begin(&self.out, self.gpa, region, op_region_add);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, added);
        const input = try begin(&self.out, self.gpa, ask.surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, input);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
        // Commit without shell sync: pointer opens this outside manage/render.
        const committed = try begin(&self.out, self.gpa, ask.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(ask.pixels);
        ask.pixels = painted;
    }

    fn syncOverview(self: *Conn) !void {
        if (!self.adapter.session.isOverviewOpen()) {
            self.dropOverview();
            return;
        }
        if (self.adapter.output == null) return;
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        if (self.overview_ui == null) try self.createOverview();
        try self.reloadOverviewEntries();
        try self.paintOverview();
        try self.placeOverview();
    }

    fn createOverview(self: *Conn) !void {
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        self.overview_ui = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 1),
        };
        self.overview_ui.?.pixels[0] = 0;
    }

    fn dropOverview(self: *Conn) void {
        const ui = self.overview_ui orelse return;
        self.forgetSurface(ui.surface);
        self.destroyObject(ui.node) catch {};
        self.destroyObject(ui.shell) catch {};
        self.destroyObject(ui.surface) catch {};
        self.gpa.free(ui.pixels);
        self.gpa.free(ui.entries);
        self.overview_ui = null;
    }

    fn reloadOverviewEntries(self: *Conn) !void {
        const ui = &self.overview_ui.?;
        const output = self.adapter.output orelse return;
        const query = if (self.adapter.session.overview) |state| state.querySlice() else "";
        var apps: []const []const u8 = &.{};
        var owned: [][]u8 = &.{};
        defer if (owned.len != 0) layout.freeStartupLinesPublic(self.gpa, owned);
        if (layout.startupStoreFromEnv(self.gpa)) |path| {
            defer self.gpa.free(path);
            owned = layout.readStartupLinesPublic(self.gpa, path) catch &.{};
            apps = owned;
        } else |_| {}
        const next = try layout.buildOverview(&self.adapter.session, output, self.gpa, query, apps);
        self.gpa.free(ui.entries);
        ui.entries = next;
        self.adapter.session.overviewClampSelected(ui.entries.len);
    }

    fn placeOverview(self: *Conn) !void {
        const ui = &self.overview_ui.?;
        const output = self.adapter.output orelse return;
        ui.x = output.x + self.adapter.origin_x;
        ui.y = output.y + self.adapter.origin_y;
        ui.width = output.width;
        ui.height = output.height;
        const at = try begin(&self.out, self.gpa, ui.node, op_set_position);
        try putI32(&self.out, self.gpa, ui.x);
        try putI32(&self.out, self.gpa, ui.y);
        end(&self.out, at);
        const raised = try begin(&self.out, self.gpa, ui.node, op_place_top);
        end(&self.out, raised);
        ui.placed = true;
    }

    fn paintOverview(self: *Conn) !void {
        const ui = &self.overview_ui.?;
        const output = self.adapter.output orelse return;
        const theme = self.adapter.session.theme;
        const width = output.width;
        const height = output.height;
        const count = try std.math.mul(u32, width, height);
        const pixels = try self.gpa.alloc(u32, count);
        errdefer self.gpa.free(pixels);
        @memset(pixels, 0);
        // Dim desk behind the overlay.
        const dim = (theme.bar & 0x00ffffff) | 0xcc000000;
        fillRaw(pixels, width, height, 0, 0, width, height, dim);
        const box = glyphBox(theme.label_size);
        const pad: i32 = @intCast(@max(theme.padding, 8));
        const search = layout.overviewSearchBox(.{ .x = 0, .y = 0, .width = width, .height = height }, theme);
        fillRaw(pixels, width, height, search.x, search.y, @intCast(search.width), @intCast(search.height), theme.unselected);
        paintBorder(pixels, width, height, search.x, search.y, @intCast(search.width), @intCast(search.height), theme.radius, theme.border, borderInk(theme));
        const query = if (self.adapter.session.overview) |state| state.querySlice() else "";
        const prompt = if (query.len == 0) "Type to search…" else query;
        try paintWord(self.gpa, pixels, width, height, prompt, search.x + pad, search.y + glyphInset(@intCast(search.height), box.h), theme.glyph, box, self.activeFace());

        const selected = if (self.adapter.session.overview) |state| state.selected else 0;
        for (ui.entries, 0..) |entry, index| {
            const row = layout.overviewRowBox(.{ .x = 0, .y = 0, .width = width, .height = height }, index, theme);
            if (row.y + row.height > @as(i32, @intCast(height)) - pad) break;
            const fill = if (index == selected) theme.selected else theme.unselected;
            const ink = if (index == selected) theme.glyph_selected else theme.glyph;
            fillRaw(pixels, width, height, row.x, row.y, @intCast(row.width), @intCast(row.height), fill);
            paintBorder(pixels, width, height, row.x, row.y, @intCast(row.width), @intCast(row.height), theme.radius, 1, borderInk(theme));
            var label_buf: [80]u8 = undefined;
            const label = switch (entry.kind) {
                .app => try std.fmt.bufPrint(&label_buf, "app  {s}", .{entry.titleSlice()}),
                .window => blk: {
                    if (entry.collapsed) break :blk try std.fmt.bufPrint(&label_buf, "win* {s}", .{entry.titleSlice()});
                    break :blk try std.fmt.bufPrint(&label_buf, "win  {s}", .{entry.titleSlice()});
                },
            };
            try paintWord(self.gpa, pixels, width, height, label, row.x + pad, row.y + glyphInset(@intCast(row.height), box.h), ink, box, self.activeFace());
        }
        try self.commitOverview(pixels);
    }

    fn commitOverview(self: *Conn, painted: []u32) !void {
        const ui = &self.overview_ui.?;
        errdefer self.gpa.free(painted);
        const width = ui.width;
        const height = ui.height;
        if (width == 0 or height == 0) {
            // placeOverview may not have run yet; size from output.
            const output = self.adapter.output orelse return;
            ui.width = output.width;
            ui.height = output.height;
        }
        const w = ui.width;
        const h = ui.height;
        const stride = try std.math.mul(u32, w, 4);
        const nbytes = try std.math.mul(u32, stride, h);
        const created = linux.memfd_create("river-panels-overview", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(w));
        try putI32(&self.out, self.gpa, @intCast(h));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, ui.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, ui.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(w));
        try putI32(&self.out, self.gpa, @intCast(h));
        end(&self.out, damaged);
        const region = self.allocId();
        const made_region = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, made_region);
        const added = try begin(&self.out, self.gpa, region, op_region_add);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(w));
        try putI32(&self.out, self.gpa, @intCast(h));
        end(&self.out, added);
        const input = try begin(&self.out, self.gpa, ui.surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, input);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
        const sync = try begin(&self.out, self.gpa, ui.shell, op_shell_sync);
        end(&self.out, sync);
        const committed = try begin(&self.out, self.gpa, ui.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(ui.pixels);
        ui.pixels = painted;
    }

    fn pressOverview(self: *Conn) void {
        const ui = self.overview_ui orelse {
            self.adapter.session.overviewClose();
            self.markDirty();
            return;
        };
        if (self.pointer_surface != ui.surface) {
            self.adapter.session.overviewClose();
            self.markDirty();
            return;
        }
        const output = self.adapter.output orelse return;
        const theme = self.adapter.session.theme;
        for (ui.entries, 0..) |entry, index| {
            const row = layout.overviewRowBox(.{ .x = 0, .y = 0, .width = output.width, .height = output.height }, index, theme);
            if (self.pointer_x < row.x or self.pointer_y < row.y) continue;
            if (self.pointer_x >= row.x + row.width or self.pointer_y >= row.y + row.height) continue;
            if (self.adapter.session.overview) |*state| state.selected = index;
            self.activateOverviewEntry(entry);
            return;
        }
    }

    fn activateOverviewSelected(self: *Conn) void {
        const ui = self.overview_ui orelse return;
        const state = self.adapter.session.overview orelse return;
        if (ui.entries.len == 0 or state.selected >= ui.entries.len) {
            self.adapter.session.overviewClose();
            self.markDirty();
            return;
        }
        self.activateOverviewEntry(ui.entries[state.selected]);
    }

    fn activateOverviewEntry(self: *Conn, entry: layout.OverviewEntry) void {
        switch (entry.kind) {
            .app => {
                var ignored: u8 = 0;
                layout.spawnStartupLine(&ignored, entry.cmdSlice()) catch {};
            },
            .window => {
                const id = entry.window orelse return;
                if (entry.collapsed) self.adapter.apply(.{ .expand = .{ .id = id } }) catch {};
                self.adapter.apply(.{ .focus = .{ .id = id } }) catch {};
            },
        }
        self.adapter.session.overviewClose();
        self.markDirty();
    }

    fn overSheet(self: *const Conn) bool {
        const sheet = self.sheet orelse return false;
        return self.pointer_surface == sheet.surface;
    }

    fn pickGrant(self: *Conn) void {
        const sheet = self.sheet orelse return;
        if (self.pointer_surface != sheet.surface or self.pointer_y < 0) return;
        const index = rowAt(self.adapter.session.theme, self.pointer_y) orelse return;
        if (index < 0) return;
        var reply: std.Io.Writer.Allocating = .init(self.gpa);
        defer reply.deinit();
        grants.pickRow(&self.adapter.session, @intCast(index), &reply.writer) catch return;
        self.markDirty();
    }

    fn overList(self: *const Conn) bool {
        const list = self.list orelse return false;
        return self.pointer_surface == list.surface;
    }

    fn listRow(self: *const Conn) ?ListPick {
        const list = self.list orelse return null;
        if (self.pointer_surface != list.surface) return null;
        const right = list.row_x + @as(i32, @intCast(list_row_w));
        if (self.pointer_x < list.row_x or self.pointer_x >= right) return null;
        const down = self.pointer_y - list.row_y;
        const index = rowAt(self.adapter.session.theme, down) orelse return null;
        const rows = listRowCount(list.visiting);
        if (index < 0 or index >= @as(i32, @intCast(rows))) return null;
        return switch (index) {
            0 => .{ .edge = .top },
            1 => .{ .edge = .left },
            2 => .{ .edge = .bottom },
            3 => .{ .edge = .right },
            4 => .{ .label = .name },
            5 => .{ .label = .icon },
            6 => .{ .label = .id },
            7 => .float,
            row_collapse => .collapse,
            row_flyout => .flyout,
            row_pin => .pin,
            row_close => .close,
            row_maximize => .maximize,
            row_undo => .undo,
            row_undo + 1 => .visit_end,
            else => null,
        };
    }

    fn openList(self: *Conn) void {
        const point = self.pointerGlobal() orelse return;
        const bar = self.barAt(point) orelse return;
        if (self.slotAt(point)) |hit| {
            self.openListAt(bar, hit.name[0..hit.name_len], point);
            return;
        }
        // Leading grip lists the pane's selected window (not tab 1's face).
        if (self.gripAt(point) == null) return;
        const id = self.selectedIn(bar.pane) orelse return;
        const title = self.adapter.session.windowTitle(id) orelse return;
        self.openListAt(bar, title, point);
    }

    fn openListForPane(self: *Conn, pane: u32, id: layout.WindowId) void {
        const bar = self.barForPane(pane) orelse return;
        const title = self.adapter.session.windowTitle(id) orelse return;
        const point = self.pointerGlobal() orelse Point{ .x = bar.x + @divTrunc(@as(i32, @intCast(bar.width)), 2), .y = bar.y + @divTrunc(@as(i32, @intCast(bar.height)), 2) };
        self.openListAt(bar, title, point);
    }

    fn barForPane(self: *const Conn, pane: u32) ?*const Bar {
        for (self.bars.items) |*bar| if (bar.pane == pane) return bar;
        return null;
    }

    fn openListAt(self: *Conn, bar: *const Bar, title: []const u8, point: Point) void {
        const output = self.adapter.output orelse return;
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        if (title.len == 0) return;
        const pane = bar.pane;
        var edge: [8]u8 = @splat(0);
        const edge_len = bar.edge_len;
        @memcpy(edge[0..edge_len], bar.edge[0..edge_len]);
        const visiting = self.paneVisiting(pane);
        const anchor = listAnchor(point, output, self.adapter.origin_x, self.adapter.origin_y, listRowCount(visiting), self.adapter.session.theme);
        if (self.list == null) self.createList() catch return;
        const list = &self.list.?;
        list.pane = pane;
        list.edge_len = edge_len;
        @memcpy(list.edge[0..edge_len], edge[0..edge_len]);
        const name_len: u8 = @intCast(@min(title.len, list.name.len));
        list.name_len = name_len;
        @memcpy(list.name[0..name_len], title[0..name_len]);
        list.row_x = anchor.x;
        list.row_y = anchor.y;
        list.width = output.width;
        list.height = output.height;
        list.collapsed = self.controlCollapsed(pane);
        list.flown = self.paneFlyout(pane);
        list.pinned = self.windowPinned(self.selectedIn(pane));
        list.maximized = self.windowMaximized(self.selectedIn(pane));
        list.visiting = visiting;
        self.paintList() catch return;
        self.placeList() catch return;
        self.setCursorDefault() catch {};
    }

    fn chooseEdge(self: *Conn, edge: layout.TabEdge) void {
        const list = self.list orelse return;
        if (layout.floatBarWindow(list.pane)) |id| {
            self.closeList();
            self.adapter.apply(.{ .float_edge = .{ .target = .{ .id = id }, .edge = edge } }) catch {};
            self.markDirty();
            return;
        }
        var name: [64]u8 = @splat(0);
        const name_len = list.name_len;
        @memcpy(name[0..name_len], list.name[0..name_len]);
        self.closeList();
        if (name_len == 0) return;
        self.adapter.apply(.{ .place_tab = .{ .target = .{ .title = name[0..name_len] }, .edge = edge } }) catch {};
        self.markDirty();
    }

    fn chooseFloat(self: *Conn) void {
        const list = self.list orelse return;
        const pane = list.pane;
        const output = self.adapter.output orelse {
            self.closeList();
            return;
        };
        var picked: ?layout.WindowId = null;
        if (self.adapter.session.arrange(output, self.gpa)) |arranged_value| {
            var arranged = arranged_value;
            defer arranged.deinit();
            for (arranged.frames) |frame| {
                if (frame.pane != pane) continue;
                if (frame.selected) |id| picked = id;
            }
        } else |_| {}
        self.closeList();
        if (picked) |id| {
            // The same rectangle `panel float` uses when no size is given.
            self.adapter.apply(.{ .place = .{
                .target = .{ .id = id },
                .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
            } }) catch {};
        }
        self.markDirty();
    }

    fn chooseCollapse(self: *Conn) void {
        const list = self.list orelse return;
        const pane = list.pane;
        const collapsing = !list.collapsed;
        const output = self.adapter.output orelse {
            self.closeList();
            return;
        };
        var picked: ?layout.WindowId = null;
        if (self.adapter.session.arrange(output, self.gpa)) |arranged_value| {
            var arranged = arranged_value;
            defer arranged.deinit();
            for (arranged.frames) |frame| {
                if (frame.pane != pane) continue;
                if (frame.selected) |id| picked = id;
            }
        } else |_| {}
        self.closeList();
        if (picked) |id| {
            if (collapsing) {
                self.adapter.apply(.{ .collapse = .{ .id = id } }) catch {};
            } else {
                self.adapter.apply(.{ .expand = .{ .id = id } }) catch {};
            }
        }
        self.markDirty();
    }

    fn chooseUndo(self: *Conn) void {
        self.closeList();
        self.adapter.apply(.undo) catch return;
        self.markDirty();
    }

    fn chooseMaximize(self: *Conn) void {
        const list = self.list orelse return;
        const restoring = list.maximized;
        const id = self.selectedIn(list.pane) orelse {
            self.closeList();
            return;
        };
        self.closeList();
        if (restoring) {
            self.adapter.apply(.unmaximize) catch {};
        } else {
            self.adapter.apply(.{ .maximize = .{ .id = id } }) catch {};
        }
        self.markDirty();
    }

    fn windowMaximized(self: *const Conn, id: ?layout.WindowId) bool {
        const window = id orelse return false;
        return self.adapter.session.isMaximized(window);
    }

    fn chooseClose(self: *Conn) void {
        const list = self.list orelse return;
        const id = self.selectedIn(list.pane) orelse {
            self.closeList();
            return;
        };
        self.closeList();
        self.adapter.apply(.{ .close = .{ .id = id } }) catch {};
        self.markDirty();
    }

    fn choosePin(self: *Conn) void {
        const list = self.list orelse return;
        const unpinning = list.pinned;
        const id = self.selectedIn(list.pane) orelse {
            self.closeList();
            return;
        };
        self.closeList();
        if (unpinning) {
            self.adapter.apply(.{ .unpin = .{ .id = id } }) catch {};
        } else {
            self.adapter.apply(.{ .pin = .{ .id = id } }) catch {};
        }
        self.markDirty();
    }

    fn selectedIn(self: *Conn, pane: u32) ?layout.WindowId {
        if (layout.floatBarWindow(pane)) |id| return id;
        const output = self.adapter.output orelse return null;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return null;
        defer arranged.deinit();
        for (arranged.frames) |frame| {
            if (frame.pane != pane) continue;
            if (frame.selected) |id| return id;
        }
        return null;
    }

    fn windowPinned(self: *const Conn, id: ?layout.WindowId) bool {
        const window = id orelse return false;
        return self.adapter.session.isPinned(window);
    }

    fn chooseFlyout(self: *Conn) void {
        const list = self.list orelse return;
        const pane = list.pane;
        const docking = list.flown;
        const output = self.adapter.output orelse {
            self.closeList();
            return;
        };
        var picked: ?layout.WindowId = null;
        if (layout.floatBarWindow(pane)) |id| {
            picked = id;
        } else if (self.adapter.session.arrange(output, self.gpa)) |arranged_value| {
            var arranged = arranged_value;
            defer arranged.deinit();
            for (arranged.frames) |frame| {
                if (frame.pane != pane) continue;
                if (frame.selected) |id| picked = id;
            }
        } else |_| {}
        self.closeList();
        if (picked) |id| {
            if (docking) {
                self.adapter.apply(.{ .dock = .{ .id = id } }) catch {};
            } else {
                self.adapter.apply(.{ .flyout = .{ .id = id } }) catch {};
            }
        }
        self.markDirty();
    }

    fn paneFlyout(self: *const Conn, pane: u32) bool {
        if (layout.floatBarWindow(pane)) |id| return self.adapter.session.isFlyout(id);
        const output = self.adapter.output orelse return false;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return false;
        defer arranged.deinit();
        for (arranged.frames) |frame| {
            if (frame.pane != pane) continue;
            if (frame.selected) |id| return self.adapter.session.isFlyout(id);
        }
        return false;
    }

    fn controlCollapsed(self: *const Conn, pane: u32) bool {
        if (self.adapter.session.chromeSelected(pane)) |id| {
            if (self.adapter.session.isFloatDocked(id)) return true;
        }
        return self.paneCollapsed(pane);
    }

    fn paneCollapsed(self: *const Conn, pane: u32) bool {
        const output = self.adapter.output orelse return false;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return false;
        defer arranged.deinit();
        for (arranged.frames) |frame| {
            if (frame.pane == pane) return frame.collapsed;
        }
        return false;
    }

    fn chooseVisitEnd(self: *Conn) void {
        const list = self.list orelse return;
        const pane = list.pane;
        const output = self.adapter.output orelse {
            self.closeList();
            return;
        };
        var picked: ?layout.WindowId = null;
        if (self.adapter.session.arrange(output, self.gpa)) |arranged_value| {
            var arranged = arranged_value;
            defer arranged.deinit();
            for (arranged.frames) |frame| {
                if (frame.pane != pane) continue;
                if (frame.selected) |id| picked = id;
            }
        } else |_| {}
        self.closeList();
        if (picked) |id| {
            self.adapter.apply(.{ .visit_end = .{ .id = id } }) catch {};
        }
        self.markDirty();
    }

    fn paneVisiting(self: *const Conn, pane: u32) bool {
        const output = self.adapter.output orelse return false;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return false;
        defer arranged.deinit();
        for (arranged.frames) |frame| {
            if (frame.pane != pane) continue;
            if (frame.selected) |id| return self.adapter.session.isVisiting(id);
        }
        return false;
    }

    fn chooseLabel(self: *Conn, mode: layout.LabelMode) void {
        const list = self.list orelse return;
        const pane = list.pane;
        self.closeList();
        if (layout.floatBarWindow(pane)) |id| {
            self.adapter.apply(.{ .float_label = .{ .target = .{ .id = id }, .mode = mode } }) catch {};
        } else {
            self.adapter.apply(.{ .label_pane = .{ .pane = pane, .mode = mode } }) catch {};
        }
        self.markDirty();
    }

    fn closeList(self: *Conn) void {
        const list = self.list orelse return;
        self.forgetSurface(list.surface);
        self.destroyObject(list.node) catch {};
        self.destroyObject(list.shell) catch {};
        self.destroyObject(list.surface) catch {};
        self.gpa.free(list.pixels);
        self.list = null;
    }

    fn createList(self: *Conn) !void {
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        self.list = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .row_x = 0,
            .row_y = 0,
            .width = 0,
            .height = 0,
            .pane = 0,
            .pixels = try self.gpa.alloc(u32, 0),
        };
    }

    fn placeList(self: *Conn) !void {
        const list = self.list orelse return;
        const mark = try begin(&self.out, self.gpa, list.node, op_set_position);
        try putI32(&self.out, self.gpa, self.adapter.origin_x);
        try putI32(&self.out, self.gpa, self.adapter.origin_y);
        end(&self.out, mark);
        try self.raiseList();
    }

    fn raiseList(self: *Conn) !void {
        const list = self.list orelse return;
        const raised = try begin(&self.out, self.gpa, list.node, op_place_top);
        end(&self.out, raised);
    }

    fn paintList(self: *Conn) !void {
        const list = &self.list.?;
        const count = try std.math.mul(u32, list.width, list.height);
        const pixels = try self.gpa.alloc(u32, count);
        @memset(pixels, 0);
        const theme = self.adapter.session.theme;
        const thick = listThick(theme);
        const step = listStep(theme);
        const box = glyphBox(theme.label_size);
        for (0..listRowCount(list.visiting)) |index| {
            const word = listWord(index, list.collapsed, list.flown, list.pinned, list.maximized);
            const row_y = list.row_y + @as(i32, @intCast(index)) * @as(i32, @intCast(step));
            fillRaw(pixels, list.width, list.height, list.row_x, row_y, list_row_w, thick, theme.unselected);
            const text_y = row_y + glyphInset(thick, box.h);
            try paintWord(self.gpa, pixels, list.width, list.height, word, list.row_x + @as(i32, @intCast(theme.padding)), text_y, theme.glyph, box, self.activeFace());
            paintBorder(pixels, list.width, list.height, list.row_x, row_y, list_row_w, thick, theme.radius, theme.border, borderInk(theme));
            coverCorners(pixels, list.width, list.height, list.row_x, row_y, list_row_w, thick, theme.radius, theme.bar);
        }
        try self.commitList(pixels);
    }

    fn commitList(self: *Conn, painted: []u32) !void {
        const list = &self.list.?;
        errdefer self.gpa.free(painted);
        const width = list.width;
        const height = list.height;
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-list", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, list.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, list.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, list.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, list.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(list.pixels);
        list.pixels = painted;
    }

    fn markDirty(self: *Conn) void {
        if (self.manager == 0) return;
        const mark = begin(&self.out, self.gpa, self.manager, op_manage_dirty) catch return;
        end(&self.out, mark);
    }

    fn pressTab(self: *Conn) void {
        const bar = self.barBySurface(self.pointer_surface) orelse return;
        const hit = self.slotAt(self.pointerGlobal()) orelse return;
        const title = hit.name[0..hit.name_len];
        self.focusHit(hit.window, title);
        var drag = Drag{
            .pane = hit.pane,
            .window = hit.window,
            .origin_x = bar.x,
            .origin_y = bar.y,
            .press_x = self.pointer_x,
            .press_y = self.pointer_y,
        };
        if (self.floatOuter(hit.pane)) |outer| {
            drag.floating = true;
            // Dragging a maximized float restores normal size under the pointer,
            // then moves. Parts may leave the output.
            if (self.adapter.session.restoreMaximizedFloat(hit.window, bar.x, self.pointer_x)) |home| {
                drag.home_x = home.x;
                drag.home_y = home.y;
                drag.home_w = home.width;
                drag.home_h = home.height;
                // Press was on the fullscreen bar; re-base so the first move
                // does not jump relative to the restored geometry.
                drag.press_x = bar.x + self.pointer_x - home.x;
                drag.press_y = bar.y + self.pointer_y - home.y;
            } else {
                drag.home_x = outer.x;
                drag.home_y = outer.y;
                drag.home_w = outer.width;
                drag.home_h = outer.height;
            }
        }
        drag.title_len = hit.name_len;
        @memcpy(drag.title[0..hit.name_len], title);
        self.drag = drag;
    }

    fn floatOuter(self: *Conn, pane: u32) ?layout.Rect {
        if (layout.floatBarWindow(pane) == null) return null;
        const output = self.adapter.output orelse return null;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return null;
        defer arranged.deinit();
        return (arranged.frame(pane) orelse return null).outer;
    }

    fn shiftFloat(self: *Conn, drag: Drag) void {
        const id = layout.floatBarWindow(drag.pane) orelse return;
        const dx = self.pointer_x - drag.press_x;
        const dy = self.pointer_y - drag.press_y;
        self.adapter.session.movePlace(id, .{
            .x = drag.home_x + dx,
            .y = drag.home_y + dy,
            .width = drag.home_w,
            .height = drag.home_h,
        });
        self.markDirty();
    }

    fn gripBySurface(self: *const Conn, surface: u32) ?*const Grip {
        for (self.grips.items) |*grip| if (grip.surface == surface) return grip;
        return null;
    }

    fn beginRatio(self: *Conn, grip: *const Grip) void {
        const split = switch (grip.kind) {
            .split => |node| node,
            .edge => return,
        };
        const output = self.adapter.output orelse return;
        const found = self.adapter.session.seams(output, self.gpa) catch return;
        defer self.gpa.free(found);
        var hit: ?layout.Seam = null;
        for (found) |seam| {
            if (seam.node == split) hit = seam;
        }
        const seam = hit orelse return;
        var bounds = seam.bounds;
        bounds.x += self.adapter.origin_x;
        bounds.y += self.adapter.origin_y;
        self.drag = .{
            .origin_x = grip.x,
            .origin_y = grip.y,
            .press_x = self.pointer_x,
            .press_y = self.pointer_y,
            .ratio_node = split,
            .ratio_bps = seam.ratio_bps,
            .ratio_axis = seam.axis,
            .ratio_bounds = bounds,
        };
    }

    fn shiftRatio(self: *Conn, drag: Drag) void {
        const node = drag.ratio_node orelse return;
        const point = Point{ .x = drag.origin_x + self.pointer_x, .y = drag.origin_y + self.pointer_y };
        self.adapter.session.setRatio(node, layout.ratioAlong(drag.ratio_axis, drag.ratio_bounds, point.x, point.y));
        self.markDirty();
    }

    fn releaseRatio(self: *Conn, drag: Drag) void {
        const node = drag.ratio_node orelse return;
        if (self.pointer_x == drag.press_x and self.pointer_y == drag.press_y) return;
        const point = Point{ .x = drag.origin_x + self.pointer_x, .y = drag.origin_y + self.pointer_y };
        const next = layout.ratioAlong(drag.ratio_axis, drag.ratio_bounds, point.x, point.y);
        self.adapter.session.setRatio(node, drag.ratio_bps);
        self.adapter.apply(.{ .set_ratio = .{ .node = node, .ratio_bps = next } }) catch {};
        self.markDirty();
    }

    fn beginResize(self: *Conn, grip: *const Grip) void {
        const edge = switch (grip.kind) {
            .edge => |item| item,
            .split => return,
        };
        const output = self.adapter.output orelse return;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return;
        defer arranged.deinit();
        const frame = arranged.frame(layout.floatBarPane(edge.window)) orelse return;
        self.drag = .{
            .origin_x = grip.x,
            .origin_y = grip.y,
            .press_x = self.pointer_x,
            .press_y = self.pointer_y,
            .resize_window = edge.window,
            .resize_side = edge.side,
            .resize_home = frame.outer,
        };
    }

    fn shiftResize(self: *Conn, drag: Drag) void {
        const id = drag.resize_window orelse return;
        const dx = self.pointer_x - drag.press_x;
        const dy = self.pointer_y - drag.press_y;
        self.adapter.session.movePlace(id, resizedRect(drag.resize_home, drag.resize_side, dx, dy));
        self.markDirty();
    }

    fn releaseResize(self: *Conn, drag: Drag) void {
        const id = drag.resize_window orelse return;
        if (self.pointer_x == drag.press_x and self.pointer_y == drag.press_y) return;
        const dx = self.pointer_x - drag.press_x;
        const dy = self.pointer_y - drag.press_y;
        const next = resizedRect(drag.resize_home, drag.resize_side, dx, dy);
        self.adapter.session.movePlace(id, drag.resize_home);
        self.adapter.apply(.{ .place = .{ .target = .{ .id = id }, .rect = next } }) catch {};
        self.markDirty();
    }

    fn releaseTab(self: *Conn) void {
        const drag = self.drag orelse return;
        self.drag = null;
        self.clearRubberband();
        if (drag.resize_window != null) {
            self.releaseResize(drag);
            return;
        }
        if (drag.ratio_node != null) {
            self.releaseRatio(drag);
            return;
        }
        const point = Point{ .x = drag.origin_x + self.pointer_x, .y = drag.origin_y + self.pointer_y };
        const hit = self.slotAt(point);
        if (drag.lifted) {
            self.releaseLifted(drag, point, hit);
            return;
        }
        if (drag.floating) {
            self.releaseFloat(drag, hit);
            return;
        }
        if (self.dropPaneAt(point, drag)) |dest| {
            self.dropOnPane(drag, dest, hit);
            return;
        }
        if (self.pointer_x == drag.press_x and self.pointer_y == drag.press_y) return;
        // Skip the axis of the bar under the pointer, even on the add/control
        // strip past the last tab, so a release near the screen edge still splits.
        const skip = if (self.barAt(point) != null) self.barAxis(point) else null;
        if (self.edgeBand(point, skip)) |toward| self.splitOff(drag, toward);
    }

    /// Live rubberband while dragging a tiled tab toward a split edge or another pane.
    fn shiftTabDrag(self: *Conn, drag: Drag) void {
        if (!drag.lifted and !drag.floating) {
            const dx = self.pointer_x - drag.press_x;
            const dy = self.pointer_y - drag.press_y;
            if (dx * dx + dy * dy >= 16) {
                self.liftTabDrag(drag);
                return;
            }
        }
        if (drag.lifted or drag.floating) self.shiftFloat(drag);
        self.shiftDropPreview(drag);
    }

    fn liftTabDrag(self: *Conn, drag: Drag) void {
        const id = drag.window;
        if (id == 0) return;
        const output = self.adapter.output orelse return;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return;
        defer arranged.deinit();
        const placed = arranged.placement(id) orelse return;
        const dx = self.pointer_x - drag.press_x;
        const dy = self.pointer_y - drag.press_y;
        const rect = layout.Rect{
            .x = placed.rect.x + dx,
            .y = placed.rect.y + dy,
            .width = placed.rect.width,
            .height = placed.rect.height,
        };
        const home = self.adapter.session.liftTileForDrag(id, rect) orelse return;
        var next = drag;
        next.lifted = true;
        next.floating = true;
        next.home_pane = home;
        next.home_x = placed.rect.x;
        next.home_y = placed.rect.y;
        next.home_w = placed.rect.width;
        next.home_h = placed.rect.height;
        // Keep press/origin from the tiled bar so dx/dy stay continuous.
        next.pane = layout.floatBarPane(id);
        self.drag = next;
        self.markDirty();
        self.shiftDropPreview(next);
    }

    fn releaseLifted(self: *Conn, drag: Drag, point: Point, hit: ?Hit) void {
        const id = drag.window;
        if (self.dropPaneAt(point, drag)) |dest| {
            self.dropOnPane(drag, dest, hit);
            if (drag.home_pane) |home| self.adapter.session.pruneEmptyDragPane(home);
            return;
        }
        // Ignore the moving float chrome; only a tiled bar under the pointer
        // should suppress that axis of edge-split.
        const skip = if (self.tiledBarAt(point, drag.pane)) |bar| self.axisOfBar(bar) else null;
        if (self.edgeBand(point, skip)) |toward| {
            self.splitLifted(drag, toward);
            return;
        }
        self.adapter.session.restoreTileFromDrag(id) catch {};
        self.markDirty();
    }

    fn splitLifted(self: *Conn, drag: Drag, toward: layout.SplitToward) void {
        const id = drag.window;
        // Seat the window back in its home pane, then split that pane so the
        // dragged window moves into the new sibling (same as a non-lifted split).
        self.adapter.session.restoreTileFromDrag(id) catch {};
        self.adapter.apply(.{ .split = .{
            .toward = toward,
            .target = dragTarget(id, drag.title[0..drag.title_len]),
        } }) catch {};
        self.markDirty();
    }

    fn dropOnPane(self: *Conn, drag: Drag, dest: u32, hit: ?Hit) void {
        if (hit) |found| {
            if (found.pane == dest) {
                self.dropOnBar(drag, found);
                return;
            }
        }
        // Content drop: focus destination pane, then move the dragged window in.
        if (self.selectedIn(dest)) |anchor| {
            const title = self.adapter.session.windowTitle(anchor) orelse "";
            self.focusHit(anchor, title);
        } else {
            self.adapter.session.workspaces.items[self.adapter.session.focused_workspace].focused_pane = dest;
        }
        self.adapter.apply(.{ .move_to_pane = .{
            .target = dragTarget(drag.window, drag.title[0..drag.title_len]),
            .at = null,
        } }) catch {};
        self.markDirty();
    }

    /// Another pane's bar or content under the pointer (not the drag's home/source).
    /// Ignores the lifted float chrome so the drop target under it still wins.
    /// Single-tab bars pack a short name face; empty strip past the name still counts.
    fn dropPaneAt(self: *Conn, point: Point, drag: Drag) ?u32 {
        const source = drag.home_pane orelse drag.pane;
        if (self.tiledSlotAt(point, drag.pane)) |hit| {
            if (hit.pane != source) return hit.pane;
        }
        if (self.tiledBarAt(point, drag.pane)) |bar| {
            if (bar.pane != source) return bar.pane;
        }
        if (self.paneContentAt(point)) |pane| {
            if (pane != source and layout.floatBarWindow(pane) == null) return pane;
        }
        return null;
    }

    fn tiledSlotAt(self: *const Conn, point: Point, ignore_pane: u32) ?Hit {
        for (self.bars.items) |*bar| {
            if (bar.pane == ignore_pane) continue;
            if (layout.floatBarWindow(bar.pane) != null) continue;
            if (bar.slots.items.len == 0 or bar.width == 0 or bar.height == 0) continue;
            for (bar.slots.items) |tab| {
                if (point.x < tab.x or point.y < tab.y) continue;
                if (point.x >= tab.x + @as(i32, @intCast(tab.width))) continue;
                if (point.y >= tab.y + @as(i32, @intCast(tab.height))) continue;
                var hit = Hit{ .pane = bar.pane, .window = tab.window };
                hit.name_len = tab.name_len;
                @memcpy(hit.name[0..tab.name_len], tab.name[0..tab.name_len]);
                return hit;
            }
        }
        return null;
    }

    /// Tiled panel chrome under the pointer, ignoring a lifted float bar.
    fn tiledBarAt(self: *const Conn, point: Point, ignore_pane: u32) ?*const Bar {
        for (self.bars.items) |*bar| {
            if (bar.pane == ignore_pane) continue;
            if (layout.floatBarWindow(bar.pane) != null) continue;
            if (bar.width == 0 or bar.height == 0) continue;
            const right = bar.x + @as(i32, @intCast(bar.width));
            const bottom = bar.y + @as(i32, @intCast(bar.height));
            if (point.x < bar.x or point.y < bar.y) continue;
            if (point.x >= right or point.y >= bottom) continue;
            return bar;
        }
        return null;
    }

    fn paneContentAt(self: *Conn, point: Point) ?u32 {
        const output = self.adapter.output orelse return null;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return null;
        defer arranged.deinit();
        var best: ?u32 = null;
        for (arranged.frames) |frame| {
            if (layout.floatBarWindow(frame.pane) != null) continue;
            const rect = layout.Rect{
                .x = frame.content.x + self.adapter.origin_x,
                .y = frame.content.y + self.adapter.origin_y,
                .width = frame.content.width,
                .height = frame.content.height,
            };
            if (point.x < rect.x or point.y < rect.y) continue;
            if (point.x >= rect.x + @as(i32, @intCast(rect.width))) continue;
            if (point.y >= rect.y + @as(i32, @intCast(rect.height))) continue;
            best = frame.pane;
        }
        return best;
    }

    /// Show a growing edge rubberband or a pane-content tab-drop highlight.
    fn shiftDropPreview(self: *Conn, drag: Drag) void {
        const point = Point{ .x = drag.origin_x + self.pointer_x, .y = drag.origin_y + self.pointer_y };
        if (self.dropPaneAt(point, drag)) |pane| {
            if (self.paneContentGlobal(pane)) |rect| {
                self.showRubberband(rect, 10_000);
                return;
            }
        }
        // Pure floats (not a tiled lift) only preview tab-drop onto another pane.
        if (drag.floating and !drag.lifted) {
            self.clearRubberband();
            return;
        }
        const skip = if (drag.lifted)
            (if (self.tiledBarAt(point, drag.pane)) |bar| self.axisOfBar(bar) else null)
        else if (self.barAt(point) != null) self.barAxis(point) else null;
        const offer = self.edgeOffer(point, skip) orelse {
            self.clearRubberband();
            return;
        };
        const area = self.outputGlobal() orelse {
            self.clearRubberband();
            return;
        };
        const band: i32 = @intCast(self.adapter.session.theme.bar_size);
        const progress = layout.rubberbandProgress(offer.inset, band);
        const local = layout.Rect{ .x = 0, .y = 0, .width = area.width, .height = area.height };
        var preview = layout.rubberbandRect(local, offer.toward, progress);
        preview.x += area.x;
        preview.y += area.y;
        self.showRubberband(preview, progress);
    }

    fn outputGlobal(self: *const Conn) ?layout.Rect {
        const output = self.adapter.output orelse return null;
        return .{
            .x = output.x + self.adapter.origin_x,
            .y = output.y + self.adapter.origin_y,
            .width = output.width,
            .height = output.height,
        };
    }

    fn paneContentGlobal(self: *Conn, pane: u32) ?layout.Rect {
        const output = self.adapter.output orelse return null;
        var arranged = self.adapter.session.arrange(output, self.gpa) catch return null;
        defer arranged.deinit();
        const frame = arranged.frame(pane) orelse return null;
        return .{
            .x = frame.content.x + self.adapter.origin_x,
            .y = frame.content.y + self.adapter.origin_y,
            .width = frame.content.width,
            .height = frame.content.height,
        };
    }

    const BarAxis = enum { horizontal, vertical };

    fn barAxis(self: *const Conn, point: Point) ?BarAxis {
        const bar = self.barAt(point) orelse return null;
        return self.axisOfBar(bar);
    }

    fn axisOfBar(_: *const Conn, bar: *const Bar) BarAxis {
        const edge = bar.edge[0..bar.edge_len];
        if (std.mem.eql(u8, edge, "left") or std.mem.eql(u8, edge, "right")) return .vertical;
        return .horizontal;
    }

    fn offerBand(best: *?layout.SplitToward, best_inset: *i32, toward: layout.SplitToward, inset: i32, band: i32) void {
        if (inset >= band) return;
        if (best.* == null or inset < best_inset.*) {
            best.* = toward;
            best_inset.* = inset;
        }
    }

    /// Outer bar-size of the output. The bar under the pointer does not count as its own edge.
    fn edgeBand(self: *const Conn, point: Point, skip: ?BarAxis) ?layout.SplitToward {
        return if (self.edgeOffer(point, skip)) |offer| offer.toward else null;
    }

    fn edgeOffer(self: *const Conn, point: Point, skip: ?BarAxis) ?EdgeOffer {
        const output = self.adapter.output orelse return null;
        const band: i32 = @intCast(self.adapter.session.theme.bar_size);
        const left_edge = output.x + self.adapter.origin_x;
        const top_edge = output.y + self.adapter.origin_y;
        const right_edge = left_edge + @as(i32, @intCast(output.width));
        const bottom_edge = top_edge + @as(i32, @intCast(output.height));
        const horizontal = if (skip) |axis| axis == .horizontal else false;
        const vertical = if (skip) |axis| axis == .vertical else false;
        var best: ?layout.SplitToward = null;
        var best_inset: i32 = 0;
        if (!vertical) {
            offerBand(&best, &best_inset, .left, point.x - left_edge, band);
            offerBand(&best, &best_inset, .right, (right_edge - 1) - point.x, band);
        }
        if (!horizontal) {
            offerBand(&best, &best_inset, .above, point.y - top_edge, band);
            offerBand(&best, &best_inset, .below, (bottom_edge - 1) - point.y, band);
        }
        return if (best) |toward| .{ .toward = toward, .inset = best_inset } else null;
    }

    fn splitOff(self: *Conn, drag: Drag, toward: layout.SplitToward) void {
        self.adapter.apply(.{ .split = .{
            .toward = toward,
            .target = dragTarget(drag.window, drag.title[0..drag.title_len]),
        } }) catch {};
        self.markDirty();
    }

    fn releaseFloat(self: *Conn, drag: Drag, hit: ?Hit) void {
        const id = layout.floatBarWindow(drag.pane) orelse return;
        if (hit) |found| {
            if (found.pane != drag.pane) {
                // The live move is not an undo entry. Tabbing restores the float
                // where the drag started.
                self.adapter.session.movePlace(id, .{
                    .x = drag.home_x,
                    .y = drag.home_y,
                    .width = drag.home_w,
                    .height = drag.home_h,
                });
                self.dropOnBar(drag, found);
                return;
            }
        }
        const dx = self.pointer_x - drag.press_x;
        const dy = self.pointer_y - drag.press_y;
        if (dx == 0 and dy == 0) return;
        const shifted = layout.Rect{
            .x = drag.home_x + dx,
            .y = drag.home_y + dy,
            .width = drag.home_w,
            .height = drag.home_h,
        };
        self.adapter.session.movePlace(id, .{
            .x = drag.home_x,
            .y = drag.home_y,
            .width = drag.home_w,
            .height = drag.home_h,
        });
        self.adapter.apply(.{ .place = .{ .target = .{ .id = id }, .rect = shifted } }) catch {};
        self.markDirty();
    }

    fn dropOnBar(self: *Conn, drag: Drag, hit: Hit) void {
        const dest = hit.name[0..hit.name_len];
        const source = drag.title[0..drag.title_len];
        if (hit.window != 0 and hit.window != drag.window) {
            self.focusHit(hit.window, dest);
        } else if (dest.len > 0 and !std.mem.eql(u8, dest, source)) {
            self.focusHit(0, dest);
        }
        self.adapter.apply(.{ .move_to_pane = .{
            .target = dragTarget(drag.window, source),
            .at = dragTarget(hit.window, dest),
        } }) catch {};
        self.markDirty();
    }

    fn focusHit(self: *Conn, window: u64, title: []const u8) void {
        self.adapter.apply(.{ .focus = dragTarget(window, title) }) catch {};
    }

    fn barBySurface(self: *const Conn, surface: u32) ?*const Bar {
        for (self.bars.items) |*bar| if (bar.surface == surface) return bar;
        return null;
    }

    fn onKey(self: *Conn, object: u32, opcode: u16) !void {
        const slot = self.keyOf(object) orelse return;
        self.adapter.session.noteActivity();
        switch (opcode) {
            0 => {
                const was_open = self.adapter.session.isOverviewOpen();
                if (was_open and slot.modifiers == 0 and chrome.overviewSearchKey(slot.keysym)) {
                    if (slot.keysym == chrome.Keysym.ret) {
                        self.activateOverviewSelected();
                    } else {
                        self.adapter.session.typeOverview(slot.keysym);
                        self.markDirty();
                    }
                    return;
                }
                chrome.press(&self.adapter.session, slot.keysym, slot.modifiers) catch |err| switch (err) {
                    error.NoFocusedWindow, error.Unbound, error.Locked => {},
                    else => |left| return left,
                };
                if (was_open != self.adapter.session.isOverviewOpen()) self.markDirty();
            },
            1 => chrome.release(&self.adapter.session, slot.keysym, slot.modifiers) catch |err| switch (err) {
                error.Unbound => {},
                else => |left| return left,
            },
            else => {},
        }
    }

    fn readControl(self: *Conn, fd: linux.fd_t) !void {
        var buf: [1024]u8 = undefined;
        var used: usize = 0;
        while (used < buf.len) {
            const n = linux.read(fd, buf[used..].ptr, buf.len - used);
            const err = linux.errno(n);
            if (err == .AGAIN) break;
            if (err != .SUCCESS) return error.Socket;
            if (n == 0) break;
            used += n;
            if (std.mem.findScalar(u8, buf[0..used], '\n') != null) break;
        }
        const newline = std.mem.findScalar(u8, buf[0..used], '\n') orelse {
            try writeAll(fd, "bad\n");
            return;
        };
        const line = std.mem.trim(u8, buf[0..newline], " \t\r");
        var scratch: [4096]u8 = undefined;
        const action = cli.parseLine(line, &scratch) catch {
            try writeAll(fd, "bad\n");
            return;
        };
        switch (action) {
            .list => try writeAll(fd, "ok\n"),
            .theme_show => {
                const text = try self.adapter.session.themeText(self.gpa);
                defer self.gpa.free(text);
                try writeAll(fd, text);
            },
            .theme_background => |request| {
                self.adapter.session.applyBackground(request) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (self.manager != 0) {
                    const at = try begin(&self.out, self.gpa, self.manager, op_manage_dirty);
                    end(&self.out, at);
                }
                try writeAll(fd, "ok\n");
            },
            .theme_preset => |name| {
                self.adapter.session.applyPreset(name) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (self.manager != 0) {
                    const at = try begin(&self.out, self.gpa, self.manager, op_manage_dirty);
                    end(&self.out, at);
                }
                try writeAll(fd, "ok\n");
            },
            .layout => |cmd| {
                self.adapter.apply(cmd) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (self.manager != 0) {
                    const at = try begin(&self.out, self.gpa, self.manager, op_manage_dirty);
                    end(&self.out, at);
                }
                try writeAll(fd, "ok\n");
            },
            .share => |cmd| {
                const reply = cli.runShare(&self.adapter.session, cmd, self.gpa) catch |err| {
                    var note: [64]u8 = undefined;
                    const message = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, message);
                    return;
                };
                defer self.gpa.free(reply);
                try writeAll(fd, reply);
            },
            .startup => |cmd| {
                var allocating: std.Io.Writer.Allocating = .init(self.gpa);
                defer allocating.deinit();
                layout.runStartup(self.gpa, cmd, &allocating.writer) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (cmd == .list) {
                    try writeAll(fd, allocating.written());
                } else {
                    try writeAll(fd, "ok\n");
                }
            },
            .bind => |cmd| {
                const path = layout.bindsStoreFromEnv(self.gpa) catch {
                    try writeAll(fd, "bad\n");
                    return;
                };
                defer self.gpa.free(path);
                var allocating: std.Io.Writer.Allocating = .init(self.gpa);
                defer allocating.deinit();
                layout.applyBinds(&self.adapter.session, path, cmd, &allocating.writer) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (cmd == .list) {
                    try writeAll(fd, allocating.written());
                } else {
                    try writeAll(fd, "ok\n");
                    try self.rebindSeat();
                }
            },
            .screenshot => |shot| {
                var ignored: u8 = 0;
                layout.takeScreenshot(&self.adapter.session, shot, &ignored, layout.runGrim) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                try writeAll(fd, "ok\n");
            },
            .idle => |cmd| {
                const path = layout.idleStoreFromEnv(self.gpa) catch {
                    try writeAll(fd, "bad\n");
                    return;
                };
                defer self.gpa.free(path);
                layout.loadIdle(&self.adapter.session, path);
                var allocating: std.Io.Writer.Allocating = .init(self.gpa);
                defer allocating.deinit();
                layout.applyIdle(&self.adapter.session, path, cmd, &allocating.writer) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                if (cmd == .show) {
                    try writeAll(fd, allocating.written());
                } else {
                    try writeAll(fd, "ok\n");
                }
            },
            .grant => |cmd| {
                var allocating: std.Io.Writer.Allocating = .init(self.gpa);
                defer allocating.deinit();
                const output = self.adapter.output orelse layout.default_output;
                grants.apply(&self.adapter.session, output, cmd, &allocating.writer, if (cmd == .watch) fd else -1) catch |err| {
                    var note: [64]u8 = undefined;
                    const text = std.fmt.bufPrint(&note, "{s}\n", .{@errorName(err)}) catch "error\n";
                    try writeAll(fd, text);
                    return;
                };
                try writeAll(fd, allocating.written());
                if (cmd == .watch) self.hold_fd = fd;
                if (cmd == .panel and self.manager != 0) {
                    const at = try begin(&self.out, self.gpa, self.manager, op_manage_dirty);
                    end(&self.out, at);
                }
            },
        }
    }

    fn answer(self: *Conn, manage: bool) !void {
        if (manage) {
            const want_overview = self.adapter.session.isOverviewOpen();
            if (self.bindings_sent and self.overview_keys_bound != want_overview) {
                try self.rebindSeat();
            } else {
                try self.ensureBindings();
            }
        }
        try self.adapter.push(if (manage) .manage_start else .render_start);
        var cursor: usize = 0;
        const text = self.adapter.proposals();
        while (cursor < text.len) {
            const end_at = std.mem.findScalarPos(u8, text, cursor, '\n') orelse text.len;
            const line = text[cursor..end_at];
            cursor = end_at + 1;
            if (line.len == 0) continue;
            try self.emitProposal(line);
        }
    }

    fn ensureBindings(self: *Conn) !void {
        if (self.bindings_sent or self.xkb == 0 or self.seat == 0) return;
        const binds = self.adapter.session.binds;
        const overview_open = self.adapter.session.isOverviewOpen();
        // Session binds + optional lock + overview type-to-search (Escape..z).
        var specs: [64]layout.KeyBind = undefined;
        specs[0] = binds.panel_next;
        specs[1] = binds.panel_previous;
        specs[2] = binds.workspace_next;
        specs[3] = binds.workspace_previous;
        specs[4] = binds.overview;
        specs[5] = .{ .keysym = chrome.Keysym.ret, .modifiers = chrome.Mod.alt };
        var count: usize = 6;
        if (binds.lock) |key| {
            specs[count] = key;
            count += 1;
        }
        if (overview_open) {
            const search = [_]u32{
                chrome.Keysym.escape,
                chrome.Keysym.backspace,
                chrome.Keysym.ret,
                chrome.Keysym.up,
                chrome.Keysym.down,
                0x20,
            };
            for (search) |sym| {
                specs[count] = .{ .keysym = sym, .modifiers = 0 };
                count += 1;
            }
            var digit: u32 = 0x30;
            while (digit <= 0x39) : (digit += 1) {
                specs[count] = .{ .keysym = digit, .modifiers = 0 };
                count += 1;
            }
            var letter: u32 = 0x61;
            while (letter <= 0x7a) : (letter += 1) {
                specs[count] = .{ .keysym = letter, .modifiers = 0 };
                count += 1;
            }
        }
        for (specs[0..count]) |spec| {
            const id = self.allocId();
            try self.keys.append(self.gpa, .{ .id = id, .keysym = spec.keysym, .modifiers = spec.modifiers });
            const at = try begin(&self.out, self.gpa, self.xkb, op_get_xkb);
            try putU32(&self.out, self.gpa, self.seat);
            try putU32(&self.out, self.gpa, id);
            try putU32(&self.out, self.gpa, spec.keysym);
            try putU32(&self.out, self.gpa, spec.modifiers);
            end(&self.out, at);
            const enable = try begin(&self.out, self.gpa, id, op_enable);
            end(&self.out, enable);
        }
        self.bindings_sent = true;
        self.overview_keys_bound = overview_open;
    }

    pub fn rebindSeat(self: *Conn) !void {
        if (self.xkb == 0 or self.seat == 0 or !self.bindings_sent) return;
        const old = try self.gpa.dupe(KeySlot, self.keys.items);
        defer self.gpa.free(old);
        for (old) |slot| try self.destroyObject(slot.id);
        self.keys.clearRetainingCapacity();
        self.bindings_sent = false;
        try self.ensureBindings();
    }

    fn emitProposal(self: *Conn, line: []const u8) !void {
        var rest = line;
        const word = nextToken(&rest);
        if (std.mem.eql(u8, word, "propose_dimensions")) {
            const window = try idOf(nextToken(&rest));
            const width = try signed(nextToken(&rest));
            const height = try signed(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, window, op_propose);
            try putI32(&self.out, self.gpa, width);
            try putI32(&self.out, self.gpa, height);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "set_position")) {
            const window = try idOf(nextToken(&rest));
            const node = self.nodeOf(window) orelse return;
            const x = try signed(nextToken(&rest));
            const y = try signed(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, node, op_set_position);
            try putI32(&self.out, self.gpa, x);
            try putI32(&self.out, self.gpa, y);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "hide") or std.mem.eql(u8, word, "show")) {
            const window = try idOf(nextToken(&rest));
            const opcode: u16 = if (std.mem.eql(u8, word, "hide")) op_hide else op_show;
            const at = try begin(&self.out, self.gpa, window, opcode);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "place_top")) {
            const window = try idOf(nextToken(&rest));
            const node = self.nodeOf(window) orelse return;
            const at = try begin(&self.out, self.gpa, node, op_place_top);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "place_above")) {
            const window = try idOf(nextToken(&rest));
            const other = try idOf(nextToken(&rest));
            const node = self.nodeOf(window) orelse return;
            const above = self.nodeOf(other) orelse return;
            const at = try begin(&self.out, self.gpa, node, op_place_above);
            try putU32(&self.out, self.gpa, above);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "close")) {
            const window = try idOf(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, window, op_close);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "focus")) {
            if (self.seat == 0) return;
            const window = try idOf(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, self.seat, op_focus);
            try putU32(&self.out, self.gpa, window);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "clear_focus")) {
            if (self.seat == 0) return;
            const at = try begin(&self.out, self.gpa, self.seat, op_clear_focus);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "use_ssd")) {
            const window = try idOf(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, window, op_use_ssd);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "set_content_clip_box")) {
            const window = try idOf(nextToken(&rest));
            const x = try signed(nextToken(&rest));
            const y = try signed(nextToken(&rest));
            const width = try signed(nextToken(&rest));
            const height = try signed(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, window, op_content_clip);
            try putI32(&self.out, self.gpa, x);
            try putI32(&self.out, self.gpa, y);
            try putI32(&self.out, self.gpa, width);
            try putI32(&self.out, self.gpa, height);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "set_tiled")) {
            const window = try idOf(nextToken(&rest));
            const edges = try idOf(nextToken(&rest));
            const at = try begin(&self.out, self.gpa, window, op_set_tiled);
            try putU32(&self.out, self.gpa, edges);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "manage_finish")) {
            const at = try begin(&self.out, self.gpa, self.manager, op_manage_finish);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "render_finish")) {
            try self.paintBars();
            const at = try begin(&self.out, self.gpa, self.manager, op_render_finish);
            end(&self.out, at);
        }
    }

    fn bind(self: *Conn, name: u32, interface: []const u8, version: u32) !u32 {
        const id = self.allocId();
        const at = try begin(&self.out, self.gpa, self.registry, op_bind);
        try putU32(&self.out, self.gpa, name);
        try putString(&self.out, self.gpa, interface);
        try putU32(&self.out, self.gpa, version);
        try putU32(&self.out, self.gpa, id);
        end(&self.out, at);
        return id;
    }

    fn allocId(self: *Conn) u32 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    fn nodeOf(self: *const Conn, window: u32) ?u32 {
        for (self.nodes.items) |slot| if (slot.window == window) return slot.node;
        return null;
    }

    fn keyOf(self: *const Conn, id: u32) ?KeySlot {
        for (self.keys.items) |slot| if (slot.id == id) return slot;
        return null;
    }

    pub fn barPixel(self: *const Conn, x: u32, y: u32) ?u32 {
        if (self.bars.items.len == 0) return null;
        const bar = self.bars.items[0];
        if (x >= bar.width or y >= bar.height) return null;
        return bar.pixels[y * bar.width + x];
    }

    pub fn menuPixel(self: *const Conn, x: u32, y: u32) ?u32 {
        const list = self.list orelse return null;
        if (x >= list.width or y >= list.height) return null;
        return list.pixels[y * list.width + x];
    }

    pub fn grantPixel(self: *const Conn, x: u32, y: u32) ?u32 {
        const sheet = self.sheet orelse return null;
        if (x >= sheet.width or y >= sheet.height) return null;
        return sheet.pixels[y * sheet.width + x];
    }

    pub fn askPixel(self: *const Conn, x: u32, y: u32) ?u32 {
        const ask = self.close_ask orelse return null;
        if (x >= ask.width or y >= ask.height) return null;
        return ask.pixels[y * ask.width + x];
    }

    pub fn flush(self: *Conn, socket: linux.fd_t, sent: *usize) !void {
        var fd_index: usize = 0;
        while (fd_index < self.out_fds.items.len and self.out_fds.items[fd_index].at < sent.*) {
            fd_index += 1;
        }
        while (sent.* < self.out.items.len) {
            if (fd_index < self.out_fds.items.len and self.out_fds.items[fd_index].at == sent.*) {
                const item = self.out_fds.items[fd_index];
                try writeWithFd(socket, self.out.items[item.at .. item.at + item.len], item.fd);
                sent.* += item.len;
                fd_index += 1;
            } else {
                const stop = if (fd_index < self.out_fds.items.len) self.out_fds.items[fd_index].at else self.out.items.len;
                try writeAll(socket, self.out.items[sent.*..stop]);
                sent.* = stop;
            }
        }
    }

    fn loadSpecs(self: *Conn, specs: *std.ArrayList(BarSpec), contents: *std.ArrayList(ContentSpec)) !void {
        if (self.adapter.session.outputLen() == 0) {
            const output = self.adapter.output orelse return;
            const text = try chrome.writeShell(&self.adapter.session, output, self.adapter.origin_x, self.adapter.origin_y, self.gpa);
            defer self.gpa.free(text);
            try parseBars(self.gpa, text, specs, contents);
        } else {
            var index: usize = 0;
            while (index < self.adapter.session.outputLen()) : (index += 1) {
                const info = self.adapter.session.outputInfo(index);
                const text = try chrome.writeOutputShell(&self.adapter.session, info.id, self.gpa);
                defer self.gpa.free(text);
                const before = specs.items.len;
                const before_content = contents.items.len;
                try parseBars(self.gpa, text, specs, contents);
                for (specs.items[before..]) |*spec| spec.output = info.id;
                for (contents.items[before_content..]) |*content| content.output = info.id;
            }
        }
        self.stampIds(specs);
    }

    fn existingBar(self: *Conn, spec: *const BarSpec) ?*Bar {
        for (self.bars.items) |*bar| {
            if (bar.output == spec.output and bar.pane == spec.pane and std.mem.eql(u8, bar.edge[0..bar.edge_len], spec.edge[0..spec.edge_len])) return bar;
        }
        return null;
    }

    fn syncHover(self: *Conn) !void {
        const next = self.hoverAt();
        if (sameHover(self.hover_at, next)) return;
        const previous = self.hover_at;
        self.hover_at = next;
        if (previous) |slot| try self.repaintSurface(slot.surface);
        if (next) |slot| {
            if (previous == null or previous.?.surface != slot.surface) try self.repaintSurface(slot.surface);
        }
    }

    fn activeFace(self: *const Conn) ?*const layout.Face {
        if (self.adapter.session.face) |*face| return face;
        return null;
    }

    fn hoverAt(self: *const Conn) ?HoverAt {
        const point = self.pointerGlobal() orelse return null;
        for (self.bars.items) |*bar| {
            for (bar.slots.items) |tab| {
                if (!insideSlot(tab, point, self.adapter.session.theme.radius)) continue;
                return .{ .surface = bar.surface, .x = tab.x, .y = tab.y };
            }
        }
        return null;
    }

    fn repaintSurface(self: *Conn, surface: u32) !void {
        if (self.compositor == 0 or self.shm == 0) return;
        var specs: std.ArrayList(BarSpec) = .empty;
        defer {
            for (specs.items) |*spec| spec.slots.deinit(self.gpa);
            specs.deinit(self.gpa);
        }
        var ignored: std.ArrayList(ContentSpec) = .empty;
        defer ignored.deinit(self.gpa);
        try self.loadSpecs(&specs, &ignored);
        for (specs.items) |*spec| {
            if (spec.width == 0 or spec.height == 0) continue;
            const slot = self.existingBar(spec) orelse continue;
            if (slot.surface != surface) continue;
            const painted = try paintSlots(self.gpa, spec, self.pointerGlobal(), self.adapter.session.theme, self.activeFace(), &self.adapter.session);
            const same = slot.width == spec.width and slot.height == spec.height and std.mem.eql(u32, slot.pixels, painted);
            if (same) {
                self.gpa.free(painted);
                continue;
            }
            // Hover runs outside a manage/render sequence. sync_next_commit
            // there is a protocol error and drops the WM (and the bar).
            try self.commitBar(slot, spec.width, spec.height, painted, false);
        }
    }

    fn paintBars(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0) return;
        if (self.adapter.session.outputLen() == 0 and self.adapter.output == null) return;
        var specs: std.ArrayList(BarSpec) = .empty;
        defer {
            for (specs.items) |*spec| spec.slots.deinit(self.gpa);
            specs.deinit(self.gpa);
        }
        var contents: std.ArrayList(ContentSpec) = .empty;
        defer contents.deinit(self.gpa);
        try self.loadSpecs(&specs, &contents);
        for (self.bars.items) |*bar| bar.seen = false;
        // River's reorder hash is the sequence of node pointers. A shell created
        // just after another is destroyed can reuse that allocation, and if it
        // sits in the same list slot River never reparents it out of the hidden
        // tree. New bars are raised first so they cannot occupy that slot.
        var born: std.ArrayList(u32) = .empty;
        defer born.deinit(self.gpa);
        for (specs.items) |*spec| {
            if (spec.width == 0 or spec.height == 0) continue;
            const slot = try self.barFor(spec);
            const is_new = slot.width == 0;
            const moved = slot.x != spec.x or slot.y != spec.y or !slot.placed;
            slot.x = spec.x;
            slot.y = spec.y;
            slot.label = spec.label;
            slot.label_len = spec.label_len;
            slot.seen = true;
            if (moved) {
                const at = try begin(&self.out, self.gpa, slot.node, op_set_position);
                try putI32(&self.out, self.gpa, spec.x);
                try putI32(&self.out, self.gpa, spec.y);
                end(&self.out, at);
                slot.placed = true;
            }
            const slots_changed = !slotsMatch(slot.slots.items, spec.slots.items);
            slot.slots.clearRetainingCapacity();
            for (spec.slots.items) |tab| try slot.slots.append(self.gpa, tab);
            if (is_new) try born.append(self.gpa, slot.node);
            const painted = try paintSlots(self.gpa, spec, self.pointerGlobal(), self.adapter.session.theme, self.activeFace(), &self.adapter.session);
            const same = slot.width == spec.width and slot.height == spec.height and std.mem.eql(u32, slot.pixels, painted);
            if (same) {
                self.gpa.free(painted);
                // Slots can move while the pixels stay identical. Refresh the
                // hit region so a closed tab cannot leave a dead click strip.
                if (slots_changed) try self.setInputRegion(slot, slot.width, slot.height);
                continue;
            }
            try self.commitBar(slot, spec.width, spec.height, painted, true);
        }
        for (born.items) |node| {
            const raised = try begin(&self.out, self.gpa, node, op_place_top);
            end(&self.out, raised);
        }
        for (self.bars.items) |*bar| {
            if (!bar.seen) continue;
            var fresh = false;
            for (born.items) |node| if (node == bar.node) {
                fresh = true;
            };
            if (fresh) continue;
            const raised = try begin(&self.out, self.gpa, bar.node, op_place_top);
            end(&self.out, raised);
        }
        var index: usize = 0;
        while (index < self.bars.items.len) {
            if (self.bars.items[index].seen) {
                index += 1;
                continue;
            }
            const gone = self.bars.items[index];
            self.forgetSurface(gone.surface);
            try self.destroyObject(gone.node);
            try self.destroyObject(gone.shell);
            try self.destroyObject(gone.surface);
            self.bars.items[index].slots.deinit(self.gpa);
            self.gpa.free(gone.pixels);
            _ = self.bars.orderedRemove(index);
        }
        try self.syncGrips();
        for (self.bars.items) |bar| {
            const raised = try begin(&self.out, self.gpa, bar.node, op_place_top);
            end(&self.out, raised);
        }
        try self.paintDesk();
        try self.paintDrops(specs.items, contents.items);
        try self.syncRubberband();
        try self.paintGrant();
        try self.raiseList();
        try self.raiseCloseAsk();
        try self.syncOverview();
        try self.paintCovers();
    }

    /// Queue a preview; surfaces are created/updated in `syncRubberband` during manage/render.
    fn showRubberband(self: *Conn, rect: layout.Rect, progress: u16) void {
        if (rect.width == 0 or rect.height == 0) {
            self.rubber_want = null;
        } else {
            self.rubber_want = .{ .rect = rect, .progress = progress };
        }
        self.markDirty();
    }

    fn clearRubberband(self: *Conn) void {
        self.rubber_want = null;
        self.markDirty();
    }

    fn syncRubberband(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        const want = self.rubber_want orelse {
            if (self.rubberband) |band| {
                self.forgetSurface(band.surface);
                try self.destroyObject(band.node);
                try self.destroyObject(band.shell);
                try self.destroyObject(band.surface);
                self.gpa.free(band.pixels);
                self.rubberband = null;
            }
            return;
        };
        const rect = want.rect;
        const progress = want.progress;
        const band = try self.ensureRubberband();
        const moved = band.x != rect.x or band.y != rect.y or !band.placed;
        band.x = rect.x;
        band.y = rect.y;
        if (moved) {
            const at = try begin(&self.out, self.gpa, band.node, op_set_position);
            try putI32(&self.out, self.gpa, rect.x);
            try putI32(&self.out, self.gpa, rect.y);
            end(&self.out, at);
            band.placed = true;
        }
        const same = band.width == rect.width and band.height == rect.height and band.progress == progress and band.pixels.len != 0;
        if (!same) {
            const painted = try paintRubberband(self.gpa, rect.width, rect.height, progress);
            try self.commitRubberband(band, rect.width, rect.height, painted);
            band.progress = progress;
        }
        const raised = try begin(&self.out, self.gpa, band.node, op_place_top);
        end(&self.out, raised);
    }

    fn ensureRubberband(self: *Conn) !*Rubberband {
        if (self.rubberband) |*band| return band;
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        // Empty input region so the rubberband never steals the drag.
        const region = self.allocId();
        const made = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, made);
        const set = try begin(&self.out, self.gpa, surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const clear = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, clear);
        self.rubberband = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        };
        return &self.rubberband.?;
    }

    fn commitRubberband(self: *Conn, band: *Rubberband, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-rubber", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, band.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, band.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const committed = try begin(&self.out, self.gpa, band.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(band.pixels);
        band.pixels = painted;
        band.width = width;
        band.height = height;
    }

    fn paintDrops(self: *Conn, specs: []const BarSpec, contents: []const ContentSpec) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        for (self.drops.items) |*drop| drop.seen = false;
        for (contents) |content| {
            if (content.width == 0 or content.height == 0) continue;
            if (!paneEmpty(specs, content.pane, content.output)) continue;
            const drop = self.dropFor(&content) catch continue;
            const moved = drop.x != content.x or drop.y != content.y or !drop.placed;
            drop.x = content.x;
            drop.y = content.y;
            drop.seen = true;
            if (moved) {
                const at = begin(&self.out, self.gpa, drop.node, op_set_position) catch continue;
                putI32(&self.out, self.gpa, content.x) catch continue;
                putI32(&self.out, self.gpa, content.y) catch continue;
                end(&self.out, at);
                drop.placed = true;
            }
            const painted = paintDropLabel(self.gpa, content.width, content.height, self.adapter.session.theme, self.activeFace()) catch continue;
            const same = drop.width == content.width and drop.height == content.height and std.mem.eql(u32, drop.pixels, painted);
            if (same) {
                self.gpa.free(painted);
                continue;
            }
            self.commitDrop(drop, content.width, content.height, painted) catch {
                self.gpa.free(painted);
                continue;
            };
        }
        var index: usize = 0;
        while (index < self.drops.items.len) {
            if (self.drops.items[index].seen) {
                index += 1;
                continue;
            }
            const gone = self.drops.items[index];
            self.forgetSurface(gone.surface);
            self.destroyObject(gone.node) catch {};
            self.destroyObject(gone.shell) catch {};
            self.destroyObject(gone.surface) catch {};
            self.gpa.free(gone.pixels);
            _ = self.drops.orderedRemove(index);
        }
        for (self.drops.items) |drop| {
            const raised = begin(&self.out, self.gpa, drop.node, op_place_top) catch continue;
            end(&self.out, raised);
        }
    }

    fn dropFor(self: *Conn, content: *const ContentSpec) !*Drop {
        for (self.drops.items) |*drop| {
            if (drop.output == content.output and drop.pane == content.pane) return drop;
        }
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        const region = self.allocId();
        const made = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, made);
        const set = try begin(&self.out, self.gpa, surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const clear = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, clear);
        try self.drops.append(self.gpa, .{
            .pane = content.pane,
            .output = content.output,
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        });
        return &self.drops.items[self.drops.items.len - 1];
    }

    fn commitDrop(self: *Conn, drop: *Drop, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-drop", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, drop.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, drop.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, drop.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, drop.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(drop.pixels);
        drop.pixels = painted;
        drop.width = width;
        drop.height = height;
    }

    fn paintCovers(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        const text = chrome.writeCovers(&self.adapter.session, self.gpa) catch return;
        defer self.gpa.free(text);
        for (self.covers.items) |*cover| cover.seen = false;
        var rest = text;
        while (rest.len > 0) {
            const newline = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
            var line: []const u8 = rest[0..newline];
            rest = if (newline < rest.len) rest[newline + 1 ..] else rest[newline..newline];
            const kind = coverField(&line) orelse continue;
            if (!std.mem.eql(u8, kind, "cover")) continue;
            const id = idOf(coverField(&line) orelse continue) catch continue;
            const x = signed(coverField(&line) orelse continue) catch continue;
            const y = signed(coverField(&line) orelse continue) catch continue;
            const width = idOf(coverField(&line) orelse continue) catch continue;
            const height = idOf(coverField(&line) orelse continue) catch continue;
            if (width == 0 or height == 0) continue;
            const cover = self.coverFor(id) catch continue;
            const moved = cover.x != x or cover.y != y or !cover.placed;
            cover.x = x;
            cover.y = y;
            cover.seen = true;
            if (moved) {
                const at = begin(&self.out, self.gpa, cover.node, op_set_position) catch continue;
                putI32(&self.out, self.gpa, x) catch continue;
                putI32(&self.out, self.gpa, y) catch continue;
                end(&self.out, at);
                cover.placed = true;
            }
            const dots = self.adapter.session.lockDots();
            if (cover.width != width or cover.height != height or cover.typed != dots) {
                const painted = self.gpa.alloc(u32, width * height) catch continue;
                paintLockCover(self.gpa, painted, width, height, dots);
                self.commitCover(cover, width, height, painted) catch {
                    self.gpa.free(painted);
                    continue;
                };
                cover.typed = dots;
            }
            self.setCoverInput(cover) catch continue;
            const raised = begin(&self.out, self.gpa, cover.node, op_place_top) catch continue;
            end(&self.out, raised);
        }
        var index: usize = 0;
        while (index < self.covers.items.len) {
            if (self.covers.items[index].seen) {
                index += 1;
                continue;
            }
            const gone = self.covers.items[index];
            self.forgetSurface(gone.surface);
            self.destroyObject(gone.node) catch {};
            self.destroyObject(gone.shell) catch {};
            self.destroyObject(gone.surface) catch {};
            self.gpa.free(gone.pixels);
            _ = self.covers.orderedRemove(index);
        }
    }

    fn coverField(line: *[]const u8) ?[]const u8 {
        const text = line.*;
        var at: usize = 0;
        while (at < text.len and text[at] == ' ') at += 1;
        if (at >= text.len) {
            line.* = text[at..];
            return null;
        }
        var stop = at;
        while (stop < text.len and text[stop] != ' ') stop += 1;
        line.* = text[stop..];
        return text[at..stop];
    }

    fn coverFor(self: *Conn, output: u32) !*Cover {
        for (self.covers.items) |*cover| if (cover.output == output) return cover;
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        try self.covers.append(self.gpa, .{
            .output = output,
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        });
        return &self.covers.items[self.covers.items.len - 1];
    }

    fn commitCover(self: *Conn, cover: *Cover, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-lock", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, cover.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, cover.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, cover.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, cover.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(cover.pixels);
        cover.pixels = painted;
        cover.width = width;
        cover.height = height;
    }

    fn setCoverInput(self: *Conn, cover: *const Cover) !void {
        if (self.compositor == 0 or cover.width == 0 or cover.height == 0) return;
        const region = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, created);
        const add = try begin(&self.out, self.gpa, region, op_region_add);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(cover.width));
        try putI32(&self.out, self.gpa, @intCast(cover.height));
        end(&self.out, add);
        const set = try begin(&self.out, self.gpa, cover.surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
    }

    fn paintDesk(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        const output = self.adapter.output orelse {
            try self.dropDesk();
            return;
        };
        if (output.width == 0 or output.height == 0) return;
        const painted = switch (self.adapter.session.background) {
            .none => {
                try self.dropDesk();
                return;
            },
            .color => |color| try self.fillDesk(output.width, output.height, color),
            .image => |paper| try self.scaleDesk(output.width, output.height, paper),
        };
        const x = output.x + self.adapter.origin_x;
        const y = output.y + self.adapter.origin_y;
        if (self.desk == null) try self.createDesk();
        const desk = &self.desk.?;
        const moved = desk.x != x or desk.y != y or desk.width == 0;
        desk.x = x;
        desk.y = y;
        if (moved) {
            const at = try begin(&self.out, self.gpa, desk.node, op_set_position);
            try putI32(&self.out, self.gpa, x);
            try putI32(&self.out, self.gpa, y);
            end(&self.out, at);
        }
        const same = desk.width == output.width and desk.height == output.height and std.mem.eql(u32, desk.pixels, painted);
        if (!same) try self.commitDesk(desk, output.width, output.height, painted) else self.gpa.free(painted);
        const lowered = try begin(&self.out, self.gpa, desk.node, op_place_bottom);
        end(&self.out, lowered);
    }

    fn fillDesk(self: *Conn, width: u32, height: u32, color: u32) ![]u32 {
        const count = try std.math.mul(u32, width, height);
        const pixels = try self.gpa.alloc(u32, count);
        @memset(pixels, color);
        return pixels;
    }

    fn scaleDesk(self: *Conn, width: u32, height: u32, paper: layout.Wallpaper) ![]u32 {
        const count = try std.math.mul(u32, width, height);
        const pixels = try self.gpa.alloc(u32, count);
        if (paper.width == 0 or paper.height == 0 or paper.pixels.len < paper.width * paper.height) {
            @memset(pixels, 0xFF000000);
            return pixels;
        }
        var y: u32 = 0;
        while (y < height) : (y += 1) {
            const sy = y * paper.height / height;
            var x: u32 = 0;
            while (x < width) : (x += 1) {
                const sx = x * paper.width / width;
                pixels[y * width + x] = paper.pixels[sy * paper.width + sx];
            }
        }
        return pixels;
    }

    fn createDesk(self: *Conn) !void {
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        const region = self.allocId();
        const made = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, made);
        const set = try begin(&self.out, self.gpa, surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
        self.desk = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        };
    }

    fn commitDesk(self: *Conn, slot: *Desk, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-desk", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, slot.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, slot.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, slot.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, slot.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(slot.pixels);
        slot.pixels = painted;
        slot.width = width;
        slot.height = height;
    }

    fn dropDesk(self: *Conn) !void {
        const desk = self.desk orelse return;
        self.forgetSurface(desk.surface);
        try self.destroyObject(desk.node);
        try self.destroyObject(desk.shell);
        try self.destroyObject(desk.surface);
        self.gpa.free(desk.pixels);
        self.desk = null;
    }

    fn syncGrips(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        const output = self.adapter.output orelse return;
        const found = self.adapter.session.seams(output, self.gpa) catch return;
        defer self.gpa.free(found);
        for (self.grips.items) |*grip| grip.seen = false;
        // A maximized window owns the output; leftover split seams must not
        // paint divider lines over it.
        const hide_splits = self.adapter.session.hasMaximized();
        for (found) |seam| {
            if (hide_splits) continue;
            const area = gripArea(seam, self.adapter.origin_x, self.adapter.origin_y, self.adapter.session.theme.bar_size) orelse continue;
            try self.showGrip(.{ .split = seam.node }, area);
        }
        var arranged = self.adapter.session.arrange(output, self.gpa) catch {
            try self.dropUnseenGrips();
            return;
        };
        defer arranged.deinit();
        for (arranged.frames) |frame| {
            const id = layout.floatBarWindow(frame.pane) orelse continue;
            const sides = [_]layout.TabEdge{ .left, .right, .top, .bottom };
            for (sides) |side| {
                const local = edgeArea(frame.outer, side, frame.edge, self.adapter.session.theme.bar_size) orelse continue;
                try self.showGrip(.{ .edge = .{ .window = id, .side = side } }, .{
                    .x = local.x + self.adapter.origin_x,
                    .y = local.y + self.adapter.origin_y,
                    .width = local.width,
                    .height = local.height,
                });
            }
        }
        try self.dropUnseenGrips();
    }

    fn showGrip(self: *Conn, kind: GripKind, area: layout.Rect) !void {
        const grip = try self.gripFor(kind);
        grip.seen = true;
        if (self.gripHeld(kind)) return;
        const moved = grip.x != area.x or grip.y != area.y or !grip.placed;
        grip.x = area.x;
        grip.y = area.y;
        if (moved) {
            const at = try begin(&self.out, self.gpa, grip.node, op_set_position);
            try putI32(&self.out, self.gpa, area.x);
            try putI32(&self.out, self.gpa, area.y);
            end(&self.out, at);
            grip.placed = true;
        }
        if (grip.width == area.width and grip.height == area.height and grip.pixels.len != 0) {
            const raised = try begin(&self.out, self.gpa, grip.node, op_place_top);
            end(&self.out, raised);
            return;
        }
        const painted = try self.gpa.alloc(u32, area.width * area.height);
        @memset(painted, color_idle);
        try self.commitGrip(grip, area.width, area.height, painted);
        const raised = try begin(&self.out, self.gpa, grip.node, op_place_top);
        end(&self.out, raised);
    }

    fn gripHeld(self: *const Conn, kind: GripKind) bool {
        const drag = self.drag orelse return false;
        return switch (kind) {
            .split => |node| drag.ratio_node == node,
            .edge => |edge| drag.resize_window == edge.window and drag.resize_side == edge.side,
        };
    }

    fn dropUnseenGrips(self: *Conn) !void {
        var index: usize = 0;
        while (index < self.grips.items.len) {
            if (self.grips.items[index].seen) {
                index += 1;
                continue;
            }
            const gone = self.grips.items[index];
            self.forgetSurface(gone.surface);
            try self.destroyObject(gone.node);
            try self.destroyObject(gone.shell);
            try self.destroyObject(gone.surface);
            self.gpa.free(gone.pixels);
            _ = self.grips.orderedRemove(index);
        }
    }

    fn gripFor(self: *Conn, kind: GripKind) !*Grip {
        for (self.grips.items) |*grip| if (std.meta.eql(grip.kind, kind)) return grip;
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        try self.grips.append(self.gpa, .{
            .kind = kind,
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        });
        return &self.grips.items[self.grips.items.len - 1];
    }

    fn commitGrip(self: *Conn, slot: *Grip, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-grip", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        const attached = try begin(&self.out, self.gpa, slot.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, slot.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, slot.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, slot.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(slot.pixels);
        slot.pixels = painted;
        slot.width = width;
        slot.height = height;
    }

    fn stampIds(self: *Conn, specs: *std.ArrayList(BarSpec)) void {
        if (self.adapter.session.outputLen() < 2) {
            const output = self.adapter.output orelse return;
            var arranged = self.adapter.session.arrange(output, self.gpa) catch return;
            defer arranged.deinit();
            stampFrom(specs, null, &arranged);
            return;
        }
        var index: usize = 0;
        while (index < self.adapter.session.outputLen()) : (index += 1) {
            const info = self.adapter.session.outputInfo(index);
            var arranged = self.adapter.session.arrangeOutput(info.id, self.gpa) catch continue;
            defer arranged.deinit();
            stampFrom(specs, info.id, &arranged);
        }
    }

    fn stampFrom(specs: *std.ArrayList(BarSpec), output: ?u32, arranged: *const layout.Arrangement) void {
        for (specs.items) |*spec| {
            if (output) |id| if (spec.output != id) continue;
            const ids = std.mem.eql(u8, spec.label[0..spec.label_len], "id");
            for (arranged.frames) |frame| {
                if (frame.pane != spec.pane) continue;
                if (!std.mem.eql(u8, @tagName(frame.edge), spec.edge[0..spec.edge_len])) continue;
                for (frame.tabs, 0..) |tab, index| {
                    if (index >= spec.slots.items.len) break;
                    spec.slots.items[index].window = tab;
                    if (!ids) continue;
                    var buf: [20]u8 = undefined;
                    const text = std.fmt.bufPrint(&buf, "{d}", .{tab}) catch continue;
                    spec.slots.items[index].paint_len = copyWord(text, &spec.slots.items[index].paint);
                }
            }
        }
    }

    fn barFor(self: *Conn, spec: *const BarSpec) !*Bar {
        for (self.bars.items) |*bar| {
            if (bar.output == spec.output and bar.pane == spec.pane and std.mem.eql(u8, bar.edge[0..bar.edge_len], spec.edge[0..spec.edge_len])) return bar;
        }
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        try self.bars.append(self.gpa, .{
            .pane = spec.pane,
            .output = spec.output,
            .edge = spec.edge,
            .edge_len = spec.edge_len,
            .label = spec.label,
            .label_len = spec.label_len,
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        });
        return &self.bars.items[self.bars.items.len - 1];
    }

    fn commitBar(self: *Conn, slot: *Bar, width: u32, height: u32, painted: []u32, sync: bool) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-bar", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        try self.setInputRegion(slot, width, height);
        const attached = try begin(&self.out, self.gpa, slot.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, slot.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        // sync_next_commit is rendering state: only legal inside a manage/render
        // sequence. Hover commits stay unsynced so the buffer applies now.
        if (sync) {
            const synced = try begin(&self.out, self.gpa, slot.shell, op_shell_sync);
            end(&self.out, synced);
        }
        const committed = try begin(&self.out, self.gpa, slot.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(slot.pixels);
        slot.pixels = painted;
        slot.width = width;
        slot.height = height;
    }

    fn setInputRegion(self: *Conn, slot: *const Bar, width: u32, height: u32) !void {
        if (self.compositor == 0) return;
        const region = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, created);
        const radius = self.adapter.session.theme.radius;
        for (slot.slots.items) |tab| {
            if (tab.width == 0 or tab.height == 0) continue;
            try self.addPaintedRegion(region, tab.x - slot.x, tab.y - slot.y, tab.width, tab.height, radius);
        }
        // Controls stay clickable even when a slot is shorter than the strip,
        // or when radius cuts the trailing corners of the last tab.
        if (slot.slots.items.len > 0 and width > 0 and height > 0) {
            const edge = tabEdge(slot.edge[0..slot.edge_len]);
            const grip = layout.barGrip(edge, @intCast(width), @intCast(height));
            if (grip.width > 0 and grip.height > 0) {
                try self.addRegionRect(region, grip.x, grip.y, grip.width, grip.height);
            }
            const pane_tabs = self.paneTabCount(slot.pane, slot.slots.items.len);
            const add = addBoxForSlotsCounted(edge, slot.x, slot.y, @intCast(width), @intCast(height), slot.slots.items, pane_tabs);
            if (add.width > 0 and add.height > 0) {
                try self.addRegionRect(region, add.x, add.y, add.width, add.height);
            }
            const boxes = layout.barControls(edge, @intCast(width), @intCast(height));
            for (boxes) |box| {
                if (box.width <= 0 or box.height <= 0) continue;
                try self.addRegionRect(region, box.x, box.y, box.width, box.height);
            }
        }
        const set = try begin(&self.out, self.gpa, slot.surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
    }

    fn addPaintedRegion(self: *Conn, region: u32, x: i32, y: i32, width: u32, height: u32, radius: u32) !void {
        if (drawnRadius(width, height, radius) == 0) {
            try self.addRegionRect(region, x, y, @intCast(width), @intCast(height));
            return;
        }
        var row: u32 = 0;
        while (row < height) {
            var left: u32 = 0;
            while (left < width and outsideCorner(left, row, width, height, radius)) left += 1;
            if (left >= width) {
                row += 1;
                continue;
            }
            var right: u32 = left;
            while (right < width and !outsideCorner(right, row, width, height, radius)) right += 1;
            var end_row = row + 1;
            while (end_row < height and sameSpan(left, right, end_row, width, height, radius)) end_row += 1;
            const span: i32 = @intCast(right - left);
            const tall: i32 = @intCast(end_row - row);
            try self.addRegionRect(region, x + @as(i32, @intCast(left)), y + @as(i32, @intCast(row)), span, tall);
            row = end_row;
        }
    }

    fn addRegionRect(self: *Conn, region: u32, x: i32, y: i32, width: i32, height: i32) !void {
        if (width <= 0 or height <= 0) return;
        const add = try begin(&self.out, self.gpa, region, op_region_add);
        try putI32(&self.out, self.gpa, x);
        try putI32(&self.out, self.gpa, y);
        try putI32(&self.out, self.gpa, width);
        try putI32(&self.out, self.gpa, height);
        end(&self.out, add);
    }

    fn destroyObject(self: *Conn, id: u32) !void {
        const at = try begin(&self.out, self.gpa, id, 0);
        end(&self.out, at);
    }

    /// Drop local pointer state tied to a surface we are about to destroy so a
    /// missing leave cannot leave tabs unclickable.
    fn forgetSurface(self: *Conn, surface: u32) void {
        if (self.pointer_surface == surface) self.pointer_surface = 0;
    }

    /// river_window_v1.closed: destroy the node, then the window, and drop any
    /// drag that targeted it. Leaving those objects alive after closed lets
    /// River reuse the slot badly and freezes chrome hit-testing.
    fn forgetClosed(self: *Conn, window: u32) !void {
        var layout_id: ?layout.WindowId = null;
        var known = false;
        for (self.adapter.windows.items) |item| {
            if (item.protocol != window) continue;
            layout_id = item.layout_id;
            known = true;
            break;
        }
        const node = self.nodeOf(window);
        if (node != null) known = true;
        try self.adapter.push(.{ .closed = window });
        if (self.drag) |drag| {
            var drop = false;
            if (layout_id) |id| {
                if (drag.window == id) drop = true;
                if (drag.resize_window == id) drop = true;
            }
            if (drop) self.drag = null;
        }
        if (node) |held| {
            try self.destroyObject(held);
            var index: usize = 0;
            while (index < self.nodes.items.len) {
                if (self.nodes.items[index].window == window) {
                    _ = self.nodes.orderedRemove(index);
                    continue;
                }
                index += 1;
            }
        }
        // Only destroy a window we tracked. A duplicate closed must not send a
        // second destroy; that is a protocol error and drops the session.
        if (known) try self.destroyObject(window);
    }

    fn forgetOutputChrome(self: *Conn, id: u32) void {
        var index: usize = 0;
        while (index < self.bars.items.len) {
            if (self.bars.items[index].output != id) {
                index += 1;
                continue;
            }
            const gone = self.bars.items[index];
            self.forgetSurface(gone.surface);
            self.destroyObject(gone.node) catch {};
            self.destroyObject(gone.shell) catch {};
            self.destroyObject(gone.surface) catch {};
            self.bars.items[index].slots.deinit(self.gpa);
            self.gpa.free(gone.pixels);
            _ = self.bars.orderedRemove(index);
        }
        index = 0;
        while (index < self.drops.items.len) {
            if (self.drops.items[index].output != id) {
                index += 1;
                continue;
            }
            const gone = self.drops.items[index];
            self.forgetSurface(gone.surface);
            self.destroyObject(gone.node) catch {};
            self.destroyObject(gone.shell) catch {};
            self.destroyObject(gone.surface) catch {};
            self.gpa.free(gone.pixels);
            _ = self.drops.orderedRemove(index);
        }
        index = 0;
        while (index < self.covers.items.len) {
            if (self.covers.items[index].output != id) {
                index += 1;
                continue;
            }
            const gone = self.covers.items[index];
            self.forgetSurface(gone.surface);
            self.destroyObject(gone.node) catch {};
            self.destroyObject(gone.shell) catch {};
            self.destroyObject(gone.surface) catch {};
            self.gpa.free(gone.pixels);
            _ = self.covers.orderedRemove(index);
        }
    }

    fn paintGrant(self: *Conn) !void {
        if (self.compositor == 0 or self.shm == 0 or self.manager == 0) return;
        const output = self.adapter.output orelse {
            try self.dropGrant();
            return;
        };
        const area = self.adapter.session.grantsRect(output, self.gpa) catch null orelse {
            try self.dropGrant();
            return;
        };
        if (self.sheet == null) try self.createGrant();
        const sheet = &self.sheet.?;
        const x = area.x + self.adapter.origin_x;
        const y = area.y + self.adapter.origin_y;
        if (!sheet.placed or sheet.x != x or sheet.y != y) {
            const mark = try begin(&self.out, self.gpa, sheet.node, op_set_position);
            try putI32(&self.out, self.gpa, x);
            try putI32(&self.out, self.gpa, y);
            end(&self.out, mark);
            sheet.x = x;
            sheet.y = y;
            sheet.placed = true;
        }
        const painted = try self.paintGrantRows(area.width, area.height);
        const same = sheet.width == area.width and sheet.height == area.height and std.mem.eql(u32, sheet.pixels, painted);
        if (same) {
            self.gpa.free(painted);
        } else {
            try self.commitGrant(sheet, area.width, area.height, painted);
        }
        const raised = try begin(&self.out, self.gpa, sheet.node, op_place_top);
        end(&self.out, raised);
    }

    fn createGrant(self: *Conn) !void {
        const surface = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_surface);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, created);
        const shell = self.allocId();
        const role = try begin(&self.out, self.gpa, self.manager, op_get_shell);
        try putU32(&self.out, self.gpa, shell);
        try putU32(&self.out, self.gpa, surface);
        end(&self.out, role);
        const node = self.allocId();
        const got = try begin(&self.out, self.gpa, shell, op_shell_node);
        try putU32(&self.out, self.gpa, node);
        end(&self.out, got);
        self.sheet = .{
            .surface = surface,
            .shell = shell,
            .node = node,
            .pixels = try self.gpa.alloc(u32, 0),
        };
    }

    fn dropGrant(self: *Conn) !void {
        const sheet = self.sheet orelse return;
        self.forgetSurface(sheet.surface);
        self.destroyObject(sheet.node) catch {};
        self.destroyObject(sheet.shell) catch {};
        self.destroyObject(sheet.surface) catch {};
        self.gpa.free(sheet.pixels);
        self.sheet = null;
    }

    fn paintGrantRows(self: *Conn, width: u32, height: u32) ![]u32 {
        const count = try std.math.mul(u32, width, height);
        const pixels = try self.gpa.alloc(u32, count);
        @memset(pixels, color_idle);
        const rows = self.adapter.session.grants.rows.items.len;
        var index: usize = 0;
        while (index < rows) : (index += 1) {
            const line = grants.rowText(&self.adapter.session, index, self.gpa) catch continue;
            defer self.gpa.free(line);
            const theme = self.adapter.session.theme;
            const box = glyphBox(theme.label_size);
            const top = @as(i32, @intCast(index)) * @as(i32, @intCast(listStep(theme)));
            const y = top + glyphInset(listThick(theme), box.h);
            if (y >= @as(i32, @intCast(height))) break;
            try paintWord(self.gpa, pixels, width, height, line, @intCast(theme.padding), y, color_selected, box, self.activeFace());
        }
        return pixels;
    }

    fn commitGrant(self: *Conn, sheet: *GrantSheet, width: u32, height: u32, painted: []u32) !void {
        const stride = try std.math.mul(u32, width, 4);
        const nbytes = try std.math.mul(u32, stride, height);
        const created = linux.memfd_create("river-panels-grants", 1);
        if (linux.errno(created) != .SUCCESS) return error.Shm;
        const fd: i32 = @intCast(created);
        if (linux.errno(linux.ftruncate(fd, nbytes)) != .SUCCESS) return error.Shm;
        const mapped = linux.mmap(null, nbytes, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (linux.errno(mapped) != .SUCCESS) return error.Shm;
        const ptr: [*]u8 = @ptrFromInt(mapped);
        @memcpy(ptr[0..nbytes], std.mem.sliceAsBytes(painted));
        try self.maps.append(self.gpa, .{ .ptr = ptr, .len = nbytes, .fd = fd });

        const pool = self.allocId();
        const pooled = try begin(&self.out, self.gpa, self.shm, op_create_pool);
        try putU32(&self.out, self.gpa, pool);
        try putI32(&self.out, self.gpa, @intCast(nbytes));
        end(&self.out, pooled);
        try self.out_fds.append(self.gpa, .{ .at = pooled, .len = self.out.items.len - pooled, .fd = fd });

        const buffer = self.allocId();
        const made = try begin(&self.out, self.gpa, pool, op_create_buffer);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        try putI32(&self.out, self.gpa, @intCast(stride));
        try putU32(&self.out, self.gpa, shm_argb8888);
        end(&self.out, made);

        try self.setGrantInput(sheet, width, height);
        const attached = try begin(&self.out, self.gpa, sheet.surface, op_attach);
        try putU32(&self.out, self.gpa, buffer);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        end(&self.out, attached);
        const damaged = try begin(&self.out, self.gpa, sheet.surface, op_damage);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, damaged);
        const synced = try begin(&self.out, self.gpa, sheet.shell, op_shell_sync);
        end(&self.out, synced);
        const committed = try begin(&self.out, self.gpa, sheet.surface, op_commit);
        end(&self.out, committed);

        self.gpa.free(sheet.pixels);
        sheet.pixels = painted;
        sheet.width = width;
        sheet.height = height;
    }

    fn setGrantInput(self: *Conn, sheet: *const GrantSheet, width: u32, height: u32) !void {
        if (self.compositor == 0) return;
        const region = self.allocId();
        const created = try begin(&self.out, self.gpa, self.compositor, op_create_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, created);
        const add = try begin(&self.out, self.gpa, region, op_region_add);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, 0);
        try putI32(&self.out, self.gpa, @intCast(width));
        try putI32(&self.out, self.gpa, @intCast(height));
        end(&self.out, add);
        const set = try begin(&self.out, self.gpa, sheet.surface, op_set_input_region);
        try putU32(&self.out, self.gpa, region);
        end(&self.out, set);
        const drop = try begin(&self.out, self.gpa, region, 0);
        end(&self.out, drop);
    }
};

pub fn socketPath(gpa: std.mem.Allocator, display: []const u8, runtime: ?[]const u8) ![]u8 {
    if (display.len > 0 and display[0] == '/') return gpa.dupe(u8, display);
    const dir = runtime orelse return error.NoRuntimeDir;
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, display });
}

fn monotonicSeconds() ?i64 {
    var ts: std.os.linux.timespec = undefined;
    if (std.os.linux.errno(std.os.linux.clock_gettime(.MONOTONIC, &ts)) != .SUCCESS) return null;
    return ts.sec;
}

pub fn runWayland(gpa: std.mem.Allocator, display: []const u8, runtime: ?[]const u8) !void {
    const path = try socketPath(gpa, display, runtime);
    defer gpa.free(path);
    if (path.len >= 108) return error.PathTooLong;

    const opened = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(opened) != .SUCCESS) return error.Socket;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);

    var addr = std.mem.zeroes(linux.sockaddr.un);
    addr.family = linux.AF.UNIX;
    @memcpy(addr.path[0..path.len], path);
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + 1);
    const connected = linux.connect(fd, &addr, len);
    if (linux.errno(connected) != .SUCCESS) return error.Socket;

    var conn = try Conn.init(gpa);
    defer conn.deinit();
    if (layout.themeStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        conn.adapter.session.loadTheme(stored) catch {};
    } else |_| {}
    if (layout.bindsStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        layout.loadBinds(&conn.adapter.session, stored);
    } else |_| {}
    if (layout.idleStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        layout.loadIdle(&conn.adapter.session, stored);
    } else |_| {}
    if (layout.panelCloseAskStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        layout.loadPanelCloseAsk(&conn.adapter.session, stored);
    } else |_| {}
    if (layout.layoutStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        conn.adapter.session.loadLayout(stored) catch {};
    } else |_| {}
    if (layout.lockStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        conn.adapter.session.loadLock(stored) catch {};
    } else |_| {}
    try conn.start();
    var sent: usize = 0;
    try conn.flush(fd, &sent);

    const listener: ?linux.fd_t = if (runtime) |dir| try openControl(dir) else null;
    defer {
        if (listener) |control| _ = linux.close(control);
        if (runtime) |dir| unlinkControl(dir);
    }

    var buf: [4096]u8 = undefined;
    var polls: [34]linux.pollfd = undefined;
    if (layout.startupStoreFromEnv(gpa)) |stored| {
        defer gpa.free(stored);
        var ignored: u8 = 0;
        layout.launchStartup(gpa, stored, &ignored, layout.spawnStartupLine);
    } else |_| {}
    while (true) {
        if (monotonicSeconds()) |now| {
            const was_locked = conn.adapter.session.isLocked();
            conn.adapter.session.setIdleClock(now);
            if (!was_locked and conn.adapter.session.isLocked() and conn.manager != 0) {
                const at = try begin(&conn.out, conn.gpa, conn.manager, op_manage_dirty);
                end(&conn.out, at);
            }
        }
        polls[0] = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
        var nfds: usize = 1;
        if (listener) |control_fd| {
            polls[nfds] = .{ .fd = control_fd, .events = linux.POLL.IN, .revents = 0 };
            nfds += 1;
        }
        const watch_at = nfds;
        const watches = conn.adapter.session.grants.watches.items;
        var watch_index: usize = 0;
        while (watch_index < watches.len and nfds < polls.len) : (watch_index += 1) {
            polls[nfds] = .{
                .fd = watches[watch_index].fd,
                .events = linux.POLL.IN | linux.POLL.HUP,
                .revents = 0,
            };
            nfds += 1;
        }
        const timeout = conn.adapter.session.idlePollTimeout();
        const polled = linux.poll(&polls, @intCast(nfds), timeout);
        if (linux.errno(polled) != .SUCCESS) return error.Socket;
        if ((polls[0].revents & linux.POLL.HUP) != 0 and (polls[0].revents & linux.POLL.IN) == 0) return;
        if ((polls[0].revents & linux.POLL.IN) != 0) {
            if (monotonicSeconds()) |now| conn.adapter.session.rememberIdle(now);
            const n = linux.read(fd, &buf, buf.len);
            if (linux.errno(n) != .SUCCESS) return error.Socket;
            if (n == 0) return;
            try conn.push(buf[0..n]);
        }
        if (listener != null and nfds > 1 and (polls[1].revents & linux.POLL.IN) != 0) {
            const client = linux.accept4(listener.?, null, null, linux.SOCK.CLOEXEC);
            if (linux.errno(client) == .SUCCESS) {
                const control: linux.fd_t = @intCast(client);
                conn.hold_fd = null;
                conn.readControl(control) catch |err| {
                    _ = linux.close(control);
                    return err;
                };
                if (conn.hold_fd == null) _ = linux.close(control);
            }
        }
        var slot = watch_at;
        while (slot < nfds) : (slot += 1) {
            const rev = polls[slot].revents;
            if ((rev & linux.POLL.HUP) != 0 or (rev & linux.POLL.ERR) != 0 or (rev & linux.POLL.NVAL) != 0) {
                grants.dropWatch(&conn.adapter.session, polls[slot].fd);
                continue;
            }
            if ((rev & linux.POLL.IN) != 0) {
                var discard: [256]u8 = undefined;
                const n = linux.read(polls[slot].fd, &discard, discard.len);
                if (linux.errno(n) != .SUCCESS or n == 0) grants.dropWatch(&conn.adapter.session, polls[slot].fd);
            }
        }
        if (conn.out.items.len > sent) try conn.flush(fd, &sent);
        if (conn.finished) return;
    }
}

const control_name = "/river-panels.sock";

fn controlAddress(runtime: []const u8) !linux.sockaddr.un {
    if (runtime.len + control_name.len >= 108) return error.PathTooLong;
    var addr = std.mem.zeroes(linux.sockaddr.un);
    addr.family = linux.AF.UNIX;
    @memcpy(addr.path[0..runtime.len], runtime);
    @memcpy(addr.path[runtime.len..][0..control_name.len], control_name);
    return addr;
}

fn controlLength(runtime: []const u8) linux.socklen_t {
    return @intCast(@offsetOf(linux.sockaddr.un, "path") + runtime.len + control_name.len + 1);
}

fn unlinkControl(runtime: []const u8) void {
    var addr = controlAddress(runtime) catch return;
    _ = linux.unlink(@ptrCast(&addr.path));
}

fn openControl(runtime: []const u8) !linux.fd_t {
    var addr = try controlAddress(runtime);
    unlinkControl(runtime);
    const opened = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(opened) != .SUCCESS) return error.Socket;
    const fd: linux.fd_t = @intCast(opened);
    errdefer _ = linux.close(fd);
    const bound = linux.bind(fd, @ptrCast(&addr), controlLength(runtime));
    if (linux.errno(bound) != .SUCCESS) return error.Socket;
    if (linux.errno(linux.fchmod(fd, 0o600)) != .SUCCESS) return error.Socket;
    // fchmod on the socket fd does not change the inode a path stat sees.
    if (linux.errno(linux.chmod(@ptrCast(&addr.path), 0o600)) != .SUCCESS) return error.Socket;
    if (linux.errno(linux.listen(fd, 4)) != .SUCCESS) return error.Socket;
    return fd;
}

/// The line `share-pick` prints: the offered output's wl_output name, and nothing else.
pub fn pickOffer(gpa: std.mem.Allocator, reply: []const u8) ![]u8 {
    const line = std.mem.trim(u8, reply, " \t\r\n");
    if (line.len == 0 or std.mem.eql(u8, line, "none") or std.mem.eql(u8, line, "Locked")) return error.NoOffer;
    const space = std.mem.findScalar(u8, line, ' ') orelse return error.NoOffer;
    const name = line[space + 1 ..];
    if (name.len == 0) return error.NoOffer;
    return std.fmt.allocPrint(gpa, "{s}\n", .{name});
}

/// Read the offer from the session socket. A down socket, a lock, or no offer is an error.
pub fn sharePick(gpa: std.mem.Allocator, runtime: []const u8) ![]u8 {
    const reply = try exchange(gpa, runtime, "session share show\n");
    defer gpa.free(reply);
    return pickOffer(gpa, reply);
}

pub fn exchange(gpa: std.mem.Allocator, runtime: []const u8, line: []const u8) ![]u8 {
    const fd = try connectControl(runtime);
    defer _ = linux.close(fd);
    try writeAll(fd, line);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [512]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return error.Socket;
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return try out.toOwnedSlice(gpa);
}

fn connectControl(runtime: []const u8) !linux.fd_t {
    const addr = try controlAddress(runtime);
    const opened = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(opened) != .SUCCESS) return error.Socket;
    const fd: linux.fd_t = @intCast(opened);
    errdefer _ = linux.close(fd);
    const connected = linux.connect(fd, @ptrCast(&addr), controlLength(runtime));
    if (linux.errno(connected) != .SUCCESS) return error.Socket;
    return fd;
}

pub fn sendControl(runtime: []const u8, line: []const u8, reply: []u8) !usize {
    const addr = try controlAddress(runtime);
    const opened = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(opened) != .SUCCESS) return error.Socket;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    const connected = linux.connect(fd, @ptrCast(&addr), controlLength(runtime));
    if (linux.errno(connected) != .SUCCESS) return error.Socket;
    try writeAll(fd, line);
    var used: usize = 0;
    while (used < reply.len) {
        const n = linux.read(fd, reply[used..].ptr, reply.len - used);
        if (linux.errno(n) != .SUCCESS) return error.Socket;
        if (n == 0) break;
        used += n;
        if (std.mem.findScalar(u8, reply[0..used], '\n') != null) break;
    }
    return used;
}

fn writeAll(fd: linux.fd_t, bytes: []const u8) !void {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        if (linux.errno(n) != .SUCCESS) return error.Socket;
        if (n == 0) return error.Socket;
        off += n;
    }
}

fn cmsgAlign(len: usize) usize {
    const align_to: usize = linux.cmsg_align;
    return (len + align_to - 1) & ~(align_to - 1);
}

fn writeWithFd(socket: linux.fd_t, bytes: []const u8, file: i32) !void {
    var iov = std.posix.iovec_const{ .base = bytes.ptr, .len = bytes.len };
    const header = cmsgAlign(@sizeOf(linux.cmsghdr));
    const space = header + cmsgAlign(@sizeOf(i32));
    var control: [32]u8 align(8) = undefined;
    if (space > control.len) return error.Socket;
    @memset(&control, 0);
    const cmsg: *linux.cmsghdr = @ptrCast(@alignCast(&control));
    cmsg.len = header + @sizeOf(i32);
    cmsg.level = linux.SOL.SOCKET;
    cmsg.type = 1;
    const filed: [4]u8 = @bitCast(file);
    @memcpy(control[header..][0..4], &filed);
    var msg = linux.msghdr_const{
        .name = null,
        .namelen = 0,
        .iov = @ptrCast(&iov),
        .iovlen = 1,
        .control = &control,
        .controllen = space,
        .flags = 0,
    };
    const n = linux.sendmsg(socket, &msg, 0);
    if (linux.errno(n) != .SUCCESS or n != bytes.len) return error.Socket;
}

fn paneEmpty(specs: []const BarSpec, pane: u32, output: u32) bool {
    var saw = false;
    for (specs) |spec| {
        if (spec.pane != pane or spec.output != output) continue;
        saw = true;
        if (spec.slots.items.len != 0) return false;
    }
    return saw;
}

fn paintDropLabel(gpa: std.mem.Allocator, width: u32, height: u32, theme: layout.Theme, face: ?*const layout.Face) ![]u32 {
    const count = try std.math.mul(u32, width, height);
    const pixels = try gpa.alloc(u32, count);
    @memset(pixels, 0);
    const word = "drop here";
    const box = glyphBox(theme.label_size);
    if (box.w == 0 or box.h == 0 or word.len == 0) return pixels;
    const step = box.w + 1;
    const word_w = @as(u32, @intCast(word.len - 1)) * step + box.w;
    const word_h = box.h;
    const x: i32 = if (word_w >= width) 0 else @intCast((width - word_w) / 2);
    const y: i32 = if (word_h >= height) 0 else @intCast((height - word_h) / 2);
    try paintWord(gpa, pixels, width, height, word, x, y, theme.glyph, box, face);
    return pixels;
}

/// Semi-opaque teal fill with a light border. Deeper edge progress raises alpha.
fn paintRubberband(gpa: std.mem.Allocator, width: u32, height: u32, progress: u16) ![]u32 {
    const count = try std.math.mul(u32, width, height);
    const pixels = try gpa.alloc(u32, count);
    const alpha: u32 = 0x38 + (@as(u32, @min(progress, 10_000)) * 0x48) / 10_000;
    const fill = color_rubber_rgb | (alpha << 24);
    @memset(pixels, fill);
    if (width == 0 or height == 0) return pixels;
    const border = color_rubber_border;
    const thick: u32 = if (width < 4 or height < 4) 1 else 2;
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            const edge = y < thick or x < thick or y + thick >= height or x + thick >= width;
            if (edge) pixels[y * width + x] = border;
        }
    }
    return pixels;
}

fn parseBars(gpa: std.mem.Allocator, text: []const u8, specs: *std.ArrayList(BarSpec), contents: *std.ArrayList(ContentSpec)) !void {
    var cursor: usize = 0;
    while (cursor < text.len) {
        const end_at = std.mem.findScalarPos(u8, text, cursor, '\n') orelse text.len;
        const line = text[cursor..end_at];
        cursor = end_at + 1;
        if (line.len == 0) continue;
        var rest = line;
        const word = nextToken(&rest);
        if (std.mem.eql(u8, word, "shell")) {
            var spec = BarSpec{};
            spec.pane = try idOf(nextToken(&rest));
            spec.edge_len = copyWord(nextToken(&rest), &spec.edge);
            spec.x = try signed(nextToken(&rest));
            spec.y = try signed(nextToken(&rest));
            spec.width = try idOf(nextToken(&rest));
            spec.height = try idOf(nextToken(&rest));
            spec.label_len = copyWord(nextToken(&rest), &spec.label);
            spec.orient_len = copyWord(nextToken(&rest), &spec.orient);
            try specs.append(gpa, spec);
        } else if (std.mem.eql(u8, word, "tab")) {
            if (specs.items.len == 0) continue;
            _ = nextToken(&rest);
            _ = nextToken(&rest);
            _ = nextToken(&rest);
            var slot = Slot{
                .x = try signed(nextToken(&rest)),
                .y = try signed(nextToken(&rest)),
                .width = try idOf(nextToken(&rest)),
                .height = try idOf(nextToken(&rest)),
                .selected = std.mem.eql(u8, nextToken(&rest), "1"),
            };
            const title = std.mem.trim(u8, rest, " ");
            slot.name_len = copyWord(title, &slot.name);
            try specs.items[specs.items.len - 1].slots.append(gpa, slot);
        } else if (std.mem.eql(u8, word, "content")) {
            try contents.append(gpa, .{
                .pane = try idOf(nextToken(&rest)),
                .x = try signed(nextToken(&rest)),
                .y = try signed(nextToken(&rest)),
                .width = try idOf(nextToken(&rest)),
                .height = try idOf(nextToken(&rest)),
            });
        }
    }
}

fn copyWord(word: []const u8, dest: []u8) u8 {
    const len = @min(word.len, dest.len);
    @memcpy(dest[0..len], word[0..len]);
    return @intCast(len);
}

fn paintSlots(gpa: std.mem.Allocator, spec: *const BarSpec, hover: ?Point, theme: layout.Theme, face: ?*const layout.Face, session: *const layout.Session) ![]u32 {
    const count = try std.math.mul(u32, spec.width, spec.height);
    const pixels = try gpa.alloc(u32, count);
    @memset(pixels, theme.bar);
    const edge = tabEdge(spec.edge[0..spec.edge_len]);
    const icon_rail = (edge == .left or edge == .right) and std.mem.eql(u8, spec.label[0..spec.label_len], "icon");
    const pane_tabs = if (layout.floatBarWindow(spec.pane) != null) spec.slots.items.len else session.tabCount(spec.pane);
    const show_close = layout.showTabClose(edge, icon_rail, pane_tabs);
    for (spec.slots.items) |slot| {
        const under = if (hover) |point| insideSlot(slot, point, theme.radius) else false;
        const color: u32 = if (slot.selected) theme.selected else if (under) hoverInk(theme) else theme.unselected;
        const local_x = slot.x - spec.x;
        const local_y = slot.y - spec.y;
        fillRect(pixels, spec, local_x, local_y, slot.width, slot.height, color);
        if (std.mem.eql(u8, spec.label[0..spec.label_len], "icon")) {
            const title = slot.name[0..slot.name_len];
            if (session.iconImagePath(title)) |path| {
                if (layout.readPng(gpa, path)) |picture| {
                    defer gpa.free(picture.pixels);
                    if (theme.label_size == 0) {
                        fillRect(pixels, spec, local_x, local_y, 8, 8, color_icon);
                    } else {
                        paintIconPicture(pixels, spec, local_x, local_y, slot.width, slot.height, picture, theme.label_size);
                    }
                } else |_| {
                    fillRect(pixels, spec, local_x, local_y, 8, 8, color_icon);
                }
            } else {
                fillRect(pixels, spec, local_x, local_y, 8, 8, color_icon);
            }
        } else {
            const ink: u32 = if (slot.selected) theme.glyph_selected else theme.glyph;
            try paintTitle(gpa, pixels, spec, slot, ink, theme, face, pane_tabs);
        }
        paintBorder(pixels, spec.width, spec.height, local_x, local_y, slot.width, slot.height, theme.radius, theme.border, borderInk(theme));
        coverCorners(pixels, spec.width, spec.height, local_x, local_y, slot.width, slot.height, theme.radius, theme.bar);
        const close = layout.tabCloseBox(edge, local_x, local_y, slot.width, slot.height, show_close);
        if (close.width > 0 and close.height > 0) {
            const ink: u32 = if (slot.selected) theme.glyph_selected else theme.glyph;
            paintTabCloseMark(pixels, spec, close, ink);
        }
    }
    paintBarControls(pixels, spec, theme, session);
    return pixels;
}

fn paintIconPicture(pixels: []u32, spec: *const BarSpec, local_x: i32, local_y: i32, slot_w: u32, slot_h: u32, picture: layout.Wallpaper, side: u32) void {
    if (side == 0 or picture.width == 0 or picture.height == 0) return;
    const origin_x = local_x + glyphInset(slot_w, side);
    const origin_y = local_y + glyphInset(slot_h, side);
    var row: u32 = 0;
    while (row < side) : (row += 1) {
        var col: u32 = 0;
        while (col < side) : (col += 1) {
            const sx = (col * picture.width) / side;
            const sy = (row * picture.height) / side;
            if (sx >= picture.width or sy >= picture.height) continue;
            stamp(pixels, spec, origin_x + @as(i32, @intCast(col)), origin_y + @as(i32, @intCast(row)), picture.pixels[sy * picture.width + sx]);
        }
    }
}

fn paintTitle(gpa: std.mem.Allocator, pixels: []u32, spec: *const BarSpec, slot: Slot, ink: u32, theme: layout.Theme, face: ?*const layout.Face, pane_tabs: usize) !void {
    if (face == null) {
        try paintBundledTitle(gpa, pixels, spec, slot, ink, theme, pane_tabs);
        return;
    }
    const edge = spec.edge[0..spec.edge_len];
    const side = std.mem.eql(u8, edge, "left") or std.mem.eql(u8, edge, "right");
    const stacked = side or
        std.mem.eql(u8, spec.label[0..spec.label_len], "vertical-text") or
        std.mem.eql(u8, spec.orient[0..spec.orient_len], "vertical");
    const box = glyphBox(theme.label_size);
    const pad: i32 = @intCast(theme.padding);
    // Match Herdr / tabNaturalAlong: named horizontal tabs pad 10px on the lead.
    const pad_lead: i32 = if (!stacked) @intCast(@max(theme.padding, 10)) else pad;
    const local_x = slot.x - spec.x;
    const local_y = slot.y - spec.y;
    const strip = controlStrip(spec, pane_tabs);
    const title_at = slotTitleLimit(spec, slot, pane_tabs);
    const lead = if (strip.after > 0) strip.after + pad_lead else 0;
    // Grip reserves the leading end along the bar axis only.
    const origin_x: i32 = if (stacked)
        local_x + glyphInset(slot.width, box.w)
    else
        @max(local_x + pad_lead, if (strip.horizontal) lead else 0);
    const origin_y: i32 = if (stacked)
        @max(local_y + pad, if (!strip.horizontal) lead else 0)
    else
        local_y + glyphInset(slot.height, box.h);
    const title = if (slot.paint_len > 0) slot.paint[0..slot.paint_len] else slot.name[0..slot.name_len];
    const step_x: i32 = @intCast(box.w + 1);
    const step_y: i32 = @intCast(box.h + 1);
    for (title, 0..) |raw, index| {
        const step: i32 = @intCast(index);
        const gx = if (stacked) origin_x else origin_x + step * step_x;
        const gy = if (stacked) origin_y + step * step_y else origin_y;
        if (strip.horizontal and !stacked and gx >= title_at) break;
        if (!strip.horizontal and stacked and gy >= title_at) break;
        const mask = try outlineMask(gpa, face, raw, box);
        defer if (mask) |bits| gpa.free(bits);
        var row: u32 = 0;
        while (row < box.h) : (row += 1) {
            var col: u32 = 0;
            while (col < box.w) : (col += 1) {
                if (!pixelOn(raw, col, row, box, face, mask)) continue;
                const px = gx + @as(i32, @intCast(col));
                const py = gy + @as(i32, @intCast(row));
                if (strip.horizontal and px >= title_at) continue;
                if (!strip.horizontal and py >= title_at) continue;
                if (pastStrip(strip, px, py)) continue;
                stamp(pixels, spec, px, py, ink);
            }
        }
    }
}

fn paintBundledTitle(gpa: std.mem.Allocator, pixels: []u32, spec: *const BarSpec, slot: Slot, ink: u32, theme: layout.Theme, pane_tabs: usize) !void {
    const edge = spec.edge[0..spec.edge_len];
    const side = std.mem.eql(u8, edge, "left") or std.mem.eql(u8, edge, "right");
    const stacked = side or
        std.mem.eql(u8, spec.label[0..spec.label_len], "vertical-text") or
        std.mem.eql(u8, spec.orient[0..spec.orient_len], "vertical");
    const cap: u32 = if (theme.label_size == 0) 1 else theme.label_size;
    const box = glyphBox(cap);
    const pad: i32 = @intCast(theme.padding);
    const pad_lead: i32 = if (!stacked) @intCast(@max(theme.padding, 10)) else pad;
    const local_x = slot.x - spec.x;
    const local_y = slot.y - spec.y;
    const strip = controlStrip(spec, pane_tabs);
    const title_at = slotTitleLimit(spec, slot, pane_tabs);
    const lead = if (strip.after > 0) strip.after + pad_lead else 0;
    const origin_y: i32 = if (stacked)
        @max(local_y + pad, if (!strip.horizontal) lead else 0)
    else
        local_y + glyphInset(slot.height, cap);
    const mid_x: i32 = local_x + @as(i32, @intCast(slot.width / 2));
    const slot_right = local_x + @as(i32, @intCast(slot.width));
    const slot_bottom = local_y + @as(i32, @intCast(slot.height));
    const title = if (slot.paint_len > 0) slot.paint[0..slot.paint_len] else slot.name[0..slot.name_len];
    var pen_x: i32 = @max(local_x + pad_lead, if (!stacked and strip.horizontal) lead else 0);
    var pen_y: i32 = if (stacked)
        @max(local_y + pad, if (!strip.horizontal) lead else 0)
    else
        local_y + pad;
    for (title) |raw| {
        if (stacked) {
            if (pen_y >= slot_bottom or pen_y >= title_at) break;
            if (!strip.horizontal and pen_y >= strip.at) break;
        } else if (pen_x >= slot_right or pen_x >= title_at or (strip.horizontal and pen_x >= strip.at)) {
            break;
        }
        const placed = try outline.place(gpa, builtin_face, raw, cap);
        if (placed) |letter| {
            defer gpa.free(letter.mask);
            const lift: i32 = @intCast(letter.em -| cap);
            const gx: i32 = if (stacked) mid_x - @as(i32, @intCast(letter.advance / 2)) else pen_x;
            const gy: i32 = (if (stacked) pen_y else origin_y) - lift;
            if (stacked) {
                if (!strip.horizontal and gy >= title_at) break;
            } else if (strip.horizontal and gx >= title_at) break;
            var row: u32 = 0;
            while (row < letter.em) : (row += 1) {
                var col: u32 = 0;
                while (col < letter.em) : (col += 1) {
                    const at = @as(usize, row) * letter.em + col;
                    if (letter.mask[at] == 0) continue;
                    const px = gx + @as(i32, @intCast(col));
                    const py = gy + @as(i32, @intCast(row));
                    if (px < local_x or py < local_y or px >= slot_right or py >= slot_bottom) continue;
                    if (strip.horizontal and px >= title_at) continue;
                    if (!strip.horizontal and py >= title_at) continue;
                    if (pastStrip(strip, px, py)) continue;
                    stamp(pixels, spec, px, py, ink);
                }
            }
            if (stacked) pen_y += @intCast(cap + 1) else pen_x += @intCast(letter.advance);
        } else {
            const step: i32 = @intCast(box.w + 1);
            const gx: i32 = if (stacked) mid_x - @as(i32, @intCast(box.w / 2)) else pen_x;
            const gy: i32 = if (stacked) pen_y else origin_y;
            var row: u32 = 0;
            while (row < box.h) : (row += 1) {
                var col: u32 = 0;
                while (col < box.w) : (col += 1) {
                    if (!pixelOn(raw, col, row, box, null, null)) continue;
                    const px = gx + @as(i32, @intCast(col));
                    const py = gy + @as(i32, @intCast(row));
                    if (px < local_x or py < local_y or px >= slot_right or py >= slot_bottom) continue;
                    if (strip.horizontal and px >= title_at) continue;
                    if (!strip.horizontal and py >= title_at) continue;
                    if (pastStrip(strip, px, py)) continue;
                    stamp(pixels, spec, px, py, ink);
                }
            }
            if (stacked) pen_y += step else pen_x += step;
        }
    }
}

const Strip = struct { horizontal: bool, at: i32, after: i32 };

fn controlStrip(spec: *const BarSpec, pane_tabs: usize) Strip {
    const edge = tabEdge(spec.edge[0..spec.edge_len]);
    const horizontal = edge == .top or edge == .bottom;
    const limit: i32 = if (horizontal) @intCast(spec.width) else @intCast(spec.height);
    if (spec.slots.items.len == 0 or spec.width == 0 or spec.height == 0) {
        return .{ .horizontal = horizontal, .at = limit, .after = 0 };
    }
    const boxes = layout.barControls(edge, @intCast(spec.width), @intCast(spec.height));
    if (boxes[0].width <= 0 or boxes[0].height <= 0) {
        return .{ .horizontal = horizontal, .at = limit, .after = 0 };
    }
    const grip = layout.barGrip(edge, @intCast(spec.width), @intCast(spec.height));
    const after: i32 = if (grip.width <= 0 or grip.height <= 0)
        0
    else if (horizontal)
        grip.x + grip.width
    else
        grip.y + grip.height;
    // Titles stop before the add button when present, else before gear.
    const add = addBoxForSlotsCounted(edge, spec.x, spec.y, @intCast(spec.width), @intCast(spec.height), spec.slots.items, pane_tabs);
    const at: i32 = if (add.width > 0 and add.height > 0)
        (if (horizontal) add.x else add.y)
    else if (horizontal)
        boxes[0].x
    else
        boxes[0].y;
    return .{
        .horizontal = horizontal,
        .at = at,
        .after = after,
    };
}

/// `+` sits just after the last packed tab (or the grip when tabs are empty of size).
fn addBoxForSlots(edge: layout.TabEdge, bar_x: i32, bar_y: i32, width: i32, height: i32, slots: []const Slot) layout.AddBox {
    return addBoxForSlotsCounted(edge, bar_x, bar_y, width, height, slots, slots.len);
}

fn addBoxForSlotsCounted(edge: layout.TabEdge, bar_x: i32, bar_y: i32, width: i32, height: i32, slots: []const Slot, pane_tabs: usize) layout.AddBox {
    // Single-window panel chrome has no `+`.
    if (!layout.showTabbedChrome(pane_tabs)) return .{};
    const horizontal = edge == .top or edge == .bottom;
    var after = layout.barLeadEnd(edge, width, height);
    for (slots) |tab| {
        if (tab.width == 0 or tab.height == 0) continue;
        const tab_end: i32 = if (horizontal)
            (tab.x - bar_x) + @as(i32, @intCast(tab.width))
        else
            (tab.y - bar_y) + @as(i32, @intCast(tab.height));
        if (tab_end > after) after = tab_end;
    }
    return layout.barAddAfter(edge, width, height, after);
}

fn slotTitleLimit(spec: *const BarSpec, slot: Slot, pane_tabs: usize) i32 {
    const edge = tabEdge(spec.edge[0..spec.edge_len]);
    const horizontal = edge == .top or edge == .bottom;
    const local_x = slot.x - spec.x;
    const local_y = slot.y - spec.y;
    const icon_rail = (edge == .left or edge == .right) and std.mem.eql(u8, spec.label[0..spec.label_len], "icon");
    const close = layout.tabCloseBox(edge, local_x, local_y, slot.width, slot.height, layout.showTabClose(edge, icon_rail, pane_tabs));
    if (close.width > 0 and close.height > 0) {
        return if (horizontal) close.x else close.y;
    }
    const strip = controlStrip(spec, pane_tabs);
    const slot_end: i32 = if (horizontal)
        local_x + @as(i32, @intCast(slot.width))
    else
        local_y + @as(i32, @intCast(slot.height));
    return @min(strip.at, slot_end);
}

fn pastStrip(strip: Strip, x: i32, y: i32) bool {
    if (strip.horizontal) return x < strip.after or x >= strip.at;
    return y < strip.after or y >= strip.at;
}

fn tabEdge(name: []const u8) layout.TabEdge {
    if (std.mem.eql(u8, name, "bottom")) return .bottom;
    if (std.mem.eql(u8, name, "left")) return .left;
    if (std.mem.eql(u8, name, "right")) return .right;
    return .top;
}

fn paintBarControls(pixels: []u32, spec: *const BarSpec, theme: layout.Theme, session: *const layout.Session) void {
    if (spec.slots.items.len == 0 or spec.width == 0 or spec.height == 0) return;
    const edge = tabEdge(spec.edge[0..spec.edge_len]);
    const grip = layout.barGrip(edge, @intCast(spec.width), @intCast(spec.height));
    if (grip.width > 0 and grip.height > 0) {
        // Own leading plate (not drawn on tab 1). Dots sit on the bar color.
        fillRect(pixels, spec, grip.x, grip.y, @intCast(grip.width), @intCast(grip.height), theme.bar);
        paintGripMark(pixels, spec, grip, theme.glyph);
    }
    const pane_tabs = if (layout.floatBarWindow(spec.pane) != null) spec.slots.items.len else session.tabCount(spec.pane);
    const add = addBoxForSlotsCounted(edge, spec.x, spec.y, @intCast(spec.width), @intCast(spec.height), spec.slots.items, pane_tabs);
    if (add.width > 0 and add.height > 0) {
        fillRect(pixels, spec, add.x, add.y, @intCast(add.width), @intCast(add.height), theme.bar);
        paintAddMark(pixels, spec, add, theme.glyph, theme.unselected);
    }
    const boxes = layout.barControls(edge, @intCast(spec.width), @intCast(spec.height));
    const collapsed = session.chromeCollapsed(spec.pane);
    const maximized = if (session.chromeSelected(spec.pane)) |id| session.isMaximized(id) else false;
    // Plates sit on the bar color so they contrast with both the selected
    // (light) and unselected (raised) slots. Marks use the light glyph.
    for (boxes) |box| {
        if (box.width <= 0 or box.height <= 0) continue;
        fillRect(pixels, spec, box.x, box.y, @intCast(box.width), @intCast(box.height), theme.bar);
        paintControlMark(pixels, spec, box, edge, collapsed, maximized, theme.glyph, theme.unselected);
    }
}

fn paintTabCloseMark(pixels: []u32, spec: *const BarSpec, box: layout.ControlBox, color: u32) void {
    const inset: i32 = 4;
    if (box.width <= inset * 2 or box.height <= inset * 2) return;
    const cx = box.x + @divFloor(box.width, 2);
    const cy = box.y + @divFloor(box.height, 2);
    const arm: i32 = @max(@divFloor(@min(box.width, box.height) - inset * 2, 2), 3);
    var i: i32 = -arm;
    while (i <= arm) : (i += 1) {
        stamp(pixels, spec, cx + i, cy + i, color);
        stamp(pixels, spec, cx + i, cy + i + 1, color);
        stamp(pixels, spec, cx + i, cy - i, color);
        stamp(pixels, spec, cx + i, cy - i + 1, color);
    }
}

fn paintAddMark(pixels: []u32, spec: *const BarSpec, box: layout.AddBox, color: u32, plate: u32) void {
    const inset: i32 = 3;
    if (box.width <= inset * 2 or box.height <= inset * 2) return;
    const x = box.x + inset;
    const y = box.y + inset;
    const w = box.width - inset * 2;
    const h = box.height - inset * 2;
    fillRect(pixels, spec, x, y, @intCast(w), @intCast(h), plate);
    strokeRect(pixels, spec, x, y, w, h, 1, color);
    const cx = box.x + @divFloor(box.width, 2);
    const cy = box.y + @divFloor(box.height, 2);
    const arm: i32 = @max(@divFloor(@min(w, h), 4), 3);
    fillRect(pixels, spec, cx - arm, cy - 1, @intCast(arm * 2 + 1), 3, color);
    fillRect(pixels, spec, cx - 1, cy - arm, 3, @intCast(arm * 2 + 1), color);
}

fn paintGripMark(pixels: []u32, spec: *const BarSpec, grip: layout.GripBox, color: u32) void {
    if (grip.width <= 0 or grip.height <= 0) return;
    const cx = grip.x + @divFloor(grip.width, 2);
    const cy = grip.y + @divFloor(grip.height, 2);
    const col_gap: i32 = 3;
    const row_gap: i32 = 4;
    var row: i32 = -1;
    while (row <= 1) : (row += 1) {
        stamp(pixels, spec, cx - col_gap, cy + row * row_gap, color);
        stamp(pixels, spec, cx - col_gap, cy + row * row_gap + 1, color);
        stamp(pixels, spec, cx + col_gap, cy + row * row_gap, color);
        stamp(pixels, spec, cx + col_gap, cy + row * row_gap + 1, color);
    }
}

fn paintControlMark(
    pixels: []u32,
    spec: *const BarSpec,
    box: layout.ControlBox,
    edge: layout.TabEdge,
    collapsed: bool,
    maximized: bool,
    color: u32,
    plate: u32,
) void {
    const inset: i32 = 3;
    if (box.width <= inset * 2 or box.height <= inset * 2) return;
    const x = box.x + inset;
    const y = box.y + inset;
    const w = box.width - inset * 2;
    const h = box.height - inset * 2;
    fillRect(pixels, spec, x, y, @intCast(w), @intCast(h), plate);
    strokeRect(pixels, spec, x, y, w, h, 1, color);
    const cx = box.x + @divFloor(box.width, 2);
    const cy = box.y + @divFloor(box.height, 2);
    const arm: i32 = @max(@divFloor(@min(w, h), 4), 3);
    const thick: i32 = if (@min(w, h) >= 14) 2 else 1;
    switch (box.kind) {
        .gear => paintGearMark(pixels, spec, cx, cy, arm, color, plate),
        .collapse => paintChevronMark(pixels, spec, cx, cy, arm, thick, edge, collapsed, color),
        .maximize => {
            if (maximized) {
                // Restore / normal icon while the window is maximized.
                strokeRect(pixels, spec, cx - arm + 2, cy - arm, @max(arm * 2 - 1, 1), @max(arm * 2 - 1, 1), thick, color);
                strokeRect(pixels, spec, cx - arm, cy - arm + 3, @max(arm * 2 - 1, 1), @max(arm * 2 - 1, 1), thick, color);
            } else {
                strokeRect(pixels, spec, cx - arm, cy - arm, @max(arm * 2, 1), @max(arm * 2, 1), thick, color);
            }
        },
        .close => {
            var i: i32 = -arm;
            while (i <= arm) : (i += 1) {
                stamp(pixels, spec, cx + i, cy + i, color);
                stamp(pixels, spec, cx + i, cy + i + 1, color);
                stamp(pixels, spec, cx + i + 1, cy + i, color);
                stamp(pixels, spec, cx + i, cy - i, color);
                stamp(pixels, spec, cx + i, cy - i + 1, color);
                stamp(pixels, spec, cx + i + 1, cy - i, color);
            }
        },
    }
}

/// Cogwheel: ring + eight teeth + hollow hub. Must not read as a `+`.
fn paintGearMark(pixels: []u32, spec: *const BarSpec, cx: i32, cy: i32, arm: i32, color: u32, plate: u32) void {
    const outer: i32 = arm;
    const tooth: i32 = @max(@divFloor(arm, 3), 2);
    const ring_t: i32 = @max(@divFloor(arm, 4), 1);
    const hub: i32 = @max(@divFloor(arm, 3), 1);
    // Body disc, then punch the hub so it reads as a ring (not a filled cross).
    fillRect(pixels, spec, cx - outer + tooth, cy - outer + tooth, @intCast((outer - tooth) * 2 + 1), @intCast((outer - tooth) * 2 + 1), color);
    fillRect(pixels, spec, cx - hub, cy - hub, @intCast(hub * 2 + 1), @intCast(hub * 2 + 1), plate);
    // Keep a thin ring if the punch ate the body on tiny controls.
    strokeRect(pixels, spec, cx - hub - ring_t, cy - hub - ring_t, hub * 2 + 1 + ring_t * 2, hub * 2 + 1 + ring_t * 2, 1, color);
    // Cardinal teeth.
    fillRect(pixels, spec, cx - 1, cy - outer, 3, @intCast(tooth + 1), color);
    fillRect(pixels, spec, cx - 1, cy + outer - tooth, 3, @intCast(tooth + 1), color);
    fillRect(pixels, spec, cx - outer, cy - 1, @intCast(tooth + 1), 3, color);
    fillRect(pixels, spec, cx + outer - tooth, cy - 1, @intCast(tooth + 1), 3, color);
    // Diagonal teeth (short stubs) so it is clearly a gear, not a plus.
    const d: i32 = outer - 1;
    stamp(pixels, spec, cx - d, cy - d, color);
    stamp(pixels, spec, cx - d + 1, cy - d, color);
    stamp(pixels, spec, cx - d, cy - d + 1, color);
    stamp(pixels, spec, cx + d, cy - d, color);
    stamp(pixels, spec, cx + d - 1, cy - d, color);
    stamp(pixels, spec, cx + d, cy - d + 1, color);
    stamp(pixels, spec, cx - d, cy + d, color);
    stamp(pixels, spec, cx - d + 1, cy + d, color);
    stamp(pixels, spec, cx - d, cy + d - 1, color);
    stamp(pixels, spec, cx + d, cy + d, color);
    stamp(pixels, spec, cx + d - 1, cy + d, color);
    stamp(pixels, spec, cx + d, cy + d - 1, color);
}

/// Open chevron points the way the body will move; collapsed points back out.
fn paintChevronMark(
    pixels: []u32,
    spec: *const BarSpec,
    cx: i32,
    cy: i32,
    arm: i32,
    thick: i32,
    edge: layout.TabEdge,
    collapsed: bool,
    color: u32,
) void {
    const toward_body = !collapsed;
    const vertical = switch (edge) {
        .top => toward_body,
        .bottom => !toward_body,
        .left, .right => false,
    };
    const leftward = switch (edge) {
        .left => toward_body,
        .right => !toward_body,
        .top, .bottom => false,
    };
    if (edge == .top or edge == .bottom) {
        var i: i32 = 0;
        while (i <= arm) : (i += 1) {
            const yy = if (vertical) cy - i else cy + i;
            const half = arm - i;
            fillRect(pixels, spec, cx - half, yy, @intCast(half * 2 + 1), @intCast(thick), color);
        }
        return;
    }
    var i: i32 = 0;
    while (i <= arm) : (i += 1) {
        const xx = if (leftward) cx - i else cx + i;
        const half = arm - i;
        fillRect(pixels, spec, xx, cy - half, @intCast(thick), @intCast(half * 2 + 1), color);
    }
}

fn strokeRect(pixels: []u32, spec: *const BarSpec, x: i32, y: i32, width: i32, height: i32, thick: i32, color: u32) void {
    if (width <= 0 or height <= 0 or thick <= 0) return;
    const w: u32 = @intCast(width);
    const h: u32 = @intCast(height);
    const t: u32 = @intCast(@min(thick, @min(width, height)));
    fillRect(pixels, spec, x, y, w, t, color);
    fillRect(pixels, spec, x, y + height - @as(i32, @intCast(t)), w, t, color);
    fillRect(pixels, spec, x, y, t, h, color);
    fillRect(pixels, spec, x + width - @as(i32, @intCast(t)), y, t, h, color);
}

fn glyphInset(span: u32, glyph_size: u32) i32 {
    if (span <= glyph_size) return 0;
    return @intCast((span - glyph_size) / 2);
}

fn stamp(pixels: []u32, spec: *const BarSpec, x: i32, y: i32, color: u32) void {
    if (x < 0 or y < 0 or x >= spec.width or y >= spec.height) return;
    pixels[@as(u32, @intCast(y)) * spec.width + @as(u32, @intCast(x))] = color;
}

fn glyph(raw: u8) ?[7]u8 {
    const c: u8 = if (raw >= 'a' and raw <= 'z') raw - 32 else raw;
    return switch (c) {
        ' ' => .{ 0, 0, 0, 0, 0, 0, 0 },
        '-' => .{ 0, 0, 0, 0x0E, 0, 0, 0 },
        '0' => .{ 0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E },
        '1' => .{ 0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E },
        '2' => .{ 0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F },
        '3' => .{ 0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E },
        '4' => .{ 0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02 },
        '5' => .{ 0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E },
        '6' => .{ 0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E },
        '7' => .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 },
        '8' => .{ 0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E },
        '9' => .{ 0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C },
        'A' => .{ 0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 },
        'B' => .{ 0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E },
        'C' => .{ 0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E },
        'D' => .{ 0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E },
        'E' => .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F },
        'F' => .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10 },
        'G' => .{ 0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F },
        'H' => .{ 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 },
        'I' => .{ 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E },
        'J' => .{ 0x01, 0x01, 0x01, 0x01, 0x11, 0x11, 0x0E },
        'K' => .{ 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 },
        'L' => .{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F },
        'M' => .{ 0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11 },
        'N' => .{ 0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11 },
        'O' => .{ 0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E },
        'P' => .{ 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10 },
        'Q' => .{ 0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D },
        'R' => .{ 0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11 },
        'S' => .{ 0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E },
        'T' => .{ 0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 },
        'U' => .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E },
        'V' => .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04 },
        'W' => .{ 0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0A },
        'X' => .{ 0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11 },
        'Y' => .{ 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04 },
        'Z' => .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F },
        else => null,
    };
}

fn listRowCount(visiting: bool) usize {
    return row_undo + 1 + @intFromBool(visiting);
}

fn listWord(index: usize, collapsed: bool, flown: bool, pinned: bool, maximized: bool) []const u8 {
    if (index < list_rows.len) return list_rows[index];
    if (index == row_collapse) return if (collapsed) "expand" else "collapse";
    if (index == row_flyout) return if (flown) "dock" else "flyout";
    if (index == row_pin) return if (pinned) "unpin" else "pin";
    if (index == row_close) return "close";
    if (index == row_maximize) return if (maximized) "restore" else "maximize";
    if (index == row_undo) return "undo";
    return "visit end";
}

fn listAnchor(point: Point, output: layout.Rect, origin_x: i32, origin_y: i32, rows: usize, theme: layout.Theme) Point {
    var x = point.x - origin_x;
    var y = point.y - origin_y;
    const limit_x: i32 = @intCast(output.width);
    const limit_y: i32 = @intCast(output.height);
    const rows_w: i32 = @intCast(list_row_w);
    const rows_h: i32 = listSpan(theme, rows);
    if (x + rows_w > limit_x) x = limit_x - rows_w;
    if (y + rows_h > limit_y) y = limit_y - rows_h;
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    return .{ .x = x, .y = y };
}

fn fillRaw(pixels: []u32, stride: u32, limit: u32, x: i32, y: i32, width: u32, height: u32, color: u32) void {
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const py = y + @as(i32, @intCast(row));
        if (py < 0 or py >= limit) continue;
        var col: u32 = 0;
        while (col < width) : (col += 1) {
            const px = x + @as(i32, @intCast(col));
            if (px < 0 or px >= stride) continue;
            pixels[@as(u32, @intCast(py)) * stride + @as(u32, @intCast(px))] = color;
        }
    }
}

fn paintWord(gpa: std.mem.Allocator, pixels: []u32, width: u32, height: u32, word: []const u8, x: i32, y: i32, ink: u32, box: GlyphBox, face: ?*const layout.Face) !void {
    const step: i32 = @intCast(box.w + 1);
    for (word, 0..) |raw, index| {
        const gx = x + @as(i32, @intCast(index)) * step;
        const mask = try outlineMask(gpa, face, raw, box);
        defer if (mask) |bits| gpa.free(bits);
        var row: u32 = 0;
        while (row < box.h) : (row += 1) {
            var col: u32 = 0;
            while (col < box.w) : (col += 1) {
                if (!pixelOn(raw, col, row, box, face, mask)) continue;
                stampRaw(pixels, width, height, gx + @as(i32, @intCast(col)), y + @as(i32, @intCast(row)), ink);
            }
        }
    }
}

const GlyphBox = struct { w: u32, h: u32 };

fn glyphBox(label: u32) GlyphBox {
    const h: u32 = if (label == 0) 1 else label;
    const w: u32 = @intCast(@max((@as(u64, h) * 5) / 7, 1));
    return .{ .w = w, .h = h };
}

fn outlineMask(gpa: std.mem.Allocator, face: ?*const layout.Face, raw: u8, box: GlyphBox) !?[]u8 {
    const loaded = face orelse return null;
    switch (loaded.*) {
        .bdf => return null,
        .outline => |*font| return outline.raster(gpa, font.bytes, raw, box.w, box.h),
    }
}

fn pixelOn(raw: u8, col: u32, row: u32, box: GlyphBox, face: ?*const layout.Face, mask: ?[]const u8) bool {
    if (mask) |bits| {
        const at = @as(usize, row) * box.w + col;
        if (at >= bits.len) return false;
        return bits[at] != 0;
    }
    return glyphInk(raw, col, row, box, face);
}

fn glyphInk(raw: u8, col: u32, row: u32, box: GlyphBox, face: ?*const layout.Face) bool {
    if (face) |loaded| {
        switch (loaded.*) {
            .bdf => |*font| if (font.find(raw)) |glyph_bits| return bdfInk(glyph_bits, col, row, box),
            .outline => {},
        }
    }
    const rows = glyph(raw) orelse return false;
    if (box.w == 0 or box.h == 0) return false;
    const sx = (col * 5) / box.w;
    const sy = (row * 7) / box.h;
    if (sx >= 5 or sy >= 7) return false;
    return (rows[@intCast(sy)] & (@as(u8, 0x10) >> @intCast(sx))) != 0;
}

fn bdfInk(glyph_bits: layout.BdfGlyph, col: u32, row: u32, box: GlyphBox) bool {
    if (box.w == 0 or box.h == 0 or glyph_bits.width == 0 or glyph_bits.height == 0) return false;
    const sx = (col * glyph_bits.width) / box.w;
    const sy = (row * glyph_bits.height) / box.h;
    if (sx >= glyph_bits.width or sy >= glyph_bits.height) return false;
    const stride = (glyph_bits.width + 7) / 8;
    const at = sy * stride + sx / 8;
    if (at >= glyph_bits.bits.len) return false;
    const shift: u3 = @intCast(7 - (sx % 8));
    return (glyph_bits.bits[at] >> shift) & 1 == 1;
}

/// Today's menu rows are 16px under a 28px bar. Scale with bar-size so an old theme stays put.
fn listThick(theme: layout.Theme) u32 {
    const scaled: u32 = @intCast((@as(u64, list_row_h) * theme.bar_size) / layout.bar_thickness);
    return @max(scaled, 1);
}

fn listStep(theme: layout.Theme) u32 {
    return std.math.add(u32, listThick(theme), theme.gap) catch std.math.maxInt(u32);
}

fn listSpan(theme: layout.Theme, rows: usize) i32 {
    if (rows == 0) return 0;
    const thick: i32 = @intCast(listThick(theme));
    const step: i32 = @intCast(listStep(theme));
    return step * @as(i32, @intCast(rows - 1)) + thick;
}

fn rowAt(theme: layout.Theme, down: i32) ?i32 {
    if (down < 0) return null;
    const thick: i32 = @intCast(listThick(theme));
    const step: i32 = @intCast(listStep(theme));
    if (step <= 0) return null;
    const index = @divFloor(down, step);
    const into = down - index * step;
    if (into >= thick) return null;
    return index;
}

const lock_bg: u32 = 0xFF16161A;
const lock_ink: u32 = 0xFFE6E6E6;

fn paintLockCover(gpa: std.mem.Allocator, pixels: []u32, width: u32, height: u32, dots: usize) void {
    @memset(pixels, lock_bg);
    paintWord(gpa, pixels, width, height, "locked", 8, 8, lock_ink, glyphBox(7), null) catch {};
    var index: usize = 0;
    while (index < dots) : (index += 1) {
        const x: i32 = 8 + @as(i32, @intCast(index)) * 6;
        fillRaw(pixels, width, height, x, 19, 2, 2, lock_ink);
    }
}

fn evdevKeysym(code: u32, mods: u32) ?u32 {
    if (mods & (4 | 8 | 64) != 0) return null;
    const shift = mods & 1 != 0;
    return switch (code) {
        1 => 0xff1b,
        14 => 0xff08,
        28 => 0xff0d,
        57 => @as(u32, ' '),
        2...11 => shiftedByte("1234567890", "!@#$%^&*()", code - 2, shift),
        12 => if (shift) @as(u32, '_') else '-',
        13 => if (shift) @as(u32, '+') else '=',
        16...25 => letterByte("qwertyuiop", code - 16, shift),
        30...38 => letterByte("asdfghjkl", code - 30, shift),
        44...50 => letterByte("zxcvbnm", code - 44, shift),
        26 => if (shift) @as(u32, '{') else '[',
        27 => if (shift) @as(u32, '}') else ']',
        39 => if (shift) @as(u32, ':') else ';',
        40 => if (shift) @as(u32, '"') else '\'',
        41 => if (shift) @as(u32, '~') else '`',
        43 => if (shift) @as(u32, '|') else '\\',
        51 => if (shift) @as(u32, '<') else ',',
        52 => if (shift) @as(u32, '>') else '.',
        53 => if (shift) @as(u32, '?') else '/',
        else => null,
    };
}

fn shiftedByte(plain: []const u8, shifted: []const u8, index: u32, shift: bool) u32 {
    return if (shift) shifted[index] else plain[index];
}

fn letterByte(plain: []const u8, index: u32, shift: bool) u32 {
    const byte = plain[index];
    return if (shift) byte - ('a' - 'A') else byte;
}

fn stampRaw(pixels: []u32, width: u32, height: u32, x: i32, y: i32, color: u32) void {
    if (x < 0 or y < 0 or x >= width or y >= height) return;
    pixels[@as(u32, @intCast(y)) * width + @as(u32, @intCast(x))] = color;
}

fn borderInk(theme: layout.Theme) u32 {
    return theme.border_color orelse theme.glyph;
}

fn hoverInk(theme: layout.Theme) u32 {
    return theme.hover orelse theme.unselected;
}

fn sameSpan(left: u32, right: u32, row: u32, width: u32, height: u32, radius: u32) bool {
    var x: u32 = 0;
    while (x < left) : (x += 1) {
        if (!outsideCorner(x, row, width, height, radius)) return false;
    }
    x = left;
    while (x < right) : (x += 1) {
        if (outsideCorner(x, row, width, height, radius)) return false;
    }
    if (right < width and !outsideCorner(right, row, width, height, radius)) return false;
    return true;
}

fn dragTarget(window: u64, title: []const u8) layout.Target {
    if (window != 0) return .{ .id = window };
    return .{ .title = title };
}

fn insideSlot(tab: Slot, point: Point, radius: u32) bool {
    if (tab.name_len == 0 or tab.width == 0 or tab.height == 0) return false;
    const right = tab.x + @as(i32, @intCast(tab.width));
    const bottom = tab.y + @as(i32, @intCast(tab.height));
    if (point.x < tab.x or point.y < tab.y) return false;
    if (point.x >= right or point.y >= bottom) return false;
    const local_x: u32 = @intCast(point.x - tab.x);
    const local_y: u32 = @intCast(point.y - tab.y);
    return !outsideCorner(local_x, local_y, tab.width, tab.height, radius);
}

fn sameHover(left: ?HoverAt, right: ?HoverAt) bool {
    if (left == null and right == null) return true;
    const a = left orelse return false;
    const b = right orelse return false;
    return a.surface == b.surface and a.x == b.x and a.y == b.y;
}

/// A ring inside the rounded slot. Thickness above half the short side is clamped here.
fn paintBorder(pixels: []u32, stride: u32, limit: u32, origin_x: i32, origin_y: i32, width: u32, height: u32, radius: u32, thickness: u32, color: u32) void {
    const used = drawnBorder(width, height, thickness);
    if (used == 0) return;
    const outer = drawnRadius(width, height, radius);
    const inner_radius: u32 = if (outer > used) outer - used else 0;
    const inner_w = width - used - used;
    const inner_h = height - used - used;
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            if (outsideCorner(x, y, width, height, radius)) continue;
            const edge = x < used or y < used or x >= width - used or y >= height - used;
            const inside = !edge and inner_w != 0 and inner_h != 0 and !outsideCorner(x - used, y - used, inner_w, inner_h, inner_radius);
            if (inside) continue;
            stampRaw(pixels, stride, limit, origin_x + @as(i32, @intCast(x)), origin_y + @as(i32, @intCast(y)), color);
        }
    }
}

fn drawnBorder(width: u32, height: u32, thickness: u32) u32 {
    if (width == 0 or height == 0 or thickness == 0) return 0;
    return @min(thickness, @min(width, height) / 2);
}

/// Pixels outside the rounded corner become `bar`. The stored radius is clamped to half the short side.
fn coverCorners(pixels: []u32, stride: u32, limit: u32, origin_x: i32, origin_y: i32, width: u32, height: u32, radius: u32, bar: u32) void {
    const used = drawnRadius(width, height, radius);
    if (used == 0) return;
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        if (y >= used and y < height - used) continue;
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            if (x >= used and x < width - used) continue;
            if (!outsideCorner(x, y, width, height, radius)) continue;
            stampRaw(pixels, stride, limit, origin_x + @as(i32, @intCast(x)), origin_y + @as(i32, @intCast(y)), bar);
        }
    }
}

fn drawnRadius(width: u32, height: u32, radius: u32) u32 {
    if (width == 0 or height == 0 or radius == 0) return 0;
    return @min(radius, @min(width, height) / 2);
}

fn outsideCorner(x: u32, y: u32, width: u32, height: u32, radius: u32) bool {
    const used = drawnRadius(width, height, radius);
    if (used == 0) return false;
    const xi: i32 = @intCast(x);
    const yi: i32 = @intCast(y);
    const w: i32 = @intCast(width);
    const h: i32 = @intCast(height);
    const ri: i32 = @intCast(used);
    const cx: i32 = if (xi < ri) ri else if (xi >= w - ri) w - ri - 1 else -1;
    const cy: i32 = if (yi < ri) ri else if (yi >= h - ri) h - ri - 1 else -1;
    if (cx < 0 or cy < 0) return false;
    const dx: i64 = xi - cx;
    const dy: i64 = yi - cy;
    const reach: i64 = ri;
    return dx * dx + dy * dy > reach * reach;
}

fn fillRect(pixels: []u32, spec: *const BarSpec, x: i32, y: i32, width: u32, height: u32, color: u32) void {
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const py = y + @as(i32, @intCast(row));
        if (py < 0 or py >= spec.height) continue;
        var col: u32 = 0;
        while (col < width) : (col += 1) {
            const px = x + @as(i32, @intCast(col));
            if (px < 0 or px >= spec.width) continue;
            pixels[@as(u32, @intCast(py)) * spec.width + @as(u32, @intCast(px))] = color;
        }
    }
}

fn begin(out: *std.ArrayList(u8), gpa: std.mem.Allocator, object: u32, opcode: u16) !usize {
    const at = out.items.len;
    try putU32(out, gpa, object);
    try putU32(out, gpa, opcode);
    return at;
}

fn end(out: *std.ArrayList(u8), at: usize) void {
    const size: u32 = @intCast(out.items.len - at);
    const opcode = std.mem.readInt(u32, out.items[at + 4 ..][0..4], .little);
    std.mem.writeInt(u32, out.items[at + 4 ..][0..4], opcode | (size << 16), .little);
}

fn putU32(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, value, .little);
    try out.appendSlice(gpa, &buf);
}

fn putI32(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: i32) !void {
    try putU32(out, gpa, @bitCast(value));
}

fn putString(out: *std.ArrayList(u8), gpa: std.mem.Allocator, text: []const u8) !void {
    const len: u32 = @intCast(text.len + 1);
    try putU32(out, gpa, len);
    try out.appendSlice(gpa, text);
    try out.append(gpa, 0);
    const pad: usize = (4 - (len % 4)) % 4;
    for (0..pad) |_| try out.append(gpa, 0);
}

fn takeU32(rest: *[]const u8) !u32 {
    if (rest.len < 4) return error.Protocol;
    const value = std.mem.readInt(u32, rest.*[0..4], .little);
    rest.* = rest.*[4..];
    return value;
}

fn takeI32(rest: *[]const u8) !i32 {
    return @bitCast(try takeU32(rest));
}

fn takeString(rest: *[]const u8) ![]const u8 {
    const len = try takeU32(rest);
    if (len == 0) return "";
    const padded = (len + 3) & ~@as(u32, 3);
    if (rest.len < padded or len < 1) return error.Protocol;
    const text = rest.*[0 .. len - 1];
    rest.* = rest.*[padded..];
    return text;
}

fn nextToken(rest: *[]const u8) []const u8 {
    const text = std.mem.trimStart(u8, rest.*, " ");
    if (text.len == 0) {
        rest.* = "";
        return "";
    }
    const cut = std.mem.findScalar(u8, text, ' ') orelse text.len;
    rest.* = if (cut == text.len) "" else text[cut + 1 ..];
    return text[0..cut];
}

fn idOf(text: []const u8) !u32 {
    if (text.len == 0) return error.Protocol;
    return std.fmt.parseInt(u32, text, 10) catch return error.Protocol;
}

fn fixedToInt(value: i32) i32 {
    return @divFloor(value, 256);
}

fn signed(text: []const u8) !i32 {
    if (text.len == 0) return error.Protocol;
    return std.fmt.parseInt(i32, text, 10) catch return error.Protocol;
}

const View = struct { object: u32, opcode: u16, body: []const u8 };

fn nextMessage(bytes: []const u8, index: usize) ?struct { view: View, next: usize } {
    if (bytes.len - index < 8) return null;
    const word = std.mem.readInt(u32, bytes[index + 4 ..][0..4], .little);
    const size: usize = word >> 16;
    if (size < 8 or index + size > bytes.len) return null;
    return .{
        .view = .{
            .object = std.mem.readInt(u32, bytes[index..][0..4], .little),
            .opcode = @truncate(word),
            .body = bytes[index + 8 .. index + size],
        },
        .next = index + size,
    };
}

fn lowestOutput(session: *const layout.Session) ?layout.OutputInfo {
    if (session.outputLen() == 0) return null;
    var best = session.outputInfo(0);
    var index: usize = 1;
    while (index < session.outputLen()) : (index += 1) {
        const info = session.outputInfo(index);
        if (info.id < best.id) best = info;
    }
    return best;
}

fn server(out: *std.ArrayList(u8), gpa: std.mem.Allocator, object: u32, opcode: u16) !usize {
    return begin(out, gpa, object, opcode);
}

test "the handshake is get_registry and sync" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    const expected = [_]u8{
        1, 0, 0, 0, 1, 0, 12, 0, 2, 0, 0, 0,
        1, 0, 0, 0, 0, 0, 12, 0, 3, 0, 0, 0,
    };
    try std.testing.expectEqualSlices(u8, &expected, conn.out.items);
}

test "a split global is still one bind" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    const at = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 7);
    try putString(&bytes, std.testing.allocator, "river_window_manager_v1");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, at);
    try conn.push(bytes.items[0..5]);
    try std.testing.expectEqual(@as(u32, 0), conn.manager);
    try conn.push(bytes.items[5..]);
    try std.testing.expectEqual(@as(u32, 4), conn.manager);
    try std.testing.expect(std.mem.indexOf(u8, conn.out.items, "river_window_manager_v1") != null);
    var saw_shell = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == conn.manager and item.view.opcode == op_get_shell) saw_shell = true;
        index = item.next;
    }
    try std.testing.expect(!saw_shell);
}

test "two windows become propose, position, hide, and show" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    var proposed_firefox = false;
    var proposed_terminal = false;
    var hid = false;
    var showed = false;
    var saw_position = false;
    var focused = false;
    var finished = false;
    var enabled: usize = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        const body = item.view.body;
        if (item.view.object == 10 and item.view.opcode == op_propose and body.len >= 8) {
            const width = std.mem.readInt(i32, body[0..4], .little);
            const height = std.mem.readInt(i32, body[4..8], .little);
            proposed_firefox = width == 800 and height == 572;
        }
        if (item.view.object == 11 and item.view.opcode == op_propose and body.len >= 8) {
            const width = std.mem.readInt(i32, body[0..4], .little);
            const height = std.mem.readInt(i32, body[4..8], .little);
            proposed_terminal = width == 800 and height == 572;
        }
        if (item.view.object == 10 and item.view.opcode == op_hide) hid = true;
        if (item.view.object == 11 and item.view.opcode == op_show) showed = true;
        if (item.view.opcode == op_set_position and body.len >= 8) {
            const y = std.mem.readInt(i32, body[4..8], .little);
            if (y == 28) saw_position = true;
        }
        if (item.view.object == 30 and item.view.opcode == op_focus and body.len >= 4) {
            focused = std.mem.readInt(u32, body[0..4], .little) == 11;
        }
        if (item.view.object == 4 and item.view.opcode == op_manage_finish) finished = true;
        if (item.view.opcode == op_enable and item.view.body.len == 0 and item.view.object != 4) enabled += 1;
        index = item.next;
    }
    try std.testing.expect(proposed_firefox and proposed_terminal and hid and showed and saw_position and focused and finished);
    try std.testing.expectEqual(@as(usize, 6), enabled);
    const focused_id = conn.adapter.session.focusedId().?;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(focused_id).?);
}

test "a float render clips a larger client to the content box" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expect(!contentClip(&conn, 11, null));
    try std.testing.expect(!contentClip(&conn, 10, null));

    try conn.adapter.push(.{ .dimensions = .{ .window = 11, .width = 600, .height = 400 } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    try std.testing.expect(contentClip(&conn, 11, .{ 480, 292 }));
    try std.testing.expect(!contentClip(&conn, 10, null));
}

test "a closed window destroys its node then the window" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    const node = conn.nodeOf(10) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 2), conn.nodes.items.len);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") != null);

    const before = conn.out.items.len;
    bytes.clearRetainingCapacity();
    const closed = try server(&bytes, std.testing.allocator, 10, 0);
    end(&bytes, closed);
    try conn.push(bytes.items);

    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expect(conn.nodeOf(10) == null);
    try std.testing.expectEqual(@as(usize, 1), conn.nodes.items.len);
    try std.testing.expect(destroyedAfter(&conn, before, node));
    try std.testing.expect(destroyedAfter(&conn, before, 10));
    try std.testing.expect(destroyOrder(&conn, before, node, 10));
}

test "tabs stay clickable after a client closes under the pointer" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    try std.testing.expect(conn.drag != null);

    bytes.clearRetainingCapacity();
    const closed = try server(&bytes, std.testing.allocator, 10, 0);
    end(&bytes, closed);
    try conn.push(bytes.items);
    try std.testing.expect(conn.drag == null);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    const bar = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 1), barNamed(&conn, 1).slots.items.len);
    const rects = inputRects(&conn, bar.surface);
    try std.testing.expect(rectCount(rects) >= 1);
    try std.testing.expect(rectsHit(rects, 8, 8));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, bar.surface, 8, 8);
    try pointerButton(&bytes, pointer, 0);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
}

fn contentClip(conn: *const Conn, window: u32, size: ?[2]i32) bool {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        const body = item.view.body;
        if (item.view.object == window and item.view.opcode == op_content_clip and body.len >= 16) {
            if (size == null) return true;
            const x = std.mem.readInt(i32, body[0..4], .little);
            const y = std.mem.readInt(i32, body[4..8], .little);
            const w = std.mem.readInt(i32, body[8..12], .little);
            const h = std.mem.readInt(i32, body[12..16], .little);
            if (x == 0 and y == 0 and w == size.?[0] and h == size.?[1]) return true;
        }
        index = item.next;
    }
    return false;
}

test "Alt+Tab on the wire focuses the other panel" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    var follow: std.ArrayList(u8) = .empty;
    defer follow.deinit(std.testing.allocator);
    const pressed = try server(&follow, std.testing.allocator, 8, 0);
    end(&follow, pressed);
    const again = try server(&follow, std.testing.allocator, 4, op_manage_start);
    end(&follow, again);
    try conn.push(follow.items);

    var last_focus: u32 = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == 30 and item.view.opcode == op_focus and item.view.body.len >= 4) {
            last_focus = std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    try std.testing.expectEqual(@as(u32, 10), last_focus);
}

test "a render sequence does not propose the size again" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const dims = try server(&bytes, std.testing.allocator, 11, 2);
    try putI32(&bytes, std.testing.allocator, 800);
    try putI32(&bytes, std.testing.allocator, 560);
    end(&bytes, dims);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    var proposes: usize = 0;
    var rendered = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == op_propose) proposes += 1;
        if (item.view.object == 4 and item.view.opcode == op_render_finish) rendered = true;
        index = item.next;
    }
    try std.testing.expectEqual(@as(usize, 2), proposes);
    try std.testing.expect(rendered);
}

test "a dialog is placed above its parent node" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const parent = try server(&bytes, std.testing.allocator, 11, 5);
    try putU32(&bytes, std.testing.allocator, 10);
    end(&bytes, parent);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    var placed = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == op_place_above and item.view.body.len >= 4) {
            const above = std.mem.readInt(u32, item.view.body[0..4], .little);
            placed = item.view.object == 7 and above == 6;
        }
        index = item.next;
    }
    try std.testing.expect(placed);
}

test "a floated window is placed on top" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(std.testing.allocator);
    const follow = try server(&again, std.testing.allocator, 4, op_manage_start);
    end(&again, follow);
    try conn.push(again.items);

    var node: ?u32 = null;
    var topped = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == 11 and item.view.opcode == op_get_node and item.view.body.len >= 4) {
            node = std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        if (node != null and item.view.object == node.? and item.view.opcode == op_place_top and item.view.body.len == 0) {
            topped = true;
        }
        index = item.next;
    }
    try std.testing.expect(topped);
}

test "display errors and an unavailable manager stop the codec" {
    var broken_conn = try Conn.init(std.testing.allocator);
    defer broken_conn.deinit();
    const broken = [_]u8{ 1, 0, 0, 0, 0, 0, 6, 0 };
    try std.testing.expectError(error.Protocol, broken_conn.push(&broken));

    var display_conn = try Conn.init(std.testing.allocator);
    defer display_conn.deinit();
    var display_error: std.ArrayList(u8) = .empty;
    defer display_error.deinit(std.testing.allocator);
    const err_at = try server(&display_error, std.testing.allocator, 1, 0);
    try putU32(&display_error, std.testing.allocator, 2);
    try putU32(&display_error, std.testing.allocator, 1);
    try putString(&display_error, std.testing.allocator, "no");
    end(&display_error, err_at);
    try std.testing.expectError(error.Protocol, display_conn.push(display_error.items));

    var gone_conn = try Conn.init(std.testing.allocator);
    defer gone_conn.deinit();
    try gone_conn.start();
    var gone: std.ArrayList(u8) = .empty;
    defer gone.deinit(std.testing.allocator);
    try globals(&gone);
    const unavailable = try server(&gone, std.testing.allocator, 4, 0);
    end(&gone, unavailable);
    try std.testing.expectError(error.Unavailable, gone_conn.push(gone.items));
}

test "finished ends the connection" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const done = try server(&bytes, std.testing.allocator, 4, 1);
    end(&bytes, done);
    try conn.push(bytes.items);
    try std.testing.expect(conn.finished);
}

test "a later dimensions event resizes the layout" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const output = try server(&bytes, std.testing.allocator, 4, op_output_event);
    try putU32(&bytes, std.testing.allocator, 20);
    end(&bytes, output);
    const position = try server(&bytes, std.testing.allocator, 20, 2);
    try putI32(&bytes, std.testing.allocator, 0);
    try putI32(&bytes, std.testing.allocator, 0);
    end(&bytes, position);
    const first = try server(&bytes, std.testing.allocator, 20, 3);
    try putI32(&bytes, std.testing.allocator, 1024);
    try putI32(&bytes, std.testing.allocator, 768);
    end(&bytes, first);
    const seat = try server(&bytes, std.testing.allocator, 4, op_seat_event);
    try putU32(&bytes, std.testing.allocator, 30);
    end(&bytes, seat);
    try oneWindow(&bytes, 10, "notes");
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    var follow: std.ArrayList(u8) = .empty;
    defer follow.deinit(std.testing.allocator);
    const later = try server(&follow, std.testing.allocator, 20, 3);
    try putI32(&follow, std.testing.allocator, 1280);
    try putI32(&follow, std.testing.allocator, 720);
    end(&follow, later);
    const again = try server(&follow, std.testing.allocator, 4, op_manage_start);
    end(&follow, again);
    try conn.push(follow.items);

    const sized = lastPropose(&conn, 10);
    try std.testing.expectEqual(@as(i32, 1024), sized.earlier_w);
    try std.testing.expectEqual(@as(i32, 740), sized.earlier_h);
    try std.testing.expectEqual(@as(i32, 1280), sized.last_w);
    try std.testing.expectEqual(@as(i32, 692), sized.last_h);

    var other: std.ArrayList(u8) = .empty;
    defer other.deinit(std.testing.allocator);
    const second = try server(&other, std.testing.allocator, 4, op_output_event);
    try putU32(&other, std.testing.allocator, 21);
    end(&other, second);
    const second_position = try server(&other, std.testing.allocator, 21, 2);
    try putI32(&other, std.testing.allocator, 0);
    try putI32(&other, std.testing.allocator, 0);
    end(&other, second_position);
    const second_size = try server(&other, std.testing.allocator, 21, 3);
    try putI32(&other, std.testing.allocator, 400);
    try putI32(&other, std.testing.allocator, 300);
    end(&other, second_size);
    const third = try server(&other, std.testing.allocator, 4, op_manage_start);
    end(&other, third);
    try conn.push(other.items);
    const kept = lastPropose(&conn, 10);
    try std.testing.expectEqual(@as(i32, 1280), kept.last_w);
    try std.testing.expectEqual(@as(i32, 692), kept.last_h);
}

fn lastPropose(conn: *const Conn, window: u32) struct { earlier_w: i32, earlier_h: i32, last_w: i32, last_h: i32 } {
    var earlier_w: i32 = -1;
    var earlier_h: i32 = -1;
    var last_w: i32 = -1;
    var last_h: i32 = -1;
    var seen = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == window and item.view.opcode == op_propose and item.view.body.len >= 8) {
            const width = std.mem.readInt(i32, item.view.body[0..4], .little);
            const height = std.mem.readInt(i32, item.view.body[4..8], .little);
            if (!seen) {
                earlier_w = width;
                earlier_h = height;
                seen = true;
            }
            last_w = width;
            last_h = height;
        }
        index = item.next;
    }
    return .{ .earlier_w = earlier_w, .earlier_h = earlier_h, .last_w = last_w, .last_h = last_h };
}

test "a render commits one shell surface for the top bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 1), shell.count);
    try std.testing.expect(positioned(&conn, shell.node, 0, 0));
    try std.testing.expectEqual(@as(usize, 1), bufferCount(&conn, 800, 28, 800 * 4));
    try std.testing.expectEqual(@as(usize, 0), bufferCount(&conn, 800, 572, 800 * 4));
    try std.testing.expectEqual(@as(usize, 0), zeroBuffers(&conn));
    try std.testing.expect(commitFollowsSync(&conn, shell.shell, shell.surface));
    // Grip plate owns the lead; tabs pack after it.
    try std.testing.expectEqual(color_idle, conn.barPixel(0, 0).?);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFE6E6E6), conn.barPixel(140, 0).?);
}

test "a second output draws its own bar and an empty output draws none" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const second = try server(&bytes, std.testing.allocator, 4, op_output_event);
    try putU32(&bytes, std.testing.allocator, 21);
    end(&bytes, second);
    const position = try server(&bytes, std.testing.allocator, 21, 2);
    try putI32(&bytes, std.testing.allocator, 800);
    try putI32(&bytes, std.testing.allocator, 0);
    end(&bytes, position);
    const dimensions = try server(&bytes, std.testing.allocator, 21, 3);
    try putI32(&bytes, std.testing.allocator, 1280);
    try putI32(&bytes, std.testing.allocator, 720);
    end(&bytes, dimensions);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const first = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 1), first.count);
    try std.testing.expect(positioned(&conn, first.node, 0, 0));
    try std.testing.expect(!hasPosition(&conn, 800, 0));
    try std.testing.expectEqual(@as(usize, 0), bufferCount(&conn, 1280, 28, 1280 * 4));

    try conn.adapter.apply(.{ .move_to_output = .{ .target = .{ .title = "Terminal" }, .output = 21 } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    const shells = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 2), shells.count);
    try std.testing.expect(surfaceAt(&conn, 0, 0) != null);
    try std.testing.expect(surfaceAt(&conn, 800, 0) != null);
    try std.testing.expect(bufferCount(&conn, 800, 28, 800 * 4) >= 1);
    try std.testing.expect(bufferCount(&conn, 1280, 28, 1280 * 4) >= 1);
}

test "the first slot stays clickable when bar controls are on the right" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    try titleOf(&bytes, 10, "Application Class");
    try titleOf(&bytes, 11, "Application Class");
    try oneWindow(&bytes, 12, "Xterm");
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const bar = barNamed(&conn, 1);
    try std.testing.expectEqual(@as(usize, 3), bar.slots.items.len);
    const first = bar.slots.items[0];
    const rects = inputRects(&conn, bar.surface);
    try std.testing.expect(rectsContain(rects, first.x - bar.x, first.y - bar.y, @intCast(first.width), @intCast(first.height)));
    const boxes = layout.barControls(.top, @intCast(bar.width), @intCast(bar.height));
    try std.testing.expect(boxes[0].x >= first.x - bar.x + @as(i32, @intCast(first.width)));
    // Xterm is focused, so a title match would land on the later Application Class.
    try std.testing.expectEqual(@as(layout.WindowId, 2), conn.adapter.session.findTitle("Application Class").?);
    try std.testing.expectEqual(@as(layout.WindowId, 3), conn.adapter.session.focusedId().?);

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, bar.surface, 40, 14);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(layout.WindowId, 1), conn.adapter.session.focusedId().?);
    try std.testing.expect(conn.adapter.session.findTitle("Xterm") != null);

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try pointerMotion(&bytes, pointer, @intCast(bar.slots.items[1].x - bar.x + 8), 14);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(layout.WindowId, 2), conn.adapter.session.focusedId().?);

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try pointerMotion(&bytes, pointer, @intCast(bar.slots.items[2].x - bar.x + 8), 14);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(layout.WindowId, 3), conn.adapter.session.focusedId().?);
}

test "a pointer press on a tab slot focuses that window" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    // Terminal is focused. The left slot is Firefox.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(focused).?);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 500, 8);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    const after = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(after).?);
}

test "a lock covers every output and clients lose pointer and keyboard" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.adapter.session.loadLock("/tmp/river-panels-lock-wire/lock");
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const second = try server(&bytes, std.testing.allocator, 4, op_output_event);
    try putU32(&bytes, std.testing.allocator, 21);
    end(&bytes, second);
    const position = try server(&bytes, std.testing.allocator, 21, 2);
    try putI32(&bytes, std.testing.allocator, 800);
    try putI32(&bytes, std.testing.allocator, 0);
    end(&bytes, position);
    const dimensions = try server(&bytes, std.testing.allocator, 21, 3);
    try putI32(&bytes, std.testing.allocator, 1280);
    try putI32(&bytes, std.testing.allocator, 720);
    end(&bytes, dimensions);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    try conn.adapter.apply(.{ .set_passphrase = "river-panels-secret" });
    try conn.adapter.apply(.lock_screen);
    const mark = conn.out.items.len;
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, again);
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);

    const fresh = conn.out.items[mark..];
    try std.testing.expect(sawSeat(fresh, op_clear_focus, 0));
    try std.testing.expect(!sawWindowFocus(fresh));
    try std.testing.expect(bufferCount(&conn, 800, 600, 800 * 4) >= 1);
    try std.testing.expect(bufferCount(&conn, 1280, 720, 1280 * 4) >= 1);
    try std.testing.expect(sawRegion(fresh, 800, 600));
    try std.testing.expect(sawRegion(fresh, 1280, 720));

    const before = conn.adapter.session.focusedId();
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqual(before, conn.adapter.session.focusedId());
    try std.testing.expect(conn.adapter.session.isLocked());
}

test "a locked cover types a password and paints dots" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.adapter.session.loadLock("/tmp/river-panels-lock-type/lock");
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expect(conn.keyboard != 0);

    try conn.adapter.apply(.{ .set_passphrase = "river-panels-secret" });
    try conn.adapter.apply(.lock_screen);
    const mark = conn.out.items.len;
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, again);
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);

    const fresh = conn.out.items[mark..];
    try std.testing.expect(sawSeat(fresh, op_clear_focus, 0));
    try std.testing.expect(!sawWindowFocus(fresh));
    const cover = lockCover(&conn, 800) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(lock_ink, cover.pixels[8 * cover.width + 8]);
    try std.testing.expectEqual(lock_bg, cover.pixels[8 * cover.width + 9]);
    try std.testing.expectEqual(lock_bg, cover.pixels[19 * cover.width + 8]);

    bytes.clearRetainingCapacity();
    try keyboardKey(&bytes, conn.keyboard, 30, 1);
    const typed = conn.out.items.len;
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isLocked());
    try std.testing.expectEqual(@as(usize, 1), conn.adapter.session.lockDots());
    const one = lockCover(&conn, 800) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(lock_ink, one.pixels[19 * one.width + 8]);
    try std.testing.expectEqual(lock_bg, one.pixels[8 * one.width + 45]);
    try std.testing.expect(!sawWindowFocus(conn.out.items[typed..]));

    bytes.clearRetainingCapacity();
    try keyboardKey(&bytes, conn.keyboard, 30, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), conn.adapter.session.lockDots());

    bytes.clearRetainingCapacity();
    try keyboardKey(&bytes, conn.keyboard, 14, 1);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.lockDots());
    const cleared = lockCover(&conn, 800) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(lock_bg, cleared.pixels[19 * cleared.width + 8]);

    const miss = [_]u32{ 49, 24, 25, 18, 28 };
    for (miss) |code| {
        bytes.clearRetainingCapacity();
        try keyboardKey(&bytes, conn.keyboard, code, 1);
        try conn.push(bytes.items);
    }
    try std.testing.expect(conn.adapter.session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.lockDots());
    try std.testing.expect(lockCover(&conn, 800) != null);

    const phrase = [_]u32{ 19, 23, 47, 18, 19, 12, 25, 30, 49, 18, 38, 31, 12, 31, 18, 46, 19, 18, 20, 28 };
    for (phrase) |code| {
        bytes.clearRetainingCapacity();
        try keyboardKey(&bytes, conn.keyboard, code, 1);
        try conn.push(bytes.items);
    }
    try std.testing.expect(!conn.adapter.session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.lockDots());
    try std.testing.expect(lockCover(&conn, 800) == null);
}

fn lockCover(conn: *const Conn, width: u32) ?*const Cover {
    for (conn.covers.items) |*cover| if (cover.width == width) return cover;
    return null;
}

fn keyboardKey(out: *std.ArrayList(u8), keyboard: u32, code: u32, state: u32) !void {
    const gpa = std.testing.allocator;
    const at = try server(out, gpa, keyboard, 3);
    try putU32(out, gpa, 1);
    try putU32(out, gpa, 0);
    try putU32(out, gpa, code);
    try putU32(out, gpa, state);
    end(out, at);
}

test "the grants panel paints each row and a click asks to revoke it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    var reply: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer reply.deinit();
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    try grants.apply(&conn.adapter.session, output, .{ .add = .{
        .holder = "app-a",
        .allow = .see,
        .subject = "app-b",
    } }, &reply.writer, -1);
    try grants.apply(&conn.adapter.session, output, .confirm, &reply.writer, -1);
    reply.clearRetainingCapacity();
    try grants.apply(&conn.adapter.session, output, .panel, &reply.writer, -1);
    try std.testing.expectEqualStrings("ok\n", reply.written());

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    const sheet = conn.sheet orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const panel_id = conn.adapter.session.findGrants() orelse return error.TestExpectedEqual;
    const list_at = (arranged.placement(panel_id) orelse return error.TestExpectedEqual).rect;
    try std.testing.expectEqual(list_at.x + conn.adapter.origin_x, sheet.x);
    try std.testing.expectEqual(list_at.y + conn.adapter.origin_y, sheet.y);
    var saw_client = false;
    for (arranged.placements) |place| {
        if (place.window == panel_id or !place.visible) continue;
        saw_client = true;
        const right = place.rect.x + @as(i32, @intCast(place.rect.width));
        const bottom = place.rect.y + @as(i32, @intCast(place.rect.height));
        const list_right = list_at.x + @as(i32, @intCast(list_at.width));
        const list_bottom = list_at.y + @as(i32, @intCast(list_at.height));
        const overlaps = list_at.x < right and place.rect.x < list_right and list_at.y < bottom and place.rect.y < list_bottom;
        try std.testing.expect(!overlaps);
    }
    try std.testing.expect(saw_client);
    try std.testing.expectEqual(color_idle, conn.grantPixel(0, 0).?);
    try std.testing.expectEqual(color_selected, conn.grantPixel(5, 4).?);
    const line = try grants.rowText(&conn.adapter.session, 0, std.testing.allocator);
    defer std.testing.allocator.free(line);
    try std.testing.expectEqualStrings("app-a see app-b", line);

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, sheet.surface, 4, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), conn.adapter.session.grants.rows.items.len);
    try std.testing.expectEqual(@as(usize, 1), conn.adapter.session.grants.asks.items.len);
    const panel = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Grants", conn.adapter.session.windowTitle(panel).?);

    reply.clearRetainingCapacity();
    try grants.apply(&conn.adapter.session, output, .list, &reply.writer, -1);
    try std.testing.expect(std.mem.indexOf(u8, reply.written(), "1 app-a see app-b owner\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, reply.written(), "pending revoke 1\n") != null);
    try grants.apply(&conn.adapter.session, output, .confirm, &reply.writer, -1);
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.grants.rows.items.len);

    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.grantPixel(5, 4).?);

    const bar = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, bar.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    const next = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(next).?);
}

test "a right-click lists the four edges and a choice places that bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const before = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(before).?);

    bytes.clearRetainingCapacity();
    // Right-click the Firefox face (not the grip) so place-left moves Firefox.
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);

    const held = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(held).?);
    const list = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(i32, 40), list.row_x);
    try std.testing.expectEqual(@as(i32, 8), list.row_y);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(0, 0).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(40, 8).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 12).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 28).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 44).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 60).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 76).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(44, 124).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(40, 136).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(40, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 64, 32);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);

    try std.testing.expect(conn.list == null);
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    // The pressed slot is Firefox. Terminal stays on the top bar.
    var top: ?layout.PaneFrame = null;
    var side: ?layout.PaneFrame = null;
    for (arranged.frames) |frame| {
        if (frame.edge == .top) top = frame;
        if (frame.edge == .left) side = frame;
    }
    const content = layout.Rect{ .x = 28, .y = 28, .width = 772, .height = 572 };
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 28 }, top.?.bar);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 28, .height = 572 }, side.?.bar);
    try std.testing.expectEqual(content, top.?.content);
    try std.testing.expectEqual(content, side.?.content);
    try std.testing.expectEqual(@as(usize, 1), top.?.tabs.len);
    try std.testing.expectEqual(@as(usize, 1), side.?.tabs.len);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(top.?.tabs[0]).?);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(side.?.tabs[0]).?);
    try std.testing.expectEqual(content, arranged.placement(side.?.tabs[0]).?.rect);
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(focused).?);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    var top_bar: ?*const Bar = null;
    for (conn.bars.items) |*bar| {
        if (std.mem.eql(u8, bar.edge[0..bar.edge_len], "top")) top_bar = bar;
    }
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, top_bar.?.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    const next = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(next).?);
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    var stayed_top: ?layout.PaneFrame = null;
    var stayed_side: ?layout.PaneFrame = null;
    for (stayed.frames) |frame| {
        if (frame.edge == .top) stayed_top = frame;
        if (frame.edge == .left) stayed_side = frame;
    }
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(stayed_top.?.tabs[0]).?);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(stayed_side.?.tabs[0]).?);
    try std.testing.expectEqual(content, stayed_top.?.content);
}

test "a click outside the edge list closes it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 400, 200);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);

    try std.testing.expect(conn.list == null);
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expectEqual(layout.TabEdge.top, arranged.frames[0].edge);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(arranged.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(arranged.frames[0].tabs[1]).?);
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(focused).?);
}

test "the edge list can label slots with a name, an icon, or an id" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.session.apply(.{ .change_edge = .left });
    bytes.clearRetainingCapacity();
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    // Left bar is 28px wide. Open the list from the grip so the menu stays at (8,8).
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    // name, icon, and id follow the four edges.
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 76).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 92).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 108).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 124).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 136).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 96);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);
    // Left bar is 28px wide; compact icon tabs sit below the grip.
    // Icon rails: natural face is 15px; tabs at y=38 and y=53.
    try std.testing.expectEqual(color_icon, conn.barPixel(4, 42).?);
    try std.testing.expectEqual(color_idle, conn.barPixel(11, 4).?); // grip
    try std.testing.expectEqual(color_unselected, conn.barPixel(11, 48).?);
    try std.testing.expectEqual(color_icon, conn.barPixel(4, 58).?);
    const held = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(held).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, conn.bars.items[0].surface, 8, 40);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(focused).?);
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expectEqual(layout.TabEdge.left, arranged.frames[0].edge);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(arranged.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(arranged.frames[0].tabs[1]).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, conn.bars.items[0].surface, 8, 40);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try conn.push(bytes.items);
    const again = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, again.surface, 32, 112);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    const ids = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, ids);
    try conn.push(bytes.items);
    // Panel 1 is Firefox, now selected. Panel 2 is Terminal.
    // Id ink starts after the leading grip on a left edge bar.
    try std.testing.expect(barRegionHas(&conn, 2, 36, 26, 70, color_ink));
    // Second compact id face (or the empty strip under it).
    try std.testing.expect(barRegionHas(&conn, 2, 70, 26, 200, color_unselected) or barRegionHas(&conn, 2, 70, 26, 200, color_idle) or barRegionHas(&conn, 2, 70, 26, 200, color_selected));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, conn.bars.items[0].surface, 8, 40);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try conn.push(bytes.items);
    const named = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    // List was opened at y=40 on the left bar; "name" is row 4.
    try pointerEnter(&bytes, pointer, named.surface, 32, 112);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    const titles = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, titles);
    try conn.push(bytes.items);
    try std.testing.expect(barRegionHas(&conn, 2, 36, 26, 120, color_ink) or barRegionHas(&conn, 2, 36, 26, 120, color_selected));
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(stayed.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(stayed.frames[0].tabs[1]).?);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
}

test "choosing float detaches the focused window" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 124).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 136).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 128);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const firefox = titledId(&conn, "Firefox");
    const terminal = titledId(&conn, "Terminal");
    const stayed = arranged.placement(firefox).?;
    const lifted = arranged.placement(terminal).?;
    const content = layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 };
    const floated = layout.Rect{ .x = 80, .y = 88, .width = 480, .height = 292 };
    try std.testing.expect(stayed.visible);
    try std.testing.expect(!stayed.floating);
    try std.testing.expectEqual(content, stayed.rect);
    try std.testing.expect(lifted.visible);
    try std.testing.expect(lifted.floating);
    try std.testing.expectEqual(floated, lifted.rect);
    try std.testing.expect(lifted.z > stayed.z);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    try std.testing.expectEqual(@as(usize, 1), arranged.frames[0].tabs.len);
    try std.testing.expectEqual(firefox, arranged.frames[0].tabs[0]);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, conn.bars.items[0].surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    var after = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer after.deinit();
    try std.testing.expectEqual(floated, after.placement(terminal).?.rect);
    try std.testing.expect(after.placement(terminal).?.floating);
    try std.testing.expectEqual(content, after.placement(firefox).?.rect);
    try std.testing.expectEqual(@as(usize, 1), after.frames[0].tabs.len);
}

test "the bar list collapses the pane and expands it again" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    // "collapse" starts one column in. The row below the list stays clear.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 136).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(12, 140).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 140).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 144);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const strip = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 28 };
    const empty = layout.Rect{ .x = 0, .y = 0, .width = 0, .height = 0 };
    try std.testing.expectEqual(@as(usize, 1), arranged.frames.len);
    try std.testing.expect(arranged.frames[0].collapsed);
    try std.testing.expectEqual(strip, arranged.frames[0].bar);
    try std.testing.expectEqual(empty, arranged.frames[0].content);
    try std.testing.expectEqual(@as(usize, 2), arranged.frames[0].tabs.len);
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    try std.testing.expect(!arranged.placement(terminal).?.visible);
    try std.testing.expect(!arranged.placement(firefox).?.visible);
    try std.testing.expect(arranged.placement(terminal).?.collapsed);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    var held = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer held.deinit();
    try std.testing.expect(held.frames[0].collapsed);
    try std.testing.expectEqual(empty, held.frames[0].content);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const again = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 140).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, again.surface, 32, 144);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var opened = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer opened.deinit();
    try std.testing.expect(!opened.frames[0].collapsed);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, opened.frames[0].content);
    try std.testing.expect(opened.placement(firefox).?.visible);
    try std.testing.expect(!opened.placement(terminal).?.visible);
}

test "the bar list docks a collapsed float and expand restores it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const lifted = otherBar(&conn, barNamed(&conn, 1));
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, lifted.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, lifted.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(color_unselected, conn.menuPixel(92, 200).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(93, 200).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 112, 204);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expect(conn.adapter.session.isFloatDocked(terminal));
    try std.testing.expect(!arranged.placement(terminal).?.floating);
    try std.testing.expect(arranged.placement(terminal).?.visible);
    try std.testing.expect(arranged.frame(layout.floatBarPane(terminal)) == null);
    for (arranged.frames) |frame| try std.testing.expect(layout.floatBarWindow(frame.pane) == null);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 28 }, arranged.frame(1).?.bar);
    try std.testing.expect(!arranged.placement(firefox).?.visible);

    bytes.clearRetainingCapacity();
    const shrunk = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, shrunk);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), zeroBuffers(&conn));
    try std.testing.expectEqual(@as(usize, 1), conn.bars.items.len);
    try std.testing.expectEqual(@as(u32, 800), conn.bars.items[0].width);

    try conn.adapter.apply(.{ .expand = .{ .id = terminal } });
    var opened = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer opened.deinit();
    try std.testing.expectEqual(layout.Rect{ .x = 80, .y = 88, .width = 480, .height = 292 }, opened.placement(terminal).?.rect);
    try std.testing.expect(opened.placement(terminal).?.visible);
    try std.testing.expect(!opened.placement(terminal).?.collapsed);
    try std.testing.expect(opened.placement(terminal).?.floating);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, opened.placement(firefox).?.rect);
}

test "a parentless float paints its own bar and leaves the tiled bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    const before_float = conn.out.items.len;
    try conn.push(bytes.items);

    try std.testing.expectEqual(@as(usize, 2), conn.bars.items.len);
    const tiled = barNamed(&conn, 1);
    const lifted = otherBar(&conn, tiled);
    // River skips reparenting a new shell when its node pointer and list slot
    // match a shell destroyed on the previous transaction (the edge list).
    // Raising the new bar before the bar that already existed avoids that slot.
    const lifted_top = placeTopIndex(&conn, lifted.node, before_float) orelse return error.TestExpectedEqual;
    const tiled_top = placeTopIndex(&conn, tiled.node, before_float) orelse return error.TestExpectedEqual;
    try std.testing.expect(lifted_top < tiled_top);
    try std.testing.expectEqual(@as(i32, 0), tiled.x);
    try std.testing.expectEqual(@as(i32, 0), tiled.y);
    try std.testing.expectEqual(@as(u32, 800), tiled.width);
    try std.testing.expect(barHas(tiled, 4, 4, 80, 24, color_ink));
    try std.testing.expectEqual(@as(i32, 80), lifted.x);
    try std.testing.expectEqual(@as(i32, 60), lifted.y);
    try std.testing.expectEqual(@as(u32, 480), lifted.width);
    try std.testing.expectEqual(@as(u32, 28), lifted.height);
    try std.testing.expect(barHas(lifted, 4, 4, 120, 24, color_ink));
    try std.testing.expectEqual(color_idle, pixelOf(lifted, 452, 0));

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    try std.testing.expectEqual(layout.Rect{ .x = 80, .y = 88, .width = 480, .height = 292 }, arranged.placement(terminal).?.rect);
    try std.testing.expect(arranged.placement(terminal).?.floating);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, arranged.placement(firefox).?.rect);

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, lifted.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 112, 156);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    const icons = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, icons);
    try conn.push(bytes.items);
    const marked = otherBar(&conn, barNamed(&conn, 1));
    try std.testing.expectEqual(color_idle, pixelOf(marked, 0, 0)); // grip
    try std.testing.expectEqual(color_icon, pixelOf(marked, 42, 4));
    try std.testing.expect(barHas(barNamed(&conn, 1), 42, 4, 90, 24, color_ink));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, barNamed(&conn, 1).surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    try std.testing.expect(stayed.placement(terminal).?.floating);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try conn.push(bytes.items);
    const edges = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, edges.surface, 112, 92);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    const moved = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, moved);
    try conn.push(bytes.items);
    const side = otherBar(&conn, barNamed(&conn, 1));
    try std.testing.expectEqual(@as(i32, 80), side.x);
    try std.testing.expectEqual(@as(i32, 60), side.y);
    try std.testing.expectEqual(@as(u32, 28), side.width);
    try std.testing.expectEqual(@as(u32, 320), side.height);
    try std.testing.expectEqualStrings("top", barNamed(&conn, 1).edge[0..barNamed(&conn, 1).edge_len]);
    var last = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer last.deinit();
    try std.testing.expectEqual(layout.Rect{ .x = 108, .y = 60, .width = 452, .height = 320 }, last.placement(terminal).?.rect);
    try std.testing.expectEqual(layout.TabEdge.top, last.frame(1).?.edge);
}

test "dragging a float bar moves that window and leaves the tiled bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    const tiled_bar = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 28 };
    const home = layout.Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };

    // A short click focuses the float and does not move it or the tiled bar.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, barNamed(&conn, 1).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    var clicked = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer clicked.deinit();
    try std.testing.expectEqual(home, clicked.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expect(clicked.placement(terminal).?.floating);
    try std.testing.expectEqual(tiled_bar, clicked.frame(1).?.bar);
    try std.testing.expectEqual(@as(usize, 1), clicked.frame(1).?.tabs.len);
    try std.testing.expectEqual(firefox, clicked.frame(1).?.selected.?);

    // The float rectangle follows the pointer. The tiled bar stays put.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 48, 38);
    try conn.push(bytes.items);
    const shifted = layout.Rect{ .x = 120, .y = 90, .width = 480, .height = 320 };
    var moving = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer moving.deinit();
    try std.testing.expectEqual(shifted, moving.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expectEqual(layout.Rect{ .x = 120, .y = 118, .width = 480, .height = 292 }, moving.placement(terminal).?.rect);
    try std.testing.expectEqual(tiled_bar, moving.frame(1).?.bar);
    try std.testing.expectEqual(@as(usize, 1), moving.frame(1).?.tabs.len);

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var parked = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer parked.deinit();
    try std.testing.expectEqual(shifted, parked.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expect(parked.placement(terminal).?.floating);
    try std.testing.expectEqual(tiled_bar, parked.frame(1).?.bar);
    try std.testing.expectEqual(firefox, parked.frame(1).?.selected.?);

    bytes.clearRetainingCapacity();
    const settled = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, settled);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(i32, 120), otherBar(&conn, barNamed(&conn, 1)).x);
    try std.testing.expectEqual(@as(i32, 90), otherBar(&conn, barNamed(&conn, 1)).y);
    try std.testing.expectEqual(@as(i32, 0), barNamed(&conn, 1).x);
    try std.testing.expectEqual(@as(i32, 0), barNamed(&conn, 1).y);

    // Dropping the float bar on the tiled bar tabs it, the same as a tab drag.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, -80, -76);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var tabbed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer tabbed.deinit();
    try std.testing.expect(tabbed.frame(layout.floatBarPane(terminal)) == null);
    try std.testing.expect(!tabbed.placement(terminal).?.floating);
    try std.testing.expectEqual(tiled_bar, tabbed.frame(1).?.bar);
    try std.testing.expectEqual(@as(usize, 2), tabbed.frame(1).?.tabs.len);
    try std.testing.expectEqual(terminal, tabbed.frame(1).?.tabs[0]);
    try std.testing.expectEqual(firefox, tabbed.frame(1).?.tabs[1]);
}

test "dragging a float keeps the client under the bar and does not clear a matching surface" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 48, 38);
    try conn.push(bytes.items);

    const shifted = layout.Rect{ .x = 120, .y = 90, .width = 480, .height = 320 };
    const client = layout.Rect{ .x = 120, .y = 118, .width = 480, .height = 292 };
    var moving = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer moving.deinit();
    try std.testing.expectEqual(shifted, moving.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expectEqual(client, moving.placement(terminal).?.rect);
    try std.testing.expectEqual(shifted.y + @as(i32, @intCast(conn.adapter.session.theme.bar_size)), client.y);

    bytes.clearRetainingCapacity();
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    const proposals = conn.adapter.proposals();
    try std.testing.expect(std.mem.indexOf(u8, proposals, "set_position 11 120 118\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, proposals, "set_content_clip_box 11") == null);
    try std.testing.expectEqual(@as(i32, 120), otherBar(&conn, barNamed(&conn, 1)).x);
    try std.testing.expectEqual(@as(i32, 90), otherBar(&conn, barNamed(&conn, 1)).y);
}

test "dragging an oversized float keeps one clip and stays under the bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    try conn.adapter.push(.{ .dimensions = .{ .window = 11, .width = 600, .height = 400 } });
    bytes.clearRetainingCapacity();
    const clipped = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, clipped);
    try conn.push(bytes.items);
    try std.testing.expect(contentClip(&conn, 11, .{ 480, 292 }));

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, otherBar(&conn, barNamed(&conn, 1)).surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 48, 38);
    try conn.push(bytes.items);

    const client = layout.Rect{ .x = 120, .y = 118, .width = 480, .height = 292 };
    var moving = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer moving.deinit();
    try std.testing.expectEqual(client, moving.placement(terminal).?.rect);

    bytes.clearRetainingCapacity();
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    const proposals = conn.adapter.proposals();
    try std.testing.expect(std.mem.indexOf(u8, proposals, "set_position 11 120 118\n") != null);
    // The same clip box is not resent. Re-clipping empties the float while it moves.
    try std.testing.expect(std.mem.indexOf(u8, proposals, "set_content_clip_box 11") == null);
}

test "dragging a float edge resizes it and a short click does not" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    const home = layout.Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    const tiled_bar = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 28 };
    var right: ?Grip = null;
    for (conn.grips.items) |grip| {
        switch (grip.kind) {
            .edge => |edge| if (edge.side == .right and edge.window == terminal) {
                right = grip;
            },
            .split => {},
        }
    }
    const grip = right orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(i32, 554), grip.x);
    try std.testing.expectEqual(@as(i32, 88), grip.y);
    try std.testing.expectEqual(@as(u32, 6), grip.width);

    const before = conn.adapter.session.undoDepth();
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, grip.surface, 3, 40);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    try std.testing.expectEqual(home, stayed.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());
    try std.testing.expectEqual(tiled_bar, stayed.frame(1).?.bar);

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 83, 40);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var grown = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer grown.deinit();
    const outer = layout.Rect{ .x = 80, .y = 60, .width = 560, .height = 320 };
    const frame = grown.frame(layout.floatBarPane(terminal)).?;
    try std.testing.expectEqual(outer, frame.outer);
    try std.testing.expectEqual(layout.Rect{ .x = 80, .y = 60, .width = 560, .height = 28 }, frame.bar);
    try std.testing.expect(grown.placement(terminal).?.floating);
    try std.testing.expect(grown.placement(firefox).?.visible);
    try std.testing.expect(!grown.placement(firefox).?.floating);
    try std.testing.expectEqual(tiled_bar, grown.frame(1).?.bar);
    try std.testing.expectEqual(before + 1, conn.adapter.session.undoDepth());

    try conn.adapter.apply(.undo);
    var restored = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer restored.deinit();
    try std.testing.expectEqual(home, restored.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());
}

fn barHas(bar: *const Bar, x0: u32, y0: u32, x1: u32, y1: u32, color: u32) bool {
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (x >= bar.width or y >= bar.height or bar.pixels.len == 0) continue;
            if (bar.pixels[y * bar.width + x] == color) return true;
        }
    }
    return false;
}

fn pixelOf(bar: *const Bar, x: u32, y: u32) u32 {
    return bar.pixels[y * bar.width + x];
}

fn barNamed(conn: *const Conn, pane: u32) *const Bar {
    for (conn.bars.items) |*bar| if (bar.pane == pane) return bar;
    unreachable;
}

fn otherBar(conn: *const Conn, pane_bar: *const Bar) *const Bar {
    for (conn.bars.items) |*bar| if (bar != pane_bar) return bar;
    unreachable;
}

fn titledId(conn: *const Conn, title: []const u8) layout.WindowId {
    return conn.adapter.session.findTitle(title).?;
}

fn barRegionHas(conn: *const Conn, x0: u32, y0: u32, x1: u32, y1: u32, color: u32) bool {
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (conn.barPixel(x, y)) |pixel| if (pixel == color) return true;
        }
    }
    return false;
}

fn titleInkSpan(conn: *const Conn, x0: u32, x1: u32, color: u32) struct { top: u32, bottom: u32 } {
    var top: ?u32 = null;
    var bottom: u32 = 0;
    if (conn.bars.items.len == 0) return .{ .top = 0, .bottom = 0 };
    var y: u32 = 0;
    while (y < conn.bars.items[0].height) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            if (conn.barPixel(x, y)) |pixel| if (pixel == color) {
                if (top == null) top = y;
                bottom = y;
            };
        }
    }
    return .{ .top = top orelse 0, .bottom = bottom };
}

test "the pointer hit region is the tab slots" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    const shape_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 6);
    try putString(&bytes, std.testing.allocator, "wp_cursor_shape_manager_v1");
    try putU32(&bytes, std.testing.allocator, 1);
    end(&bytes, shape_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const rects = inputRects(&conn, shell.surface);
    // Grip, two compact tabs, the add button, and the four trailing Herdr controls.
    try std.testing.expectEqual(@as(usize, 8), rectCount(rects));
    try std.testing.expect(rectsContain(rects, 8, 0, 22, 28));
    try std.testing.expect(rectsContain(rects, 38, 0, 69, 28));
    try std.testing.expect(rectsContain(rects, 107, 0, 77, 28));
    try std.testing.expect(rectsContain(rects, 186, 0, 28, 28));
    try std.testing.expect(rectsContain(rects, 680, 0, 28, 28));
    try std.testing.expect(rectsContain(rects, 710, 0, 28, 28));
    try std.testing.expect(rectsContain(rects, 740, 0, 28, 28));
    try std.testing.expect(rectsContain(rects, 770, 0, 28, 28));
    try std.testing.expect(!rectsHit(rects, 200, 28));
    try std.testing.expect(!rectsHit(rects, 200, 40));
    try std.testing.expect(placedTop(&conn, shell.node));

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try conn.push(bytes.items);
    try std.testing.expect(cursorShapes(&conn, 1));
    try std.testing.expect(!cursorShapes(&conn, 19));
    try std.testing.expect(!cursorShapes(&conn, 27));
    try std.testing.expect(!cursorShapes(&conn, 31));
}

test "a painted slot keeps the default arrow and the pointer" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    const shape_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 6);
    try putString(&bytes, std.testing.allocator, "wp_cursor_shape_manager_v1");
    try putU32(&bytes, std.testing.allocator, 1);
    end(&bytes, shape_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    var buf: [256]u8 = undefined;
    const curved = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --gap 10 --radius 8 --label-size 7", &buf);
    switch (curved) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    // Compact tabs after grip; gap 10 between faces. Radius 8 leaves (0,0) as bar/corner.
    // Firefox 69 @38, gap 10, Terminal 77 @117.
    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(0, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(8, 0).?); // grip plate
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(40, 14).?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(111, 8).?); // gap
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 0).?);
    try std.testing.expect(regionHits(&conn, shell.surface, 8, 0)); // grip
    try std.testing.expect(regionHits(&conn, shell.surface, 40, 14));
    try std.testing.expect(regionHits(&conn, shell.surface, 160, 14));
    try std.testing.expect(!regionHits(&conn, shell.surface, 0, 0));
    try std.testing.expect(!regionHits(&conn, shell.surface, 111, 8));
    try std.testing.expect(!regionHas(&conn, shell.surface, 0, 0, 800, 28));

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(terminal).?);
    try std.testing.expectEqual(@as(usize, 0), shapeCount(&conn, shape_default));

    // The corner is not a slot. The press does not focus, and the arrow is not set.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 0, 0);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), shapeCount(&conn, shape_default));
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);

    // Entering the painted slot sets the default arrow, not a resize cursor.
    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try pointerEnter(&bytes, pointer, shell.surface, 40, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(sawShape(&conn, shape_default, 1));
    try std.testing.expectEqual(@as(usize, 0), shapeCount(&conn, 19));
    try std.testing.expectEqual(@as(usize, 0), shapeCount(&conn, 27));
    try std.testing.expectEqual(@as(usize, 0), shapeCount(&conn, 31));
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);

    // The gap and the other corner miss, so focus stays. The other painted slot focuses.
    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 111, 8); // gap between compact tabs
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try pointerMotion(&bytes, pointer, 0, 0);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 160, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
}

test "dragging a tab onto another bar tabs the windows" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    try conn.adapter.apply(.{ .split = .{ .toward = .right } });
    try conn.adapter.apply(.{ .move_to_pane = .{ .target = .{ .title = "Firefox" } } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 2), paneCount(&conn));

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 500, 8);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    try std.testing.expect(conn.drag != null);
    try std.testing.expect(conn.drag.?.lifted);
    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    try std.testing.expectEqual(@as(usize, 1), paneCount(&conn));
    try std.testing.expectEqual(@as(usize, 2), tabCount(&conn));

    bytes.clearRetainingCapacity();
    // Re-enter a packed tab face (not the empty strip) before the no-op drag.
    const bar = &conn.bars.items[0];
    try pointerEnter(&bytes, pointer, bar.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 80, 8);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), paneCount(&conn));
    try std.testing.expectEqual(@as(usize, 2), tabCount(&conn));
}

test "a drop on another bar shows that window under its own slot" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    try conn.adapter.apply(.{ .split = .{ .toward = .right } });
    try conn.adapter.apply(.{ .move_to_pane = .{ .target = .{ .title = "Firefox" } } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    const right = surfaceAt(&conn, 400, 0) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, right, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    // Land on the left pane's packed tab face (x≈40), not the grip.
    try pointerMotion(&bytes, pointer, -360, 8);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expectEqual(@as(usize, 1), arranged.frames.len);
    const frame = arranged.frames[0];
    try std.testing.expectEqual(@as(usize, 2), frame.tabs.len);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(frame.tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(frame.tabs[1]).?);
    try std.testing.expectEqual(frame.tabs[0], frame.selected.?);
    try std.testing.expectEqual(@as(i32, 0), frame.content.x);
    try std.testing.expectEqual(@as(i32, 28), frame.content.y);
    try std.testing.expectEqual(@as(u32, 800), frame.content.width);
    try std.testing.expectEqual(@as(u32, 572), frame.content.height);
    const shown = arranged.placement(frame.tabs[0]).?;
    const hidden = arranged.placement(frame.tabs[1]).?;
    try std.testing.expect(shown.visible);
    try std.testing.expect(!hidden.visible);
    try std.testing.expectEqual(frame.content, shown.rect);
    try std.testing.expectEqual(frame.content, hidden.rect);

    try conn.adapter.apply(.{ .focus = .{ .title = "Terminal" } });
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    const again_frame = stayed.frames[0];
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(again_frame.tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(again_frame.tabs[1]).?);
    try std.testing.expectEqual(again_frame.tabs[1], again_frame.selected.?);
    const focused = stayed.placement(again_frame.tabs[1]).?;
    const other = stayed.placement(again_frame.tabs[0]).?;
    try std.testing.expect(focused.visible);
    try std.testing.expect(!other.visible);
    try std.testing.expectEqual(again_frame.content, focused.rect);
    try std.testing.expectEqual(again_frame.content, other.rect);
}

test "a release on the same bar does not split the tabs" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 500, 8);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), paneCount(&conn));
    try std.testing.expectEqual(@as(usize, 2), tabCount(&conn));
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(focused).?);
}

test "dragging a tab toward an edge shows a growing rubberband preview" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 400, 300);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    try std.testing.expect(conn.rubberband == null);
    try std.testing.expect(conn.rubber_want == null);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 790, 8);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    const band = conn.rubberband orelse return error.TestExpectedEqual;
    try std.testing.expect(band.width > 8);
    try std.testing.expect(band.width <= 400);
    try std.testing.expectEqual(@as(u32, 600), band.height);
    try std.testing.expectEqual(@as(i32, @intCast(800 - band.width)), band.x);
    try std.testing.expect(band.progress > 0);
    try std.testing.expect(band.pixels.len == band.width * band.height);
    try std.testing.expect(band.pixels[0] == color_rubber_border);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 799, 8);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    const deeper = conn.rubberband orelse return error.TestExpectedEqual;
    try std.testing.expect(deeper.width >= band.width);
    try std.testing.expect(deeper.progress >= band.progress);

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    try std.testing.expect(conn.rubberband == null);
    try std.testing.expect(conn.rubber_want == null);
}

fn paintAfterDrag(conn: *Conn, bytes: *std.ArrayList(u8)) !void {
    bytes.clearRetainingCapacity();
    const manage = try server(bytes, std.testing.allocator, 4, op_manage_start);
    end(bytes, manage);
    const render = try server(bytes, std.testing.allocator, 4, op_render_start);
    end(bytes, render);
    try conn.push(bytes.items);
}

test "dropping a tab on a screen edge splits that window out" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const output = conn.adapter.output orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), paneCount(&conn));
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 400, 300);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 1), paneCount(&conn));
    try std.testing.expectEqual(@as(usize, 2), tabCount(&conn));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 790, 8);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try expectSplit(&conn, output, 400, null);

    try conn.adapter.session.apply(.undo);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 790, 300);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try expectSplit(&conn, output, 400, null);

    try conn.adapter.session.apply(.undo);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 8, 300);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try expectSplit(&conn, output, 0, null);

    try conn.adapter.session.apply(.undo);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 400, 590);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try expectSplit(&conn, output, null, 328);

    try conn.adapter.session.apply(.undo);
    try conn.adapter.session.apply(.{ .change_edge = .bottom });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);
    const bottom = surfaceAt(&conn, 0, 572) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, bottom, 40, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 400, -568);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try paintAfterDrag(&conn, &bytes);
    try expectSplit(&conn, output, null, 28);
}

fn expectSplit(conn: *Conn, output: layout.Rect, dragged_x: ?i32, dragged_y: ?i32) !void {
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const firefox = arranged.placement(titledId(conn, "Firefox")).?;
    const terminal = arranged.placement(titledId(conn, "Terminal")).?;
    try std.testing.expectEqual(@as(usize, 2), paneCount(conn));
    try std.testing.expect(firefox.visible);
    try std.testing.expect(terminal.visible);
    try std.testing.expect(!firefox.floating);
    try std.testing.expect(!terminal.floating);
    if (dragged_x) |x| {
        try std.testing.expectEqual(x, firefox.rect.x);
        try std.testing.expectEqual(@as(u32, 400), firefox.rect.width);
        const other: i32 = if (x == 0) 400 else 0;
        try std.testing.expectEqual(other, terminal.rect.x);
    }
    if (dragged_y) |y| {
        try std.testing.expectEqual(y, firefox.rect.y);
        try std.testing.expectEqual(@as(u32, 800), firefox.rect.width);
        if (y < 300) {
            try std.testing.expect(terminal.rect.y >= 300);
        } else {
            try std.testing.expect(terminal.rect.y < 300);
        }
    }
}

const grip_thickness: u32 = 6;

fn gripArea(seam: layout.Seam, origin_x: i32, origin_y: i32, bar: u32) ?layout.Rect {
    const total: u32 = if (seam.axis == .horizontal) seam.bounds.width else seam.bounds.height;
    if (total <= grip_thickness) return null;
    const span: u32 = @intCast((@as(u64, total) * seam.ratio_bps) / 10000);
    if (seam.axis == .horizontal) {
        const boundary = seam.bounds.x + @as(i32, @intCast(span));
        const y = seam.bounds.y + @as(i32, @intCast(bar));
        const bottom = seam.bounds.y + @as(i32, @intCast(seam.bounds.height));
        if (bottom <= y) return null;
        var x = boundary - @divTrunc(@as(i32, grip_thickness), 2);
        const left = seam.bounds.x;
        const right_limit = seam.bounds.x + @as(i32, @intCast(seam.bounds.width)) - @as(i32, grip_thickness);
        if (x < left) x = left;
        if (x > right_limit) x = right_limit;
        return .{
            .x = x + origin_x,
            .y = y + origin_y,
            .width = grip_thickness,
            .height = @intCast(bottom - y),
        };
    }
    const boundary = seam.bounds.y + @as(i32, @intCast(span));
    const y = boundary - @as(i32, grip_thickness);
    if (y < seam.bounds.y) return null;
    return .{
        .x = seam.bounds.x + origin_x,
        .y = y + origin_y,
        .width = seam.bounds.width,
        .height = grip_thickness,
    };
}

fn edgeArea(outer: layout.Rect, side: layout.TabEdge, bar: layout.TabEdge, bar_size: u32) ?layout.Rect {
    if (side == bar) return null;
    const thick: i32 = @intCast(grip_thickness);
    const bar_px: i32 = @intCast(bar_size);
    const x = outer.x;
    const y = outer.y;
    const w: i32 = @intCast(outer.width);
    const h: i32 = @intCast(outer.height);
    if (w <= thick or h <= thick) return null;
    switch (side) {
        .left, .right => {
            var top = y;
            var height = h;
            if (bar == .top) {
                top += bar_px;
                height -= bar_px;
            }
            if (bar == .bottom) height -= bar_px;
            if (height <= thick) return null;
            const left: i32 = if (side == .left) x else x + w - thick;
            return .{ .x = left, .y = top, .width = grip_thickness, .height = @intCast(height) };
        },
        .top, .bottom => {
            var left = x;
            var width = w;
            if (bar == .left) {
                left += bar_px;
                width -= bar_px;
            }
            if (bar == .right) width -= bar_px;
            if (width <= thick) return null;
            const top: i32 = if (side == .top) y else y + h - thick;
            return .{ .x = left, .y = top, .width = @intCast(width), .height = grip_thickness };
        },
    }
}

fn resizedRect(home: layout.Rect, side: layout.TabEdge, dx: i32, dy: i32) layout.Rect {
    const min_w: i32 = 120;
    const min_h: i32 = 80;
    var x = home.x;
    var y = home.y;
    var w: i32 = @intCast(home.width);
    var h: i32 = @intCast(home.height);
    switch (side) {
        .left => {
            x = home.x + dx;
            w = @as(i32, @intCast(home.width)) - dx;
        },
        .right => w = @as(i32, @intCast(home.width)) + dx,
        .top => {
            y = home.y + dy;
            h = @as(i32, @intCast(home.height)) - dy;
        },
        .bottom => h = @as(i32, @intCast(home.height)) + dy,
    }
    if (w < min_w) {
        if (side == .left) x = home.x + @as(i32, @intCast(home.width)) - min_w;
        w = min_w;
    }
    if (h < min_h) {
        if (side == .top) y = home.y + @as(i32, @intCast(home.height)) - min_h;
        h = min_h;
    }
    return .{ .x = x, .y = y, .width = @intCast(w), .height = @intCast(h) };
}

test "a background fills the output behind the bars and undo removes it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expect(conn.desk == null);
    const bars = (shellSurface(&conn, 4) orelse return error.TestExpectedEqual).count;

    const before = conn.adapter.session.undoDepth();
    try conn.adapter.apply(.{ .set_background = .{ .color = 0xFFFF00FF } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);
    const desk = conn.desk orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(u32, 800), desk.width);
    try std.testing.expectEqual(@as(u32, 600), desk.height);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), desk.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), desk.pixels[desk.pixels.len - 1]);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
    try std.testing.expect(nodeLowered(&conn, desk.node));
    try std.testing.expectEqual(bars + 1, (shellSurface(&conn, 4) orelse return error.TestExpectedEqual).count);

    var sample = [_]u32{ 0xFFFF00FF, 0xFF00FF00 };
    try conn.adapter.apply(.{ .set_background = .{ .image = .{ .width = 2, .height = 1, .pixels = &sample } } });
    bytes.clearRetainingCapacity();
    const scaled = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, scaled);
    try conn.push(bytes.items);
    const again = conn.desk orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), again.pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), again.pixels[400]);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
    try std.testing.expectEqual(before + 2, conn.adapter.session.undoDepth());

    try conn.adapter.apply(.undo);
    try conn.adapter.apply(.undo);
    bytes.clearRetainingCapacity();
    const cleared = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, cleared);
    try conn.push(bytes.items);
    try std.testing.expect(conn.desk == null);
    try std.testing.expect(conn.adapter.session.background == .none);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
}

fn nodeLowered(conn: *const Conn, node: u32) bool {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == node and item.view.opcode == op_place_bottom and item.view.body.len == 0) return true;
        index = item.next;
    }
    return false;
}

test "a theme recolors the bar and the list and undo restores them" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);

    const before = conn.adapter.session.undoDepth();
    try conn.adapter.apply(.{ .set_theme = .{
        .bar = 0xFF112233,
        .selected = 0xFF00AA00,
        .unselected = 0xFFCC0000,
        .glyph = 0xFF0000FF,
        .glyph_selected = 0xFFFFFF00,
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFF0000FF));
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);
    try std.testing.expect(barRegionHas(&conn, 130, 4, 200, 24, 0xFFFFFF00));
    try std.testing.expectEqual(before + 1, conn.adapter.session.undoDepth());

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.menuPixel(8, 8).?);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), conn.menuPixel(12, 12).?);

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);
    try conn.adapter.apply(.undo);
    bytes.clearRetainingCapacity();
    const restored = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, restored);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());
}

test "dragging a split boundary sets the ratio and a short click does not" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    try conn.adapter.apply(.{ .split = .{ .toward = .right } });
    try conn.adapter.apply(.{ .move_to_pane = .{ .target = .{ .title = "Terminal" } } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    try std.testing.expectEqual(@as(usize, 1), conn.grips.items.len);
    const grip = conn.grips.items[0];
    try std.testing.expectEqual(@as(i32, 397), grip.x);
    try std.testing.expectEqual(@as(i32, 28), grip.y);
    try std.testing.expectEqual(@as(u32, 6), grip.width);
    try std.testing.expectEqual(@as(u32, 572), grip.height);

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const before = conn.adapter.session.undoDepth();
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, grip.surface, 3, 100);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    try std.testing.expectEqual(@as(u32, 400), stayed.placement(titledId(&conn, "Firefox")).?.rect.width);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());

    bytes.clearRetainingCapacity();
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 163, 100);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    const firefox = arranged.placement(titledId(&conn, "Firefox")).?;
    const terminal = arranged.placement(titledId(&conn, "Terminal")).?;
    try std.testing.expect(firefox.visible);
    try std.testing.expect(terminal.visible);
    try std.testing.expectEqual(@as(u32, 560), firefox.rect.width);
    try std.testing.expectEqual(@as(i32, 560), terminal.rect.x);
    try std.testing.expectEqual(before + 1, conn.adapter.session.undoDepth());

    try conn.adapter.apply(.undo);
    var restored = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer restored.deinit();
    try std.testing.expectEqual(@as(u32, 400), restored.placement(titledId(&conn, "Firefox")).?.rect.width);
    try std.testing.expectEqual(before, conn.adapter.session.undoDepth());
}

test "the bar list pins the focused window and unpins it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const firefox = titledId(&conn, "Firefox");
    const terminal = titledId(&conn, "Terminal");

    // A short left click only focuses. It does not pin.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);
    try std.testing.expect(!conn.adapter.session.isPinned(firefox));
    try std.testing.expect(!conn.adapter.session.isPinned(terminal));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(terminal, conn.adapter.session.focusedId().?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    // "pin" is the row under flyout. P's first two columns are ink.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 168).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 172).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 172).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 176);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);
    try std.testing.expect(conn.adapter.session.isPinned(terminal));
    try std.testing.expect(!conn.adapter.session.isPinned(firefox));
    var pinned = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer pinned.deinit();
    try std.testing.expectEqual(firefox, pinned.frames[0].tabs[0]);
    try std.testing.expectEqual(terminal, pinned.frames[0].tabs[1]);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "unpin" keeps the first column and clears the second.
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 172).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(13, 172).?);
    const unpin = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, unpin.surface, 32, 176);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isPinned(terminal));
    try std.testing.expect(!conn.adapter.session.isPinned(firefox));
}

test "the bar list closes the focused window and a pin refuses it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const firefox = titledId(&conn, "Firefox");
    const terminal = titledId(&conn, "Terminal");

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "close" is the row under pin. C's first column is empty and the next is ink.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 184).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(12, 188).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 188).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    const list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 192);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") == null);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const pin_list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, pin_list.surface, 32, 176);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isPinned(firefox));

    bytes.clearRetainingCapacity();
    const pinned = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, pinned);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const refused = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, refused.surface, 32, 192);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);
    try std.testing.expect(conn.adapter.session.isPinned(firefox));
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") == null);

    bytes.clearRetainingCapacity();
    const unpinned = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, unpinned);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const unpin_list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, unpin_list.surface, 32, 176);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isPinned(firefox));

    bytes.clearRetainingCapacity();
    const closing = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, closing);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const last = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, last.surface, 32, 192);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.windowCount());
    _ = terminal;
}

test "the bar list maximizes the focused window and restores the layout" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const firefox = titledId(&conn, "Firefox");
    const terminal = titledId(&conn, "Terminal");
    const content = layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 };

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);
    var still = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer still.deinit();
    try std.testing.expectEqual(content, still.placement(firefox).?.rect);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "maximize" is the row under close. M's second column is empty.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 200).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 204).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(13, 204).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    const list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 208);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var filled = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer filled.deinit();
    try std.testing.expectEqual(content, filled.placement(terminal).?.rect);
    try std.testing.expect(filled.placement(terminal).?.visible);
    try std.testing.expect(filled.placement(terminal).?.z >= 50);
    try std.testing.expect(!filled.placement(firefox).?.visible);
    try std.testing.expectEqual(firefox, filled.frames[0].tabs[0]);
    try std.testing.expectEqual(terminal, filled.frames[0].tabs[1]);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "restore" fills that second column.
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 204).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(13, 204).?);
    const restore = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, restore.surface, 32, 208);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var back = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer back.deinit();
    try std.testing.expectEqual(content, back.placement(terminal).?.rect);
    try std.testing.expect(back.placement(terminal).?.visible);
    try std.testing.expect(!back.placement(firefox).?.visible);
    try std.testing.expectEqual(firefox, back.frames[0].tabs[0]);
    try std.testing.expectEqual(terminal, back.frames[0].tabs[1]);
    try std.testing.expect(!conn.adapter.session.isMaximized(terminal));
}

test "the bar list undoes one step and refuses an empty history" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const output = conn.adapter.output orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var clicked = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer clicked.deinit();
    try std.testing.expectEqual(@as(usize, 1), clicked.frames.len);
    try std.testing.expectEqual(layout.TabEdge.top, clicked.frames[0].edge);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(clicked.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(clicked.frames[0].tabs[1]).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const placing = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, placing.surface, 32, 32);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    const depth = conn.adapter.session.undoDepth();

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    var top_bar: ?*const Bar = null;
    for (conn.bars.items) |*bar| {
        if (std.mem.eql(u8, bar.edge[0..bar.edge_len], "top")) top_bar = bar;
    }
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, top_bar.?.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "undo" is the row under maximize. U's second column is empty.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 216).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 220).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(13, 220).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 232).?);

    const list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 224);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(depth - 1, conn.adapter.session.undoDepth());
    var back = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer back.deinit();
    try std.testing.expectEqual(@as(usize, 1), back.frames.len);
    try std.testing.expectEqual(layout.TabEdge.top, back.frames[0].edge);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(back.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(back.frames[0].tabs[1]).?);

    bytes.clearRetainingCapacity();
    const opened = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, opened);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    while (conn.adapter.session.undoDepth() > 0) {
        conn.adapter.session.apply(.undo) catch break;
    }
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.undoDepth());
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.windowCount());
    const empty = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, empty.surface, 32, 224);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.undoDepth());
    try std.testing.expectEqual(@as(usize, 0), conn.adapter.session.windowCount());
}

test "the bar list flies a tab out and docks it again" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    // "flyout" is the row under collapse. List is anchored on the Terminal face.
    try std.testing.expectEqual(color_selected, conn.menuPixel(154, 156).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(184, 156).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(150, 232).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 174, 160);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var flown = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer flown.deinit();
    const content = layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 };
    const hang = layout.Rect{ .x = 400, .y = 28, .width = 400, .height = 286 };
    try std.testing.expectEqual(@as(usize, 1), flown.frames.len);
    try std.testing.expectEqual(@as(usize, 2), flown.frames[0].tabs.len);
    const firefox = titledId(&conn, "Firefox");
    const terminal = titledId(&conn, "Terminal");
    try std.testing.expectEqual(firefox, flown.frames[0].tabs[0]);
    try std.testing.expectEqual(terminal, flown.frames[0].tabs[1]);
    try std.testing.expectEqual(content, flown.placement(firefox).?.rect);
    try std.testing.expect(flown.placement(firefox).?.visible);
    try std.testing.expectEqual(hang, flown.placement(terminal).?.rect);
    try std.testing.expect(flown.placement(terminal).?.visible);
    try std.testing.expect(!flown.placement(terminal).?.floating);
    try std.testing.expect(!flown.placement(firefox).?.floating);

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const dock_list = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(color_selected, conn.menuPixel(154, 156).?);
    try std.testing.expectEqual(color_unselected, conn.menuPixel(150, 168).?);
    bytes.clearRetainingCapacity();
    // Click outside the 64px row so the list closes without docking yet.
    try pointerEnter(&bytes, pointer, dock_list.surface, 400, 200);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var clicked = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer clicked.deinit();
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(conn.adapter.session.focusedId().?).?);
    try std.testing.expectEqual(hang, clicked.placement(terminal).?.rect);
    try std.testing.expectEqual(content, clicked.placement(firefox).?.rect);
    try std.testing.expect(clicked.placement(firefox).?.visible);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 150, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const dock_again = conn.list orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, dock_again.surface, 174, 160);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    var docked = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer docked.deinit();
    try std.testing.expectEqual(firefox, docked.frames[0].tabs[0]);
    try std.testing.expectEqual(terminal, docked.frames[0].tabs[1]);
    try std.testing.expectEqual(content, docked.placement(terminal).?.rect);
    try std.testing.expect(docked.placement(terminal).?.visible);
    try std.testing.expect(!docked.placement(firefox).?.visible);
    try std.testing.expect(!docked.placement(terminal).?.floating);
}

test "the bar list ends a visit and leaves the workspace" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .move_to_workspace = .{ .target = .{ .title = "Terminal" }, .workspace = 2 } });
    try conn.adapter.apply(.{ .focus_workspace = 1 });
    try conn.adapter.apply(.{ .visit = .{ .title = "Terminal" } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "visit end" is the row under undo. V's first column is ink.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(8, 232).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(12, 236).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 248).?);

    const list = conn.list orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, list.surface, 32, 240);
    try pointerClick(&bytes, pointer, 0x110, 1);
    try pointerClick(&bytes, pointer, 0x110, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list == null);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 1), conn.adapter.session.focusedWorkspace());
    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var stayed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer stayed.deinit();
    const terminal = titledId(&conn, "Terminal");
    const firefox = titledId(&conn, "Firefox");
    try std.testing.expect(stayed.placement(terminal) == null);
    try std.testing.expect(stayed.placement(firefox) != null);
    try conn.adapter.apply(.{ .focus_workspace = 2 });
    var home = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer home.deinit();
    try std.testing.expect(home.placement(terminal) != null);
}

test "theme radius rounds tab slots and right-click rows" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // The selected tab packs after the grip (Terminal ~x=126). Radius 0 leaves its corner square.
    try std.testing.expectEqual(@as(u32, 0), conn.adapter.session.theme.radius);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);

    var buf: [256]u8 = undefined;
    const colors = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00", &buf);
    switch (colors) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const tinted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, tinted);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);

    // Radius 8 cuts the corner back to the bar. The top edge past the radius stays the slot.
    const curved = try cli.parseLine("theme set --radius 8", &buf);
    switch (curved) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const rounded = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, rounded);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 8), conn.adapter.session.theme.radius);
    try std.testing.expectEqual(@as(u32, 28), conn.adapter.session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 4), conn.adapter.session.theme.padding);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.adapter.session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(107, 0).?); // radius corner at Terminal lead
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(140, 6).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(0, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);

    // 100 is stored as 100. A 28px slot draws at 14, so the corner is deeper but the edge past 14 is not.
    const wide = try cli.parseLine("theme set --radius 100", &buf);
    switch (wide) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const clamped = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, clamped);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 100), conn.adapter.session.theme.radius);
    // Empty bar after compact tabs+add stays the bar color.
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(250, 0).?);
    // Deep radius eats more of the compact tab; sample farther into the face.
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(140, 10).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 0).?);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // A 16px row draws at radius 8. The corner is the bar; the top edge past that is the row.
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.menuPixel(8, 8).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.menuPixel(16, 8).?);

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);

    const square = try cli.parseLine("theme set --radius 0", &buf);
    switch (square) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const flat = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, flat);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0), conn.adapter.session.theme.radius);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
}

test "theme border draws inside the tab slots and the right-click rows" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // Border 0 leaves the slot fill on the corner. The color is still unset, so it follows the glyph.
    try std.testing.expectEqual(@as(u32, 0), conn.adapter.session.theme.border);
    try std.testing.expectEqual(@as(?u32, null), conn.adapter.session.theme.border_color);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);

    var buf: [256]u8 = undefined;
    const colors = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00", &buf);
    switch (colors) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const edged = try cli.parseLine("theme set --border 4", &buf);
    switch (edged) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const tinted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, tinted);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(?u32, null), conn.adapter.session.theme.border_color);
    // Border 4 on Terminal (~107..184) and Firefox (~38..107).
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), conn.barPixel(107, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(114, 14).?);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), conn.barPixel(38, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(44, 14).?);

    // A later glyph change is the border until a color is set.
    const shifted = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 00ff00 --glyph-selected FFFF00", &buf);
    switch (shifted) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const followed = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, followed);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 14).?);

    const ink = try cli.parseLine("theme set --border-color FF8800", &buf);
    switch (ink) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const restored = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00", &buf);
    switch (restored) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const fixed = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, fixed);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(?u32, 0xFFFF8800), conn.adapter.session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), conn.adapter.session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 0xFFFF8800), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 4).?);

    // The ring sits inside the rounded corner. The cut corner stays the bar.
    const curved = try cli.parseLine("theme set --radius 8 --border 3", &buf);
    switch (curved) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const rounded = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, rounded);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(250, 0).?);
    try std.testing.expect(barRegionHas(&conn, 107, 0, 184, 28, 0xFFFF8800));
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(114, 8).?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(0, 0).?);
    try std.testing.expect(barRegionHas(&conn, 38, 0, 107, 28, 0xFFFF8800));
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(44, 8).?);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.menuPixel(8, 8).?);
    try std.testing.expectEqual(@as(u32, 0xFFFF8800), conn.menuPixel(16, 8).?);
    // Row fill sits inside the bordered/radius ring.
    try std.testing.expect(conn.menuPixel(28, 16).? == 0xFFCC0000 or conn.menuPixel(32, 18).? == 0xFFCC0000);

    // 100 is stored as 100. A 28px slot draws at 14, so the fill is gone and the corner is still the bar.
    const wide = try cli.parseLine("theme set --border 100", &buf);
    switch (wide) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const clamped = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, clamped);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 100), conn.adapter.session.theme.border);
    try std.testing.expectEqual(@as(u32, 8), conn.adapter.session.theme.radius);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(250, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFFF8800), conn.barPixel(140, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFFF8800), conn.barPixel(140, 14).?);

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);

    const square = try cli.parseLine("theme set --radius 0 --border 0", &buf);
    switch (square) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const flat = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, flat);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0), conn.adapter.session.theme.border);
    try std.testing.expectEqual(@as(?u32, 0xFFFF8800), conn.adapter.session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
}

test "theme hover colors the unselected slot under the pointer" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // No pointer. Default hover is distinct; without a pointer the slot stays unselected.
    try std.testing.expectEqual(@as(?u32, 0xFF4A4A4A), conn.adapter.session.theme.hover);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF4A4A4A), conn.barPixel(40, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);

    var buf: [256]u8 = undefined;
    const colors = try cli.parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --hover 00FF88", &buf);
    switch (colors) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const tinted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, tinted);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(?u32, 0xFF00FF88), conn.adapter.session.theme.hover);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);

    // Entering the left slot repaints it. The selected slot keeps its color.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00FF88), conn.barPixel(40, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 50, 8);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00FF88), conn.barPixel(40, 0).?);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 150, 8);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);

    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 40, 8);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00FF88), conn.barPixel(40, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(150, 0).?);

    // A gap is outside every slot, so the left slot returns to the unselected color.
    const spaced = try cli.parseLine("theme set --gap 10", &buf);
    switch (spaced) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const gapped = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, gapped);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFF00FF88), conn.barPixel(40, 0).?);
    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 111, 8); // gap between compact tabs
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), conn.barPixel(111, 8).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 0).?);

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), conn.barPixel(52, 0).?);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), conn.barPixel(160, 0).?);
}

test "hovering a tab bar commits without shell sync" {
    // River forbids sync_next_commit outside a manage/render sequence. A hover
    // that syncs kills the WM client and the bar vanishes on the nested desk.
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expect(shellSyncedAfter(&conn, shell.shell, 0));
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);

    const before = conn.out.items.len;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 8);
    try conn.push(bytes.items);

    try std.testing.expectEqual(@as(u32, 0xFF4A4A4A), conn.barPixel(40, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(150, 0).?);
    try std.testing.expect(surfaceCommittedAfter(&conn, shell.surface, before));
    try std.testing.expect(!shellSyncedAfter(&conn, shell.shell, before));
    try std.testing.expect(!placeTopAfter(&conn, shell.node, before));

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_unselected, conn.barPixel(40, 0).?);
    try std.testing.expect(!shellSyncedAfter(&conn, shell.shell, before));
}

test "a bdf font replaces the built-in title and list glyphs" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // The bundled face paints both titles before a bitmap replaces it.
    try std.testing.expect(conn.adapter.session.font_path == null);
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFFE6E6E6));
    try std.testing.expect(barRegionHas(&conn, 130, 4, 200, 24, 0xFF1A1A1A));

    var buf: [256]u8 = undefined;
    const loaded = try cli.parseLine("theme set --font examples/tiny.bdf", &buf);
    switch (loaded) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    // F is the fixture's second-row pixel, after the leading grip. T is not in the
    // fixture, so it stays built-in on the selected slot (also after that slot's left pad).
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?); // grip
    try std.testing.expect(barRegionHas(&conn, 32, 4, 120, 24, 0xFFE6E6E6));
    try std.testing.expect(barRegionHas(&conn, 126, 4, 228, 24, 0xFF1A1A1A));
    try std.testing.expect(barRegionHas(&conn, 126, 4, 228, 24, 0xFFE6E6E6));

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "top" uses the fixture t, which is blank on the first row and ink on the second.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(12, 12).?);
    try std.testing.expectEqual(@as(u32, 0xFFE6E6E6), conn.menuPixel(12, 13).?);

    const scaled = try cli.parseLine("theme set --label-size 14", &buf);
    switch (scaled) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const bigger = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, bigger);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 7).?); // grip, not a hover slot
    try std.testing.expect(barRegionHas(&conn, 32, 4, 120, 24, 0xFFE6E6E6));

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);

    const flat = try cli.parseLine("theme set --label-size 7", &buf);
    switch (flat) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const stacked = try cli.parseLine("tabs label --mode vertical-text", &buf);
    switch (stacked) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const down = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, down);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?);
    try std.testing.expect(barRegionHas(&conn, 50, 2, 100, 26, 0xFFE6E6E6));

    const named = try cli.parseLine("tabs label --mode name", &buf);
    switch (named) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const builtin = try cli.parseLine("theme set --font builtin", &buf);
    switch (builtin) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const restored = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, restored);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.font_path == null);
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFFE6E6E6));
    try std.testing.expect(barRegionHas(&conn, 126, 4, 228, 24, 0xFF1A1A1A));
}

test "a truetype face is rasterized at label size and an opentype face uses the same box" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    var buf: [256]u8 = undefined;
    const loaded = try cli.parseLine("theme set --font examples/tiny.ttf", &buf);
    switch (loaded) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    // The fixture F is the second column of the em square, after the leading grip.
    // T is not in the font.
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?);
    try std.testing.expect(barRegionHas(&conn, 32, 4, 120, 24, 0xFFE6E6E6));
    try std.testing.expect(barRegionHas(&conn, 126, 4, 228, 24, 0xFF1A1A1A));
    try std.testing.expect(barRegionHas(&conn, 126, 4, 228, 24, 0xFFE6E6E6));

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    // "top" uses the fixture t, ink only on the bottom row of the label box.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(12, 12).?);
    try std.testing.expectEqual(@as(u32, 0xFFE6E6E6), conn.menuPixel(12, 18).?);

    const scaled = try cli.parseLine("theme set --label-size 14", &buf);
    switch (scaled) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const bigger = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, bigger);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 7).?);
    try std.testing.expect(barRegionHas(&conn, 32, 4, 120, 24, 0xFFE6E6E6));

    bytes.clearRetainingCapacity();
    try pointerLeave(&bytes, pointer, shell.surface);
    try conn.push(bytes.items);

    const flat = try cli.parseLine("theme set --label-size 7", &buf);
    switch (flat) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const stacked = try cli.parseLine("tabs label --mode vertical-text", &buf);
    switch (stacked) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const down = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, down);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?);
    try std.testing.expect(barRegionHas(&conn, 50, 2, 100, 26, 0xFFE6E6E6));

    const named = try cli.parseLine("tabs label --mode name", &buf);
    switch (named) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    const otf = try cli.parseLine("theme set --font examples/tiny.otf", &buf);
    switch (otf) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const drawn_otf = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn_otf);
    try conn.push(bytes.items);
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?);
    try std.testing.expect(barRegionHas(&conn, 32, 4, 120, 24, 0xFFE6E6E6));

    const builtin = try cli.parseLine("theme set --font builtin", &buf);
    switch (builtin) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const restored = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, restored);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.font_path == null);
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFFE6E6E6));
}

test "a name label paints the title into the tab slot" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // Firefox is the unselected left tab. The bundled face paints its title.
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFFE6E6E6));
    // Terminal is the selected right tab. Its title is dark ink on the light slot.
    try std.testing.expect(barRegionHas(&conn, 130, 4, 200, 24, 0xFF1A1A1A));
    // The control plates cover the right end of that focused slot.
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), conn.barPixel(772, 0).?);
    try std.testing.expect(barRegionHas(&conn, 772, 2, 798, 26, 0xFFE6E6E6));
}

test "bar controls collapse maximize and close the focused window" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const output = conn.adapter.output orelse return error.TestExpectedEqual;

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    const focused = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(focused).?);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 730, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var collapsed = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer collapsed.deinit();
    try std.testing.expect(collapsed.frames[0].collapsed);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 730, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var opened = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer opened.deinit();
    try std.testing.expect(!opened.frames[0].collapsed);

    const firefox = conn.adapter.session.findTitle("Firefox") orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 758, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isMaximized(firefox));

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 758, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isMaximized(firefox));

    try conn.adapter.session.apply(.{ .pin = .focused });
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    // Trailing X opens confirm; pin still refuses close-all when accepted.
    try std.testing.expect(conn.close_ask != null);
    const pinned_ask = conn.close_ask orelse return error.TestExpectedEqual;
    const pinned_card = layout.closeAskCard(conn.adapter.session.theme);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, pinned_ask.surface, pinned_card.accept.x + 4, pinned_card.accept.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") != null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);

    try conn.adapter.session.apply(.{ .unpin = .focused });
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask != null);
    const ask = conn.close_ask orelse return error.TestExpectedEqual;
    const card = layout.closeAskCard(conn.adapter.session.theme);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, ask.surface, card.accept.x + 4, card.accept.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") == null);
}

test "trailing close asks then closes every tab" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    try std.testing.expect(conn.adapter.session.ask_panel_close);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask != null);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") != null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);
    try std.testing.expectEqual(@as(usize, 2), conn.close_ask.?.tab_count);
    try std.testing.expect(conn.askPixel(8, 8) != null);

    const ask = conn.close_ask orelse return error.TestExpectedEqual;
    const card = layout.closeAskCard(conn.adapter.session.theme);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, ask.surface, card.cancel.x + 4, card.cancel.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask == null);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") != null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    const again = conn.close_ask orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, again.surface, card.accept.x + 4, card.accept.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask == null);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") == null);
}

test "unchecking ask me each time skips later prompts" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const card = layout.closeAskCard(conn.adapter.session.theme);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    const ask = conn.close_ask orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, ask.surface, card.checkbox.x + 1, card.checkbox.y + 1);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask != null);
    try std.testing.expect(!conn.close_ask.?.ask_checked);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, ask.surface, card.accept.x + 4, card.accept.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask == null);
    try std.testing.expect(!conn.adapter.session.ask_panel_close);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") == null);

    try conn.adapter.apply(.{ .new_window = .{ .title = "One" } });
    try conn.adapter.apply(.{ .new_window = .{ .title = "Two" } });
    bytes.clearRetainingCapacity();
    const again_render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again_render);
    try conn.push(bytes.items);
    const bar = &conn.bars.items[0];
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, bar.surface, 786, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.close_ask == null);
    try std.testing.expect(conn.adapter.session.findTitle("One") == null);
    try std.testing.expect(conn.adapter.session.findTitle("Two") == null);
}

test "a tab close control closes that window" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const firefox = shell.slots.items[0];
    const local_x = firefox.x - shell.x;
    const close = layout.tabCloseBox(.top, local_x, firefox.y - shell.y, firefox.width, firefox.height, true);
    try std.testing.expect(close.width > 0);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, close.x + @divFloor(close.width, 2), 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") == null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);
}

test "the add control puts a blank tab on the bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const add = addBoxForSlots(.top, shell.x, shell.y, @intCast(shell.width), @intCast(shell.height), shell.slots.items);
    // Compact Firefox(69) + Terminal(77) after grip → last tab ends 184; + gap → 186.
    try std.testing.expectEqual(@as(i32, 186), add.x);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, add.x + 14, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.findTitle("Tab") != null);
    try std.testing.expect(conn.adapter.session.findTitle("Firefox") != null);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);
}

test "the gear control opens the bar list" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const shell = &conn.bars.items[0];
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 40, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);

    try std.testing.expect(conn.list == null);
    bytes.clearRetainingCapacity();
    // Gear is the first trailing control on an 800px top bar (x 680..708).
    try pointerEnter(&bytes, pointer, shell.surface, 694, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    try std.testing.expect(conn.list != null);
    try std.testing.expectEqualStrings("Firefox", conn.list.?.name[0..conn.list.?.name_len]);
}

test "a float bar control does not drag and the title still does" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const terminal = titledId(&conn, "Terminal");
    const home = layout.Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    const floated = otherBar(&conn, barNamed(&conn, 1));
    try std.testing.expectEqual(@as(u32, 480), floated.width);
    try std.testing.expectEqual(@as(u32, 28), floated.height);

    try conn.adapter.session.apply(.{ .pin = .focused });
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, floated.surface, 466, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    // Trailing X asks first; pin still keeps the float after Cancel.
    try std.testing.expect(conn.close_ask != null);
    const pinned_ask = conn.close_ask orelse return error.TestExpectedEqual;
    const pinned_card = layout.closeAskCard(conn.adapter.session.theme);
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, pinned_ask.surface, pinned_card.cancel.x + 4, pinned_card.cancel.y + 4);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var pinned = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer pinned.deinit();
    try std.testing.expectEqual(home, pinned.frame(layout.floatBarPane(terminal)).?.outer);
    try std.testing.expect(conn.adapter.session.findTitle("Terminal") != null);

    try conn.adapter.session.apply(.{ .unpin = .focused });
    // No motion between these clicks. A motion repaints, and a maximized float's
    // bar moves, so the second click would miss the control it just pressed.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, floated.surface, 438, 14);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try pointerButton(&bytes, pointer, 1);
    try pointerButton(&bytes, pointer, 0);
    try conn.push(bytes.items);
    var restored = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer restored.deinit();
    try std.testing.expect(!conn.adapter.session.isMaximized(terminal));
    try std.testing.expectEqual(home, restored.frame(layout.floatBarPane(terminal)).?.outer);

    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, floated.surface, 8, 8);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 48, 38);
    try conn.push(bytes.items);
    var moved = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer moved.deinit();
    try std.testing.expectEqual(layout.Rect{ .x = 120, .y = 90, .width = 480, .height = 320 }, moved.frame(layout.floatBarPane(terminal)).?.outer);
}

test "dragging a maximized float bar restores normal size then moves" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    const home = layout.Rect{ .x = 80, .y = 60, .width = 480, .height = 320 };
    try conn.adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = home,
    } });
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    const terminal = titledId(&conn, "Terminal");
    try conn.adapter.apply(.{ .maximize = .{ .id = terminal } });
    bytes.clearRetainingCapacity();
    const max_paint = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, max_paint);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isMaximized(terminal));

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    const floated = blk: {
        for (conn.bars.items) |*bar| {
            if (layout.floatBarWindow(bar.pane) != null) break :blk bar;
        }
        return error.TestExpectedEqual;
    };
    try std.testing.expectEqual(@as(u32, 800), floated.width);

    // Grip is the float drag handle; trailing controls stay out of the way.
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, floated.surface, 12, 10);
    try pointerButton(&bytes, pointer, 1);
    try pointerMotion(&bytes, pointer, 52, 40);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isMaximized(terminal));
    var live = try conn.adapter.session.arrange(conn.adapter.output.?, std.testing.allocator);
    defer live.deinit();
    const outer = live.frame(layout.floatBarPane(terminal)).?.outer;
    try std.testing.expectEqual(@as(u32, 480), outer.width);
    try std.testing.expectEqual(@as(u32, 320), outer.height);
}

test "the bundled face is the builtin title and label-size scales it" {
    const small = (try outline.place(std.testing.allocator, builtin_face, 'H', 7)).?;
    defer std.testing.allocator.free(small.mask);
    const big = (try outline.place(std.testing.allocator, builtin_face, 'H', 14)).?;
    defer std.testing.allocator.free(big.mask);
    try std.testing.expect(small.mask.len != 5 * 7);
    try std.testing.expect(big.em > small.em);
    try std.testing.expect(big.advance > small.advance);
    var ink: usize = 0;
    for (small.mask) |bit| ink += bit;
    try std.testing.expect(ink > 0);

    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.font_path == null);
    const at_seven = titleInkSpan(&conn, 40, 80, color_selected);
    try std.testing.expect(at_seven.bottom > at_seven.top);

    var buf: [64]u8 = undefined;
    const scaled = try cli.parseLine("theme set --label-size 14", &buf);
    switch (scaled) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    const at_fourteen = titleInkSpan(&conn, 40, 80, color_selected);
    try std.testing.expect(at_fourteen.bottom - at_fourteen.top > at_seven.bottom - at_seven.top);

    const builtin = try cli.parseLine("theme set --font builtin", &buf);
    switch (builtin) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    try std.testing.expect(conn.adapter.session.font_path == null);
}

test "bar metrics move the title glyphs and thicken the right-click list" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // 42px bar, 10px padding, 8px gap, 14px glyphs. The list row stays 16px at a
    // 28px bar, so 42px is 24px rows with the gap after each one.
    var buf: [128]u8 = undefined;
    const action = try cli.parseLine("theme set --bar-size 42 --padding 10 --gap 8 --label-size 14", &buf);
    switch (action) {
        .layout => |cmd| try conn.adapter.apply(cmd),
        else => return error.BadCommand,
    }
    bytes.clearRetainingCapacity();
    const painted = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, painted);
    try conn.push(bytes.items);

    // Grip owns the lead; padding 10 leaves the grip plate empty of title ink.
    // label-size 14 still paints the bundled title inside the thicker bar.
    // Firefox 105px @38, gap 8, Terminal @151.
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?);
    try std.testing.expect(barRegionHas(&conn, 56, 12, 120, 36, color_selected));
    try std.testing.expectEqual(color_idle, conn.barPixel(0, 41).?);
    // The 8px gap sits after the compact first tab (ends 143).
    try std.testing.expectEqual(color_idle, conn.barPixel(146, 0).?);
    try std.testing.expectEqual(color_selected, conn.barPixel(170, 0).?);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerEnter(&bytes, pointer, shell.surface, 8, 8);
    try pointerClick(&bytes, pointer, 0x111, 1);
    try pointerClick(&bytes, pointer, 0x111, 0);
    try conn.push(bytes.items);
    const list = conn.list orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(i32, 8), list.row_x);
    try std.testing.expectEqual(@as(i32, 8), list.row_y);
    // Padding 10 moves "top" off x=12. The gap under the 24px row is empty.
    try std.testing.expectEqual(color_unselected, conn.menuPixel(12, 12).?);
    try std.testing.expectEqual(color_selected, conn.menuPixel(19, 13).?);
    try std.testing.expectEqual(@as(u32, 0), conn.menuPixel(8, 32).?);
}

test "a left or right bar draws each title down its slot" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.session.apply(.{ .change_edge = .left });

    bytes.clearRetainingCapacity();
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    const output = conn.adapter.output orelse return error.TestExpectedEqual;
    var arranged = try conn.adapter.session.arrange(output, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expectEqual(@as(usize, 1), arranged.frames.len);
    try std.testing.expectEqual(layout.TabEdge.left, arranged.frames[0].edge);
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(arranged.frames[0].tabs[0]).?);
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(arranged.frames[0].tabs[1]).?);

    // Firefox is stacked down the unselected top slot. Terminal is the selected lower slot.
    try std.testing.expect(barRegionHas(&conn, 2, 36, 26, 100, 0xFFE6E6E6));
    try std.testing.expect(barRegionHas(&conn, 2, 130, 26, 200, 0xFF1A1A1A));
    // The three controls are stacked at the bottom of the strip.
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), conn.barPixel(0, 572).?);
    try std.testing.expect(barRegionHas(&conn, 2, 574, 26, 598, 0xFFE6E6E6));

    try conn.adapter.session.apply(.{ .change_edge = .right });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    try std.testing.expect(barRegionHas(&conn, 2, 36, 26, 100, 0xFFE6E6E6));

    try conn.adapter.session.apply(.{ .change_edge = .top });
    bytes.clearRetainingCapacity();
    const top = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, top);
    try conn.push(bytes.items);
    try std.testing.expect(barRegionHas(&conn, 36, 4, 90, 24, 0xFFE6E6E6));
    try std.testing.expectEqual(color_idle, conn.barPixel(0, 0).?);
}

test "vertical text stacks the title down the tab" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.session.apply(.{ .change_label_mode = .vertical_text });
    bytes.clearRetainingCapacity();
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    // The title is stacked at the top of the left slot, centered in that span.
    try std.testing.expect(barRegionHas(&conn, 50, 2, 100, 28, 0xFFE6E6E6));
    try std.testing.expectEqual(color_idle, conn.barPixel(4, 10).?); // grip plate
}

test "a second bar is its own shell surface" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.session.apply(.{ .place_tab = .{ .target = .{ .title = "Terminal" }, .edge = .left } });

    var render_bytes: std.ArrayList(u8) = .empty;
    defer render_bytes.deinit(std.testing.allocator);
    const render = try server(&render_bytes, std.testing.allocator, 4, op_render_start);
    end(&render_bytes, render);
    try conn.push(render_bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 2), shell.count);
    try std.testing.expect(hasPosition(&conn, 0, 0));
    try std.testing.expect(hasPosition(&conn, 0, 28));
    try std.testing.expectEqual(@as(usize, 1), bufferCount(&conn, 800, 28, 800 * 4));
    try std.testing.expectEqual(@as(usize, 1), bufferCount(&conn, 28, 572, 28 * 4));
}

test "a collapsed pane does not commit a zero-size buffer" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try conn.adapter.session.apply(.{ .collapse = .{ .title = "Terminal" } });

    var render_bytes: std.ArrayList(u8) = .empty;
    defer render_bytes.deinit(std.testing.allocator);
    const render = try server(&render_bytes, std.testing.allocator, 4, op_render_start);
    end(&render_bytes, render);
    try conn.push(render_bytes.items);

    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 1), shell.count);
    try std.testing.expectEqual(@as(usize, 1), bufferCount(&conn, 800, 28, 800 * 4));
    try std.testing.expectEqual(@as(usize, 0), zeroBuffers(&conn));
    try std.testing.expectEqual(@as(usize, 0), zeroProposals(&conn));
}

test "the shell position includes the output origin" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAt(&bytes, 100, 40);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expect(hasPosition(&conn, 100, 40));
}

test "a second render does not create a second shell for the same bar" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    const shell = shellSurface(&conn, 4) orelse return error.TestExpectedEqual;
    try std.testing.expectEqual(@as(usize, 1), shell.count);
}

test "the pool fd arrives with the create_pool message" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    var pair: [2]linux.fd_t = undefined;
    const opened = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair);
    try std.testing.expect(linux.errno(opened) == .SUCCESS);
    defer {
        _ = linux.close(pair[0]);
        _ = linux.close(pair[1]);
    }
    var sent: usize = 0;
    try conn.flush(pair[0], &sent);

    var got: usize = 0;
    var received: ?i32 = null;
    var storage: [16384]u8 = undefined;
    while (got < sent) {
        var control: [128]u8 align(8) = undefined;
        var iov = std.posix.iovec{ .base = storage[got..].ptr, .len = storage.len - got };
        var msg = linux.msghdr{
            .name = null,
            .namelen = 0,
            .iov = @ptrCast(&iov),
            .iovlen = 1,
            .control = &control,
            .controllen = control.len,
            .flags = 0,
        };
        const n = linux.recvmsg(pair[1], &msg, 0);
        try std.testing.expect(linux.errno(n) == .SUCCESS);
        if (n == 0) break;
        got += n;
        if (msg.controllen >= @sizeOf(linux.cmsghdr)) {
            const hdr: *const linux.cmsghdr = @ptrCast(@alignCast(&control));
            if (hdr.level == linux.SOL.SOCKET and hdr.type == 1 and hdr.len >= cmsgAlign(@sizeOf(linux.cmsghdr)) + 4) {
                const at = cmsgAlign(@sizeOf(linux.cmsghdr));
                received = @bitCast(control[at..][0..4].*);
            }
        }
    }
    try std.testing.expectEqual(sent, got);
    const file = received orelse return error.TestExpectedEqual;
    defer _ = linux.close(file);
    const size = linux.lseek(file, 0, 2);
    try std.testing.expect(linux.errno(size) == .SUCCESS);
    try std.testing.expectEqual(@as(u64, 800 * 28 * 4), size);
}

const FoundShell = struct { count: usize, shell: u32, surface: u32, node: u32 };

fn shellSurface(conn: *const Conn, manager: u32) ?FoundShell {
    var found: ?FoundShell = null;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == manager and item.view.opcode == op_get_shell and item.view.body.len >= 8) {
            const shell = std.mem.readInt(u32, item.view.body[0..4], .little);
            const surface = std.mem.readInt(u32, item.view.body[4..8], .little);
            const node = nodeFor(conn, shell);
            if (found == null) {
                found = .{ .count = 1, .shell = shell, .surface = surface, .node = node };
            } else {
                found.?.count += 1;
            }
        }
        index = item.next;
    }
    return found;
}

fn surfaceAt(conn: *const Conn, x: i32, y: i32) ?u32 {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == 4 and item.view.opcode == op_get_shell and item.view.body.len >= 8) {
            const shell = std.mem.readInt(u32, item.view.body[0..4], .little);
            const surface = std.mem.readInt(u32, item.view.body[4..8], .little);
            if (positioned(conn, nodeFor(conn, shell), x, y)) return surface;
        }
        index = item.next;
    }
    return null;
}

fn nodeFor(conn: *const Conn, shell: u32) u32 {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == shell and item.view.opcode == 1 and item.view.body.len >= 4) {
            return std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    return 0;
}

fn positioned(conn: *const Conn, node: u32, x: i32, y: i32) bool {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == node and item.view.opcode == op_set_position and item.view.body.len >= 8) {
            const px = std.mem.readInt(i32, item.view.body[0..4], .little);
            const py = std.mem.readInt(i32, item.view.body[4..8], .little);
            if (px == x and py == y) return true;
        }
        index = item.next;
    }
    return false;
}

fn hasPosition(conn: *const Conn, x: i32, y: i32) bool {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == op_set_position and item.view.body.len >= 8) {
            const px = std.mem.readInt(i32, item.view.body[0..4], .little);
            const py = std.mem.readInt(i32, item.view.body[4..8], .little);
            if (px == x and py == y) return true;
        }
        index = item.next;
    }
    return false;
}

fn sawWindowFocus(bytes: []const u8) bool {
    var index: usize = 0;
    while (nextMessage(bytes, index)) |item| {
        if (item.view.object == 30 and item.view.opcode == op_focus and item.view.body.len >= 4) {
            const window = std.mem.readInt(u32, item.view.body[0..4], .little);
            if (window == 10 or window == 11) return true;
        }
        index = item.next;
    }
    return false;
}

fn sawSeat(bytes: []const u8, opcode: u16, body_len: usize) bool {
    var index: usize = 0;
    while (nextMessage(bytes, index)) |item| {
        if (item.view.object == 30 and item.view.opcode == opcode and item.view.body.len == body_len) return true;
        index = item.next;
    }
    return false;
}

fn sawRegion(bytes: []const u8, width: i32, height: i32) bool {
    var index: usize = 0;
    while (nextMessage(bytes, index)) |item| {
        if (item.view.opcode == op_region_add and item.view.body.len >= 16) {
            const w = std.mem.readInt(i32, item.view.body[8..12], .little);
            const h = std.mem.readInt(i32, item.view.body[12..16], .little);
            if (w == width and h == height) return true;
        }
        index = item.next;
    }
    return false;
}

fn bufferCount(conn: *const Conn, width: i32, height: i32, stride: i32) usize {
    var count: usize = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == 0 and item.view.body.len >= 24) {
            const w = std.mem.readInt(i32, item.view.body[8..12], .little);
            const h = std.mem.readInt(i32, item.view.body[12..16], .little);
            const step = std.mem.readInt(i32, item.view.body[16..20], .little);
            const format = std.mem.readInt(u32, item.view.body[20..24], .little);
            if (w == width and h == height and step == stride and format == 0) count += 1;
        }
        index = item.next;
    }
    return count;
}

fn zeroBuffers(conn: *const Conn) usize {
    var count: usize = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == 0 and item.view.body.len >= 24) {
            const w = std.mem.readInt(i32, item.view.body[8..12], .little);
            const h = std.mem.readInt(i32, item.view.body[12..16], .little);
            if (w <= 0 or h <= 0) count += 1;
        }
        index = item.next;
    }
    return count;
}

fn zeroProposals(conn: *const Conn) usize {
    var count: usize = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == op_propose and item.view.body.len >= 8) {
            const w = std.mem.readInt(i32, item.view.body[0..4], .little);
            const h = std.mem.readInt(i32, item.view.body[4..8], .little);
            if (w == 0 or h == 0) count += 1;
        }
        index = item.next;
    }
    return count;
}

fn commitFollowsSync(conn: *const Conn, shell: u32, surface: u32) bool {
    var synced = false;
    var committed = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == shell and item.view.opcode == 2 and item.view.body.len == 0) synced = true;
        if (synced and item.view.object == surface and item.view.opcode == 6) committed = true;
        if (committed and item.view.object == conn.manager and item.view.opcode == op_render_finish) return true;
        index = item.next;
    }
    return false;
}

test "a control line splits the pane the wire proposes" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);

    var pair: [2]linux.fd_t = undefined;
    const opened = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair);
    try std.testing.expect(linux.errno(opened) == .SUCCESS);
    defer _ = linux.close(pair[0]);
    defer _ = linux.close(pair[1]);
    const line = "split --direction right\n";
    const wrote = linux.write(pair[0], line, line.len);
    try std.testing.expect(linux.errno(wrote) == .SUCCESS);
    try std.testing.expectEqual(line.len, wrote);
    try conn.readControl(pair[1]);

    var follow: std.ArrayList(u8) = .empty;
    defer follow.deinit(std.testing.allocator);
    const again = try server(&follow, std.testing.allocator, 4, op_manage_start);
    end(&follow, again);
    try conn.push(follow.items);

    var dirty = false;
    var width: i32 = -1;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == conn.manager and item.view.opcode == op_manage_dirty and item.view.body.len == 0) dirty = true;
        if (item.view.object == 10 and item.view.opcode == op_propose and item.view.body.len >= 8) {
            width = std.mem.readInt(i32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    try std.testing.expect(dirty);
    try std.testing.expectEqual(@as(i32, 400), width);
}

test "the display path is the runtime directory plus the name" {
    const joined = try socketPath(std.testing.allocator, "wayland-1", "/run/user/1000");
    defer std.testing.allocator.free(joined);
    try std.testing.expectEqualStrings("/run/user/1000/wayland-1", joined);
    const absolute = try socketPath(std.testing.allocator, "/tmp/wayland-0", null);
    defer std.testing.allocator.free(absolute);
    try std.testing.expectEqualStrings("/tmp/wayland-0", absolute);
    try std.testing.expectError(error.NoRuntimeDir, socketPath(std.testing.allocator, "wayland-0", null));
}

fn slotsMatch(a: []const Slot, b: []const Slot) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (left.x != right.x or left.y != right.y) return false;
        if (left.width != right.width or left.height != right.height) return false;
        if (left.window != right.window or left.selected != right.selected) return false;
    }
    return true;
}

fn destroyedAfter(conn: *const Conn, before: usize, id: u32) bool {
    var index: usize = before;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == id and item.view.opcode == 0 and item.view.body.len == 0) return true;
        index = item.next;
    }
    return false;
}

fn destroyOrder(conn: *const Conn, before: usize, first: u32, second: u32) bool {
    var saw_first: ?usize = null;
    var saw_second: ?usize = null;
    var index: usize = before;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == 0 and item.view.body.len == 0) {
            if (item.view.object == first and saw_first == null) saw_first = index;
            if (item.view.object == second and saw_second == null) saw_second = index;
        }
        index = item.next;
    }
    return saw_first != null and saw_second != null and saw_first.? < saw_second.?;
}

fn compositorGlobals(out: *std.ArrayList(u8)) !void {
    const gpa = std.testing.allocator;
    const compositor = try server(out, gpa, 2, 0);
    try putU32(out, gpa, 3);
    try putString(out, gpa, "wl_compositor");
    try putU32(out, gpa, 4);
    end(out, compositor);
    const shm = try server(out, gpa, 2, 0);
    try putU32(out, gpa, 4);
    try putString(out, gpa, "wl_shm");
    try putU32(out, gpa, 1);
    end(out, shm);
}

fn outputAt(out: *std.ArrayList(u8), x: i32, y: i32) !void {
    const gpa = std.testing.allocator;
    const output = try server(out, gpa, 4, op_output_event);
    try putU32(out, gpa, 20);
    end(out, output);
    const position = try server(out, gpa, 20, 2);
    try putI32(out, gpa, x);
    try putI32(out, gpa, y);
    end(out, position);
    const dimensions = try server(out, gpa, 20, 3);
    try putI32(out, gpa, 800);
    try putI32(out, gpa, 600);
    end(out, dimensions);
    const seat = try server(out, gpa, 4, op_seat_event);
    try putU32(out, gpa, 30);
    end(out, seat);
    try oneWindow(out, 10, "Firefox");
    try oneWindow(out, 11, "Terminal");
}

fn globals(out: *std.ArrayList(u8)) !void {
    const gpa = std.testing.allocator;
    const manager = try server(out, gpa, 2, 0);
    try putU32(out, gpa, 1);
    try putString(out, gpa, "river_window_manager_v1");
    try putU32(out, gpa, 7);
    end(out, manager);
    const xkb = try server(out, gpa, 2, 0);
    try putU32(out, gpa, 2);
    try putString(out, gpa, "river_xkb_bindings_v1");
    try putU32(out, gpa, 3);
    end(out, xkb);
    const done = try server(out, gpa, 3, 0);
    try putU32(out, gpa, 0);
    end(out, done);
}

fn outputAndWindows(out: *std.ArrayList(u8)) !void {
    const gpa = std.testing.allocator;
    const output = try server(out, gpa, 4, op_output_event);
    try putU32(out, gpa, 20);
    end(out, output);
    const position = try server(out, gpa, 20, 2);
    try putI32(out, gpa, 0);
    try putI32(out, gpa, 0);
    end(out, position);
    const dimensions = try server(out, gpa, 20, 3);
    try putI32(out, gpa, 800);
    try putI32(out, gpa, 600);
    end(out, dimensions);
    const seat = try server(out, gpa, 4, op_seat_event);
    try putU32(out, gpa, 30);
    end(out, seat);
    try oneWindow(out, 10, "Firefox");
    try oneWindow(out, 11, "Terminal");
}

const HitRect = struct { x: i32, y: i32, width: i32, height: i32 };

fn inputRects(conn: *const Conn, surface: u32) [8]HitRect {
    var rects: [8]HitRect = @splat(.{ .x = 0, .y = 0, .width = 0, .height = 0 });
    var region: u32 = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == surface and item.view.opcode == 5 and item.view.body.len >= 4) {
            region = std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    if (region == 0) return rects;
    var count: usize = 0;
    index = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == region and item.view.opcode == 1 and item.view.body.len >= 16 and count < rects.len) {
            rects[count] = .{
                .x = std.mem.readInt(i32, item.view.body[0..4], .little),
                .y = std.mem.readInt(i32, item.view.body[4..8], .little),
                .width = std.mem.readInt(i32, item.view.body[8..12], .little),
                .height = std.mem.readInt(i32, item.view.body[12..16], .little),
            };
            count += 1;
        }
        index = item.next;
    }
    return rects;
}

fn rectCount(rects: [8]HitRect) usize {
    var count: usize = 0;
    for (rects) |rect| if (rect.width > 0 and rect.height > 0) {
        count += 1;
    };
    return count;
}

fn rectsContain(rects: [8]HitRect, x: i32, y: i32, width: i32, height: i32) bool {
    for (rects) |rect| {
        if (rect.x == x and rect.y == y and rect.width == width and rect.height == height) return true;
    }
    return false;
}

fn rectsHit(rects: [8]HitRect, x: i32, y: i32) bool {
    for (rects) |rect| {
        if (rect.width <= 0 or rect.height <= 0) continue;
        if (x < rect.x or y < rect.y) continue;
        if (x >= rect.x + rect.width or y >= rect.y + rect.height) continue;
        return true;
    }
    return false;
}

fn placedTop(conn: *const Conn, node: u32) bool {
    return placeTopIndex(conn, node, 0) != null;
}

fn placeTopIndex(conn: *const Conn, node: u32, from: usize) ?usize {
    var index = from;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == node and item.view.opcode == op_place_top and item.view.body.len == 0) return index;
        index = item.next;
    }
    return null;
}

fn placeTopAfter(conn: *const Conn, node: u32, from: usize) bool {
    return placeTopIndex(conn, node, from) != null;
}

fn shellSyncedAfter(conn: *const Conn, shell: u32, from: usize) bool {
    var index = from;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == shell and item.view.opcode == op_shell_sync and item.view.body.len == 0) return true;
        index = item.next;
    }
    return false;
}

fn surfaceCommittedAfter(conn: *const Conn, surface: u32, from: usize) bool {
    var index = from;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == surface and item.view.opcode == op_commit and item.view.body.len == 0) return true;
        index = item.next;
    }
    return false;
}

fn cursorShapes(conn: *const Conn, shape: u32) bool {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == 1 and item.view.body.len == 8) {
            const value = std.mem.readInt(u32, item.view.body[4..8], .little);
            if (value == shape and value <= 36) return true;
        }
        index = item.next;
    }
    return false;
}

fn latestRegion(conn: *const Conn, surface: u32) u32 {
    var region: u32 = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == surface and item.view.opcode == op_set_input_region and item.view.body.len >= 4) {
            region = std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    return region;
}

fn regionHits(conn: *const Conn, surface: u32, x: i32, y: i32) bool {
    const region = latestRegion(conn, surface);
    if (region == 0) return false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == region and item.view.opcode == op_region_add and item.view.body.len >= 16) {
            const rx = std.mem.readInt(i32, item.view.body[0..4], .little);
            const ry = std.mem.readInt(i32, item.view.body[4..8], .little);
            const rw = std.mem.readInt(i32, item.view.body[8..12], .little);
            const rh = std.mem.readInt(i32, item.view.body[12..16], .little);
            if (rw > 0 and rh > 0 and x >= rx and y >= ry and x < rx + rw and y < ry + rh) return true;
        }
        index = item.next;
    }
    return false;
}

fn regionHas(conn: *const Conn, surface: u32, x: i32, y: i32, width: i32, height: i32) bool {
    const region = latestRegion(conn, surface);
    if (region == 0) return false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == region and item.view.opcode == op_region_add and item.view.body.len >= 16) {
            const rx = std.mem.readInt(i32, item.view.body[0..4], .little);
            const ry = std.mem.readInt(i32, item.view.body[4..8], .little);
            const rw = std.mem.readInt(i32, item.view.body[8..12], .little);
            const rh = std.mem.readInt(i32, item.view.body[12..16], .little);
            if (rx == x and ry == y and rw == width and rh == height) return true;
        }
        index = item.next;
    }
    return false;
}

fn shapeCount(conn: *const Conn, shape: u32) usize {
    const device = conn.cursor_device;
    if (device == 0) return 0;
    var count: usize = 0;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == device and item.view.opcode == op_set_shape and item.view.body.len >= 8) {
            const value = std.mem.readInt(u32, item.view.body[4..8], .little);
            if (value == shape) count += 1;
        }
        index = item.next;
    }
    return count;
}

fn sawShape(conn: *const Conn, shape: u32, serial: u32) bool {
    const device = conn.cursor_device;
    if (device == 0) return false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == device and item.view.opcode == op_set_shape and item.view.body.len >= 8) {
            const sent = std.mem.readInt(u32, item.view.body[0..4], .little);
            const value = std.mem.readInt(u32, item.view.body[4..8], .little);
            if (sent == serial and value == shape) return true;
        }
        index = item.next;
    }
    return false;
}

fn paneCount(conn: *const Conn) usize {
    const output = conn.adapter.output orelse return 0;
    var arranged = conn.adapter.session.arrange(output, std.testing.allocator) catch return 0;
    defer arranged.deinit();
    var count: usize = 0;
    var seen: [8]u32 = @splat(0);
    for (arranged.frames) |frame| {
        var known = false;
        for (seen[0..count]) |pane| if (pane == frame.pane) {
            known = true;
        };
        if (!known and count < seen.len) {
            seen[count] = frame.pane;
            count += 1;
        }
    }
    return count;
}

fn tabCount(conn: *const Conn) usize {
    const output = conn.adapter.output orelse return 0;
    var arranged = conn.adapter.session.arrange(output, std.testing.allocator) catch return 0;
    defer arranged.deinit();
    var count: usize = 0;
    for (arranged.frames) |frame| count += frame.tabs.len;
    return count;
}

fn pointerObject(conn: *const Conn) ?u32 {
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object > 3 and item.view.opcode == 0 and item.view.body.len == 4) {
            return std.mem.readInt(u32, item.view.body[0..4], .little);
        }
        index = item.next;
    }
    return null;
}

fn pointerEnter(out: *std.ArrayList(u8), pointer: u32, surface: u32, x: i32, y: i32) !void {
    const gpa = std.testing.allocator;
    const at = try server(out, gpa, pointer, 0);
    try putU32(out, gpa, 1);
    try putU32(out, gpa, surface);
    try putI32(out, gpa, x * 256);
    try putI32(out, gpa, y * 256);
    end(out, at);
}

fn pointerMotion(out: *std.ArrayList(u8), pointer: u32, x: i32, y: i32) !void {
    const gpa = std.testing.allocator;
    const at = try server(out, gpa, pointer, 2);
    try putU32(out, gpa, 1);
    try putI32(out, gpa, x * 256);
    try putI32(out, gpa, y * 256);
    end(out, at);
}

fn pointerLeave(out: *std.ArrayList(u8), pointer: u32, surface: u32) !void {
    const gpa = std.testing.allocator;
    const at = try server(out, gpa, pointer, 1);
    try putU32(out, gpa, 1);
    try putU32(out, gpa, surface);
    end(out, at);
}

fn pointerButton(out: *std.ArrayList(u8), pointer: u32, state: u32) !void {
    try pointerClick(out, pointer, 0x110, state);
}

fn pointerClick(out: *std.ArrayList(u8), pointer: u32, button: u32, state: u32) !void {
    const gpa = std.testing.allocator;
    const at = try server(out, gpa, pointer, 3);
    try putU32(out, gpa, 1);
    try putU32(out, gpa, 1);
    try putU32(out, gpa, button);
    try putU32(out, gpa, state);
    end(out, at);
}

fn oneWindow(out: *std.ArrayList(u8), id: u32, title: []const u8) !void {
    const gpa = std.testing.allocator;
    const window = try server(out, gpa, 4, op_window_event);
    try putU32(out, gpa, id);
    end(out, window);
    try titleOf(out, id, title);
}

fn titleOf(out: *std.ArrayList(u8), id: u32, title: []const u8) !void {
    const gpa = std.testing.allocator;
    const named = try server(out, gpa, id, 4);
    try putString(out, gpa, title);
    end(out, named);
}

fn acceptControl(listener: linux.fd_t) !linux.fd_t {
    const client = linux.accept4(listener, null, null, linux.SOCK.CLOEXEC);
    if (linux.errno(client) != .SUCCESS) return error.Socket;
    return @intCast(client);
}

fn readClosed(fd: linux.fd_t, gpa: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [256]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return error.Socket;
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return try out.toOwnedSlice(gpa);
}

fn readLine(fd: linux.fd_t, gpa: std.mem.Allocator) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    while (true) {
        var byte: [1]u8 = undefined;
        const n = linux.read(fd, &byte, 1);
        if (linux.errno(n) != .SUCCESS) return error.Socket;
        if (n == 0) break;
        try out.append(gpa, byte[0]);
        if (byte[0] == '\n') break;
    }
    return try out.toOwnedSlice(gpa);
}

fn controlRound(conn: *Conn, listener: linux.fd_t, runtime: []const u8, line: []const u8) ![]u8 {
    const client = try connectControl(runtime);
    defer _ = linux.close(client);
    try writeAll(client, line);
    const accepted = try acceptControl(listener);
    conn.hold_fd = null;
    try conn.readControl(accepted);
    if (conn.hold_fd == null) _ = linux.close(accepted);
    return try readClosed(client, conn.gpa);
}

test "a grant watch is bound to the focused app" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.adapter.push(.{ .output = .{ .id = 1, .width = 800, .height = 600 } });
    try conn.adapter.push(.{ .window = 10 });
    try conn.adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try conn.adapter.push(.{ .app_id = .{ .window = 10, .text = "app-a" } });
    try conn.adapter.push(.{ .window = 11 });
    try conn.adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try conn.adapter.push(.{ .app_id = .{ .window = 11, .text = "app-b" } });
    try conn.adapter.push(.manage_start);

    const runtime = "/tmp/river-panels-grant-sock";
    const made = linux.mkdir(runtime, 0o700);
    if (linux.errno(made) != .SUCCESS and linux.errno(made) != .EXIST) return error.Socket;
    defer {
        unlinkControl(runtime);
        _ = linux.rmdir(runtime);
    }
    const listener = try openControl(runtime);
    defer _ = linux.close(listener);
    var stx = std.mem.zeroes(linux.Statx);
    const statted = linux.statx(linux.AT.FDCWD, "/tmp/river-panels-grant-sock/river-panels.sock", 0, .{ .MODE = true }, &stx);
    if (linux.errno(statted) != .SUCCESS) return error.Socket;
    try std.testing.expectEqual(@as(u16, 0o600), stx.mode & 0o777);

    const focused = try controlRound(&conn, listener, runtime, "panel focus --name Firefox\n");
    defer conn.gpa.free(focused);
    try std.testing.expectEqualStrings("ok\n", focused);

    const watch_a = try connectControl(runtime);
    defer _ = linux.close(watch_a);
    try writeAll(watch_a, "grant watch\n");
    const server_a = try acceptControl(listener);
    conn.hold_fd = null;
    try conn.readControl(server_a);
    try std.testing.expect(conn.hold_fd != null);
    const opened = try readLine(watch_a, conn.gpa);
    defer conn.gpa.free(opened);
    try std.testing.expectEqualStrings("generation 0\n", opened);

    const asked = try controlRound(&conn, listener, runtime, "grant add --holder app-a --allow see --subject app-b\n");
    defer conn.gpa.free(asked);
    try std.testing.expectEqualStrings("asked\n", asked);
    const bumped = try readLine(watch_a, conn.gpa);
    defer conn.gpa.free(bumped);
    try std.testing.expectEqualStrings("generation 1\n", bumped);

    const shown = try controlRound(&conn, listener, runtime, "grant show\n");
    defer conn.gpa.free(shown);
    try std.testing.expect(std.mem.indexOf(u8, shown, "generation 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, shown, "pending app-a see app-b\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, shown, "1 app-a") == null);

    const away = try controlRound(&conn, listener, runtime, "panel focus --name Terminal\n");
    defer conn.gpa.free(away);
    const watch_b = try connectControl(runtime);
    defer _ = linux.close(watch_b);
    try writeAll(watch_b, "grant watch\n");
    const server_b = try acceptControl(listener);
    conn.hold_fd = null;
    try conn.readControl(server_b);
    const opened_b = try readLine(watch_b, conn.gpa);
    defer conn.gpa.free(opened_b);
    try std.testing.expectEqualStrings("generation 0\n", opened_b);

    const hidden = try controlRound(&conn, listener, runtime, "grant show\n");
    defer conn.gpa.free(hidden);
    try std.testing.expect(std.mem.indexOf(u8, hidden, "app-a") == null);

    const committed = try controlRound(&conn, listener, runtime, "grant confirm\n");
    defer conn.gpa.free(committed);
    try std.testing.expectEqualStrings("ok\n", committed);
    const moved = try readLine(watch_a, conn.gpa);
    defer conn.gpa.free(moved);
    try std.testing.expectEqualStrings("generation 2\n", moved);

    var quiet = linux.pollfd{ .fd = watch_b, .events = linux.POLL.IN, .revents = 0 };
    const polled = linux.poll(@ptrCast(&quiet), 1, 0);
    try std.testing.expect(linux.errno(polled) == .SUCCESS);
    try std.testing.expectEqual(@as(i16, 0), quiet.revents & linux.POLL.IN);
}

test "share-pick prints the offered output name" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    try conn.adapter.session.loadLock("/tmp/river-panels-share-wire/lock");
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 8);
    try putString(&bytes, std.testing.allocator, "wl_output");
    try putU32(&bytes, std.testing.allocator, 4);
    end(&bytes, global);
    const named = try server(&bytes, std.testing.allocator, 6, 4);
    try putString(&bytes, std.testing.allocator, "DP-1");
    end(&bytes, named);
    const output = try server(&bytes, std.testing.allocator, 4, op_output_event);
    try putU32(&bytes, std.testing.allocator, 20);
    end(&bytes, output);
    const link = try server(&bytes, std.testing.allocator, 20, 1);
    try putU32(&bytes, std.testing.allocator, 8);
    end(&bytes, link);
    const position = try server(&bytes, std.testing.allocator, 20, 2);
    try putI32(&bytes, std.testing.allocator, 800);
    try putI32(&bytes, std.testing.allocator, 0);
    end(&bytes, position);
    const dimensions = try server(&bytes, std.testing.allocator, 20, 3);
    try putI32(&bytes, std.testing.allocator, 1280);
    try putI32(&bytes, std.testing.allocator, 720);
    end(&bytes, dimensions);
    try oneWindow(&bytes, 10, "Firefox");
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try std.testing.expect(std.mem.indexOf(u8, conn.out.items, "screencopy") == null);
    try std.testing.expect(std.mem.indexOf(u8, conn.out.items, "wl_output") != null);

    const runtime = "/tmp/river-panels-share-sock";
    const made = linux.mkdir(runtime, 0o700);
    if (linux.errno(made) != .SUCCESS and linux.errno(made) != .EXIST) return error.Socket;
    defer {
        unlinkControl(runtime);
        _ = linux.rmdir(runtime);
        _ = linux.unlink("/tmp/river-panels-share-wire/lock");
    }
    const listener = try openControl(runtime);
    defer _ = linux.close(listener);

    const missing = try controlRound(&conn, listener, runtime, "session share show\n");
    defer conn.gpa.free(missing);
    try std.testing.expectEqualStrings("none\n", missing);
    try std.testing.expectError(error.NoOffer, pickOffer(std.testing.allocator, missing));

    const offered = try controlRound(&conn, listener, runtime, "session share --window Firefox\n");
    defer conn.gpa.free(offered);
    try std.testing.expectEqualStrings("ok\n", offered);
    const shown = try controlRound(&conn, listener, runtime, "session share show\n");
    defer conn.gpa.free(shown);
    try std.testing.expectEqualStrings("20 DP-1\n", shown);
    const line = try pickOffer(std.testing.allocator, shown);
    defer std.testing.allocator.free(line);
    try std.testing.expectEqualStrings("DP-1\n", line);
    try std.testing.expect(std.mem.indexOf(u8, line, " ") == null);
    try std.testing.expect(std.mem.indexOf(u8, shown, "1280") == null);

    const depth = conn.adapter.session.undoDepth();
    const undone = try controlRound(&conn, listener, runtime, "undo\n");
    defer conn.gpa.free(undone);
    try std.testing.expectEqualStrings("ok\n", undone);
    try std.testing.expect(conn.adapter.session.undoDepth() < depth);
    const held = try controlRound(&conn, listener, runtime, "session share show\n");
    defer conn.gpa.free(held);
    try std.testing.expectEqualStrings("20 DP-1\n", held);

    const locked_pw = try controlRound(&conn, listener, runtime, "session password --password river-panels-secret\n");
    defer conn.gpa.free(locked_pw);
    try std.testing.expectEqualStrings("ok\n", locked_pw);
    const locked = try controlRound(&conn, listener, runtime, "session lock\n");
    defer conn.gpa.free(locked);
    try std.testing.expectEqualStrings("ok\n", locked);
    const refused = try controlRound(&conn, listener, runtime, "session share show\n");
    defer conn.gpa.free(refused);
    try std.testing.expectEqualStrings("Locked\n", refused);
    try std.testing.expectError(error.NoOffer, pickOffer(std.testing.allocator, refused));
    const opened = try controlRound(&conn, listener, runtime, "session unlock --password river-panels-secret\n");
    defer conn.gpa.free(opened);
    try std.testing.expectEqualStrings("ok\n", opened);
    const back = try controlRound(&conn, listener, runtime, "session share show\n");
    defer conn.gpa.free(back);
    try std.testing.expectEqualStrings("20 DP-1\n", back);

    try std.testing.expectError(error.Socket, sharePick(std.testing.allocator, "/tmp/river-panels-share-absent"));
}

test "an icon label scales a png into a label-size square" {
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .change_label_mode = .icon });

    var spec = BarSpec{ .width = 800, .height = 28 };
    defer spec.slots.deinit(std.testing.allocator);
    spec.label_len = copyWord("icon", &spec.label);
    try spec.slots.append(std.testing.allocator, .{
        .x = 0,
        .y = 0,
        .width = 800,
        .height = 28,
        .selected = true,
    });
    spec.slots.items[0].name_len = copyWord("Firefox", &spec.slots.items[0].name);

    const plain = try paintSlots(std.testing.allocator, &spec, null, session.theme, null, &session);
    defer std.testing.allocator.free(plain);
    try std.testing.expectEqual(color_icon, plain[0]);

    try session.apply(.{ .set_icon_image = .{ .target = .focused, .path = "examples/tiny-icon.png" } });
    const painted = try paintSlots(std.testing.allocator, &spec, null, session.theme, null, &session);
    defer std.testing.allocator.free(painted);
    const side = session.theme.label_size;
    const origin_x: u32 = (800 - side) / 2;
    const origin_y: u32 = (28 - side) / 2;
    try std.testing.expectEqual(@as(u32, 7), side);
    try std.testing.expectEqual(@as(u32, 396), origin_x);
    try std.testing.expectEqual(@as(u32, 10), origin_y);
    try std.testing.expectEqual(@as(u32, 0xFFFF8000), painted[origin_y * 800 + origin_x]);
    try std.testing.expectEqual(@as(u32, 0xFF0080FF), painted[origin_y * 800 + origin_x + 4]);
    try std.testing.expectEqual(session.theme.selected, painted[origin_y * 800 + origin_x - 1]);
    try std.testing.expectEqual(session.theme.selected, painted[0]);

    try session.apply(.{ .set_icon_image = .{ .target = .focused, .path = null } });
    const cleared = try paintSlots(std.testing.allocator, &spec, null, session.theme, null, &session);
    defer std.testing.allocator.free(cleared);
    try std.testing.expectEqual(color_icon, cleared[0]);
    try std.testing.expectEqual(session.theme.selected, cleared[origin_y * 800 + origin_x]);
}

test "a rebound key is sent to the seat and a release does not repeat it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    const terminal = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(terminal).?);
    try std.testing.expect(sentBinding(&conn, 0, 0xff09, 8));

    var old_ids: [8]u32 = undefined;
    const old_len = conn.keys.items.len;
    for (conn.keys.items, 0..) |slot, index| old_ids[index] = slot.id;
    const mark = conn.out.items.len;
    var buf: [80]u8 = undefined;
    const action = try cli.parseLine("bind set --action panel-next --key a", &buf);
    var ignored: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer ignored.deinit();
    try layout.applyBinds(&conn.adapter.session, "/tmp/river-panels-seat-binds/binds", action.bind, &ignored.writer);
    try conn.rebindSeat();

    var destroyed: usize = 0;
    var index: usize = mark;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == 0 and item.view.body.len == 0) {
            for (old_ids[0..old_len]) |id| if (id == item.view.object) {
                destroyed += 1;
            };
        }
        index = item.next;
    }
    try std.testing.expectEqual(old_len, destroyed);
    try std.testing.expect(sentBinding(&conn, mark, 'a', 0));
    try std.testing.expect(!sentBinding(&conn, mark, 0xff09, 8));
    try std.testing.expect(sentBinding(&conn, mark, 0xff0d, 8));

    const bound = keyId(&conn, 'a', 0) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    const press = try server(&bytes, std.testing.allocator, bound, 0);
    end(&bytes, press);
    try conn.push(bytes.items);
    const firefox = conn.adapter.session.focusedId() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Firefox", conn.adapter.session.windowTitle(firefox).?);

    bytes.clearRetainingCapacity();
    const release = try server(&bytes, std.testing.allocator, bound, 1);
    end(&bytes, release);
    try conn.push(bytes.items);
    try std.testing.expectEqual(firefox, conn.adapter.session.focusedId().?);
}

test "a lock bind is not a seat key until it is set" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    _ = std.os.linux.unlink("/tmp/river-panels-lock-key/lock");
    try conn.adapter.session.loadLock("/tmp/river-panels-lock-key/lock");
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try std.testing.expect(!sentBinding(&conn, 0, 'l', 8));

    var buf: [80]u8 = undefined;
    const action = try cli.parseLine("bind set --action lock --key l --mod1", &buf);
    try std.testing.expectEqual(layout.BindAction.lock, action.bind.set.action);
    var ignored: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer ignored.deinit();
    const mark = conn.out.items.len;
    try layout.applyBinds(&conn.adapter.session, "/tmp/river-panels-lock-key/binds", action.bind, &ignored.writer);
    try conn.rebindSeat();
    try std.testing.expect(sentBinding(&conn, mark, 'l', 8));
    try std.testing.expect(sentBinding(&conn, mark, 0xff09, 8));

    const bound = keyId(&conn, 'l', 8) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    const early = try server(&bytes, std.testing.allocator, bound, 1);
    end(&bytes, early);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isLocked());

    bytes.clearRetainingCapacity();
    const refused = try server(&bytes, std.testing.allocator, bound, 0);
    end(&bytes, refused);
    try std.testing.expectError(error.NoPassphrase, conn.push(bytes.items));
    try std.testing.expect(!conn.adapter.session.isLocked());

    try conn.adapter.session.apply(.{ .set_passphrase = "river-panels-secret" });
    bytes.clearRetainingCapacity();
    const press = try server(&bytes, std.testing.allocator, bound, 0);
    end(&bytes, press);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isLocked());
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, bound, 0);
    end(&bytes, again);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isLocked());
    bytes.clearRetainingCapacity();
    const release = try server(&bytes, std.testing.allocator, bound, 1);
    end(&bytes, release);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isLocked());

    const cleared = conn.out.items.len;
    try layout.applyBinds(&conn.adapter.session, "/tmp/river-panels-lock-key/binds", .reset, &ignored.writer);
    try conn.rebindSeat();
    try std.testing.expect(!sentBinding(&conn, cleared, 'l', 8));
    try std.testing.expect(conn.adapter.session.binds.lock == null);
}

test "overview binds type-to-search keys and filters the query" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    try conn.push(bytes.items);
    try std.testing.expect(!sentBinding(&conn, 0, 't', 0));
    try std.testing.expect(keyId(&conn, 0xffeb, 0) != null);

    const super = keyId(&conn, 0xffeb, 0) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    const open = try server(&bytes, std.testing.allocator, super, 0);
    end(&bytes, open);
    const after_open = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, after_open);
    try conn.push(bytes.items);
    try std.testing.expect(conn.adapter.session.isOverviewOpen());
    try std.testing.expect(conn.overview_keys_bound);
    try std.testing.expect(keyId(&conn, 't', 0) != null);
    try std.testing.expect(keyId(&conn, chrome.Keysym.escape, 0) != null);

    const tee = keyId(&conn, 't', 0) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    const type_t = try server(&bytes, std.testing.allocator, tee, 0);
    end(&bytes, type_t);
    const after_t = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, after_t);
    try conn.push(bytes.items);
    try std.testing.expectEqualStrings("t", conn.adapter.session.overview.?.querySlice());

    const esc = keyId(&conn, chrome.Keysym.escape, 0) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    const close = try server(&bytes, std.testing.allocator, esc, 0);
    end(&bytes, close);
    const after_close = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, after_close);
    try conn.push(bytes.items);
    try std.testing.expect(!conn.adapter.session.isOverviewOpen());
    try std.testing.expect(!conn.overview_keys_bound);
    try std.testing.expect(keyId(&conn, 't', 0) == null);
}

test "pointer and keyboard activity reset the idle lock" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    _ = std.os.linux.unlink("/tmp/river-panels-idle-wire/idle");
    _ = std.os.linux.unlink("/tmp/river-panels-idle-wire/lock");
    try conn.adapter.session.loadLock("/tmp/river-panels-idle-wire/lock");
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    const seat_global = try server(&bytes, std.testing.allocator, 2, 0);
    try putU32(&bytes, std.testing.allocator, 5);
    try putString(&bytes, std.testing.allocator, "wl_seat");
    try putU32(&bytes, std.testing.allocator, 7);
    end(&bytes, seat_global);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    try conn.adapter.apply(.{ .set_passphrase = "river-panels-secret" });
    var ignored: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer ignored.deinit();
    try layout.applyIdle(&conn.adapter.session, "/tmp/river-panels-idle-wire/idle", .{ .seconds = 10 }, &ignored.writer);
    conn.adapter.session.setIdleClock(1000);
    conn.adapter.session.setIdleClock(1009);
    try std.testing.expect(!conn.adapter.session.isLocked());

    const pointer = pointerObject(&conn) orelse return error.TestExpectedEqual;
    bytes.clearRetainingCapacity();
    try pointerMotion(&bytes, pointer, 4, 4);
    try conn.push(bytes.items);
    conn.adapter.session.setIdleClock(1018);
    try std.testing.expect(!conn.adapter.session.isLocked());
    conn.adapter.session.setIdleClock(1019);
    try std.testing.expect(conn.adapter.session.isLocked());

    try conn.adapter.apply(.{ .unlock = "river-panels-secret" });
    conn.adapter.session.setIdleClock(1028);
    bytes.clearRetainingCapacity();
    try keyboardKey(&bytes, conn.keyboard, 30, 1);
    try conn.push(bytes.items);
    conn.adapter.session.setIdleClock(1037);
    try std.testing.expect(!conn.adapter.session.isLocked());
    conn.adapter.session.setIdleClock(1038);
    try std.testing.expect(conn.adapter.session.isLocked());

    const mark = conn.out.items.len;
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, again);
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    try std.testing.expect(sawSeat(conn.out.items[mark..], op_clear_focus, 0));
    try std.testing.expect(!sawWindowFocus(conn.out.items[mark..]));
    try std.testing.expect(lockCover(&conn, 800) != null);
}

test "an empty pane paints drop here and a window clears it" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), conn.drops.items.len);
    try std.testing.expectEqual(@as(usize, 0), bufferCount(&conn, 800, 572, 800 * 4));

    try conn.adapter.apply(.{ .split = .{ .toward = .right } });
    try conn.adapter.apply(.{ .set_theme = .{ .glyph = 0xFF0000FF, .glyph_selected = 0xFFFFFF00 } });
    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);

    try std.testing.expectEqual(@as(usize, 1), conn.drops.items.len);
    const drop = &conn.drops.items[0];
    try std.testing.expectEqual(@as(u32, 400), drop.width);
    try std.testing.expectEqual(@as(u32, 572), drop.height);
    try std.testing.expect(positioned(&conn, drop.node, 400, 28));
    try std.testing.expectEqual(@as(u32, 0), drop.pixels[0]);
    var drop_ink: usize = 0;
    for (drop.pixels) |pixel| {
        if (pixel == 0xFF0000FF) drop_ink += 1;
        try std.testing.expect(pixel != 0xFFFFFF00);
    }
    try std.testing.expect(drop_ink > 20);

    const shell = try chrome.writeShell(&conn.adapter.session, conn.adapter.output.?, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(shell);
    try std.testing.expect(std.mem.indexOf(u8, shell, "drop here") == null);
    try std.testing.expect(std.mem.indexOf(u8, shell, "tab 2") == null);

    const before = conn.adapter.session.windows.items.len;
    try conn.adapter.apply(.{ .new_window = .{ .title = "Terminal 2" } });
    try std.testing.expectEqual(before + 1, conn.adapter.session.windows.items.len);
    bytes.clearRetainingCapacity();
    const filled = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, filled);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), conn.drops.items.len);

    try conn.adapter.apply(.undo);
    const pane = conn.adapter.session.workspaces.items[conn.adapter.session.focused_workspace].focused_pane.?;
    if (conn.adapter.session.nodes.items[pane]) |*node| node.pane.collapsed = true;
    bytes.clearRetainingCapacity();
    const quiet = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, quiet);
    try conn.push(bytes.items);
    try std.testing.expectEqual(@as(usize, 0), conn.drops.items.len);
}

test "a removed output drops its bars" {
    var conn = try Conn.init(std.testing.allocator);
    defer conn.deinit();
    try conn.start();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    try globals(&bytes);
    try compositorGlobals(&bytes);
    try outputAndWindows(&bytes);
    const second = try server(&bytes, std.testing.allocator, 4, op_output_event);
    try putU32(&bytes, std.testing.allocator, 21);
    end(&bytes, second);
    const position = try server(&bytes, std.testing.allocator, 21, 2);
    try putI32(&bytes, std.testing.allocator, 800);
    try putI32(&bytes, std.testing.allocator, 0);
    end(&bytes, position);
    const dimensions = try server(&bytes, std.testing.allocator, 21, 3);
    try putI32(&bytes, std.testing.allocator, 1280);
    try putI32(&bytes, std.testing.allocator, 720);
    end(&bytes, dimensions);
    const manage = try server(&bytes, std.testing.allocator, 4, op_manage_start);
    end(&bytes, manage);
    const render = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, render);
    try conn.push(bytes.items);

    try conn.adapter.apply(.{ .move_to_output = .{ .target = .{ .title = "Terminal" }, .output = 21 } });
    bytes.clearRetainingCapacity();
    const drawn = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, drawn);
    try conn.push(bytes.items);
    try conn.adapter.session.shareOutput(21);
    try std.testing.expect(conn.bars.items.len >= 2);

    bytes.clearRetainingCapacity();
    const removed = try server(&bytes, std.testing.allocator, 21, 0);
    end(&bytes, removed);
    try conn.push(bytes.items);

    try std.testing.expectEqual(@as(usize, 1), conn.adapter.session.outputLen());
    try std.testing.expectEqual(@as(u32, 20), conn.adapter.session.outputInfo(0).id);
    try std.testing.expect(conn.adapter.session.share_output == null);
    try std.testing.expectEqual(@as(usize, 1), conn.outputs.items.len);
    try std.testing.expectEqual(@as(u32, 20), conn.outputs.items[0].id);
    for (conn.bars.items) |bar| try std.testing.expect(bar.output != 21);
    for (conn.drops.items) |drop| try std.testing.expect(drop.output != 21);
    for (conn.covers.items) |cover| try std.testing.expect(cover.output != 21);
    var destroyed = false;
    var index: usize = 0;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.object == 21 and item.view.opcode == 0) destroyed = true;
        index = item.next;
    }
    try std.testing.expect(destroyed);
    var arranged = try conn.adapter.session.arrangeOutput(20, std.testing.allocator);
    defer arranged.deinit();
    try std.testing.expectEqual(@as(usize, 2), arranged.placements.len);
    try std.testing.expectError(error.UnknownOutput, conn.adapter.session.arrangeOutput(21, std.testing.allocator));

    bytes.clearRetainingCapacity();
    const again = try server(&bytes, std.testing.allocator, 4, op_render_start);
    end(&bytes, again);
    try conn.push(bytes.items);
    for (conn.bars.items) |bar| try std.testing.expect(bar.output != 21);
    try std.testing.expect(conn.bars.items.len >= 1);
}

fn sentBinding(conn: *const Conn, from: usize, keysym: u32, modifiers: u32) bool {
    var index = from;
    while (nextMessage(conn.out.items, index)) |item| {
        if (item.view.opcode == op_get_xkb and item.view.body.len >= 16) {
            const sym = std.mem.readInt(u32, item.view.body[8..12], .little);
            const mods = std.mem.readInt(u32, item.view.body[12..16], .little);
            if (sym == keysym and mods == modifiers) return true;
        }
        index = item.next;
    }
    return false;
}

fn keyId(conn: *const Conn, keysym: u32, modifiers: u32) ?u32 {
    for (conn.keys.items) |slot| {
        if (slot.keysym == keysym and slot.modifiers == modifiers) return slot.id;
    }
    return null;
}
