//! Print a layout after structured commands, or run the River session.
//! The session reads a fixture connection. It does not open a display.

const std = @import("std");
const layout = @import("layout.zig");
const cli = @import("cli.zig");
const session_mod = @import("session.zig");
const wire = @import("wire.zig");
const grants = @import("grants.zig");

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(init.gpa);
    _ = args.next();
    while (args.next()) |arg| try argv.append(init.gpa, arg);

    if (argv.items.len > 0 and std.mem.eql(u8, argv.items[0], "share-pick")) {
        if (argv.items.len != 1) {
            std.process.exit(1);
        }
        const runtime = init.environ_map.get("XDG_RUNTIME_DIR") orelse std.process.exit(1);
        const line = wire.sharePick(init.gpa, runtime) catch std.process.exit(1);
        defer init.gpa.free(line);
        try std.Io.File.stdout().writeStreamingAll(init.io, line);
        return;
    }

    if (argv.items.len > 0 and std.mem.eql(u8, argv.items[0], "session")) {
        try runSession(init, argv.items[1..]);
        return;
    }

    var buf: [4096]u8 = undefined;
    const invocation = cli.parseInvocation(argv.items, &buf) catch {
        try writeUsage(init.io);
        std.process.exit(1);
    };

    if (invocation.live) {
        if (invocation.action == null) {
            try writeUsage(init.io);
            std.process.exit(1);
        }
        const runtime = init.environ_map.get("XDG_RUNTIME_DIR") orelse {
            try report(init.io, init.gpa, "no XDG_RUNTIME_DIR\n", .{});
            std.process.exit(1);
        };
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(init.gpa);
        for (invocation.command, 0..) |token, index| {
            if (index != 0) try line.append(init.gpa, ' ');
            try writeQuoted(&line, init.gpa, token);
        }
        try line.append(init.gpa, '\n');
        const reply = wire.exchange(init.gpa, runtime, line.items) catch {
            try report(init.io, init.gpa, "no river-panels session\n", .{});
            std.process.exit(1);
        };
        defer init.gpa.free(reply);
        try std.Io.File.stdout().writeStreamingAll(init.io, reply);
        if (grantFailed(reply)) std.process.exit(1);
        return;
    }

    var session = try layout.Session.init(init.gpa);
    defer session.deinit();

    if (invocation.script) |path| {
        const text = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(1 << 20));
        defer init.gpa.free(text);
        try applyScript(&session, text, init.io, init.gpa);
        try printListing(&session, .{ .json = invocation.json }, init.io, init.gpa);
        return;
    }

    const loaded: ?[]u8 = if (invocation.session) |path| try readSession(init.io, init.gpa, path) else null;
    defer if (loaded) |text| init.gpa.free(text);
    if (invocation.session != null) try applyScript(&session, loaded orelse "", init.io, init.gpa);

    const action = invocation.action orelse {
        try writeUsage(init.io);
        std.process.exit(1);
    };
    var listing = cli.ListRequest{ .json = invocation.json };
    switch (action) {
        .grant => |cmd| {
            var allocating: std.Io.Writer.Allocating = .init(init.gpa);
            defer allocating.deinit();
            grants.apply(&session, layout.default_output, cmd, &allocating.writer, -1) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            if (invocation.session) |path| {
                try saveCommand(init.io, init.gpa, path, loaded orelse "", invocation.command);
            }
            try std.Io.File.stdout().writeStreamingAll(init.io, allocating.written());
            return;
        },
        .theme_background => |request| session.applyBackground(request) catch |err| {
            try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
            std.process.exit(1);
        },
        .theme_preset => |name| session.applyPreset(name) catch |err| {
            try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
            std.process.exit(1);
        },
        .theme_show => {
            const text = try session.themeText(init.gpa);
            defer init.gpa.free(text);
            try std.Io.File.stdout().writeStreamingAll(init.io, text);
            return;
        },
        .share => |cmd| {
            const text = cli.runShare(&session, cmd, init.gpa) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            defer init.gpa.free(text);
            try std.Io.File.stdout().writeStreamingAll(init.io, text);
            return;
        },
        .startup => |cmd| {
            var allocating: std.Io.Writer.Allocating = .init(init.gpa);
            defer allocating.deinit();
            layout.runStartup(init.gpa, cmd, &allocating.writer) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            try std.Io.File.stdout().writeStreamingAll(init.io, allocating.written());
            return;
        },
        .bind => |cmd| {
            const path = layout.bindsStoreFromEnv(init.gpa) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            defer init.gpa.free(path);
            layout.loadBinds(&session, path);
            var allocating: std.Io.Writer.Allocating = .init(init.gpa);
            defer allocating.deinit();
            layout.applyBinds(&session, path, cmd, &allocating.writer) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            try std.Io.File.stdout().writeStreamingAll(init.io, allocating.written());
            return;
        },
        .screenshot => |shot| {
            var ignored: u8 = 0;
            layout.takeScreenshot(&session, shot, &ignored, layout.runGrim) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            try std.Io.File.stdout().writeStreamingAll(init.io, "ok\n");
            return;
        },
        .idle => |cmd| {
            const path = layout.idleStoreFromEnv(init.gpa) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            defer init.gpa.free(path);
            layout.loadIdle(&session, path);
            var allocating: std.Io.Writer.Allocating = .init(init.gpa);
            defer allocating.deinit();
            layout.applyIdle(&session, path, cmd, &allocating.writer) catch |err| {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
                std.process.exit(1);
            };
            try std.Io.File.stdout().writeStreamingAll(init.io, allocating.written());
            return;
        },
        .list => |spec| {
            listing.workspaces = spec.workspaces;
            listing.outputs = spec.outputs;
            listing.json = listing.json or spec.json;
        },
        .layout => |cmd| session.apply(cmd) catch |err| {
            if (err == error.Pinned) {
                try report(init.io, init.gpa, "refused to close (pinned)\n", .{});
            } else {
                try report(init.io, init.gpa, "{s}\n", .{@errorName(err)});
            }
            std.process.exit(1);
        },
    }

    if (invocation.session) |path| {
        if (action != .list) try saveCommand(init.io, init.gpa, path, loaded orelse "", invocation.command);
    }
    try printListing(&session, listing, init.io, init.gpa);
}

fn readSession(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => |left| return left,
    };
}

fn applyScript(session: *layout.Session, text: []const u8, io: std.Io, gpa: std.mem.Allocator) !void {
    var start: usize = 0;
    var line_no: usize = 1;
    while (start < text.len) {
        const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[start..end], " \t\r");
        const current = line_no;
        start = end + 1;
        line_no += 1;
        if (line.len == 0 or line[0] == '#') continue;

        var buf: [4096]u8 = undefined;
        const action = cli.parseLine(line, &buf) catch |err| {
            try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
            return err;
        };
        switch (action) {
            .list, .theme_show => {},
            .share => |cmd| {
                const reply = cli.runShare(session, cmd, gpa) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
                gpa.free(reply);
            },
            .theme_background => |request| session.applyBackground(request) catch |err| {
                try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                return err;
            },
            .theme_preset => |name| session.applyPreset(name) catch |err| {
                try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                return err;
            },
            .grant => |cmd| {
                var allocating: std.Io.Writer.Allocating = .init(gpa);
                defer allocating.deinit();
                grants.apply(session, layout.default_output, cmd, &allocating.writer, -1) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
            },
            .startup => |cmd| {
                var allocating: std.Io.Writer.Allocating = .init(gpa);
                defer allocating.deinit();
                layout.runStartup(gpa, cmd, &allocating.writer) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
            },
            .bind => |cmd| {
                const path = layout.bindsStoreFromEnv(gpa) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
                defer gpa.free(path);
                layout.loadBinds(session, path);
                var allocating: std.Io.Writer.Allocating = .init(gpa);
                defer allocating.deinit();
                layout.applyBinds(session, path, cmd, &allocating.writer) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
            },
            .screenshot => |shot| {
                var ignored: u8 = 0;
                layout.takeScreenshot(session, shot, &ignored, layout.runGrim) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
            },
            .idle => |cmd| {
                const path = layout.idleStoreFromEnv(gpa) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
                defer gpa.free(path);
                layout.loadIdle(session, path);
                var allocating: std.Io.Writer.Allocating = .init(gpa);
                defer allocating.deinit();
                layout.applyIdle(session, path, cmd, &allocating.writer) catch |err| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
                    return err;
                };
            },
            .layout => |cmd| session.apply(cmd) catch |err| switch (err) {
                error.Pinned => try report(io, gpa, "line {}: refused to close (pinned)\n", .{current}),
                else => |left| {
                    try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(left), line });
                    return left;
                },
            },
        }
    }
}

fn saveCommand(io: std.Io, gpa: std.mem.Allocator, path: []const u8, previous: []const u8, tokens: []const []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, previous);
    if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') try out.append(gpa, '\n');
    for (tokens, 0..) |token, index| {
        if (index != 0) try out.append(gpa, ' ');
        try writeQuoted(&out, gpa, token);
    }
    try out.append(gpa, '\n');
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

fn writeQuoted(out: *std.ArrayList(u8), gpa: std.mem.Allocator, token: []const u8) !void {
    var plain = true;
    for (token) |byte| if (byte == ' ' or byte == '"' or byte == '\\' or byte == '\n') {
        plain = false;
    };
    if (plain) {
        try out.appendSlice(gpa, token);
        return;
    }
    try out.append(gpa, '"');
    for (token) |byte| {
        if (byte == '"' or byte == '\\') try out.append(gpa, '\\');
        try out.append(gpa, byte);
    }
    try out.append(gpa, '"');
}

fn printListing(session: *const layout.Session, listing: cli.ListRequest, io: std.Io, gpa: std.mem.Allocator) !void {
    const text = if (listing.outputs)
        try cli.writeOutputs(session, listing.json, gpa)
    else if (listing.workspaces)
        try cli.writeWorkspaces(session, listing.json, gpa)
    else
        try cli.writeList(session, layout.default_output, listing.json, gpa);
    defer gpa.free(text);
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

fn grantFailed(reply: []const u8) bool {
    const line = std.mem.trim(u8, reply, " \t\r\n");
    const names = [_][]const u8{
        "NoGrant",    "NoInput",         "Duplicate",    "OwnWindow",
        "Relative",   "BadSubject",      "UnknownGrant", "SelfManage",
        "NoAsk",      "NoFocusedWindow", "Pinned",       "bad",
        "BadCommand", "BadFlag",         "MissingFlag",
    };
    for (names) |name| if (std.mem.eql(u8, line, name)) return true;
    return false;
}

fn report(io: std.Io, gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();
    try allocating.writer.print(fmt, args);
    try std.Io.File.stderr().writeStreamingAll(io, allocating.written());
}

fn runSession(init: std.process.Init, args: []const []const u8) !void {
    var fixture: ?[]const u8 = null;
    var index: usize = 0;
    while (index < args.len) {
        if (std.mem.eql(u8, args[index], "--fixture")) {
            if (index + 1 >= args.len) {
                try writeUsage(init.io);
                std.process.exit(1);
            }
            fixture = args[index + 1];
            index += 2;
            continue;
        }
        try writeUsage(init.io);
        std.process.exit(1);
    }

    if (fixture == null) {
        if (init.environ_map.get("WAYLAND_DISPLAY")) |name| {
            if (name.len > 0) {
                const runtime = init.environ_map.get("XDG_RUNTIME_DIR");
                wire.runWayland(init.gpa, name, runtime) catch |err| {
                    try report(init.io, init.gpa, "could not join the Wayland display: {s}\n", .{@errorName(err)});
                    std.process.exit(1);
                };
                return;
            }
        }
    }

    const text = if (fixture) |path|
        try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(1 << 20))
    else blk: {
        var buffer: [8192]u8 = undefined;
        var reader = std.Io.File.stdin().readerStreaming(init.io, &buffer);
        break :blk try reader.interface.allocRemaining(init.gpa, .limited(1 << 20));
    };
    defer init.gpa.free(text);

    const out = try session_mod.runStored(init.gpa, text);
    defer init.gpa.free(out);
    try std.Io.File.stdout().writeStreamingAll(init.io, out);
}

fn writeUsage(io: std.Io) !void {
    try std.Io.File.stderr().writeStreamingAll(io,
        \\usage: river-panels run <file> [--json]
        \\       river-panels [--json] [--session <file>] <command>
        \\       river-panels --live <command>
        \\       river-panels session [--fixture <file>]
        \\       river-panels share-pick
        \\
        \\panel add|open --name NAME [--edge top|bottom|left|right] [--float]
        \\panel close|pin|unpin|collapse|expand|maximize|flyout|dock [--name NAME]
        \\panel restore
        \\panel focus --name NAME
        \\panel float [--name NAME] [--x N --y N --width N --height N]
        \\panel icon --image PATH|none [--name NAME]
        \\panel move --workspace ID [--name NAME]
        \\panel move --pane focused [--name NAME]
        \\split --direction up|down|left|right
        \\split ratio --percent N [--node ID]
        \\theme set [--bar RRGGBB --selected RRGGBB --unselected RRGGBB --glyph RRGGBB --glyph-selected RRGGBB] [--bar-size N] [--padding N] [--gap N] [--label-size N] [--radius N] [--border N] [--border-color RRGGBB] [--hover RRGGBB] [--font PATH]
        \\theme show
        \\theme background --color RRGGBB
        \\theme background --image PATH
        \\tabs place --edge top|bottom|left|right [--name NAME]
        \\tabs label --mode name|icon|id|vertical-text
        \\tabs names --orientation horizontal|vertical
        \\panel next
        \\panel previous
        \\visit [--name NAME]
        \\visit end [--name NAME]
        \\grant add --holder APP --allow see|capture|type|folder|full|manage --subject SUBJECT
        \\grant revoke --id ID
        \\grant confirm
        \\grant list
        \\grant panel
        \\grant show
        \\grant watch
        \\grant see [--subject APP]
        \\grant capture --subject APP
        \\grant type --subject APP
        \\workspace use --id ID
        \\workspace list [--json]
        \\workspace next
        \\workspace previous
        \\list [--json]
        \\undo
        \\layout save
        \\layout clear
        \\session startup --add COMMAND
        \\session startup --list
        \\session startup --remove N
        \\session screenshot --output ID --file PATH
        \\session idle --seconds N
        \\session idle --show
        \\bind set --action panel-next|panel-previous|workspace-next|workspace-previous|lock --key NAME [--mod1] [--shift] [--ctrl] [--logo]
        \\bind list
        \\bind reset
        \\
    );
}

test "sample script keeps the pinned window and builds both workspaces" {
    const text = @import("desk").text;
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();

    var start: usize = 0;
    var refused: usize = 0;
    while (start < text.len) {
        const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[start..end], " \t\r");
        start = end + 1;
        if (line.len == 0 or line[0] == '#') continue;
        var buf: [256]u8 = undefined;
        const action = try cli.parseLine(line, &buf);
        switch (action) {
            .list, .theme_show => {},
            .share => |cmd| {
                const reply = cli.runShare(&session, cmd, std.testing.allocator) catch |err| return err;
                std.testing.allocator.free(reply);
            },
            .theme_background => |request| try session.applyBackground(request),
            .theme_preset => |name| try session.applyPreset(name),
            .grant => |cmd| {
                var allocating: std.Io.Writer.Allocating = .init(std.testing.allocator);
                defer allocating.deinit();
                try grants.apply(&session, layout.default_output, cmd, &allocating.writer, -1);
            },
            .startup, .bind, .screenshot, .idle => {},
            .layout => |cmd| session.apply(cmd) catch |err| switch (err) {
                error.Pinned => {
                    refused += 1;
                    continue;
                },
                else => return err,
            },
        }
    }
    try std.testing.expectEqual(@as(usize, 1), refused);
    try std.testing.expect(session.findTitle("Notes") != null);
    try std.testing.expect(session.findTitle("Terminal") != null);

    const columns = try cli.writeList(&session, layout.default_output, false, std.testing.allocator);
    defer std.testing.allocator.free(columns);
    try std.testing.expect(std.mem.indexOf(u8, columns, "100 108 400 252") != null);

    var notes = false;
    var terminal = false;
    var firefox = false;
    var line_start: usize = 0;
    while (line_start < columns.len) {
        const line_end = std.mem.findScalarPos(u8, columns, line_start, '\n') orelse columns.len;
        const line = columns[line_start..line_end];
        line_start = line_end + 1;
        var fields: [12][]const u8 = undefined;
        var rest = line;
        var count: usize = 0;
        while (count < fields.len and rest.len > 0) {
            const cut = std.mem.findScalar(u8, rest, ' ') orelse rest.len;
            fields[count] = rest[0..cut];
            count += 1;
            rest = if (cut == rest.len) "" else rest[cut + 1 ..];
        }
        if (count < 12) continue;
        if (std.mem.eql(u8, rest, "Notes")) {
            notes = true;
            try std.testing.expectEqualStrings("1", fields[8]);
            try std.testing.expectEqualStrings("1", fields[9]);
        } else if (std.mem.eql(u8, rest, "Terminal")) {
            terminal = true;
            try std.testing.expectEqualStrings("2", fields[1]);
        } else if (std.mem.eql(u8, rest, "Firefox")) {
            firefox = true;
            try std.testing.expectEqualStrings("1", fields[11]);
        }
    }
    try std.testing.expect(notes and terminal and firefox);
}
