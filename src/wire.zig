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
//! A shell surface still needs a `wl_surface` and a buffer. This file does
//! not allocate one, so it does not send `get_shell_surface`. The fixture
//! path still prints the shell geometry.

const std = @import("std");
const linux = std.os.linux;
const river = @import("river.zig");
const chrome = @import("chrome.zig");
const cli = @import("cli.zig");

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
const op_place_above: u16 = 4;
const op_focus: u16 = 1;
const op_get_xkb: u16 = 1;
const op_enable: u16 = 2;
const manager_version: u32 = 7;
const xkb_version: u32 = 3;

const NodeSlot = struct { window: u32, node: u32 };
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
    nodes: std.ArrayList(NodeSlot) = .empty,
    keys: std.ArrayList(KeySlot) = .empty,
    output: ?OutputSlot = null,
    bindings_sent: bool = false,
    finished: bool = false,

    pub fn init(gpa: std.mem.Allocator) !Conn {
        return .{
            .gpa = gpa,
            .adapter = try river.Adapter.init(gpa),
        };
    }

    pub fn deinit(self: *Conn) void {
        self.inbox.deinit(self.gpa);
        self.out.deinit(self.gpa);
        self.nodes.deinit(self.gpa);
        self.keys.deinit(self.gpa);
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
            if (opcode == 0) return error.Protocol;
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
        if (self.output != null and self.output.?.id == object) {
            try self.onOutput(opcode, &rest);
            return;
        }
        if (self.nodeOf(object) != null) {
            switch (opcode) {
                4 => try self.onTitle(object, &rest),
                2 => try self.onDimensions(object, &rest),
                5 => try self.onParent(object, &rest),
                0 => try self.adapter.push(.{ .closed = object }),
                else => {},
            }
            return;
        }
        if (self.keyOf(object) != null) try self.onKey(object, opcode);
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
        }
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
                if (self.output == null) self.output = .{ .id = id };
            },
            op_seat_event => self.seat = try takeU32(rest),
            else => {},
        }
    }

    fn onOutput(self: *Conn, opcode: u16, rest: *[]const u8) !void {
        var slot = self.output orelse return;
        switch (opcode) {
            2 => {
                slot.x = try takeI32(rest);
                slot.y = try takeI32(rest);
                slot.have_position = true;
            },
            3 => {
                const width = try takeI32(rest);
                const height = try takeI32(rest);
                if (width < 0 or height < 0) {
                    self.output = slot;
                    return;
                }
                slot.width = @intCast(width);
                slot.height = @intCast(height);
                slot.have_dimensions = true;
            },
            else => return,
        }
        if (!slot.sent and slot.have_position and slot.have_dimensions) {
            slot.sent = true;
            self.output = slot;
            try self.adapter.push(.{ .output = .{
                .id = slot.id,
                .x = slot.x,
                .y = slot.y,
                .width = slot.width,
                .height = slot.height,
            } });
            return;
        }
        self.output = slot;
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

    fn onKey(self: *Conn, object: u32, opcode: u16) !void {
        const slot = self.keyOf(object) orelse return;
        switch (opcode) {
            0 => chrome.press(&self.adapter.session, slot.keysym, slot.modifiers) catch |err| switch (err) {
                error.NoFocusedWindow, error.Unbound => {},
                else => |left| return left,
            },
            1 => chrome.release(slot.keysym, slot.modifiers) catch |err| switch (err) {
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
        }
    }

    fn answer(self: *Conn, manage: bool) !void {
        if (manage) try self.ensureBindings();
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
        for (0..chrome.binding_count) |index| {
            const spec = chrome.bindingSpec(index);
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
        } else if (std.mem.eql(u8, word, "manage_finish")) {
            const at = try begin(&self.out, self.gpa, self.manager, op_manage_finish);
            end(&self.out, at);
        } else if (std.mem.eql(u8, word, "render_finish")) {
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
};

pub fn socketPath(gpa: std.mem.Allocator, display: []const u8, runtime: ?[]const u8) ![]u8 {
    if (display.len > 0 and display[0] == '/') return gpa.dupe(u8, display);
    const dir = runtime orelse return error.NoRuntimeDir;
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, display });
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
    try conn.start();
    var sent: usize = 0;
    try writeAll(fd, conn.out.items);
    sent = conn.out.items.len;

    const listener: ?linux.fd_t = if (runtime) |dir| try openControl(dir) else null;
    defer {
        if (listener) |control| _ = linux.close(control);
        if (runtime) |dir| unlinkControl(dir);
    }

    var buf: [4096]u8 = undefined;
    while (true) {
        var fds = [_]linux.pollfd{
            .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = listener orelse -1, .events = linux.POLL.IN, .revents = 0 },
        };
        const polled = linux.poll(&fds, if (listener == null) 1 else 2, -1);
        if (linux.errno(polled) != .SUCCESS) return error.Socket;
        if ((fds[0].revents & linux.POLL.HUP) != 0 and (fds[0].revents & linux.POLL.IN) == 0) return;
        if ((fds[0].revents & linux.POLL.IN) != 0) {
            const n = linux.read(fd, &buf, buf.len);
            if (linux.errno(n) != .SUCCESS) return error.Socket;
            if (n == 0) return;
            try conn.push(buf[0..n]);
        }
        if (listener != null and (fds[1].revents & linux.POLL.IN) != 0) {
            const client = linux.accept4(listener.?, null, null, linux.SOCK.CLOEXEC);
            if (linux.errno(client) == .SUCCESS) {
                const control: linux.fd_t = @intCast(client);
                defer _ = linux.close(control);
                try conn.readControl(control);
            }
        }
        if (conn.out.items.len > sent) {
            try writeAll(fd, conn.out.items[sent..]);
            sent = conn.out.items.len;
        }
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
    if (linux.errno(linux.listen(fd, 4)) != .SUCCESS) return error.Socket;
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
    var positioned = false;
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
            if (y == 28) positioned = true;
        }
        if (item.view.object == 30 and item.view.opcode == op_focus and body.len >= 4) {
            focused = std.mem.readInt(u32, body[0..4], .little) == 11;
        }
        if (item.view.object == 4 and item.view.opcode == op_manage_finish) finished = true;
        if (item.view.opcode == op_enable and item.view.body.len == 0 and item.view.object != 4) enabled += 1;
        index = item.next;
    }
    try std.testing.expect(proposed_firefox and proposed_terminal and hid and showed and positioned and focused and finished);
    try std.testing.expectEqual(@as(usize, 4), enabled);
    const focused_id = conn.adapter.session.focusedId().?;
    try std.testing.expectEqualStrings("Terminal", conn.adapter.session.windowTitle(focused_id).?);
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

fn oneWindow(out: *std.ArrayList(u8), id: u32, title: []const u8) !void {
    const gpa = std.testing.allocator;
    const window = try server(out, gpa, 4, op_window_event);
    try putU32(out, gpa, id);
    end(out, window);
    const named = try server(out, gpa, id, 4);
    try putString(out, gpa, title);
    end(out, named);
}
