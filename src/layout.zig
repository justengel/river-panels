//! Layout tree for a River window manager.
//!
//! Panes, tabs, and floats are plain data. Nothing in this file is a Wayland
//! type: a later `river-window-management-v1` client can turn `Placement`
//! into a size and a position. Dialogs ignore the new-window rule and float
//! over their parent. `place` on a tiled window is a drag-out: the window
//! leaves its pane and floats at the given rectangle. Hidden tabs still
//! receive the content size, so the window manager can propose it and then
//! hide them. A pinned window, or a pinned dialog of that window, refuses
//! to close, and that refusal is not an undo entry.

const std = @import("std");

pub const WindowId = u64;
pub const NodeId = u32;
pub const WorkspaceId = u32;

pub const bar_thickness: u32 = 28;
pub const max_undo: usize = 64;

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

pub const default_output = Rect{ .x = 0, .y = 0, .width = 1920, .height = 1080 };

pub const TabEdge = enum { top, bottom, left, right };
pub const LabelMode = enum { icon, name, vertical_text };
pub const NameOrientation = enum { horizontal, vertical };
pub const NewWindowRule = enum { tab, split, float };
pub const SplitToward = enum { left, right, above, below };
pub const SplitAxis = enum { horizontal, vertical };

pub const Target = union(enum) {
    focused,
    id: WindowId,
    title: []const u8,
};

pub const Command = union(enum) {
    new_window: struct {
        title: []const u8,
        icon: ?[]const u8 = null,
        parent: ?Target = null,
    },
    close: Target,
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
    split: struct {
        toward: SplitToward,
        ratio_bps: u16 = 5000,
    },
    change_edge: TabEdge,
    change_label_mode: LabelMode,
    change_name_orientation: NameOrientation,
    set_new_window_rule: NewWindowRule,
    move_to_workspace: struct {
        target: Target,
        workspace: WorkspaceId,
    },
    focus: Target,
    /// Zero-based index in the focused pane.
    select_tab: usize,
    undo,
};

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

const Window = struct {
    id: WindowId,
    title: []u8,
    icon: []u8,
    pinned: bool,
    collapsed: bool,
    parent: ?WindowId,
    floating: bool,
    pane: ?NodeId,
    place: ?Rect,
    workspace: WorkspaceId,
};

const Pane = struct {
    edge: TabEdge = .top,
    label_mode: LabelMode = .name,
    name_orientation: NameOrientation = .horizontal,
    collapsed: bool = false,
    tabs: std.ArrayList(WindowId) = .empty,
    selected: u32 = 0,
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

const Snapshot = struct {
    windows: std.ArrayList(Window),
    nodes: std.ArrayList(?Node),
    workspaces: std.ArrayList(Workspace),
    focused_workspace: usize,
    next_window_id: WindowId,
    rule: NewWindowRule,
    split_toward: SplitToward,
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
    focused_workspace: usize = 0,
    next_window_id: WindowId = 1,
    rule: NewWindowRule = .tab,
    split_toward: SplitToward = .right,
    undo_stack: std.ArrayList(Snapshot) = .empty,

    pub fn init(gpa: std.mem.Allocator) error{OutOfMemory}!Session {
        var self = Session{ .gpa = gpa };
        try self.nodes.append(gpa, null);
        errdefer self.nodes.deinit(gpa);
        try self.workspaces.append(gpa, .{ .id = 1 });
        return self;
    }

    pub fn deinit(self: *Session) void {
        self.freeWindowList(&self.windows);
        self.freeNodeList(&self.nodes);
        self.workspaces.deinit(self.gpa);
        for (self.undo_stack.items) |*snap| self.destroySnapshot(snap);
        self.undo_stack.deinit(self.gpa);
    }

    pub fn undoDepth(self: *const Session) usize {
        return self.undo_stack.items.len;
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
        if (cmd == .undo) return self.undo();
        try self.preflight(cmd);
        try self.undo_stack.ensureUnusedCapacity(self.gpa, 1);
        const snap = try self.snapshot();
        self.applyLive(cmd) catch |err| {
            self.restoreFrom(snap);
            return err;
        };
        self.undo_stack.appendAssumeCapacity(snap);
        while (self.undo_stack.items.len > max_undo) {
            var old = self.undo_stack.orderedRemove(0);
            self.destroySnapshot(&old);
        }
    }

    pub fn arrange(self: *const Session, output: Rect, gpa: std.mem.Allocator) !Arrangement {
        var placements: std.ArrayList(Placement) = .empty;
        errdefer placements.deinit(gpa);
        var built: std.ArrayList(BuiltFrame) = .empty;
        errdefer built.deinit(gpa);
        var tabs: std.ArrayList(WindowId) = .empty;
        errdefer tabs.deinit(gpa);

        const ws = self.workspaces.items[self.focused_workspace];
        if (ws.root) |root| {
            const area = rootArea(self.nodes.items[root].?, output);
            try self.layoutNode(root, area, &placements, &built, &tabs, gpa);
        }
        if (ws.maximized) |maximized| {
            for (placements.items) |*item| {
                if (item.window == maximized) {
                    item.rect = output;
                    item.visible = true;
                    item.collapsed = false;
                } else {
                    item.visible = false;
                }
            }
        }
        try self.layoutFloats(ws, output, &placements, gpa);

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
            if (window.pinned) try writer.writeAll(" pinned");
            try writer.writeAll("\n");
        }
    }

    /// Text scene for the panel demo. Rectangles come from `arrange`.
    ///
    /// `M focused undo tabs maximized collapsed pane bar`. A missing id is
    /// -1. `pane` is 1 when a pane is focused. `bar` is the tab thickness.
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
        try writer.print("M {} {} {} {} {} {} {}\n", .{
            focused_i,
            self.undoDepth(),
            tabs,
            max_i,
            collapsed,
            @intFromBool(ws.focused_pane != null),
            bar_thickness,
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

    fn undo(self: *Session) !void {
        const snap = self.undo_stack.pop() orelse return error.NothingToUndo;
        self.restoreFrom(snap);
    }

    fn preflight(self: *const Session, cmd: Command) !void {
        switch (cmd) {
            .undo => unreachable,
            .unmaximize, .set_new_window_rule => {},
            .new_window => |spec| {
                if (spec.parent) |parent| _ = try self.resolve(parent);
            },
            .close => |target| {
                const id = try self.resolve(target);
                if (self.closeBlocked(id)) return error.Pinned;
            },
            .pin, .unpin, .collapse, .expand, .maximize, .focus => |target| {
                _ = try self.resolve(target);
            },
            .place => |spec| _ = try self.resolve(spec.target),
            .retitle => |spec| _ = try self.resolve(spec.target),
            .set_icon => |spec| _ = try self.resolve(spec.target),
            .split, .change_edge, .change_label_mode, .change_name_orientation => {
                if (self.workspaces.items[self.focused_workspace].focused_pane == null) {
                    return error.NoFocusedPane;
                }
            },
            .move_to_workspace => |spec| _ = try self.resolve(spec.target),
            .select_tab => |index| {
                const pane = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
                if (index >= self.tabCount(pane)) return error.BadTab;
            },
        }
    }

    fn applyLive(self: *Session, cmd: Command) !void {
        switch (cmd) {
            .undo => unreachable,
            .new_window => |spec| try self.cmdNew(spec),
            .close => |target| try self.cmdClose(target),
            .pin => |target| self.setPinned(try self.resolve(target), true),
            .unpin => |target| self.setPinned(try self.resolve(target), false),
            .collapse => |target| self.setCollapsed(try self.resolve(target), true),
            .expand => |target| self.setCollapsed(try self.resolve(target), false),
            .maximize => |target| self.cmdMaximize(try self.resolve(target)),
            .unmaximize => self.workspaces.items[self.focused_workspace].maximized = null,
            .place => |spec| self.cmdPlace(try self.resolve(spec.target), spec.rect),
            .retitle => |spec| try self.cmdRetitle(try self.resolve(spec.target), spec.title),
            .set_icon => |spec| try self.cmdIcon(try self.resolve(spec.target), spec.icon),
            .split => |spec| try self.cmdSplit(spec.toward, spec.ratio_bps),
            .change_edge => |edge| self.focusedPane().?.edge = edge,
            .change_label_mode => |mode| self.focusedPane().?.label_mode = mode,
            .change_name_orientation => |orientation| self.focusedPane().?.name_orientation = orientation,
            .set_new_window_rule => |rule| self.rule = rule,
            .move_to_workspace => |spec| try self.moveTo(try self.resolve(spec.target), spec.workspace),
            .focus => |target| self.focusWindow(try self.resolve(target)),
            .select_tab => |index| self.cmdSelect(index),
        }
    }

    fn cmdNew(self: *Session, spec: @FieldType(Command, "new_window")) !void {
        const parent = if (spec.parent) |target| try self.resolve(target) else null;
        const icon = spec.icon orelse spec.title;
        const id = try self.createWindow(spec.title, icon, parent);
        if (parent) |owner| {
            self.adoptDialog(id, owner);
        } else switch (self.rule) {
            .float => self.adoptFloat(id),
            .tab, .split => try self.insertTiled(id),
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

    fn cmdMaximize(self: *Session, id: WindowId) void {
        self.focusWindow(id);
        self.workspaces.items[self.focused_workspace].maximized = id;
    }

    fn cmdPlace(self: *Session, id: WindowId, rect: Rect) void {
        if (self.at(id).?.pane != null) self.detachFromPane(id);
        const window = self.atMut(id);
        window.place = rect;
        window.floating = true;
        window.collapsed = false;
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

    fn cmdSplit(self: *Session, toward: SplitToward, ratio_bps: u16) !void {
        const pane_id = self.workspaces.items[self.focused_workspace].focused_pane orelse return error.NoFocusedPane;
        self.split_toward = toward;
        const spawned = try self.splitPane(pane_id, toward, clampRatio(ratio_bps));
        self.workspaces.items[self.focused_workspace].focused_pane = spawned;
        self.workspaces.items[self.focused_workspace].focused_window = null;
    }

    fn cmdSelect(self: *Session, index: usize) void {
        const pane_id = self.workspaces.items[self.focused_workspace].focused_pane.?;
        self.paneMut(pane_id).selected = @intCast(index);
        const id = self.paneMut(pane_id).tabs.items[index];
        self.workspaces.items[self.focused_workspace].focused_window = id;
    }

    fn setPinned(self: *Session, id: WindowId, pinned: bool) void {
        self.atMut(id).pinned = pinned;
    }

    fn setCollapsed(self: *Session, id: WindowId, collapsed: bool) void {
        self.focusWindow(id);
        if (self.at(id).?.pane) |pane| {
            self.paneMut(pane).collapsed = collapsed;
        } else {
            self.atMut(id).collapsed = collapsed;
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
        const dest = self.at(parent).?.workspace;
        const window = self.atMut(id);
        window.parent = parent;
        window.floating = true;
        window.pane = null;
        window.workspace = dest;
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
    fn insertTiled(self: *Session, id: WindowId) !void {
        const ws_index = self.focused_workspace;
        if (self.workspaces.items[ws_index].focused_pane) |pane_id| {
            if (self.nodes.items[pane_id] != null and self.nodes.items[pane_id].? == .pane) {
                const empty = self.tabCount(pane_id) == 0;
                if (empty or self.rule != .split) {
                    try self.addTab(pane_id, id);
                    return;
                }
                const spawned = try self.splitPane(pane_id, self.split_toward, 5000);
                try self.addTab(spawned, id);
                return;
            }
        }
        if (self.workspaces.items[ws_index].root == null) {
            const pane_id = try self.allocNode(.{ .pane = .{} });
            self.workspaces.items[ws_index].root = pane_id;
            self.workspaces.items[ws_index].focused_pane = pane_id;
            try self.addTab(pane_id, id);
            return;
        }
        const root = self.workspaces.items[ws_index].root.?;
        const pane_id = self.firstPane(root).?;
        if (self.rule == .split and self.tabCount(pane_id) > 0) {
            const spawned = try self.splitPane(pane_id, self.split_toward, 5000);
            try self.addTab(spawned, id);
        } else {
            try self.addTab(pane_id, id);
        }
    }

    fn addTab(self: *Session, pane_id: NodeId, id: WindowId) !void {
        const ws_index = self.workspaceIndexOfPane(pane_id).?;
        const ws_id = self.workspaces.items[ws_index].id;
        try self.paneMut(pane_id).tabs.append(self.gpa, id);
        const len = self.paneMut(pane_id).tabs.items.len;
        self.paneMut(pane_id).selected = @intCast(len - 1);
        const window = self.atMut(id);
        window.pane = pane_id;
        window.floating = false;
        window.workspace = ws_id;
        window.collapsed = false;
        self.workspaces.items[ws_index].focused_pane = pane_id;
        self.workspaces.items[ws_index].focused_window = id;
        self.focused_workspace = ws_index;
    }

    fn splitPane(self: *Session, pane_id: NodeId, toward: SplitToward, ratio_bps: u16) !NodeId {
        const edge = self.paneMut(pane_id).edge;
        const label_mode = self.paneMut(pane_id).label_mode;
        const name_orientation = self.paneMut(pane_id).name_orientation;
        const new_pane = try self.allocNode(.{ .pane = .{
            .edge = edge,
            .label_mode = label_mode,
            .name_orientation = name_orientation,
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
            try self.insertTiled(id);
        }
        for (family.items[1..]) |member| {
            const window = self.atMut(member);
            window.workspace = dest;
            window.floating = true;
            window.pane = null;
        }
    }

    fn detachFromPane(self: *Session, id: WindowId) void {
        const pane_id = self.at(id).?.pane orelse return;
        const window = self.atMut(id);
        window.pane = null;
        window.floating = true;
        self.removeTab(pane_id, id);
    }

    fn removeTab(self: *Session, pane_id: NodeId, id: WindowId) void {
        const pane = self.paneMut(pane_id);
        var found: ?usize = null;
        for (pane.tabs.items, 0..) |tab, index| {
            if (tab == id) {
                found = index;
                break;
            }
        }
        const index = found orelse return;
        _ = pane.tabs.orderedRemove(index);
        if (pane.tabs.items.len == 0) {
            self.destroyPane(pane_id);
            return;
        }
        if (index < pane.selected) pane.selected -= 1;
        if (pane.selected >= pane.tabs.items.len) {
            pane.selected = @intCast(pane.tabs.items.len - 1);
        }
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
    }

    fn focusWindow(self: *Session, id: WindowId) void {
        const pane = self.at(id).?.pane;
        const ws_id = self.at(id).?.workspace;
        const index = self.workspaceIndex(ws_id).?;
        self.focused_workspace = index;
        self.workspaces.items[index].focused_window = id;
        if (pane) |pane_id| {
            self.workspaces.items[index].focused_pane = pane_id;
            const tabs = self.paneMut(pane_id).tabs.items;
            for (tabs, 0..) |tab, tab_index| {
                if (tab == id) {
                    self.paneMut(pane_id).selected = @intCast(tab_index);
                    break;
                }
            }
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

    fn tabCount(self: *const Session, pane: NodeId) usize {
        const node = self.nodes.items[pane] orelse return 0;
        return switch (node) {
            .pane => |item| item.tabs.items.len,
            .split => 0,
        };
    }

    fn selectedIn(self: *const Session, pane: NodeId) ?WindowId {
        const node = self.nodes.items[pane] orelse return null;
        switch (node) {
            .pane => |item| {
                if (item.tabs.items.len == 0) return null;
                const index = @min(item.selected, item.tabs.items.len - 1);
                return item.tabs.items[index];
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
    ) !void {
        const node = self.nodes.items[id] orelse return;
        switch (node) {
            .pane => |pane| try layoutPane(id, pane, rect, placements, frames, tabs, gpa),
            .split => |split| {
                const pair = splitRects(split, rect, self.fixedSpan(split.first, split.axis), self.fixedSpan(split.second, split.axis));
                try self.layoutNode(split.first, pair[0], placements, frames, tabs, gpa);
                try self.layoutNode(split.second, pair[1], placements, frames, tabs, gpa);
            },
        }
    }

    fn layoutPane(
        id: NodeId,
        pane: Pane,
        rect: Rect,
        placements: *std.ArrayList(Placement),
        frames: *std.ArrayList(BuiltFrame),
        tabs: *std.ArrayList(WindowId),
        gpa: std.mem.Allocator,
    ) !void {
        const parts = inset(rect, pane.edge, pane.collapsed);
        const tab_start = tabs.items.len;
        try tabs.appendSlice(gpa, pane.tabs.items);
        const selected = if (pane.tabs.items.len == 0) null else pane.tabs.items[@min(pane.selected, pane.tabs.items.len - 1)];
        try frames.append(gpa, .{
            .pane = id,
            .outer = rect,
            .content = parts.content,
            .bar = parts.bar,
            .edge = pane.edge,
            .label_mode = pane.label_mode,
            .name_orientation = pane.name_orientation,
            .collapsed = pane.collapsed,
            .selected = selected,
            .tab_start = tab_start,
            .tab_len = pane.tabs.items.len,
        });
        for (pane.tabs.items) |wid| {
            // A collapsed pane keeps its windows in the bar's rectangle. The
            // content size is zero; the surface stays hidden.
            try placements.append(gpa, .{
                .window = wid,
                .rect = if (pane.collapsed) rect else parts.content,
                .visible = !pane.collapsed and selected != null and wid == selected.?,
                .floating = false,
                .z = 0,
                .collapsed = pane.collapsed,
            });
        }
    }

    fn layoutFloats(
        self: *const Session,
        ws: Workspace,
        output: Rect,
        placements: *std.ArrayList(Placement),
        gpa: std.mem.Allocator,
    ) !void {
        for (self.windows.items) |window| {
            if (window.workspace != ws.id or window.pane != null) continue;
            var rect = floatRect(window, output, placements.items);
            var collapsed = window.collapsed;
            if (ws.maximized != null and ws.maximized.? == window.id) {
                rect = output;
                collapsed = false;
            } else if (collapsed) {
                rect.height = @min(bar_thickness, rect.height);
            }
            const visible = self.floatVisible(window, ws.maximized);
            const depth = self.dialogDepth(window.id);
            try placements.append(gpa, .{
                .window = window.id,
                .rect = rect,
                .visible = visible,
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
                return bar_thickness;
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
                try writer.print("pane {} edge={s} label={s} names={s}", .{
                    id,
                    @tagName(pane.edge),
                    labelName(pane.label_mode),
                    @tagName(pane.name_orientation),
                });
                if (pane.collapsed) try writer.writeAll(" collapsed");
                if (focused) try writer.writeAll(" focused");
                try writer.writeAll("\n");
                if (pane.tabs.items.len == 0) {
                    try writeIndent(indent + 1, writer);
                    try writer.writeAll("(empty)\n");
                }
                for (pane.tabs.items, 0..) |wid, index| {
                    const window = self.at(wid) orelse continue;
                    try writeIndent(indent + 1, writer);
                    if (index == pane.selected) try writer.writeAll("* ") else try writer.writeAll("  ");
                    try writer.writeAll(window.title);
                    if (self.focusedWindow() != null and self.focusedWindow().? == wid) {
                        try writer.writeAll(" focused");
                    }
                    if (window.pinned) try writer.writeAll(" pinned");
                    try writer.writeAll("\n");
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
            try windows.append(self.gpa, .{
                .id = window.id,
                .title = title,
                .icon = icon,
                .pinned = window.pinned,
                .collapsed = window.collapsed,
                .parent = window.parent,
                .floating = window.floating,
                .pane = window.pane,
                .place = window.place,
                .workspace = window.workspace,
            });
        }
        for (self.nodes.items) |slot| {
            if (slot) |node| {
                try nodes.append(self.gpa, try self.copyNode(node));
            } else {
                try nodes.append(self.gpa, null);
            }
        }
        return .{
            .windows = windows,
            .nodes = nodes,
            .workspaces = workspaces,
            .focused_workspace = self.focused_workspace,
            .next_window_id = self.next_window_id,
            .rule = self.rule,
            .split_toward = self.split_toward,
        };
    }

    fn copyNode(self: *const Session, node: Node) !Node {
        switch (node) {
            .split => |split| return .{ .split = split },
            .pane => |pane| {
                const tabs = try pane.tabs.clone(self.gpa);
                return .{ .pane = .{
                    .edge = pane.edge,
                    .label_mode = pane.label_mode,
                    .name_orientation = pane.name_orientation,
                    .collapsed = pane.collapsed,
                    .tabs = tabs,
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
    }

    fn destroySnapshot(self: *const Session, snap: *Snapshot) void {
        self.freeWindowList(&snap.windows);
        self.freeNodeList(&snap.nodes);
        snap.workspaces.deinit(self.gpa);
    }

    fn freeWindowList(self: *const Session, list: *std.ArrayList(Window)) void {
        for (list.items) |window| {
            self.gpa.free(window.title);
            self.gpa.free(window.icon);
        }
        list.deinit(self.gpa);
    }

    fn freeNodeList(self: *const Session, list: *std.ArrayList(?Node)) void {
        for (list.items) |*slot| self.freeNodeContents(slot);
        list.deinit(self.gpa);
    }

    fn freeNodeContents(self: *const Session, slot: *?Node) void {
        if (slot.*) |*node| {
            switch (node.*) {
                .pane => |*pane| pane.tabs.deinit(self.gpa),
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
    };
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

fn rootArea(node: Node, output: Rect) Rect {
    switch (node) {
        .split => return output,
        .pane => |pane| {
            if (!pane.collapsed) return output;
            return switch (pane.edge) {
                .top => .{ .x = output.x, .y = output.y, .width = output.width, .height = @min(bar_thickness, output.height) },
                .bottom => .{
                    .x = output.x,
                    .y = output.y + @as(i32, @intCast(output.height - @min(bar_thickness, output.height))),
                    .width = output.width,
                    .height = @min(bar_thickness, output.height),
                },
                .left => .{ .x = output.x, .y = output.y, .width = @min(bar_thickness, output.width), .height = output.height },
                .right => .{
                    .x = output.x + @as(i32, @intCast(output.width - @min(bar_thickness, output.width))),
                    .y = output.y,
                    .width = @min(bar_thickness, output.width),
                    .height = output.height,
                },
            };
        },
    }
}

const Inset = struct { content: Rect, bar: Rect };

fn inset(outer: Rect, edge: TabEdge, collapsed: bool) Inset {
    const too_small = collapsed or outer.width <= bar_thickness or outer.height <= bar_thickness;
    if (too_small) {
        const content: Rect = switch (edge) {
            .top => .{
                .x = outer.x,
                .y = outer.y + @as(i32, @intCast(@min(bar_thickness, outer.height))),
                .width = outer.width,
                .height = 0,
            },
            .bottom => .{ .x = outer.x, .y = outer.y, .width = outer.width, .height = 0 },
            .left => .{
                .x = outer.x + @as(i32, @intCast(@min(bar_thickness, outer.width))),
                .y = outer.y,
                .width = 0,
                .height = outer.height,
            },
            .right => .{ .x = outer.x, .y = outer.y, .width = 0, .height = outer.height },
        };
        return .{ .content = content, .bar = outer };
    }
    return switch (edge) {
        .top => .{
            .bar = .{ .x = outer.x, .y = outer.y, .width = outer.width, .height = bar_thickness },
            .content = .{
                .x = outer.x,
                .y = outer.y + @as(i32, @intCast(bar_thickness)),
                .width = outer.width,
                .height = outer.height - bar_thickness,
            },
        },
        .bottom => .{
            .bar = .{
                .x = outer.x,
                .y = outer.y + @as(i32, @intCast(outer.height - bar_thickness)),
                .width = outer.width,
                .height = bar_thickness,
            },
            .content = .{ .x = outer.x, .y = outer.y, .width = outer.width, .height = outer.height - bar_thickness },
        },
        .left => .{
            .bar = .{ .x = outer.x, .y = outer.y, .width = bar_thickness, .height = outer.height },
            .content = .{
                .x = outer.x + @as(i32, @intCast(bar_thickness)),
                .y = outer.y,
                .width = outer.width - bar_thickness,
                .height = outer.height,
            },
        },
        .right => .{
            .bar = .{
                .x = outer.x + @as(i32, @intCast(outer.width - bar_thickness)),
                .y = outer.y,
                .width = bar_thickness,
                .height = outer.height,
            },
            .content = .{ .x = outer.x, .y = outer.y, .width = outer.width - bar_thickness, .height = outer.height },
        },
    };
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

const screen = Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

fn fresh() !Session {
    return Session.init(std.testing.allocator);
}

fn titled(session: *Session, title: []const u8) WindowId {
    return session.findTitle(title).?;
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
    try std.testing.expectEqual(default_float, firefox.rect);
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
    try std.testing.expectEqual(screen, firefox.rect);
    try std.testing.expect(firefox.visible);
    try std.testing.expect(!terminal.visible);

    try session.apply(.undo);
    const after = try session.dump(screen);
    defer session.gpa.free(after);
    try std.testing.expectEqualStrings(before, after);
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
    try std.testing.expectEqual(dropped, arranged.placement(titled(&session, "Terminal")).?.rect);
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
    try std.testing.expect(std.mem.endsWith(u8, text[0..std.mem.findScalar(u8, text, '\n').?], " 28"));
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
    const want = try std.fmt.bufPrint(&needle, "W {} 0 0 800 600 1 ", .{titled(&session, "Notes")});
    try std.testing.expect(std.mem.indexOf(u8, allocating.written(), want) != null);
}
