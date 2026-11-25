const std = @import("std");

test "the wayland session entry starts river-panels" {
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "share/wayland-sessions/river-panels.desktop", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Name=River Panels\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Exec=river -c \"river-panels session\"\n") != null);
}

test "two outputs share one workspace list and a window tiles on the output it is moved to" {
    const layout = @import("layout.zig");
    const cli = @import("cli.zig");

    // One output keeps today's tiling: the content sits under the bar on the rect arrange is given.
    {
        var alone = try layout.Session.init(std.testing.allocator);
        defer alone.deinit();
        try alone.noteOutput(1, 800, 600);
        try apply(&alone, "panel add --name Solo");
        var arranged = try alone.arrange(.{ .x = 0, .y = 0, .width = 800, .height = 600 }, alone.gpa);
        defer arranged.deinit();
        const spot = arranged.placement(alone.findTitle("Solo").?).?;
        try std.testing.expect(spot.visible);
        try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, spot.rect);
        const listed = try cli.writeOutputs(&alone, false, std.testing.allocator);
        defer std.testing.allocator.free(listed);
        try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 1\n", listed);
    }

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.noteOutput(1, 800, 600);
    try apply(&session, "panel add --name Firefox");
    const firefox = session.findTitle("Firefox").?;
    // A new output starts empty. The window that already exists stays on output 1.
    try session.noteOutput(2, 1280, 720);

    var buf: [64]u8 = undefined;
    const plain = try cli.parseLine("output list", &buf);
    try std.testing.expect(plain.list.outputs);
    try std.testing.expect(!plain.list.json);
    const as_json = try cli.parseLine("output list --json", &buf);
    try std.testing.expect(as_json.list.outputs);
    try std.testing.expect(as_json.list.json);

    const columns = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(columns);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 1\n2 1280 720 1 0\n", columns);
    const json = try cli.writeOutputs(&session, true, std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"id\":1,\"width\":800,\"height\":600,\"factor\":1,\"panels\":1}") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"id\":2,\"width\":1280,\"height\":720,\"factor\":1,\"panels\":0}") != null);

    const parsed = try cli.parseLine("panel move --output 2", &buf);
    try std.testing.expectEqual(@as(u32, 2), parsed.layout.move_to_output.output);
    try apply(&session, "panel move --output 2");

    var on_second = try session.arrangeOutput(2, std.testing.allocator);
    const tiled = on_second.placement(firefox).?;
    try std.testing.expect(tiled.visible);
    try std.testing.expect(!tiled.floating);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 1280, .height = 692 }, tiled.rect);
    on_second.deinit();
    var on_first = try session.arrangeOutput(1, std.testing.allocator);
    if (on_first.placement(firefox)) |spot| try std.testing.expect(!spot.visible);
    on_first.deinit();

    const moved = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(moved);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 0\n2 1280 720 1 1\n", moved);

    try std.testing.expectError(error.UnknownOutput, apply(&session, "panel move --output 9"));
    const refused = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(refused);
    try std.testing.expectEqualStrings(moved, refused);

    try apply(&session, "panel move --output 2");
    const again = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(again);
    try std.testing.expectEqualStrings(moved, again);

    try apply(&session, "undo");
    const undone = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(undone);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 1\n2 1280 720 1 0\n", undone);
    var back = try session.arrangeOutput(1, std.testing.allocator);
    defer back.deinit();
    const restored = back.placement(firefox).?;
    try std.testing.expect(restored.visible);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, restored.rect);

    // One workspace list for the whole desk. The window is on one workspace and one output.
    const desks = try cli.writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(desks);
    try std.testing.expectEqualStrings("id current panels\n1 1 1\n", desks);
    try apply(&session, "workspace use --id 2");
    var hidden = try session.arrangeOutput(1, std.testing.allocator);
    defer hidden.deinit();
    if (hidden.placement(firefox)) |spot| try std.testing.expect(!spot.visible);
    const still = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(still);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 1\n2 1280 720 1 0\n", still);
    const desks_after = try cli.writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(desks_after);
    try std.testing.expect(std.mem.startsWith(u8, desks_after, "id current panels\n"));
    try std.testing.expect(std.mem.indexOf(u8, desks_after, "1 0 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, desks_after, "2 1 0\n") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, desks_after, "id current panels\n"));

    try session.noteOutput(3, 640, 480);
    const empty = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(empty);
    try std.testing.expect(std.mem.indexOf(u8, empty, "3 640 480 1 0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, empty, "1 800 600 1 1\n") != null);
}

test "output scale lays a monitor out in logical pixels and one undo restores the factor" {
    const layout = @import("layout.zig");
    const cli = @import("cli.zig");
    const chrome = @import("chrome.zig");

    // river-window-management-v1 does not report a scale, so the factor starts at 1.
    // One output at that factor keeps today's content rectangle.
    var alone = try layout.Session.init(std.testing.allocator);
    defer alone.deinit();
    try alone.noteOutput(1, 800, 600);
    try apply(&alone, "panel add --name Solo");
    var today = try alone.arrangeOutput(1, std.testing.allocator);
    defer today.deinit();
    const solo = alone.findTitle("Solo").?;
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 800, .height = 572 }, today.placement(solo).?.rect);
    const one = try cli.writeOutputs(&alone, false, std.testing.allocator);
    defer std.testing.allocator.free(one);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 1\n", one);
    const one_shell = try chrome.writeOutputShell(&alone, 1, std.testing.allocator);
    defer std.testing.allocator.free(one_shell);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 1 Solo
        \\content 1 0 28 800 572
        \\
    , one_shell);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.noteOutput(1, 800, 600);
    try session.noteOutput(2, 1280, 720);
    try apply(&session, "panel add --name Firefox");
    try apply(&session, "panel move --output 2");
    const firefox = session.findTitle("Firefox").?;

    var physical = try session.arrangeOutput(2, std.testing.allocator);
    defer physical.deinit();
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 1280, .height = 692 }, physical.placement(firefox).?.rect);

    var buf: [64]u8 = undefined;
    const parsed = try cli.parseLine("output scale --id 2 --factor 2", &buf);
    try std.testing.expectEqual(@as(u32, 2), parsed.layout.set_output_factor.output);
    try std.testing.expectEqual(@as(u32, 2), parsed.layout.set_output_factor.factor);
    try apply(&session, "output scale --id 2 --factor 2");

    var logical = try session.arrangeOutput(2, std.testing.allocator);
    defer logical.deinit();
    const tiled = logical.placement(firefox).?;
    try std.testing.expect(tiled.visible);
    try std.testing.expect(!tiled.floating);
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 640, .height = 332 }, tiled.rect);
    var other = try session.arrangeOutput(1, std.testing.allocator);
    defer other.deinit();
    try std.testing.expect(other.placement(firefox) == null or !other.placement(firefox).?.visible);

    const shell = try chrome.writeOutputShell(&session, 2, std.testing.allocator);
    defer std.testing.allocator.free(shell);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 640 28 name horizontal
        \\tab 1 top 0 0 0 640 28 1 Firefox
        \\content 1 0 28 640 332
        \\
    , shell);

    const listed = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(listed);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 0\n2 1280 720 2 1\n", listed);
    const json = try cli.writeOutputs(&session, true, std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"id\":2,\"width\":1280,\"height\":720,\"factor\":2,\"panels\":1}") != null);

    try std.testing.expectError(error.BadFlag, apply(&session, "output scale --id 2 --factor 0"));
    try std.testing.expectError(error.UnknownOutput, apply(&session, "output scale --id 9 --factor 3"));
    const kept = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings(listed, kept);

    try apply(&session, "undo");
    const restored = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(restored);
    try std.testing.expectEqualStrings("id width height factor panels\n1 800 600 1 0\n2 1280 720 1 1\n", restored);
    var back = try session.arrangeOutput(2, std.testing.allocator);
    defer back.deinit();
    try std.testing.expectEqual(layout.Rect{ .x = 0, .y = 28, .width = 1280, .height = 692 }, back.placement(firefox).?.rect);
    const bar = try chrome.writeOutputShell(&session, 2, std.testing.allocator);
    defer std.testing.allocator.free(bar);
    try std.testing.expect(std.mem.indexOf(u8, bar, "shell 1 top 0 0 1280 28 name horizontal\n") != null);
}

test "a passphrase locks every output and undo does not unlock" {
    const layout = @import("layout.zig");
    const chrome = @import("chrome.zig");
    const grants = @import("grants.zig");
    const store = "/tmp/river-panels-lock-e37a/lock";
    _ = std.os.linux.unlink(store);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.loadLock(store);
    try session.noteOutputAt(1, 0, 0, 800, 600);
    try session.noteOutputAt(2, 800, 0, 1280, 720);

    try std.testing.expectError(error.NoPassphrase, apply(&session, "session lock"));
    try std.testing.expect(!session.isLocked());
    const open = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(open);
    try std.testing.expectEqualStrings("", open);

    const depth = session.undoDepth();
    try apply(&session, "session password --password river-panels-secret");
    try std.testing.expectEqual(depth, session.undoDepth());
    const stored = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, store, std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(stored);
    try std.testing.expect(stored.len > 0);
    try std.testing.expect(std.mem.indexOf(u8, stored, "river-panels-secret") == null);
    try std.testing.expect(std.mem.indexOf(u8, store, "river-panels/src") == null);

    var again = try layout.Session.init(std.testing.allocator);
    defer again.deinit();
    try again.loadLock(store);
    try again.noteOutput(1, 800, 600);
    try apply(&again, "session lock");
    try std.testing.expect(again.isLocked());
    try apply(&again, "session unlock --password river-panels-secret");
    try std.testing.expect(!again.isLocked());

    try apply(&session, "panel add --name Firefox");
    const added = session.undoDepth();
    try apply(&session, "undo");
    try std.testing.expect(session.findTitle("Firefox") == null);
    try std.testing.expectEqual(depth, session.undoDepth());
    try apply(&session, "session lock");
    try apply(&session, "session unlock --password river-panels-secret");
    try apply(&session, "panel add --name Firefox");
    try std.testing.expectEqual(added, session.undoDepth());

    try apply(&session, "session lock");
    try std.testing.expect(session.isLocked());
    try std.testing.expectEqual(added, session.undoDepth());
    const covered = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(covered);
    try std.testing.expectEqualStrings(
        \\cover 1 0 0 800 600
        \\cover 2 800 0 1280 720
        \\
    , covered);

    try std.testing.expectError(error.Locked, apply(&session, "panel add --name Terminal"));
    try std.testing.expect(session.findTitle("Terminal") == null);
    try std.testing.expectError(error.Locked, apply(&session, "undo"));
    try std.testing.expect(session.isLocked());
    try std.testing.expect(session.findTitle("Firefox") != null);
    try std.testing.expectError(error.Locked, apply(&session, "session password --password other-secret"));
    try std.testing.expectError(error.Locked, apply(&session, "session lock"));
    var sink: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer sink.deinit();
    try std.testing.expectError(error.Locked, grants.apply(&session, .{ .x = 0, .y = 0, .width = 800, .height = 600 }, .list, &sink.writer, -1));

    try std.testing.expectError(error.BadPassword, apply(&session, "session unlock --password nope"));
    try std.testing.expect(session.isLocked());
    const still = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(still);
    try std.testing.expectEqualStrings(covered, still);

    try apply(&session, "session unlock --password river-panels-secret");
    try std.testing.expect(!session.isLocked());
    const gone = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(gone);
    try std.testing.expectEqualStrings("", gone);
    try std.testing.expectEqual(added, session.undoDepth());
    try apply(&session, "undo");
    try std.testing.expect(!session.isLocked());
    try std.testing.expect(session.findTitle("Firefox") == null);
    try apply(&session, "session lock");
    try std.testing.expect(session.isLocked());
}

test "session share offers one output and undo does not start or stop it" {
    const layout = @import("layout.zig");
    const store = "/tmp/river-panels-share-e37a/lock";
    const stray = "/tmp/river-panels-share-e37a/share";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink(stray);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.loadLock(store);
    try session.noteOutputAt(1, 0, 0, 800, 600);
    try session.noteOutputAt(2, 800, 0, 1280, 720);
    try session.noteOutputName(1, "eDP-1");
    try session.noteOutputName(2, "DP-1");

    const depth = session.undoDepth();
    const none = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(none);
    try std.testing.expectEqualStrings("none\n", none);
    try std.testing.expectEqual(depth, session.undoDepth());

    try apply(&session, "session password --password river-panels-secret");
    try std.testing.expectEqual(depth, session.undoDepth());
    try apply(&session, "session lock");
    try std.testing.expectError(error.Locked, shareLine(&session, "session share --output 2"));
    try std.testing.expectError(error.Locked, shareLine(&session, "session share --window Firefox"));
    try std.testing.expectError(error.Locked, shareLine(&session, "session share show"));
    try std.testing.expectError(error.Locked, shareLine(&session, "session share stop"));
    try apply(&session, "session unlock --password river-panels-secret");
    const still_none = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(still_none);
    try std.testing.expectEqualStrings("none\n", still_none);
    try std.testing.expectEqual(depth, session.undoDepth());

    try std.testing.expectError(error.BadFlag, shareLine(&session, "session share --output 2 --window Firefox"));
    try std.testing.expectError(error.UnknownOutput, shareLine(&session, "session share --output 9"));
    const refused = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(refused);
    try std.testing.expectEqualStrings("none\n", refused);

    const offered = try shareLine(&session, "session share --output 2");
    defer std.testing.allocator.free(offered);
    try std.testing.expectEqualStrings("ok\n", offered);
    const shown = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(shown);
    try std.testing.expectEqualStrings("2 DP-1\n", shown);
    try std.testing.expectEqual(depth, session.undoDepth());

    try session.apply(.{ .new_window = .{ .title = "Firefox" } });
    try session.apply(.{ .move_to_output = .{ .target = .{ .title = "Firefox" }, .output = 2 } });
    try session.apply(.{ .new_window = .{ .title = "Save", .parent = .{ .title = "Firefox" } } });
    const dialog = try shareLine(&session, "session share --window Save");
    defer std.testing.allocator.free(dialog);
    try std.testing.expectEqualStrings("ok\n", dialog);
    const whole = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(whole);
    try std.testing.expectEqualStrings("2 DP-1\n", whole);
    try std.testing.expect(std.mem.indexOf(u8, whole, "400") == null);

    try std.testing.expectError(error.UnknownWindow, shareLine(&session, "session share --window Missing"));
    const kept = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings("2 DP-1\n", kept);

    const placed = session.undoDepth();
    try session.apply(.{ .new_window = .{ .title = "Terminal" } });
    const moved = try shareLine(&session, "session share --window Terminal");
    defer std.testing.allocator.free(moved);
    try std.testing.expectEqualStrings("ok\n", moved);
    const home = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(home);
    try std.testing.expectEqualStrings("1 eDP-1\n", home);
    try std.testing.expectEqual(placed + 1, session.undoDepth());

    try session.apply(.undo);
    try std.testing.expect(session.findTitle("Terminal") == null);
    try std.testing.expectEqual(placed, session.undoDepth());
    const stayed = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(stayed);
    try std.testing.expectEqualStrings("1 eDP-1\n", stayed);

    const stopped = try shareLine(&session, "session share stop");
    defer std.testing.allocator.free(stopped);
    try std.testing.expectEqualStrings("ok\n", stopped);
    const cleared = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(cleared);
    try std.testing.expectEqualStrings("none\n", cleared);
    try std.testing.expectEqual(placed, session.undoDepth());
    try session.apply(.undo);
    const not_restored = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(not_restored);
    try std.testing.expectEqualStrings("none\n", not_restored);

    const again = try shareLine(&session, "session share --output 2");
    defer std.testing.allocator.free(again);
    try std.testing.expectEqualStrings("ok\n", again);
    const replaced = try shareLine(&session, "session share --output 1");
    defer std.testing.allocator.free(replaced);
    try std.testing.expectEqualStrings("ok\n", replaced);
    const latest = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(latest);
    try std.testing.expectEqualStrings("1 eDP-1\n", latest);
    try session.apply(.undo);
    const after_undo = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(after_undo);
    try std.testing.expectEqualStrings("1 eDP-1\n", after_undo);

    try apply(&session, "session lock");
    try std.testing.expectError(error.Locked, shareLine(&session, "session share stop"));
    try apply(&session, "session unlock --password river-panels-secret");
    const held = try shareLine(&session, "session share show");
    defer std.testing.allocator.free(held);
    try std.testing.expectEqualStrings("1 eDP-1\n", held);

    const hashed = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, store, std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(hashed);
    try std.testing.expect(std.mem.indexOf(u8, hashed, "DP-1") == null);
    try std.testing.expect(std.mem.indexOf(u8, hashed, "eDP-1") == null);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().readFileAlloc(std.testing.io, stray, std.testing.allocator, .limited(64)));
}

fn shareLine(session: *@import("layout.zig").Session, line: []const u8) ![]u8 {
    const cli = @import("cli.zig");
    var buf: [128]u8 = undefined;
    const action = try cli.parseLine(line, &buf);
    switch (action) {
        .share => |cmd| return cli.runShare(session, cmd, std.testing.allocator),
        else => return error.BadCommand,
    }
}

fn apply(session: *@import("layout.zig").Session, line: []const u8) !void {
    const cli = @import("cli.zig");
    var buf: [128]u8 = undefined;
    const action = try cli.parseLine(line, &buf);
    switch (action) {
        .layout => |cmd| try session.apply(cmd),
        else => return error.BadCommand,
    }
}

test {
    std.testing.refAllDecls(@import("cli.zig"));
    std.testing.refAllDecls(@import("main.zig"));
    std.testing.refAllDecls(@import("river.zig"));
    std.testing.refAllDecls(@import("chrome.zig"));
    std.testing.refAllDecls(@import("session.zig"));
    std.testing.refAllDecls(@import("wire.zig"));
    std.testing.refAllDecls(@import("grants.zig"));
}
