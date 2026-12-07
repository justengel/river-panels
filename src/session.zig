//! The process River starts.
//!
//! River runs an init command. This is that program: it reads a
//! river-window-management-v1 connection, admits the windows, and writes
//! the proposals and shell geometry this repo already computes. A key line
//! applies the Alt+Tab and workspace bindings.
//!
//! The connection in tests is a fixture, one event per line. The Wayland
//! socket is `wire.zig`, used when `WAYLAND_DISPLAY` is set and no fixture
//! is given.

const std = @import("std");
const layout = @import("layout.zig");
const cli = @import("cli.zig");
const river = @import("river.zig");
const chrome = @import("chrome.zig");
const grants = @import("grants.zig");

pub fn run(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    return runLines(gpa, text, false);
}

/// Session start. The theme loads, then the layout, before the first window.
pub fn runStored(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    return runLines(gpa, text, true);
}

fn runLines(gpa: std.mem.Allocator, text: []const u8, stored: bool) ![]u8 {
    var adapter = try river.Adapter.init(gpa);
    defer adapter.deinit();
    if (stored) loadSessionStores(&adapter.session, gpa);

    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();

    var bindings_sent = false;
    var start: usize = 0;
    while (start < text.len) {
        const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[start..end], " \t\r");
        start = end + 1;
        if (line.len == 0 or line[0] == '#') continue;
        try handle(&adapter, line, &allocating.writer, &bindings_sent, gpa);
    }
    return try allocating.toOwnedSlice();
}

fn loadSessionStores(session: *layout.Session, gpa: std.mem.Allocator) void {
    if (layout.themeStoreFromEnv(gpa)) |path| {
        defer gpa.free(path);
        session.loadTheme(path) catch {};
    } else |_| {}
    if (layout.bindsStoreFromEnv(gpa)) |path| {
        defer gpa.free(path);
        layout.loadBinds(session, path);
    } else |_| {}
    if (layout.idleStoreFromEnv(gpa)) |path| {
        defer gpa.free(path);
        layout.loadIdle(session, path);
    } else |_| {}
    if (layout.layoutStoreFromEnv(gpa)) |path| {
        defer gpa.free(path);
        session.loadLayout(path) catch {};
    } else |_| {}
}

fn handle(
    adapter: *river.Adapter,
    line: []const u8,
    writer: *std.Io.Writer,
    bindings_sent: *bool,
    gpa: std.mem.Allocator,
) !void {
    var rest = line;
    const word = next(&rest);
    if (std.mem.eql(u8, word, "output")) {
        const id = try integer(u32, next(&rest));
        const x = try integer(i32, next(&rest));
        const y = try integer(i32, next(&rest));
        const width = try integer(u32, next(&rest));
        const height = try integer(u32, next(&rest));
        if (rest.len != 0) return error.BadFixture;
        try adapter.push(.{ .output = .{ .id = id, .x = x, .y = y, .width = width, .height = height } });
    } else if (std.mem.eql(u8, word, "window")) {
        const id = try integer(river.Id, next(&rest));
        if (rest.len != 0) return error.BadFixture;
        try adapter.push(.{ .window = id });
    } else if (std.mem.eql(u8, word, "app_id")) {
        const id = try integer(river.Id, next(&rest));
        if (rest.len == 0) return error.BadFixture;
        const text: ?[]const u8 = if (std.mem.eql(u8, rest, "none")) null else rest;
        try adapter.push(.{ .app_id = .{ .window = id, .text = text } });
    } else if (std.mem.eql(u8, word, "title")) {
        const id = try integer(river.Id, next(&rest));
        if (rest.len == 0) return error.BadFixture;
        try adapter.push(.{ .title = .{ .window = id, .text = rest } });
    } else if (std.mem.eql(u8, word, "parent")) {
        const id = try integer(river.Id, next(&rest));
        const parent_word = next(&rest);
        if (rest.len != 0 or parent_word.len == 0) return error.BadFixture;
        const parent: ?river.Id = if (std.mem.eql(u8, parent_word, "none")) null else try integer(river.Id, parent_word);
        try adapter.push(.{ .parent = .{ .window = id, .parent = parent } });
    } else if (std.mem.eql(u8, word, "closed")) {
        const id = try integer(river.Id, next(&rest));
        if (rest.len != 0) return error.BadFixture;
        try adapter.push(.{ .closed = id });
    } else if (std.mem.eql(u8, word, "dimensions")) {
        const id = try integer(river.Id, next(&rest));
        const width = try integer(u32, next(&rest));
        const height = try integer(u32, next(&rest));
        if (rest.len != 0) return error.BadFixture;
        try adapter.push(.{ .dimensions = .{ .window = id, .width = width, .height = height } });
    } else if (std.mem.eql(u8, word, "manage") or std.mem.eql(u8, word, "render")) {
        if (rest.len != 0) return error.BadFixture;
        const manage = std.mem.eql(u8, word, "manage");
        if (manage and !bindings_sent.*) {
            const bindings = try chrome.bindingText(gpa, adapter.session.binds);
            defer gpa.free(bindings);
            try writer.writeAll(bindings);
            bindings_sent.* = true;
        }
        try adapter.push(if (manage) .manage_start else .render_start);
        try writer.writeAll(adapter.proposals());
        try writeShell(adapter, writer, gpa);
    } else if (std.mem.eql(u8, word, "key")) {
        const keysym = try integer(u32, next(&rest));
        const modifiers = try integer(u32, next(&rest));
        const phase = next(&rest);
        if (rest.len != 0) return error.BadFixture;
        adapter.session.noteActivity();
        if (std.mem.eql(u8, phase, "press")) {
            if (adapter.session.isLocked()) {
                adapter.session.typeLock(keysym);
            } else chrome.press(&adapter.session, keysym, modifiers) catch |err| switch (err) {
                error.Unbound, error.NoAsk, error.NoFocusedWindow, error.Locked => {},
                else => |left| return left,
            };
        } else if (std.mem.eql(u8, phase, "release")) {
            if (!adapter.session.isLocked()) try chrome.release(&adapter.session, keysym, modifiers);
        } else return error.BadFixture;
    } else if (std.mem.eql(u8, word, "close")) {
        const id = try integer(river.Id, next(&rest));
        if (rest.len != 0) return error.BadFixture;
        adapter.requestClose(id) catch |err| switch (err) {
            error.Pinned => try writer.print("refused {d}\n", .{id}),
            else => |left| return left,
        };
    } else if (std.mem.eql(u8, word, "command")) {
        if (rest.len == 0) return error.BadFixture;
        var buf: [4096]u8 = undefined;
        const action = cli.parseLine(rest, &buf) catch return error.BadFixture;
        switch (action) {
            .list => {},
            .theme_show => try adapter.session.writeTheme(writer),
            .theme_background => |request| adapter.session.applyBackground(request) catch |err| {
                try writer.print("{s}\n", .{@errorName(err)});
            },
            .theme_preset => |name| adapter.session.applyPreset(name) catch |err| {
                try writer.print("{s}\n", .{@errorName(err)});
            },
            .layout => |cmd| adapter.apply(cmd) catch |err| switch (err) {
                error.Pinned => try writer.writeAll("refused\n"),
                else => |left| return left,
            },
            .grant => |cmd| {
                const output = adapter.output orelse layout.default_output;
                grants.apply(&adapter.session, output, cmd, writer, -1) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                };
            },
            .share => |cmd| {
                const text = cli.runShare(&adapter.session, cmd, gpa) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                    return;
                };
                defer gpa.free(text);
                try writer.writeAll(text);
            },
            .startup => |cmd| layout.runStartup(gpa, cmd, writer) catch |err| {
                try writer.print("{s}\n", .{@errorName(err)});
            },
            .bind => |cmd| {
                const path = layout.bindsStoreFromEnv(gpa) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                    return;
                };
                defer gpa.free(path);
                layout.applyBinds(&adapter.session, path, cmd, writer) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                };
            },
            .screenshot => |shot| {
                var ignored: u8 = 0;
                layout.takeScreenshot(&adapter.session, shot, &ignored, layout.runGrim) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                    return;
                };
                try writer.writeAll("ok\n");
            },
            .idle => |cmd| {
                const path = layout.idleStoreFromEnv(gpa) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                    return;
                };
                defer gpa.free(path);
                layout.loadIdle(&adapter.session, path);
                var allocating: std.Io.Writer.Allocating = .init(gpa);
                defer allocating.deinit();
                layout.applyIdle(&adapter.session, path, cmd, &allocating.writer) catch |err| {
                    try writer.print("{s}\n", .{@errorName(err)});
                    return;
                };
                try writer.writeAll(allocating.written());
            },
        }
    } else return error.BadFixture;
}

fn writeShell(adapter: *river.Adapter, writer: *std.Io.Writer, gpa: std.mem.Allocator) !void {
    if (adapter.session.outputLen() == 0) {
        const output = adapter.output orelse layout.default_output;
        const shell = try chrome.writeShell(&adapter.session, output, adapter.origin_x, adapter.origin_y, gpa);
        defer gpa.free(shell);
        try writer.writeAll(shell);
        return;
    }
    var index: usize = 0;
    while (index < adapter.session.outputLen()) : (index += 1) {
        const info = adapter.session.outputInfo(index);
        const shell = try chrome.writeOutputShell(&adapter.session, info.id, gpa);
        defer gpa.free(shell);
        try writer.writeAll(shell);
    }
}

fn next(rest: *[]const u8) []const u8 {
    const text = std.mem.trimStart(u8, rest.*, " ");
    if (text.len == 0) {
        rest.* = "";
        return "";
    }
    const cut = std.mem.findScalar(u8, text, ' ') orelse text.len;
    rest.* = if (cut == text.len) "" else text[cut + 1 ..];
    return text[0..cut];
}

fn integer(comptime T: type, text: []const u8) !T {
    if (text.len == 0) return error.BadFixture;
    return std.fmt.parseInt(T, text, 10) catch return error.BadFixture;
}

// Same script as examples/session.fixture.
const sample =
    \\# The connection a compositor would report, as a fixture.
    \\output 1 0 0 800 600
    \\window 10
    \\title 10 Firefox
    \\window 11
    \\title 11 Terminal
    \\manage
    \\
;

fn count(haystack: []const u8, needle: []const u8) usize {
    var found: usize = 0;
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, haystack, start, needle)) |at| {
        found += 1;
        start = at + needle.len;
    }
    return found;
}

fn lastAfter(haystack: []const u8, marker: []const u8) []const u8 {
    const at = std.mem.lastIndexOf(u8, haystack, marker) orelse return "";
    return haystack[at + marker.len ..];
}

test "the session admits two windows and emits proposals and shell geometry" {
    const text = try run(std.testing.allocator, sample);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(
        \\binding 65289 8 panel next
        \\binding 65289 9 panel previous
        \\binding 65364 8 workspace next
        \\binding 65362 8 workspace previous
        \\binding 65515 0 overview
        \\binding 65293 8 grant confirm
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
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 38 0 69 28 0 Firefox
        \\tab 1 top 1 107 0 77 28 1 Terminal
        \\content 1 0 28 800 572
        \\
    , text);
}

test "shell coordinates follow the output origin" {
    const text = try run(std.testing.allocator,
        \\output 1 100 40 800 600
        \\window 10
        \\title 10 Firefox
        \\manage
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "set_position 10 100 68\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "shell 1 top 100 40 800 28 name horizontal\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "content 1 100 68 800 572\n") != null);
}

test "Alt+Tab cycles panels and a release does not" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\window 11
        \\title 11 Terminal
        \\manage
        \\key 65289 8 press
        \\manage
        \\key 65289 8 release
        \\manage
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expectEqual(@as(usize, 6), count(text, "binding "));
    try std.testing.expectEqual(@as(usize, 1), count(text, "focus 11\n"));
    try std.testing.expectEqual(@as(usize, 2), count(text, "focus 10\n"));
    try std.testing.expect(std.mem.indexOf(u8, lastAfter(text, "manage_finish\n"), "tab 1 top 0 38 0 69 28 1 Firefox\n") != null);
}

test "Alt+Down moves to the other workspace" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\window 11
        \\title 11 Terminal
        \\manage
        \\command panel move --workspace 2 --name Terminal
        \\command workspace use --id 1
        \\key 65364 8 press
        \\manage
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "hide 10\nset_position 11 0 28\nshow 11\nuse_ssd 11\nset_tiled 11 15\nfocus 11\n") != null);
    const shell = lastAfter(text, "manage_finish\n");
    try std.testing.expect(std.mem.indexOf(u8, shell, "Terminal") != null);
    try std.testing.expect(std.mem.indexOf(u8, shell, "Firefox") == null);
}

test "a render sequence repeats the shell and does not propose a size again" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\window 11
        \\title 11 Terminal
        \\manage
        \\dimensions 11 800 560
        \\render
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expectEqual(@as(usize, 2), count(text, "propose_dimensions "));
    try std.testing.expect(std.mem.indexOf(u8, text, "render_finish\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, lastAfter(text, "render_finish\n"), "shell 1 top ") != null);
}

test "a dialog floats and is not a tab" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\manage
        \\window 12
        \\title 12 Save
        \\parent 12 10
        \\manage
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "place_above 12 10\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "set_position 12 200 164\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Save") == null);
}

test "pinned close is refused and the window stays" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\window 11
        \\title 11 Terminal
        \\manage
        \\command panel pin --name Terminal
        \\close 11
        \\manage
        \\
    );
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "refused 11\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "close ") == null);
    try std.testing.expect(std.mem.indexOf(u8, lastAfter(text, "manage_finish\n"), "Terminal") != null);
}

test "a bad connection line is an error" {
    try std.testing.expectError(error.BadFixture, run(std.testing.allocator, "nope\n"));
}

fn expectOrder(text: []const u8, parts: []const []const u8) !void {
    var start: usize = 0;
    for (parts) |part| {
        const at = std.mem.indexOfPos(u8, text, start, part) orelse {
            std.debug.print("missing `{s}` after {d} in:\n{s}\n", .{ part, start, text });
            return error.TestExpectedEqual;
        };
        start = at + part.len;
    }
}

test "grants are one desk list the owner confirms" {
    const text = try run(std.testing.allocator,
        \\output 1 0 0 800 600
        \\window 10
        \\title 10 Firefox
        \\app_id 10 app-a
        \\window 11
        \\title 11 Terminal
        \\app_id 11 app-b
        \\window 12
        \\title 12 Notes
        \\app_id 12 app-c
        \\window 13
        \\title 13 Solo
        \\manage
        \\command panel focus --name Firefox
        \\command grant see --subject app-b
        \\command grant capture --subject app-b
        \\command grant type --subject app-b
        \\command grant see
        \\command grant list
        \\command grant add --holder app-a --allow see --subject app-b
        \\command grant list
        \\command grant confirm
        \\command grant show
        \\command grant see --subject app-b
        \\command grant see --subject app-c
        \\command grant add --holder app-a --allow see --subject app-b
        \\command grant add --holder app-a --allow see --subject app-a
        \\command grant add --holder app-a --allow full --subject app-b
        \\command panel focus --name Terminal
        \\command grant show
        \\command panel focus --name Firefox
        \\command grant add --holder app-a --allow capture --subject app-b
        \\command grant confirm
        \\command grant add --holder app-a --allow type --subject app-b
        \\command grant confirm
        \\command grant capture --subject app-b
        \\command grant type --subject app-b
        \\command grant revoke --id 2
        \\command grant confirm
        \\command grant capture --subject app-b
        \\command grant revoke --id 3
        \\command grant confirm
        \\command grant type --subject app-b
        \\command grant add --holder app-a --allow folder --subject /home/owner/notes
        \\command grant confirm
        \\command grant list
        \\command grant show
        \\command panel focus --name Terminal
        \\command grant show
        \\command panel focus --name Firefox
        \\command grant add --holder app-a --allow folder --subject notes
        \\command grant add --holder app-a --allow full --subject desk
        \\command grant confirm
        \\command grant see --subject app-c
        \\command grant list
        \\command grant add --holder app-a --allow see --subject app-c
        \\command grant show
        \\command grant confirm
        \\command grant add --holder app-a --allow capture --subject app-c
        \\key 65293 8 press
        \\key 65293 8 release
        \\command grant list
        \\command grant add --holder app-a --allow manage --subject desk
        \\command grant confirm
        \\command grant add --holder app-a --allow see --subject app-d
        \\command grant list
        \\command grant add --holder app-a --allow manage --subject desk
        \\command panel focus --name Terminal
        \\command grant revoke --id 8
        \\command grant list
        \\command grant confirm
        \\command grant list
        \\command panel focus --name Firefox
        \\command grant add --holder app-a --allow see --subject app-e
        \\command grant show
        \\command grant confirm
        \\command panel pin --name Terminal
        \\command grant revoke --id 1
        \\command grant confirm
        \\command panel close --name Terminal
        \\command grant list
        \\command panel move --workspace 2 --name Terminal
        \\command grant list
        \\command workspace use --id 2
        \\command grant list
        \\command panel focus --name Solo
        \\command grant see
        \\command grant add --holder Solo --allow see --subject app-a
        \\command grant confirm
        \\command grant list
        \\
    );
    defer std.testing.allocator.free(text);
    try expectOrder(text, &.{
        "NoGrant\n",
        "NoGrant\n",
        "NoGrant\n",
        "Firefox workspace 1 0 28 800 572\n",
        "id holder allow subject by\n",
        "asked\n",
        "pending app-a see app-b\n",
        "ok\n",
        "generation 2\n",
        "1 app-a see app-b owner\n",
        "Terminal workspace 1 0 28 800 572\n",
        "NoGrant\n",
        "Duplicate\n",
        "OwnWindow\n",
        "BadSubject\n",
        "generation 0\n",
        "asked\n",
        "ok\n",
        "asked\n",
        "ok\n",
        "allowed\n",
        "NoInput\n",
        "asked\n",
        "ok\n",
        "NoGrant\n",
        "asked\n",
        "ok\n",
        "NoGrant\n",
        "asked\n",
        "ok\n",
        "4 app-a folder /home/owner/notes owner\n",
        "4 app-a folder /home/owner/notes owner\n",
        "generation 0\n",
        "Relative\n",
        "asked\n",
        "ok\n",
        "Notes workspace 1 0 28 800 572\n",
        "5 app-a full desk owner\n",
        "asked\n",
        "pending app-a see app-c\n",
        "ok\n",
        "asked\n",
        "7 app-a capture app-c owner\n",
        "asked\n",
        "ok\n",
        "ok\n",
        "9 app-a see app-d app-a\n",
        "SelfManage\n",
        "asked\n",
        "8 app-a manage desk owner\n",
        "ok\n",
        "asked\n",
        "pending app-a see app-e\n",
        "ok\n",
        "refused\n",
        "4 app-a folder /home/owner/notes owner\n",
        "4 app-a folder /home/owner/notes owner\n",
        "4 app-a folder /home/owner/notes owner\n",
        "Solo workspace 1 0 28 800 572\n",
        "asked\n",
        "ok\n",
        "Solo see app-a owner\n",
    });
    try std.testing.expect(std.mem.indexOf(u8, text, "5 app-a full desk owner\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "app-b full") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "app-c full") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "folder notes") == null);
    const after_pin = lastAfter(text, "refused\n");
    try std.testing.expect(std.mem.indexOf(u8, after_pin, "manage desk") == null);
    try std.testing.expect(std.mem.indexOf(u8, after_pin, "see app-b") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "binding 65293 8 grant confirm\n") != null);
}
