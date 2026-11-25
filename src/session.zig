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

pub fn run(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var adapter = try river.Adapter.init(gpa);
    defer adapter.deinit();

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
            const bindings = try chrome.bindingText(gpa);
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
        if (std.mem.eql(u8, phase, "press")) {
            try chrome.press(&adapter.session, keysym, modifiers);
        } else if (std.mem.eql(u8, phase, "release")) {
            try chrome.release(keysym, modifiers);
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
            .layout => |cmd| adapter.apply(cmd) catch |err| switch (err) {
                error.Pinned => try writer.writeAll("refused\n"),
                else => |left| return left,
            },
        }
    } else return error.BadFixture;
}

fn writeShell(adapter: *river.Adapter, writer: *std.Io.Writer, gpa: std.mem.Allocator) !void {
    const output = adapter.output orelse layout.default_output;
    const shell = try chrome.writeShell(&adapter.session, output, adapter.origin_x, adapter.origin_y, gpa);
    defer gpa.free(shell);
    try writer.writeAll(shell);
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
        \\tab 1 top 0 0 0 400 28 0 Firefox
        \\tab 1 top 1 400 0 400 28 1 Terminal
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
    try std.testing.expectEqual(@as(usize, 4), count(text, "binding "));
    try std.testing.expectEqual(@as(usize, 1), count(text, "focus 11\n"));
    try std.testing.expectEqual(@as(usize, 2), count(text, "focus 10\n"));
    try std.testing.expect(std.mem.indexOf(u8, lastAfter(text, "manage_finish\n"), "tab 1 top 0 0 0 400 28 1 Firefox\n") != null);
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
