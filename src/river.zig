//! Fixture adapter for river-window-management-v1.
//!
//! The compositor is a list of reports. The layout engine stays the source
//! of truth, and the adapter answers a manage or render sequence with the
//! proposals that protocol already has: content size, content position, and
//! hide or show. Nothing here opens a socket or a display.
//!
//! A live second copy of one window is not proposed. Pin is not protocol
//! state. A zero size is not used for a collapsed tiled window. A parent
//! announced after the window is already tiled is left as the layout has it.

const std = @import("std");
const layout = @import("layout.zig");

pub const Id = u32;

pub const Report = union(enum) {
    output: struct {
        id: Id,
        x: i32 = 0,
        y: i32 = 0,
        width: u32,
        height: u32,
    },
    window: Id,
    title: struct { window: Id, text: []const u8 },
    app_id: struct { window: Id, text: ?[]const u8 },
    parent: struct { window: Id, parent: ?Id },
    closed: Id,
    dimensions: struct { window: Id, width: u32, height: u32 },
    /// River `decoration_hint`. 0 = only CSD; see river_window_v1.decoration_hint.
    decoration_hint: struct { window: Id, hint: u32 },
    manage_start,
    render_start,
};

/// River decoration_hint: client only draws CSD; use_ssd has no effect.
const decoration_only_csd: u32 = 0;

const OutputView = struct {
    arranged: layout.Arrangement,
    x: i32,
    y: i32,
};

fn placedOn(views: []const OutputView, id: layout.WindowId) ?struct { placement: layout.Placement, x: i32, y: i32 } {
    for (views) |view| {
        if (view.arranged.placement(id)) |placement| {
            return .{ .placement = placement, .x = view.x, .y = view.y };
        }
    }
    return null;
}

const Tracked = struct {
    protocol: Id,
    layout_id: ?layout.WindowId = null,
    title: []u8,
    app_id: ?[]u8 = null,
    parent: ?Id = null,
    /// The layout already adopted this protocol parent. A later manage does not adopt it again.
    parent_linked: bool = false,
    admitted: bool = false,
    proposed_w: ?u32 = null,
    proposed_h: ?u32 = null,
    committed_w: ?u32 = null,
    committed_h: ?u32 = null,
    // One extra proposal after the client commits a different size.
    // A second mismatch is the size the client will keep.
    reproposed: bool = false,
    /// A content clip is currently applied. A later matching commit clears it.
    clipped: bool = false,
    /// Last clip box sent for this window. Re-sending the same box every
    /// render shifts the buffer and the float looks empty while it moves.
    clip_w: u32 = 0,
    clip_h: u32 = 0,
    /// Latest decoration_hint, if River sent one. Null until the first hint.
    decoration_hint: ?u32 = null,
    close_requested: bool = false,
};

pub const Adapter = struct {
    gpa: std.mem.Allocator,
    session: layout.Session,
    windows: std.ArrayList(Tracked) = .empty,
    output: ?layout.Rect = null,
    output_id: ?Id = null,
    origin_x: i32 = 0,
    origin_y: i32 = 0,
    text: std.ArrayList(u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Adapter {
        return .{
            .gpa = gpa,
            .session = try layout.Session.init(gpa),
        };
    }

    pub fn deinit(self: *Adapter) void {
        for (self.windows.items) |item| {
            self.gpa.free(item.title);
            if (item.app_id) |app| self.gpa.free(app);
        }
        self.windows.deinit(self.gpa);
        self.text.deinit(self.gpa);
        self.session.deinit();
    }

    pub fn proposals(self: *const Adapter) []const u8 {
        return self.text.items;
    }

    pub fn apply(self: *Adapter, command: layout.Command) !void {
        try self.session.apply(command);
    }

    /// Ask the window to close on the next manage sequence.
    /// A pinned window, or the parent of a pinned dialog, is refused here
    /// and no close request is queued.
    pub fn requestClose(self: *Adapter, window: Id) !void {
        const index = self.indexOf(window) orelse return error.UnknownWindow;
        const id = self.windows.items[index].layout_id orelse return error.UnknownWindow;
        if (try self.session.closeRefused(.{ .id = id })) return error.Pinned;
        self.windows.items[index].close_requested = true;
    }

    pub fn push(self: *Adapter, report: Report) !void {
        switch (report) {
            .output => |event| {
                try self.session.noteOutputAt(event.id, event.x, event.y, event.width, event.height);
                if (self.output_id == null or self.output_id.? == event.id) {
                    self.output_id = event.id;
                    self.origin_x = event.x;
                    self.origin_y = event.y;
                    self.output = .{
                        .x = 0,
                        .y = 0,
                        .width = event.width,
                        .height = event.height,
                    };
                }
            },
            .window => |id| {
                if (self.indexOf(id) != null) return;
                try self.windows.append(self.gpa, .{
                    .protocol = id,
                    .title = try self.gpa.dupe(u8, ""),
                });
            },
            .title => |event| {
                const index = self.indexOf(event.window) orelse return error.UnknownWindow;
                const copy = try self.gpa.dupe(u8, event.text);
                self.gpa.free(self.windows.items[index].title);
                self.windows.items[index].title = copy;
                if (self.windows.items[index].layout_id) |id| {
                    try self.session.apply(.{ .retitle = .{ .target = .{ .id = id }, .title = copy } });
                }
            },
            .app_id => |event| {
                const index = self.indexOf(event.window) orelse return error.UnknownWindow;
                if (self.windows.items[index].app_id) |old| self.gpa.free(old);
                if (event.text) |text| {
                    if (text.len == 0) {
                        self.windows.items[index].app_id = null;
                    } else {
                        self.windows.items[index].app_id = try self.gpa.dupe(u8, text);
                    }
                } else {
                    self.windows.items[index].app_id = null;
                }
                if (self.windows.items[index].layout_id) |id| {
                    try self.session.setAppId(id, self.windows.items[index].app_id);
                }
            },
            .parent => |event| {
                const index = self.indexOf(event.window) orelse return error.UnknownWindow;
                if (event.parent == null) {
                    if (!self.windows.items[index].admitted) self.windows.items[index].parent = null;
                    return;
                }
                if (self.windows.items[index].parent != event.parent) {
                    self.windows.items[index].parent = event.parent;
                    self.windows.items[index].parent_linked = false;
                }
                if (!self.windows.items[index].admitted) return;
                try self.linkParent(index);
            },
            .closed => |id| {
                const index = self.indexOf(id) orelse return;
                if (self.windows.items[index].layout_id) |layout_id| {
                    try self.session.release(.{ .id = layout_id });
                }
                self.gpa.free(self.windows.items[index].title);
                if (self.windows.items[index].app_id) |app| self.gpa.free(app);
                _ = self.windows.orderedRemove(index);
            },
            .dimensions => |event| {
                const index = self.indexOf(event.window) orelse return;
                self.windows.items[index].committed_w = event.width;
                self.windows.items[index].committed_h = event.height;
                if (self.windows.items[index].proposed_w == event.width and
                    self.windows.items[index].proposed_h == event.height)
                {
                    self.windows.items[index].reproposed = false;
                }
            },
            .decoration_hint => |event| {
                const index = self.indexOf(event.window) orelse return;
                self.windows.items[index].decoration_hint = event.hint;
            },
            .manage_start => try self.respond(true),
            .render_start => try self.respond(false),
        }
    }

    fn outputViews(self: *Adapter) ![]OutputView {
        if (self.session.outputLen() >= 2) {
            const views = try self.gpa.alloc(OutputView, self.session.outputLen());
            var filled: usize = 0;
            errdefer {
                for (views[0..filled]) |*view| view.arranged.deinit();
                self.gpa.free(views);
            }
            while (filled < views.len) : (filled += 1) {
                const info = self.session.outputInfo(filled);
                views[filled] = .{
                    .arranged = try self.session.arrangeOutput(info.id, self.gpa),
                    .x = info.x,
                    .y = info.y,
                };
            }
            return views;
        }
        const views = try self.gpa.alloc(OutputView, 1);
        errdefer self.gpa.free(views);
        var output = self.output orelse layout.default_output;
        if (self.session.outputLen() == 1) {
            const info = self.session.outputInfo(0);
            output.width = info.logicalWidth();
            output.height = info.logicalHeight();
        }
        views[0] = .{
            .arranged = try self.session.arrange(output, self.gpa),
            .x = self.origin_x,
            .y = self.origin_y,
        };
        return views;
    }

    fn respond(self: *Adapter, manage: bool) !void {
        self.text.clearRetainingCapacity();
        if (manage) try self.admit();

        const views = try self.outputViews();
        defer {
            for (views) |*view| view.arranged.deinit();
            self.gpa.free(views);
        }

        if (manage) try self.emitCloses();

        const order = try self.gpa.alloc(usize, self.windows.items.len);
        defer self.gpa.free(order);
        self.sortIndices(order);

        const focused = self.session.focusedId();
        var focus_protocol: ?Id = null;
        var fallback: ?Id = null;
        var fallback_z: u32 = 0;

        for (order) |index| {
            const layout_id = self.windows.items[index].layout_id orelse continue;
            const protocol = self.windows.items[index].protocol;
            const parent = self.windows.items[index].parent;
            const proposed_w = self.windows.items[index].proposed_w;
            const proposed_h = self.windows.items[index].proposed_h;
            const committed_w = self.windows.items[index].committed_w;
            const committed_h = self.windows.items[index].committed_h;
            const reproposed = self.windows.items[index].reproposed;
            const found = placedOn(views, layout_id);
            const placed = if (found) |item| item.placement else null;
            const tiled_collapse = if (placed) |p| p.collapsed and !p.floating else false;

            if (placed) |p| {
                if (!tiled_collapse and p.rect.width > 0 and p.rect.height > 0) {
                    // CSD-only clients paint a titleband into the content surface.
                    // Tuck that surface under our top shell bar so the opaque bar
                    // covers the band. SSD-capable clients keep the content box.
                    const box = self.csdCoverBox(views, layout_id, index, p) orelse p.rect;
                    const asked = proposed_w == box.width and proposed_h == box.height;
                    const committed_differs = committed_w != null and committed_h != null and
                        (committed_w != box.width or committed_h != box.height);
                    if (manage and !asked) {
                        try self.write("propose_dimensions {d} {d} {d}\n", .{ protocol, box.width, box.height });
                        self.windows.items[index].proposed_w = box.width;
                        self.windows.items[index].proposed_h = box.height;
                        self.windows.items[index].reproposed = false;
                    } else if (manage and committed_differs and !reproposed) {
                        try self.write("propose_dimensions {d} {d} {d}\n", .{ protocol, box.width, box.height });
                        self.windows.items[index].reproposed = true;
                    }
                    const origin_x = if (found) |item| item.x else 0;
                    const origin_y = if (found) |item| item.y else 0;
                    try self.write("set_position {d} {d} {d}\n", .{
                        protocol,
                        box.x + origin_x,
                        box.y + origin_y,
                    });
                    // The effective rect is the content box, or the CSD cover box
                    // when tucked under the bar. A float that commits a larger
                    // surface is clipped to that box. A tile is left alone. A
                    // matching surface is left alone. The same clip box is not
                    // sent again: re-clipping on every render shifts the buffer
                    // and the window looks empty while its bar moves.
                    if (!manage) {
                        try self.syncFloatClip(index, protocol, p.floating, box);
                    }
                }
            }

            const visible = if (placed) |p| p.visible and !tiled_collapse else false;
            try self.write("{s} {d}\n", .{ if (visible) "show" else "hide", protocol });
            // Our panel bar is the window bar. Always ask for server-side
            // decoration so decoration-aware clients drop their own CSD.
            // Tiled edges still keep the resize border off the slots and seam.
            if (manage) {
                if (placed) |p| {
                    try self.write("use_ssd {d}\n", .{protocol});
                    if (!p.floating) {
                        try self.write("set_tiled {d} 15\n", .{protocol});
                    }
                }
            }

            if (parent) |above| {
                const floats = if (placed) |p| p.floating else false;
                if (floats and self.indexOf(above) != null) {
                    try self.write("place_above {d} {d}\n", .{ protocol, above });
                }
            }
            // Keyboard focus follows the layout when that window is in this
            // arrangement. A window on another workspace is hidden, so focus
            // falls to a visible window here.
            if (focused == layout_id and placed != null) focus_protocol = protocol;
            if (visible) {
                const depth = if (placed) |p| p.z else 0;
                if (fallback == null or depth >= fallback_z) {
                    fallback = protocol;
                    fallback_z = depth;
                }
            }
        }
        // A flyout hangs over the pane. A float stays above that.
        for (order) |index| {
            const layout_id = self.windows.items[index].layout_id orelse continue;
            const placed = if (placedOn(views, layout_id)) |item| item.placement else continue;
            if (!placed.visible or placed.floating or placed.z == 0) continue;
            try self.write("place_top {d}\n", .{self.windows.items[index].protocol});
        }
        for (order) |index| {
            if (self.windows.items[index].parent != null) continue;
            const layout_id = self.windows.items[index].layout_id orelse continue;
            const placed = if (placedOn(views, layout_id)) |item| item.placement else continue;
            if (!placed.visible or !placed.floating) continue;
            try self.write("place_top {d}\n", .{self.windows.items[index].protocol});
        }
        if (focus_protocol == null) focus_protocol = fallback;

        if (manage) {
            // Lock and overview both steal typing from clients.
            if (self.session.isLocked() or self.session.isOverviewOpen()) {
                try self.write("clear_focus\n", .{});
            } else if (focus_protocol) |id| try self.write("focus {d}\n", .{id});
            try self.write("manage_finish\n", .{});
        } else {
            try self.write("render_finish\n", .{});
        }
    }

    fn emitCloses(self: *Adapter) !void {
        var index: usize = 0;
        while (index < self.windows.items.len) : (index += 1) {
            if (!self.windows.items[index].close_requested) continue;
            const layout_id = self.windows.items[index].layout_id orelse continue;
            // Layout may already have erased the window (close_pane). Still tell
            // River to close the client; pin only blocks while the window exists.
            const refused = self.session.closeRefused(.{ .id = layout_id }) catch false;
            if (refused) {
                self.windows.items[index].close_requested = false;
                continue;
            }
            try self.write("close {d}\n", .{self.windows.items[index].protocol});
            self.windows.items[index].close_requested = false;
        }
    }

    fn admit(self: *Adapter) !void {
        while (true) {
            var admitted: usize = 0;
            var index: usize = 0;
            while (index < self.windows.items.len) : (index += 1) {
                if (self.windows.items[index].admitted) continue;
                var parent_id: ?layout.WindowId = null;
                if (self.windows.items[index].parent) |protocol| {
                    const parent_index = self.indexOf(protocol) orelse continue;
                    if (!self.windows.items[parent_index].admitted) continue;
                    parent_id = self.windows.items[parent_index].layout_id;
                }
                const owned = self.windows.items[index].title;
                var fallback: []u8 = &.{};
                const title: []const u8 = if (owned.len > 0) owned else blk: {
                    fallback = try std.fmt.allocPrint(self.gpa, "window {d}", .{self.windows.items[index].protocol});
                    break :blk fallback;
                };
                defer if (fallback.len > 0) self.gpa.free(fallback);
                try self.session.apply(.{ .new_window = .{
                    .title = title,
                    .app_id = self.windows.items[index].app_id,
                    .parent = if (parent_id) |id| layout.Target{ .id = id } else null,
                } });
                self.windows.items[index].layout_id = self.session.next_window_id - 1;
                self.windows.items[index].admitted = true;
                self.windows.items[index].parent_linked = parent_id != null;
                admitted += 1;
            }
            if (admitted == 0) break;
        }
        var link: usize = 0;
        while (link < self.windows.items.len) : (link += 1) {
            try self.linkParent(link);
        }
    }

    /// Clip an oversized float once. Clear the clip when the surface matches
    /// or the window is no longer floating. The same box is not resent.
    /// `box` is the effective placed rect (content, or CSD cover when tucked).
    fn syncFloatClip(self: *Adapter, index: usize, protocol: Id, floating: bool, box: layout.Rect) !void {
        const committed_w = self.windows.items[index].committed_w;
        const committed_h = self.windows.items[index].committed_h;
        const larger = floating and committed_w != null and committed_h != null and
            (committed_w.? > box.width or committed_h.? > box.height);
        if (larger) {
            const want_w = box.width;
            const want_h = box.height;
            const same = self.windows.items[index].clipped and
                self.windows.items[index].clip_w == want_w and
                self.windows.items[index].clip_h == want_h;
            if (same) return;
            try self.write("set_content_clip_box {d} 0 0 {d} {d}\n", .{ protocol, want_w, want_h });
            self.windows.items[index].clipped = true;
            self.windows.items[index].clip_w = want_w;
            self.windows.items[index].clip_h = want_h;
            return;
        }
        if (!self.windows.items[index].clipped) return;
        try self.write("set_content_clip_box {d} 0 0 0 0\n", .{protocol});
        self.windows.items[index].clipped = false;
        self.windows.items[index].clip_w = 0;
        self.windows.items[index].clip_h = 0;
    }

    /// True when River says this window only supports CSD (use_ssd is a no-op),
    /// or when app_id is a known stubborn client (weston-terminal).
    fn needsCsdCover(self: *const Adapter, index: usize) bool {
        if (self.windows.items[index].decoration_hint) |hint| {
            return hint == decoration_only_csd;
        }
        const app = self.windows.items[index].app_id orelse return false;
        return std.mem.eql(u8, app, "weston-terminal") or
            std.mem.eql(u8, app, "org.freedesktop.weston.wayland-terminal");
    }

    /// Expand the content box up under a top shell bar so our opaque bar covers
    /// the client titleband. Returns null when there is no top bar to tuck into
    /// or the window does not need cover.
    fn csdCoverBox(
        self: *const Adapter,
        views: []const OutputView,
        layout_id: layout.WindowId,
        index: usize,
        placed: layout.Placement,
    ) ?layout.Rect {
        if (!self.needsCsdCover(index)) return null;
        const content = placed.rect;
        for (views) |view| {
            for (view.arranged.frames) |frame| {
                var on_frame = false;
                for (frame.tabs) |tab| {
                    if (tab == layout_id) {
                        on_frame = true;
                        break;
                    }
                }
                if (!on_frame) continue;
                // Client CSD sits on the top of the surface. Only a top shell
                // bar can cover it without inventing an overlay strip.
                if (frame.edge != .top) return null;
                if (frame.bar.height == 0) return null;
                const thick = frame.bar.height;
                if (content.height > std.math.maxInt(u32) - thick) return null;
                return .{
                    .x = content.x,
                    .y = content.y - @as(i32, @intCast(thick)),
                    .width = content.width,
                    .height = content.height + thick,
                };
            }
        }
        return null;
    }

    /// A parent event can arrive before that parent is admitted. Remember it
    /// and float the window once the parent is a real window, so a gtk dialog
    /// does not stay tiled beside its parent.
    fn linkParent(self: *Adapter, index: usize) !void {
        if (self.windows.items[index].parent_linked) return;
        if (!self.windows.items[index].admitted) return;
        const layout_id = self.windows.items[index].layout_id orelse return;
        const protocol_parent = self.windows.items[index].parent orelse return;
        const parent_index = self.indexOf(protocol_parent) orelse return;
        if (!self.windows.items[parent_index].admitted) return;
        const parent_layout = self.windows.items[parent_index].layout_id orelse return;
        if (parent_layout == layout_id) return;
        try self.session.apply(.{ .reparent = .{
            .target = .{ .id = layout_id },
            .parent = parent_layout,
        } });
        self.windows.items[index].parent_linked = true;
    }

    fn sortIndices(self: *const Adapter, order: []usize) void {
        for (order, 0..) |*slot, index| slot.* = index;
        var index: usize = 1;
        while (index < order.len) : (index += 1) {
            var cursor = index;
            while (cursor > 0 and self.windows.items[order[cursor - 1]].protocol > self.windows.items[order[cursor]].protocol) : (cursor -= 1) {
                std.mem.swap(usize, &order[cursor - 1], &order[cursor]);
            }
        }
    }

    fn indexOf(self: *const Adapter, id: Id) ?usize {
        for (self.windows.items, 0..) |item, index| {
            if (item.protocol == id) return index;
        }
        return null;
    }

    fn write(self: *Adapter, comptime fmt: []const u8, args: anytype) !void {
        var buf: [96]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, fmt, args) catch return error.OutOfMemory;
        try self.text.appendSlice(self.gpa, line);
    }
};

const screen = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

fn fresh() !Adapter {
    return Adapter.init(std.testing.allocator);
}

fn expectHas(text: []const u8, needle: []const u8) !void {
    try std.testing.expect(std.mem.indexOf(u8, text, needle) != null);
}

fn expectMissing(text: []const u8, needle: []const u8) !void {
    try std.testing.expect(std.mem.indexOf(u8, text, needle) == null);
}

fn twoTabs(adapter: *Adapter) !void {
    try adapter.push(.{ .output = .{ .id = 1, .width = screen.width, .height = screen.height } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try adapter.push(.manage_start);
}

test "two tabs propose the content size and hide the one that is not selected" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try std.testing.expectEqualStrings(
        \\propose_dimensions 10 800 572
        \\set_position 10 0 28
        \\hide 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\propose_dimensions 11 800 572
        \\set_position 11 0 28
        \\show 11
        \\use_ssd 11
        \\set_tiled 11 15
        \\focus 11
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a tiled window is not given a resize edge" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try expectHas(adapter.proposals(), "use_ssd 10\n");
    try expectHas(adapter.proposals(), "set_tiled 10 15\n");
    try expectHas(adapter.proposals(), "use_ssd 11\n");
    try expectHas(adapter.proposals(), "set_tiled 11 15\n");
    try expectMissing(adapter.proposals(), "set_borders");

    try adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    try adapter.push(.manage_start);
    const floated = adapter.proposals();
    // Floats still request SSD so the client drops CSD under our float bar.
    try std.testing.expect(std.mem.indexOf(u8, floated, "use_ssd 11\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, floated, "set_tiled 11 ") == null);
    try std.testing.expect(std.mem.indexOf(u8, floated, "use_ssd 10\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, floated, "set_tiled 10 15\n") != null);
}

test "a later size of the same output changes the content size" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = 1024, .height = 768 } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "notes" } });
    try adapter.push(.manage_start);
    try adapter.push(.{ .output = .{ .id = 1, .width = 1280, .height = 720 } });
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 10 1280 692\n");
    try adapter.push(.{ .output = .{ .id = 2, .width = 400, .height = 300 } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "400");
    try std.testing.expectEqual(@as(u32, 1280), adapter.output.?.width);
    try std.testing.expectEqual(@as(u32, 720), adapter.output.?.height);
}

test "positions are added to the output origin" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .x = 100, .y = 40, .width = 800, .height = 600 } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\propose_dimensions 10 800 572
        \\set_position 10 100 68
        \\show 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\focus 10
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a dialog floats over its parent" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = 800, .height = 600 } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.manage_start);
    try adapter.push(.{ .window = 12 });
    try adapter.push(.{ .title = .{ .window = 12, .text = "Save" } });
    try adapter.push(.{ .parent = .{ .window = 12, .parent = 10 } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\set_position 10 0 28
        \\show 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\propose_dimensions 12 400 300
        \\set_position 12 200 164
        \\show 12
        \\use_ssd 12
        \\place_above 12 10
        \\focus 12
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a floated window is placed above the tiled windows" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\set_position 10 0 28
        \\show 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\propose_dimensions 11 480 292
        \\set_position 11 80 88
        \\show 11
        \\use_ssd 11
        \\place_top 11
        \\focus 11
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a maximized tiled window is raised above the split" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = screen.width, .height = screen.height } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.manage_start);
    try adapter.apply(.{ .set_new_window_rule = .split });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try adapter.push(.manage_start);
    try adapter.apply(.{ .maximize = .{ .title = "Terminal" } });
    try adapter.push(.manage_start);
    const text = adapter.proposals();
    try expectHas(text, "show 11\n");
    try expectHas(text, "hide 10\n");
    try expectHas(text, "place_top 11\n");
    try expectHas(text, "set_position 11 0 28\n");
    try expectHas(text, "propose_dimensions 11 800 572\n");
}

test "a CSD-only tile tucks under the top shell bar" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = screen.width, .height = screen.height } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try adapter.push(.{ .decoration_hint = .{ .window = 11, .hint = decoration_only_csd } });
    try adapter.push(.manage_start);
    // Content was 800x572 at y=28; tuck adds the 28px bar strip at y=0.
    try expectHas(adapter.proposals(), "propose_dimensions 11 800 600\n");
    try expectHas(adapter.proposals(), "set_position 11 0 0\n");
    // SSD-capable sibling stays on the content box.
    try expectHas(adapter.proposals(), "propose_dimensions 10 800 572\n");
    try expectHas(adapter.proposals(), "set_position 10 0 28\n");
    try expectHas(adapter.proposals(), "use_ssd 11\n");
}

test "a CSD-only float tucks under its top bar" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    try adapter.push(.{ .decoration_hint = .{ .window = 11, .hint = decoration_only_csd } });
    try adapter.push(.manage_start);
    // Float content is 480x292 at (80,88); tuck back to outer 480x320 at (80,60).
    try expectHas(adapter.proposals(), "propose_dimensions 11 480 320\n");
    try expectHas(adapter.proposals(), "set_position 11 80 60\n");
}

test "weston-terminal app_id tucks without a decoration hint" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = screen.width, .height = screen.height } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try adapter.push(.{ .app_id = .{ .window = 11, .text = "weston-terminal" } });
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 11 800 600\n");
    try expectHas(adapter.proposals(), "set_position 11 0 0\n");
    try expectHas(adapter.proposals(), "set_position 10 0 28\n");
}

test "a larger float is clipped to the content box and a matching tile is not" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .place = .{
        .target = .{ .title = "Terminal" },
        .rect = .{ .x = 80, .y = 60, .width = 480, .height = 320 },
    } });
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 11 480 292\n");
    try expectHas(adapter.proposals(), "set_position 11 80 88\n");

    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 600, .height = 400 } });
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 11 480 292\n");
    try expectMissing(adapter.proposals(), "set_content_clip_box");

    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 600, .height = 400 } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "propose_dimensions");

    try adapter.push(.{ .dimensions = .{ .window = 10, .width = 800, .height = 572 } });
    try adapter.push(.render_start);
    try expectHas(adapter.proposals(), "set_content_clip_box 11 0 0 480 292\n");
    try expectMissing(adapter.proposals(), "set_content_clip_box 10");
    try expectMissing(adapter.proposals(), "propose_dimensions");
    try expectHas(adapter.proposals(), "set_position 10 0 28\n");

    // A second render keeps the same clip. Re-sending it empties the float.
    try adapter.push(.render_start);
    try expectMissing(adapter.proposals(), "set_content_clip_box");
    try expectHas(adapter.proposals(), "set_position 11 80 88\n");

    // A drag moves the client under the bar without touching the clip again.
    adapter.session.movePlace(adapter.session.findTitle("Terminal").?, .{
        .x = 120,
        .y = 90,
        .width = 480,
        .height = 320,
    });
    try adapter.push(.render_start);
    try expectMissing(adapter.proposals(), "set_content_clip_box");
    try expectHas(adapter.proposals(), "set_position 11 120 118\n");

    // Docking clears the leftover clip so a tiled surface is not cut.
    try adapter.apply(.{ .move_to_pane = .{
        .target = .{ .title = "Terminal" },
        .at = .{ .title = "Firefox" },
    } });
    try adapter.push(.render_start);
    try expectHas(adapter.proposals(), "set_content_clip_box 11 0 0 0 0\n");
}

test "a flyout is shown over the other tab and is not a second window" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .flyout = .{ .title = "Firefox" } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\propose_dimensions 10 400 286
        \\set_position 10 0 28
        \\show 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\set_position 11 0 28
        \\show 11
        \\use_ssd 11
        \\set_tiled 11 15
        \\place_top 10
        \\focus 10
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a window on another workspace is hidden" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .move_to_workspace = .{ .target = .{ .title = "Terminal" }, .workspace = 2 } });
    try adapter.apply(.{ .focus_workspace = 1 });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\set_position 10 0 28
        \\show 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\hide 11
        \\focus 10
        \\manage_finish
        \\
    , adapter.proposals());
}

test "a collapsed tiled window is hidden and is not given a zero size" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .collapse = .{ .title = "Terminal" } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\hide 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\hide 11
        \\use_ssd 11
        \\set_tiled 11 15
        \\focus 11
        \\manage_finish
        \\
    , adapter.proposals());
    try expectMissing(adapter.proposals(), "propose_dimensions");
    try expectMissing(adapter.proposals(), " 0 0");
}

test "a render sequence repeats position and visibility and does not propose a size" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 800, .height = 560 } });
    try adapter.push(.render_start);
    try std.testing.expectEqualStrings(
        \\set_position 10 0 28
        \\hide 10
        \\set_position 11 0 28
        \\show 11
        \\render_finish
        \\
    , adapter.proposals());
}

test "a committed size that misses the layout is proposed once more" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 700, .height = 500 } });
    try adapter.push(.manage_start);
    try std.testing.expectEqualStrings(
        \\set_position 10 0 28
        \\hide 10
        \\use_ssd 10
        \\set_tiled 10 15
        \\propose_dimensions 11 800 572
        \\set_position 11 0 28
        \\show 11
        \\use_ssd 11
        \\set_tiled 11 15
        \\focus 11
        \\manage_finish
        \\
    , adapter.proposals());

    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 700, .height = 500 } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "propose_dimensions");
}

test "a committed size that matches the layout is not proposed again" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.push(.{ .dimensions = .{ .window = 11, .width = 800, .height = 572 } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "propose_dimensions");
}

test "a parent announced after the window is tiled adopts it as a dialog" {
    const chrome = @import("chrome.zig");
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    const depth = adapter.session.undoDepth();

    try adapter.push(.{ .parent = .{ .window = 11, .parent = null } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "place_above");
    try expectMissing(adapter.proposals(), "400 300");
    try expectHas(adapter.proposals(), "set_position 11 0 28\n");
    try expectHas(adapter.proposals(), "set_tiled 11 15\n");
    try std.testing.expectEqual(depth, adapter.session.undoDepth());

    try adapter.push(.{ .parent = .{ .window = 11, .parent = 99 } });
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "place_above");
    try expectHas(adapter.proposals(), "set_tiled 11 15\n");
    try std.testing.expectEqual(depth, adapter.session.undoDepth());

    try adapter.push(.{ .parent = .{ .window = 11, .parent = 10 } });
    try std.testing.expectEqual(depth + 1, adapter.session.undoDepth());
    try adapter.push(.{ .parent = .{ .window = 11, .parent = 10 } });
    try std.testing.expectEqual(depth + 1, adapter.session.undoDepth());
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 11 400 300\n");
    try expectHas(adapter.proposals(), "set_position 11 200 164\n");
    try expectHas(adapter.proposals(), "show 11\n");
    try expectHas(adapter.proposals(), "place_above 11 10\n");
    try expectHas(adapter.proposals(), "use_ssd 11\n");
    try expectMissing(adapter.proposals(), "set_tiled 11 15\n");
    try expectHas(adapter.proposals(), "set_position 10 0 28\n");
    try expectHas(adapter.proposals(), "focus 11\n");

    const floated = try chrome.writeOutputShell(&adapter.session, 1, std.testing.allocator);
    defer std.testing.allocator.free(floated);
    try std.testing.expect(std.mem.indexOf(u8, floated, "Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, floated, "Terminal") == null);

    try adapter.push(.{ .parent = .{ .window = 11, .parent = null } });
    try std.testing.expectEqual(depth + 1, adapter.session.undoDepth());
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "place_above 11 10\n");

    try adapter.apply(.undo);
    try std.testing.expectEqual(depth, adapter.session.undoDepth());
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "place_above");
    try expectMissing(adapter.proposals(), "400 300");
    try expectHas(adapter.proposals(), "set_position 11 0 28\n");
    try expectHas(adapter.proposals(), "set_tiled 11 15\n");
    try expectHas(adapter.proposals(), "use_ssd 11\n");
    const restored = try chrome.writeOutputShell(&adapter.session, 1, std.testing.allocator);
    defer std.testing.allocator.free(restored);
    try std.testing.expect(std.mem.indexOf(u8, restored, "Terminal") != null);
    try std.testing.expect(adapter.session.findTitle("Terminal") != null);
}

test "a dialog whose parent is not admitted yet does not stay a peer tab" {
    const chrome = @import("chrome.zig");
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = 800, .height = 600 } });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Application Class" } });
    try adapter.push(.manage_start);
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Application Class" } });
    try adapter.push(.{ .parent = .{ .window = 11, .parent = 10 } });
    try adapter.push(.manage_start);

    try expectHas(adapter.proposals(), "place_above 11 10\n");
    try expectHas(adapter.proposals(), "propose_dimensions 11 400 300\n");
    try expectMissing(adapter.proposals(), "set_tiled 11 15\n");
    const text = try chrome.writeOutputShell(&adapter.session, 1, std.testing.allocator);
    defer std.testing.allocator.free(text);
    const once = std.mem.indexOf(u8, text, "Application Class") orelse return error.TestExpectedEqual;
    try std.testing.expect(std.mem.indexOfPos(u8, text, once + "Application Class".len, "Application Class") == null);
}

test "a late parent puts the dialog on the parent's output" {
    const chrome = @import("chrome.zig");
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = 800, .height = 600 } });
    try adapter.push(.{ .output = .{ .id = 2, .x = 800, .y = 0, .width = 1280, .height = 720 } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.{ .window = 11 });
    try adapter.push(.{ .title = .{ .window = 11, .text = "Terminal" } });
    try adapter.push(.manage_start);
    try adapter.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    const depth = adapter.session.undoDepth();

    try adapter.push(.{ .parent = .{ .window = 11, .parent = 10 } });
    try std.testing.expectEqual(depth + 1, adapter.session.undoDepth());
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "propose_dimensions 11 400 300\n");
    try expectHas(adapter.proposals(), "set_position 11 1240 224\n");
    try expectHas(adapter.proposals(), "place_above 11 10\n");
    try expectHas(adapter.proposals(), "set_position 10 800 28\n");
    try expectMissing(adapter.proposals(), "set_tiled 11 15\n");
    try expectHas(adapter.proposals(), "use_ssd 11\n");

    const home = try chrome.writeOutputShell(&adapter.session, 1, std.testing.allocator);
    defer std.testing.allocator.free(home);
    try std.testing.expectEqualStrings("", home);
    const over = try chrome.writeOutputShell(&adapter.session, 2, std.testing.allocator);
    defer std.testing.allocator.free(over);
    try std.testing.expect(std.mem.indexOf(u8, over, "Firefox") != null);
    try std.testing.expect(std.mem.indexOf(u8, over, "Terminal") == null);

    try adapter.apply(.undo);
    try std.testing.expectEqual(depth, adapter.session.undoDepth());
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "place_above");
    try expectMissing(adapter.proposals(), "400 300");
    try expectHas(adapter.proposals(), "set_position 11 0 28\n");
    try expectHas(adapter.proposals(), "set_tiled 11 15\n");
    try expectHas(adapter.proposals(), "set_position 10 800 28\n");
    const back = try chrome.writeOutputShell(&adapter.session, 1, std.testing.allocator);
    defer std.testing.allocator.free(back);
    try std.testing.expect(std.mem.indexOf(u8, back, "Terminal") != null);
    const stayed = try chrome.writeOutputShell(&adapter.session, 2, std.testing.allocator);
    defer std.testing.allocator.free(stayed);
    try std.testing.expect(std.mem.indexOf(u8, stayed, "Firefox") != null);
}

test "pinned close is refused and emits no close request" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .pin = .{ .title = "Terminal" } });
    try std.testing.expectError(error.Pinned, adapter.requestClose(11));
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "close ");
    try std.testing.expect(adapter.session.findTitle("Terminal") != null);
}

test "a pinned dialog refuses close of itself and of its parent" {
    var adapter = try fresh();
    defer adapter.deinit();
    try adapter.push(.{ .output = .{ .id = 1, .width = 800, .height = 600 } });
    try adapter.push(.{ .window = 10 });
    try adapter.push(.{ .title = .{ .window = 10, .text = "Firefox" } });
    try adapter.push(.{ .window = 12 });
    try adapter.push(.{ .title = .{ .window = 12, .text = "Save" } });
    try adapter.push(.{ .parent = .{ .window = 12, .parent = 10 } });
    try adapter.push(.manage_start);
    try adapter.apply(.{ .pin = .{ .title = "Save" } });
    try std.testing.expectError(error.Pinned, adapter.requestClose(12));
    try std.testing.expectError(error.Pinned, adapter.requestClose(10));
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), "close ");
    try std.testing.expect(adapter.session.findTitle("Save") != null);
    try std.testing.expect(adapter.session.findTitle("Firefox") != null);
}

test "an unpinned close is proposed and the window stays until the compositor closes it" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.requestClose(10);
    try adapter.push(.manage_start);
    try expectHas(adapter.proposals(), "close 10\n");
    try std.testing.expect(adapter.session.findTitle("Firefox") != null);
    try adapter.push(.{ .closed = 10 });
    try std.testing.expect(adapter.session.findTitle("Firefox") == null);
    try adapter.push(.manage_start);
    try expectMissing(adapter.proposals(), " 10");
}

test "a pinned window leaves the layout when the compositor reports it closed" {
    var adapter = try fresh();
    defer adapter.deinit();
    try twoTabs(&adapter);
    try adapter.apply(.{ .pin = .{ .title = "Terminal" } });
    try adapter.push(.{ .closed = 11 });
    try std.testing.expect(adapter.session.findTitle("Terminal") == null);
}

test "closing an unknown window is an error" {
    var adapter = try fresh();
    defer adapter.deinit();
    try std.testing.expectError(error.UnknownWindow, adapter.requestClose(99));
}
