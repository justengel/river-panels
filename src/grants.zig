//! The desk's grant list.
//!
//! One list for the whole desk. The session is the only writer. An add or a
//! revoke from the focused panel is a pending ask, unless that panel already
//! holds manage. The owner confirms an ask from the command or from the
//! confirm key. A pending ask allows nothing. Own windows need no grant.
//!
//! Capture does not hand over another client's surface. Type is refused when
//! the row exists, because river-window-management-v1 has no request that
//! sends input into a window. The row stays.
//!
//! `grant panel` opens one window titled Grants. A click on a row files a
//! revoke ask. The owner's confirm removes the row. An app without manage
//! cannot open the panel or change a row.

const std = @import("std");
const builtin = @import("builtin");
const layout = @import("layout.zig");

pub const Command = union(enum) {
    add: struct {
        holder: []const u8,
        allow: layout.GrantPower,
        subject: []const u8,
    },
    revoke: u32,
    confirm,
    list,
    show,
    watch,
    see: ?[]const u8,
    capture: []const u8,
    type_into: []const u8,
    panel,
};

pub fn apply(
    session: *layout.Session,
    output: layout.Rect,
    cmd: Command,
    writer: *std.Io.Writer,
    watch_fd: i32,
) !void {
    if (session.isLocked()) return error.Locked;
    switch (cmd) {
        .add => |spec| try add(session, spec, writer),
        .revoke => |id| try revoke(session, id, writer),
        .confirm => {
            try confirm(session);
            try writer.writeAll("ok\n");
        },
        .list => try writeTable(session, null, false, writer),
        .show => {
            const who = try focused(session);
            defer freeName(session.gpa, who);
            try writeTable(session, who, true, writer);
        },
        .watch => try watch(session, watch_fd, writer),
        .see => |subject| try see(session, output, subject, writer),
        .capture => |subject| try request(session, .capture, subject, writer),
        .type_into => |subject| try request(session, .type, subject, writer),
        .panel => try openPanel(session, writer),
    }
}

fn appLacksManage(session: *layout.Session) !bool {
    const who = focused(session) catch return false;
    defer freeName(session.gpa, who);
    return switch (who) {
        .window => false,
        .app => !holdsManage(session, who),
    };
}

fn openPanel(session: *layout.Session, writer: *std.Io.Writer) !void {
    if (try appLacksManage(session)) return error.NoGrant;
    if (session.findGrants()) |id| {
        try session.apply(.{ .focus = .{ .id = id } });
        try writer.writeAll("ok\n");
        return;
    }
    try session.apply(.{ .new_window = .{ .title = "Grants" } });
    const id = session.focusedId() orelse return error.NoFocusedWindow;
    session.setDeskGrants(id);
    // A shared tab paints the list across the other client's rectangle.
    // The panel takes the pane to its right so the rows sit in Grants.
    if (session.sharesPane(id)) {
        try session.apply(.{ .split = .{ .toward = .right, .target = .{ .id = id } } });
    }
    try writer.writeAll("ok\n");
}

/// A click on the panel. The row stays until the owner confirms.
pub fn pickRow(session: *layout.Session, index: usize, writer: *std.Io.Writer) !void {
    const panel = session.findGrants() orelse return error.NoGrant;
    if (try appLacksManage(session)) return error.NoGrant;
    if (index >= session.grants.rows.items.len) return error.UnknownGrant;
    const id = session.grants.rows.items[index].id;
    if (session.focusedId() != panel) try session.apply(.{ .focus = .{ .id = panel } });
    if (pendingRevoke(session, id)) return error.Duplicate;
    try session.grants.asks.append(session.gpa, .{ .revoke = .{ .asker = null, .id = id } });
    notify(session);
    try writer.writeAll("asked\n");
}

pub fn rowText(session: *const layout.Session, index: usize, gpa: std.mem.Allocator) ![]u8 {
    if (index >= session.grants.rows.items.len) return error.UnknownGrant;
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    errdefer allocating.deinit();
    const row = session.grants.rows.items[index];
    try writeName(session, row.holder, &allocating.writer);
    try allocating.writer.print(" {s} ", .{@tagName(row.power)});
    try writeSubject(session, row.subject, &allocating.writer);
    return allocating.toOwnedSlice();
}

pub fn confirm(session: *layout.Session) !void {
    if (session.grants.asks.items.len == 0) return error.NoAsk;
    const ask = session.grants.asks.orderedRemove(0);
    switch (ask) {
        .add => |spec| {
            if (findRow(session, spec.holder, spec.power, spec.subject) != null) {
                if (spec.asker) |who| bump(session, who) catch {};
                freeAsk(session.gpa, .{ .add = spec });
                return error.Duplicate;
            }
            const holder_copy = try copyName(session.gpa, spec.holder);
            try session.grants.rows.append(session.gpa, .{
                .id = takeId(session),
                .holder = spec.holder,
                .power = spec.power,
                .subject = spec.subject,
                .by = .owner,
            });
            if (spec.asker) |who| {
                bump(session, who) catch {};
                if (!nameEql(who, holder_copy)) bump(session, holder_copy) catch {};
                freeName(session.gpa, who);
            } else {
                bump(session, holder_copy) catch {};
            }
            freeName(session.gpa, holder_copy);
        },
        .revoke => |spec| {
            const index = rowIndex(session, spec.id) orelse {
                if (spec.asker) |who| {
                    bump(session, who) catch {};
                    freeName(session.gpa, who);
                }
                return error.UnknownGrant;
            };
            const holder = session.grants.rows.items[index].holder;
            const holder_copy = try copyName(session.gpa, holder);
            freeRow(session.gpa, session.grants.rows.items[index]);
            _ = session.grants.rows.orderedRemove(index);
            if (spec.asker) |who| {
                bump(session, who) catch {};
                if (!nameEql(who, holder_copy)) bump(session, holder_copy) catch {};
                freeName(session.gpa, who);
            } else {
                bump(session, holder_copy) catch {};
            }
            freeName(session.gpa, holder_copy);
        },
    }
    notify(session);
}

fn add(session: *layout.Session, spec: @FieldType(Command, "add"), writer: *std.Io.Writer) !void {
    if (spec.holder.len == 0 or spec.subject.len == 0) return error.BadSubject;
    const subject = try parseSubject(session, spec.allow, spec.subject);
    const holder = try parseName(session, spec.holder);
    if (spec.allow == .see or spec.allow == .capture or spec.allow == .type) {
        if (ownName(holder, subject)) {
            freeName(session.gpa, holder);
            freeSubject(session.gpa, subject);
            return error.OwnWindow;
        }
    }
    const actor = focused(session) catch null;
    if (actor) |who| {
        if (holdsManage(session, who) and spec.allow == .manage and nameEql(who, holder)) {
            freeName(session.gpa, who);
            freeName(session.gpa, holder);
            freeSubject(session.gpa, subject);
            return error.SelfManage;
        }
    }
    if (findRow(session, holder, spec.allow, subject) != null or pendingAdd(session, holder, spec.allow, subject)) {
        if (actor) |who| freeName(session.gpa, who);
        freeName(session.gpa, holder);
        freeSubject(session.gpa, subject);
        return error.Duplicate;
    }
    if (actor) |who| {
        if (holdsManage(session, who)) {
            const by = try copyName(session.gpa, who);
            freeName(session.gpa, who);
            try session.grants.rows.append(session.gpa, .{
                .id = takeId(session),
                .holder = holder,
                .power = spec.allow,
                .subject = subject,
                .by = .{ .name = by },
            });
            bump(session, holder) catch {};
            notify(session);
            try writer.writeAll("ok\n");
            return;
        }
    }
    try session.grants.asks.append(session.gpa, .{ .add = .{
        .asker = actor,
        .holder = holder,
        .power = spec.allow,
        .subject = subject,
    } });
    if (actor) |who| bump(session, who) catch {};
    notify(session);
    try writer.writeAll("asked\n");
}

fn revoke(session: *layout.Session, id: u32, writer: *std.Io.Writer) !void {
    const index = rowIndex(session, id) orelse return error.UnknownGrant;
    const actor = focused(session) catch null;
    if (actor) |who| {
        if (holdsManage(session, who)) {
            freeName(session.gpa, who);
            const holder = try copyName(session.gpa, session.grants.rows.items[index].holder);
            freeRow(session.gpa, session.grants.rows.items[index]);
            _ = session.grants.rows.orderedRemove(index);
            dropPendingRevoke(session, id);
            bump(session, holder) catch {};
            freeName(session.gpa, holder);
            notify(session);
            try writer.writeAll("ok\n");
            return;
        }
    }
    if (pendingRevoke(session, id)) {
        if (actor) |who| freeName(session.gpa, who);
        return error.Duplicate;
    }
    try session.grants.asks.append(session.gpa, .{ .revoke = .{ .asker = actor, .id = id } });
    if (actor) |who| bump(session, who) catch {};
    notify(session);
    try writer.writeAll("asked\n");
}

fn watch(session: *layout.Session, fd: i32, writer: *std.Io.Writer) !void {
    const who = try focused(session);
    const gen = generation(session, who);
    if (fd >= 0) {
        const key = try keyOf(session.gpa, who);
        try session.grants.watches.append(session.gpa, .{ .fd = fd, .key = key, .sent = gen });
    }
    freeName(session.gpa, who);
    try writer.print("generation {d}\n", .{gen});
}

fn see(session: *layout.Session, output: layout.Rect, subject_text: ?[]const u8, writer: *std.Io.Writer) !void {
    const actor = try focused(session);
    defer freeName(session.gpa, actor);
    if (subject_text == null) {
        try writeWindows(session, output, actor, null, writer);
        return;
    }
    const subject = try parseSubject(session, .see, subject_text.?);
    defer freeSubject(session.gpa, subject);
    if (!allowed(session, actor, .see, subject)) return error.NoGrant;
    try writeWindows(session, output, actor, subject, writer);
}

fn request(session: *layout.Session, power: layout.GrantPower, subject_text: []const u8, writer: *std.Io.Writer) !void {
    const actor = try focused(session);
    defer freeName(session.gpa, actor);
    const subject = try parseSubject(session, power, subject_text);
    defer freeSubject(session.gpa, subject);
    if (!allowed(session, actor, power, subject)) return error.NoGrant;
    if (power == .type) return error.NoInput;
    try writer.writeAll("allowed\n");
}

fn writeTable(session: *const layout.Session, only: ?layout.GrantName, with_gen: bool, writer: *std.Io.Writer) !void {
    if (with_gen) {
        if (only) |who| try writer.print("generation {d}\n", .{generation(session, who)});
    }
    try writer.writeAll("id holder allow subject by\n");
    for (session.grants.rows.items) |row| {
        if (only) |who| if (!nameEql(row.holder, who)) continue;
        try writer.print("{d} ", .{row.id});
        try writeName(session, row.holder, writer);
        try writer.print(" {s} ", .{@tagName(row.power)});
        try writeSubject(session, row.subject, writer);
        try writer.writeByte(' ');
        switch (row.by) {
            .owner => try writer.writeAll("owner"),
            .name => |name| try writeName(session, name, writer),
        }
        try writer.writeByte('\n');
    }
    for (session.grants.asks.items) |ask| {
        switch (ask) {
            .add => |spec| {
                if (only) |who| {
                    if (spec.asker == null or !nameEql(spec.asker.?, who)) continue;
                }
                try writer.writeAll("pending ");
                try writeName(session, spec.holder, writer);
                try writer.print(" {s} ", .{@tagName(spec.power)});
                try writeSubject(session, spec.subject, writer);
                try writer.writeByte('\n');
            },
            .revoke => |spec| {
                if (only) |who| {
                    if (spec.asker == null or !nameEql(spec.asker.?, who)) continue;
                }
                try writer.print("pending revoke {d}\n", .{spec.id});
            },
        }
    }
}

const Seen = struct { id: layout.WindowId, title: []const u8, workspace: layout.WorkspaceId, x: i32, y: i32, w: u32, h: u32 };

fn writeWindows(
    session: *layout.Session,
    output: layout.Rect,
    actor: layout.GrantName,
    subject: ?layout.GrantSubject,
    writer: *std.Io.Writer,
) !void {
    var found: std.ArrayList(Seen) = .empty;
    defer found.deinit(session.gpa);
    var index: usize = 0;
    while (index < session.windowCount()) : (index += 1) {
        const view = session.windowView(index);
        if (!windowWanted(actor, subject, view)) continue;
        const ws = workspaceIndex(session, view.workspace) orelse continue;
        var arranged = try session.arrangeWorkspace(ws, output, session.gpa);
        defer arranged.deinit();
        const placed = arranged.placement(view.id) orelse continue;
        try found.append(session.gpa, .{
            .id = view.id,
            .title = view.title,
            .workspace = view.workspace,
            .x = placed.rect.x,
            .y = placed.rect.y,
            .w = placed.rect.width,
            .h = placed.rect.height,
        });
    }
    std.mem.sort(Seen, found.items, {}, struct {
        fn less(_: void, a: Seen, b: Seen) bool {
            return a.id < b.id;
        }
    }.less);
    for (found.items) |item| {
        try writer.print("{s} workspace {d} {d} {d} {d} {d}\n", .{
            item.title,
            item.workspace,
            item.x,
            item.y,
            item.w,
            item.h,
        });
    }
}

fn windowWanted(actor: layout.GrantName, subject: ?layout.GrantSubject, view: layout.Session.WindowView) bool {
    if (subject) |item| {
        return switch (item) {
            .app => |name| view.app_id != null and std.mem.eql(u8, view.app_id.?, name),
            .window => |id| view.id == id,
            .path, .desk => false,
        };
    }
    return switch (actor) {
        .app => |name| view.app_id != null and std.mem.eql(u8, view.app_id.?, name),
        .window => |id| view.id == id,
    };
}

fn allowed(session: *const layout.Session, actor: layout.GrantName, power: layout.GrantPower, subject: layout.GrantSubject) bool {
    if (ownSubject(session, actor, subject)) return true;
    for (session.grants.rows.items) |row| {
        if (!nameEql(row.holder, actor)) continue;
        if (row.power == .full and (power == .see or power == .capture or power == .type)) return true;
        if (row.power == power and subjectEql(row.subject, subject)) return true;
    }
    return false;
}

fn ownSubject(session: *const layout.Session, actor: layout.GrantName, subject: layout.GrantSubject) bool {
    switch (actor) {
        .app => |name| switch (subject) {
            .app => |other| return std.mem.eql(u8, name, other),
            .window => |id| {
                var index: usize = 0;
                while (index < session.windowCount()) : (index += 1) {
                    const view = session.windowView(index);
                    if (view.id == id) return view.app_id != null and std.mem.eql(u8, view.app_id.?, name);
                }
                return false;
            },
            .path, .desk => return false,
        },
        .window => |id| switch (subject) {
            .window => |other| return id == other,
            else => return false,
        },
    }
}

fn ownName(holder: layout.GrantName, subject: layout.GrantSubject) bool {
    return switch (holder) {
        .app => |name| switch (subject) {
            .app => |other| std.mem.eql(u8, name, other),
            else => false,
        },
        .window => |id| switch (subject) {
            .window => |other| id == other,
            else => false,
        },
    };
}

fn holdsManage(session: *const layout.Session, who: layout.GrantName) bool {
    for (session.grants.rows.items) |row| {
        if (row.power != .manage) continue;
        if (row.subject != .desk) continue;
        if (nameEql(row.holder, who)) return true;
    }
    return false;
}

fn findRow(session: *const layout.Session, holder: layout.GrantName, power: layout.GrantPower, subject: layout.GrantSubject) ?u32 {
    for (session.grants.rows.items) |row| {
        if (row.power == power and nameEql(row.holder, holder) and subjectEql(row.subject, subject)) return row.id;
    }
    return null;
}

fn pendingAdd(session: *const layout.Session, holder: layout.GrantName, power: layout.GrantPower, subject: layout.GrantSubject) bool {
    for (session.grants.asks.items) |ask| {
        switch (ask) {
            .add => |spec| if (spec.power == power and nameEql(spec.holder, holder) and subjectEql(spec.subject, subject)) return true,
            .revoke => {},
        }
    }
    return false;
}

fn pendingRevoke(session: *const layout.Session, id: u32) bool {
    for (session.grants.asks.items) |ask| {
        switch (ask) {
            .revoke => |spec| if (spec.id == id) return true,
            .add => {},
        }
    }
    return false;
}

fn dropPendingRevoke(session: *layout.Session, id: u32) void {
    var index: usize = 0;
    while (index < session.grants.asks.items.len) {
        switch (session.grants.asks.items[index]) {
            .revoke => |spec| if (spec.id == id) {
                freeAsk(session.gpa, session.grants.asks.items[index]);
                _ = session.grants.asks.orderedRemove(index);
                continue;
            },
            .add => {},
        }
        index += 1;
    }
}

fn rowIndex(session: *const layout.Session, id: u32) ?usize {
    for (session.grants.rows.items, 0..) |row, index| if (row.id == id) return index;
    return null;
}

fn takeId(session: *layout.Session) u32 {
    const id = session.grants.next_id;
    session.grants.next_id += 1;
    return id;
}

fn focused(session: *const layout.Session) !layout.GrantName {
    const id = session.focusedId() orelse return error.NoFocusedWindow;
    var index: usize = 0;
    while (index < session.windowCount()) : (index += 1) {
        const view = session.windowView(index);
        if (view.id != id) continue;
        if (view.app_id) |app| return .{ .app = try session.gpa.dupe(u8, app) };
        return .{ .window = id };
    }
    return error.NoFocusedWindow;
}

fn parseName(session: *const layout.Session, text: []const u8) !layout.GrantName {
    var index: usize = 0;
    while (index < session.windowCount()) : (index += 1) {
        const view = session.windowView(index);
        if (view.app_id) |app| if (std.mem.eql(u8, app, text)) {
            return .{ .app = try session.gpa.dupe(u8, text) };
        };
    }
    const focused_id = session.focusedId();
    var fallback: ?layout.WindowId = null;
    index = 0;
    while (index < session.windowCount()) : (index += 1) {
        const view = session.windowView(index);
        if (view.app_id != null) continue;
        if (!std.mem.eql(u8, view.title, text)) continue;
        if (focused_id != null and view.id == focused_id.?) return .{ .window = view.id };
        fallback = view.id;
    }
    if (fallback) |id| return .{ .window = id };
    return .{ .app = try session.gpa.dupe(u8, text) };
}

fn parseSubject(session: *const layout.Session, power: layout.GrantPower, text: []const u8) !layout.GrantSubject {
    switch (power) {
        .full, .manage => {
            if (!std.mem.eql(u8, text, "desk")) return error.BadSubject;
            return .desk;
        },
        .folder => {
            if (text.len == 0 or text[0] != '/') return error.Relative;
            return .{ .path = try session.gpa.dupe(u8, text) };
        },
        .see, .capture, .type => {
            if (std.mem.eql(u8, text, "desk")) return error.BadSubject;
            const name = try parseName(session, text);
            return switch (name) {
                .app => |app| .{ .app = app },
                .window => |id| .{ .window = id },
            };
        },
    }
}

fn nameEql(a: layout.GrantName, b: layout.GrantName) bool {
    return switch (a) {
        .app => |left| switch (b) {
            .app => |right| std.mem.eql(u8, left, right),
            .window => false,
        },
        .window => |left| switch (b) {
            .window => |right| left == right,
            .app => false,
        },
    };
}

fn subjectEql(a: layout.GrantSubject, b: layout.GrantSubject) bool {
    return switch (a) {
        .app => |left| switch (b) {
            .app => |right| std.mem.eql(u8, left, right),
            else => false,
        },
        .window => |left| switch (b) {
            .window => |right| left == right,
            else => false,
        },
        .path => |left| switch (b) {
            .path => |right| std.mem.eql(u8, left, right),
            else => false,
        },
        .desk => b == .desk,
    };
}

fn writeName(session: *const layout.Session, name: layout.GrantName, writer: *std.Io.Writer) !void {
    switch (name) {
        .app => |text| try writer.writeAll(text),
        .window => |id| {
            var index: usize = 0;
            while (index < session.windowCount()) : (index += 1) {
                const view = session.windowView(index);
                if (view.id == id) {
                    try writer.writeAll(view.title);
                    return;
                }
            }
            try writer.print("window {d}", .{id});
        },
    }
}

fn writeSubject(session: *const layout.Session, subject: layout.GrantSubject, writer: *std.Io.Writer) !void {
    switch (subject) {
        .app => |text| try writer.writeAll(text),
        .path => |text| try writer.writeAll(text),
        .desk => try writer.writeAll("desk"),
        .window => |id| try writeName(session, .{ .window = id }, writer),
    }
}

fn workspaceIndex(session: *const layout.Session, id: layout.WorkspaceId) ?usize {
    var index: usize = 0;
    while (index < session.workspaceCount()) : (index += 1) {
        if (session.workspaceIdAt(index) == id) return index;
    }
    return null;
}

fn generation(session: *const layout.Session, who: layout.GrantName) u32 {
    const key = keyOf(session.gpa, who) catch return 0;
    defer session.gpa.free(key);
    for (session.grants.gens.items) |gen| {
        if (std.mem.eql(u8, gen.key, key)) return gen.generation;
    }
    return 0;
}

fn bump(session: *layout.Session, who: layout.GrantName) !void {
    const key = try keyOf(session.gpa, who);
    for (session.grants.gens.items) |*gen| {
        if (std.mem.eql(u8, gen.key, key)) {
            gen.generation += 1;
            session.gpa.free(key);
            return;
        }
    }
    try session.grants.gens.append(session.gpa, .{ .key = key, .generation = 1 });
}

fn keyOf(gpa: std.mem.Allocator, who: layout.GrantName) ![]u8 {
    return switch (who) {
        .app => |name| try std.fmt.allocPrint(gpa, "a:{s}", .{name}),
        .window => |id| try std.fmt.allocPrint(gpa, "w:{d}", .{id}),
    };
}

fn notify(session: *layout.Session) void {
    if (builtin.os.tag != .linux) return;
    for (session.grants.watches.items) |*item| {
        const gen = generationOfKey(session, item.key);
        if (gen == item.sent) continue;
        var buf: [64]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "generation {d}\n", .{gen}) catch continue;
        writeFd(item.fd, line);
        item.sent = gen;
    }
}

fn generationOfKey(session: *const layout.Session, key: []const u8) u32 {
    for (session.grants.gens.items) |gen| {
        if (std.mem.eql(u8, gen.key, key)) return gen.generation;
    }
    return 0;
}

fn writeFd(fd: i32, bytes: []const u8) void {
    if (builtin.os.tag != .linux or fd < 0) return;
    var off: usize = 0;
    while (off < bytes.len) {
        const n = std.os.linux.write(fd, bytes[off..].ptr, bytes.len - off);
        if (std.os.linux.errno(n) != .SUCCESS or n == 0) return;
        off += n;
    }
}

pub fn dropWatch(session: *layout.Session, fd: i32) void {
    var index: usize = 0;
    while (index < session.grants.watches.items.len) {
        if (session.grants.watches.items[index].fd == fd) {
            session.gpa.free(session.grants.watches.items[index].key);
            if (builtin.os.tag == .linux and fd >= 0) _ = std.os.linux.close(fd);
            _ = session.grants.watches.orderedRemove(index);
            return;
        }
        index += 1;
    }
}

fn copyName(gpa: std.mem.Allocator, name: layout.GrantName) !layout.GrantName {
    return switch (name) {
        .app => |text| .{ .app = try gpa.dupe(u8, text) },
        .window => |id| .{ .window = id },
    };
}

fn freeName(gpa: std.mem.Allocator, name: layout.GrantName) void {
    switch (name) {
        .app => |text| gpa.free(text),
        .window => {},
    }
}

fn freeSubject(gpa: std.mem.Allocator, subject: layout.GrantSubject) void {
    switch (subject) {
        .app, .path => |text| gpa.free(text),
        .window, .desk => {},
    }
}

fn freeRow(gpa: std.mem.Allocator, row: layout.GrantRow) void {
    freeName(gpa, row.holder);
    freeSubject(gpa, row.subject);
    switch (row.by) {
        .owner => {},
        .name => |name| freeName(gpa, name),
    }
}

fn freeAsk(gpa: std.mem.Allocator, ask: layout.GrantAsk) void {
    switch (ask) {
        .add => |spec| {
            if (spec.asker) |who| freeName(gpa, who);
            freeName(gpa, spec.holder);
            freeSubject(gpa, spec.subject);
        },
        .revoke => |spec| if (spec.asker) |who| freeName(gpa, who),
    }
}

test "the grants panel lists every row and a click waits for confirm" {
    const gpa = std.testing.allocator;
    var session = try layout.Session.init(gpa);
    defer session.deinit();
    try session.apply(.{ .new_window = .{ .title = "Named", .app_id = null } });
    try session.apply(.{ .retitle = .{ .target = .focused, .title = "Grants" } });
    try session.apply(.{ .new_window = .{ .title = "Firefox", .app_id = "app-a" } });
    try session.apply(.{ .new_window = .{ .title = "Terminal", .app_id = "app-b" } });
    const clients = session.windowCount();

    var reply: std.Io.Writer.Allocating = .init(gpa);
    defer reply.deinit();
    try std.testing.expectError(error.NoGrant, openPanel(&session, &reply.writer));
    try std.testing.expectEqual(clients, session.windowCount());
    try std.testing.expect(session.findGrants() == null);

    try session.apply(.{ .new_window = .{ .title = "Desk" } });
    reply.clearRetainingCapacity();
    try openPanel(&session, &reply.writer);
    try std.testing.expectEqualStrings("ok\n", reply.written());
    const panel = session.findGrants() orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("Grants", session.windowTitle(panel).?);
    try std.testing.expect(session.windowTitle(session.focusedId().?) != null);
    try std.testing.expectEqual(panel, session.focusedId().?);
    var arranged = try session.arrange(layout.default_output, gpa);
    defer arranged.deinit();
    const list_rect = (arranged.placement(panel) orelse return error.TestExpectedEqual).rect;
    const client_rect = (arranged.placement(findTitle(&session, "Firefox")) orelse return error.TestExpectedEqual).rect;
    try std.testing.expect(!rectsOverlap(list_rect, client_rect));
    const titled = session.windowCount();
    reply.clearRetainingCapacity();
    try openPanel(&session, &reply.writer);
    try std.testing.expectEqual(titled, session.windowCount());
    try std.testing.expectEqual(panel, session.findGrants().?);

    reply.clearRetainingCapacity();
    try apply(&session, layout.default_output, .{ .add = .{
        .holder = "app-a",
        .allow = .see,
        .subject = "app-b",
    } }, &reply.writer, -1);
    try std.testing.expectEqualStrings("asked\n", reply.written());
    try apply(&session, layout.default_output, .confirm, &reply.writer, -1);
    reply.clearRetainingCapacity();
    try apply(&session, layout.default_output, .{ .add = .{
        .holder = "app-b",
        .allow = .capture,
        .subject = "app-a",
    } }, &reply.writer, -1);
    try apply(&session, layout.default_output, .confirm, &reply.writer, -1);

    const first = try rowText(&session, 0, gpa);
    defer gpa.free(first);
    const second = try rowText(&session, 1, gpa);
    defer gpa.free(second);
    try std.testing.expectEqualStrings("app-a see app-b", first);
    try std.testing.expectEqualStrings("app-b capture app-a", second);
    try std.testing.expectError(error.UnknownGrant, rowText(&session, 2, gpa));

    reply.clearRetainingCapacity();
    try apply(&session, layout.default_output, .list, &reply.writer, -1);
    const listed = reply.written();
    try std.testing.expect(std.mem.indexOf(u8, listed, "id holder allow subject by\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, listed, "1 app-a see app-b owner\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, listed, "2 app-b capture app-a owner\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, first, "id ") == null);

    try session.apply(.{ .focus = .{ .id = findTitle(&session, "Terminal") } });
    reply.clearRetainingCapacity();
    try std.testing.expectError(error.NoGrant, pickRow(&session, 0, &reply.writer));
    try std.testing.expectEqual(@as(usize, 2), session.grants.rows.items.len);
    try std.testing.expectEqual(@as(usize, 0), session.grants.asks.items.len);

    try session.apply(.{ .focus = .{ .id = panel } });
    reply.clearRetainingCapacity();
    try pickRow(&session, 0, &reply.writer);
    try std.testing.expectEqualStrings("asked\n", reply.written());
    try std.testing.expectEqual(@as(usize, 2), session.grants.rows.items.len);
    try std.testing.expect(pendingRevoke(&session, 1));
    reply.clearRetainingCapacity();
    try apply(&session, layout.default_output, .list, &reply.writer, -1);
    try std.testing.expect(std.mem.indexOf(u8, reply.written(), "1 app-a see app-b owner\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, reply.written(), "pending revoke 1\n") != null);
    try apply(&session, layout.default_output, .confirm, &reply.writer, -1);
    try std.testing.expectEqual(@as(usize, 1), session.grants.rows.items.len);
    const left = try rowText(&session, 0, gpa);
    defer gpa.free(left);
    try std.testing.expectEqualStrings("app-b capture app-a", left);

    reply.clearRetainingCapacity();
    try apply(&session, layout.default_output, .{ .add = .{
        .holder = "app-a",
        .allow = .manage,
        .subject = "desk",
    } }, &reply.writer, -1);
    try apply(&session, layout.default_output, .confirm, &reply.writer, -1);
    try session.apply(.{ .focus = .{ .title = "Firefox" } });
    reply.clearRetainingCapacity();
    try pickRow(&session, 0, &reply.writer);
    try std.testing.expectEqualStrings("asked\n", reply.written());
    try std.testing.expectEqual(@as(usize, 2), session.grants.rows.items.len);
    try std.testing.expect(pendingRevoke(&session, 2));
    const before = session.windowCount();
    reply.clearRetainingCapacity();
    try openPanel(&session, &reply.writer);
    try std.testing.expectEqual(before, session.windowCount());
    try std.testing.expectEqual(panel, session.focusedId().?);

    try session.apply(.{ .new_window = .{ .title = "Extra" } });
    try session.apply(.undo);
    try std.testing.expectEqual(panel, session.findGrants().?);
}

fn rectsOverlap(a: layout.Rect, b: layout.Rect) bool {
    if (a.width == 0 or a.height == 0 or b.width == 0 or b.height == 0) return false;
    const ax2 = a.x + @as(i32, @intCast(a.width));
    const ay2 = a.y + @as(i32, @intCast(a.height));
    const bx2 = b.x + @as(i32, @intCast(b.width));
    const by2 = b.y + @as(i32, @intCast(b.height));
    return a.x < bx2 and b.x < ax2 and a.y < by2 and b.y < ay2;
}

fn findTitle(session: *layout.Session, title: []const u8) layout.WindowId {
    var index: usize = 0;
    while (index < session.windowCount()) : (index += 1) {
        const view = session.windowView(index);
        if (std.mem.eql(u8, view.title, title)) return view.id;
    }
    return 0;
}
