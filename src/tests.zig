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

test "a locked cover takes the password and a miss stays locked" {
    const layout = @import("layout.zig");
    const chrome = @import("chrome.zig");
    const store = "/tmp/river-panels-lock-keys/lock";
    _ = std.os.linux.unlink(store);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.loadLock(store);
    try session.noteOutputAt(1, 0, 0, 800, 600);
    try session.apply(.{ .set_passphrase = "river-panels-secret" });
    try session.apply(.lock_screen);
    try std.testing.expect(session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());
    const covered = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(covered);
    try std.testing.expectEqualStrings("cover 1 0 0 800 600\n", covered);

    const backspace = layout.keysymOf("BackSpace").?;
    const escape = layout.keysymOf("Escape").?;
    const ret = layout.keysymOf("Return").?;
    session.typeLock('r');
    session.typeLock('i');
    try std.testing.expectEqual(@as(usize, 2), session.lockDots());
    session.typeLock(backspace);
    try std.testing.expectEqual(@as(usize, 1), session.lockDots());
    session.typeLock(escape);
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());
    try std.testing.expect(session.isLocked());

    for ("nope") |byte| session.typeLock(byte);
    try std.testing.expectEqual(@as(usize, 4), session.lockDots());
    const depth = session.undoDepth();
    session.typeLock(ret);
    try std.testing.expect(session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());
    try std.testing.expectEqual(depth, session.undoDepth());
    const stayed = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(stayed);
    try std.testing.expectEqualStrings(covered, stayed);

    for ("river-panels-secret") |byte| session.typeLock(byte);
    session.typeLock(ret);
    try std.testing.expect(!session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());
    const gone = try chrome.writeCovers(&session, std.testing.allocator);
    defer std.testing.allocator.free(gone);
    try std.testing.expectEqualStrings("", gone);

    session.typeLock('a');
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());

    try session.apply(.lock_screen);
    session.typeLock('a');
    session.typeLock('b');
    try std.testing.expectError(error.BadPassword, apply(&session, "session unlock --password nope"));
    try std.testing.expect(session.isLocked());
    try std.testing.expectEqual(@as(usize, 2), session.lockDots());
    try apply(&session, "session unlock --password river-panels-secret");
    try std.testing.expect(!session.isLocked());
    try std.testing.expectEqual(@as(usize, 0), session.lockDots());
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

test "theme metrics are saved with the colors and size the bars and a parentless float" {
    const layout = @import("layout.zig");
    const chrome = @import("chrome.zig");
    const screen = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-bar-metrics/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-bar-metrics-old");
    try session.loadTheme(store);

    const defaults = try session.themeText(session.gpa);
    defer session.gpa.free(defaults);
    try std.testing.expectEqualStrings(
        \\bar 2C2C2C
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\bar-size 28
        \\padding 4
        \\gap 0
        \\label-size 7
        \\radius 0
        \\border 0
        \\border-color glyph
        \\hover unselected
        \\font builtin
        \\
    , defaults);

    try metricApply(&session, "panel add --name Firefox");
    try metricApply(&session, "panel add --name Terminal");
    const opened = try chrome.writeShell(&session, screen, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(opened);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 400 28 0 Firefox
        \\tab 1 top 1 400 0 400 28 1 Terminal
        \\content 1 0 28 800 572
        \\
    , opened);

    // Colors stay when metrics are set, together or one flag at a time.
    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00");
    const depth = session.undoDepth();
    try metricApply(&session, "theme set --bar-size 40 --padding 6 --gap 10 --label-size 14");
    try std.testing.expectEqual(depth + 1, session.undoDepth());
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), session.theme.unselected);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 0xFFFFFF00), session.theme.glyph_selected);
    try std.testing.expectEqual(@as(u32, 40), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 10), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 14), session.theme.label_size);

    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expectEqualStrings(
        \\bar 112233
        \\selected 00AA00
        \\unselected CC0000
        \\glyph 0000FF
        \\glyph-selected FFFF00
        \\bar-size 40
        \\padding 6
        \\gap 10
        \\label-size 14
        \\radius 0
        \\border 0
        \\border-color glyph
        \\hover unselected
        \\font builtin
        \\
    , shown);

    const gapped = try chrome.writeShell(&session, screen, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(gapped);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 40 name horizontal
        \\tab 1 top 0 0 0 395 40 0 Firefox
        \\tab 1 top 1 405 0 395 40 1 Terminal
        \\content 1 0 40 800 560
        \\
    , gapped);

    try metricApply(&session, "theme set --padding 9");
    try std.testing.expectEqual(@as(u32, 40), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 9), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 10), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 14), session.theme.label_size);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    // The same numbers are not another undo step.
    const held = session.undoDepth();
    try metricApply(&session, "theme set --bar-size 40 --padding 9 --gap 10 --label-size 14");
    try std.testing.expectEqual(held, session.undoDepth());

    var loaded = try layout.Session.init(std.testing.allocator);
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expectEqual(session.theme, loaded.theme);

    // 0 or a missing number is refused, and the theme stays.
    const stayed = try session.themeText(session.gpa);
    defer session.gpa.free(stayed);
    const refused = session.undoDepth();
    try std.testing.expectError(error.BadFlag, metricLine("theme set --bar-size 0"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --padding"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --gap 0"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --label-size"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set --bar 112233"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set --bar-size 32 --bar 112233"));
    try std.testing.expectEqual(refused, session.undoDepth());
    const after_refuse = try session.themeText(session.gpa);
    defer session.gpa.free(after_refuse);
    try std.testing.expectEqualStrings(stayed, after_refuse);

    // One undo restores the previous metrics and writes them back.
    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 40), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 10), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 14), session.theme.label_size);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqual(session.theme, written.theme);

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 28), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 4), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 0), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 7), session.theme.label_size);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    var restored = try layout.Session.init(std.testing.allocator);
    defer restored.deinit();
    try restored.loadTheme(store);
    try std.testing.expectEqual(session.theme, restored.theme);
    const back = try chrome.writeShell(&session, screen, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(back);
    try std.testing.expectEqualStrings(opened, back);

    // An old theme file has no metric lines. The bars stay at today's size.
    const old =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-bar-metrics-old", old);
    var aged = try layout.Session.init(std.testing.allocator);
    defer aged.deinit();
    try aged.loadTheme("/tmp/river-panels-bar-metrics-old");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), aged.theme.bar);
    try std.testing.expectEqual(@as(u32, 28), aged.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 4), aged.theme.padding);
    try std.testing.expectEqual(@as(u32, 0), aged.theme.gap);
    try std.testing.expectEqual(@as(u32, 7), aged.theme.label_size);
    try metricApply(&aged, "panel add --name Firefox");
    const aged_shell = try chrome.writeShell(&aged, screen, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(aged_shell);
    try std.testing.expectEqualStrings(
        \\shell 1 top 0 0 800 28 name horizontal
        \\tab 1 top 0 0 0 800 28 1 Firefox
        \\content 1 0 28 800 572
        \\
    , aged_shell);

    // A parentless float's bar uses the same thickness.
    var floated = try layout.Session.init(std.testing.allocator);
    defer floated.deinit();
    try metricApply(&floated, "panel add --name Note --float");
    try metricApply(&floated, "theme set --bar-size 40");
    const pane = layout.floatBarPane(floated.findTitle("Note").?);
    var expect: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expect.deinit();
    try expect.writer.print(
        \\shell {d} top 80 60 480 40 name horizontal
        \\tab {d} top 0 80 60 480 40 1 Note
        \\content {d} 80 100 480 280
        \\
    , .{ pane, pane, pane });
    const float_shell = try chrome.writeShell(&floated, screen, 0, 0, std.testing.allocator);
    defer std.testing.allocator.free(float_shell);
    try std.testing.expectEqualStrings(expect.written(), float_shell);
}

test "theme radius is saved with the theme and one undo writes the previous value back" {
    const layout = @import("layout.zig");

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-slot-radius/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-slot-radius-old");
    try session.loadTheme(store);

    const defaults = try session.themeText(session.gpa);
    defer session.gpa.free(defaults);
    try std.testing.expect(std.mem.endsWith(u8, defaults, "label-size 7\nradius 0\nborder 0\nborder-color glyph\nhover unselected\nfont builtin\n"));
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00");
    try metricApply(&session, "theme set --padding 6");
    const depth = session.undoDepth();
    try metricApply(&session, "theme set --radius 12");
    try std.testing.expectEqual(depth + 1, session.undoDepth());
    try std.testing.expectEqual(@as(u32, 12), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), session.theme.unselected);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 28), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 0), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 7), session.theme.label_size);

    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expect(std.mem.indexOf(u8, shown, "bar 112233\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, shown, "padding 6\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, shown, "radius 12\nborder 0\nborder-color glyph\nhover unselected\nfont builtin\n"));

    // 0 is square and is stored. A missing number is refused and the theme stays.
    try metricApply(&session, "theme set --radius 0");
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    const square = session.undoDepth();
    try std.testing.expectError(error.BadFlag, metricLine("theme set --radius"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --radius -1"));
    try std.testing.expectEqual(square, session.undoDepth());
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    try metricApply(&session, "theme set --radius 40");
    const held = session.undoDepth();
    try metricApply(&session, "theme set --radius 40");
    try std.testing.expectEqual(held, session.undoDepth());

    var loaded = try layout.Session.init(std.testing.allocator);
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expectEqual(session.theme, loaded.theme);

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqual(session.theme, written.theme);

    const old =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-slot-radius-old", old);
    var aged = try layout.Session.init(std.testing.allocator);
    defer aged.deinit();
    try aged.loadTheme("/tmp/river-panels-slot-radius-old");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), aged.theme.bar);
    try std.testing.expectEqual(@as(u32, 0), aged.theme.radius);
    try std.testing.expectEqual(@as(u32, 28), aged.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 4), aged.theme.padding);
}

test "theme border is saved with the theme and one undo writes the previous value back" {
    const layout = @import("layout.zig");

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-slot-border/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-slot-border-old");
    try session.loadTheme(store);

    const defaults = try session.themeText(session.gpa);
    defer session.gpa.free(defaults);
    try std.testing.expect(std.mem.endsWith(u8, defaults, "radius 0\nborder 0\nborder-color glyph\nhover unselected\nfont builtin\n"));
    try std.testing.expectEqual(@as(u32, 0), session.theme.border);
    try std.testing.expectEqual(@as(?u32, null), session.theme.border_color);

    // 0 is the default, so setting it again is not an undo. A missing number is refused.
    const opened = session.undoDepth();
    try metricApply(&session, "theme set --border 0");
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expectError(error.BadFlag, metricLine("theme set --border"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --border -1"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --border-color"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --border-color gg0000"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set --border 4 --bar 112233"));
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expectEqual(@as(u32, 0), session.theme.border);
    try std.testing.expectEqual(@as(?u32, null), session.theme.border_color);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00");
    try metricApply(&session, "theme set --padding 6");
    const depth = session.undoDepth();
    try metricApply(&session, "theme set --border 4");
    try std.testing.expectEqual(depth + 1, session.undoDepth());
    try std.testing.expectEqual(@as(u32, 4), session.theme.border);
    try std.testing.expectEqual(@as(?u32, null), session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 28), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 0), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 7), session.theme.label_size);
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);

    const followed = try session.themeText(session.gpa);
    defer session.gpa.free(followed);
    try std.testing.expect(std.mem.indexOf(u8, followed, "glyph 0000FF\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, followed, "border 4\nborder-color glyph\nhover unselected\nfont builtin\n"));

    try metricApply(&session, "theme set --border-color FF00AA");
    try std.testing.expectEqual(@as(u32, 4), session.theme.border);
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    const colored = try session.themeText(session.gpa);
    defer session.gpa.free(colored);
    try std.testing.expect(std.mem.endsWith(u8, colored, "border 4\nborder-color FF00AA\nhover unselected\nfont builtin\n"));

    // The same border again is not another undo. A later glyph change leaves an explicit color.
    const held = session.undoDepth();
    try metricApply(&session, "theme set --border 4 --border-color FF00AA");
    try std.testing.expectEqual(held, session.undoDepth());
    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 00ff00 --glyph-selected FFFF00");
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.theme.glyph);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --padding 5 --radius 1 --border 6 --border-color 123456");
    try std.testing.expectEqual(@as(u32, 6), session.theme.border);
    try std.testing.expectEqual(@as(?u32, 0xFF123456), session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 28), session.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 5), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 0), session.theme.gap);
    try std.testing.expectEqual(@as(u32, 7), session.theme.label_size);
    try std.testing.expectEqual(@as(u32, 1), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    var loaded = try layout.Session.init(std.testing.allocator);
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expectEqual(session.theme, loaded.theme);

    try session.apply(.undo);
    try std.testing.expectEqual(@as(u32, 4), session.theme.border);
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.border_color);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqual(session.theme, written.theme);

    const old =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-slot-border-old", old);
    var aged = try layout.Session.init(std.testing.allocator);
    defer aged.deinit();
    try aged.loadTheme("/tmp/river-panels-slot-border-old");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), aged.theme.bar);
    try std.testing.expectEqual(@as(u32, 0), aged.theme.border);
    try std.testing.expectEqual(@as(?u32, null), aged.theme.border_color);
    try std.testing.expectEqual(@as(u32, 28), aged.theme.bar_size);
    try std.testing.expectEqual(@as(u32, 0), aged.theme.radius);
}

test "theme hover is saved with the theme and one undo writes the previous color back" {
    const layout = @import("layout.zig");

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-slot-hover/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-slot-hover-old");
    try session.loadTheme(store);

    const defaults = try session.themeText(session.gpa);
    defer session.gpa.free(defaults);
    try std.testing.expect(std.mem.endsWith(u8, defaults, "border-color glyph\nhover unselected\nfont builtin\n"));
    try std.testing.expectEqual(@as(?u32, null), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), session.theme.unselected);

    const opened = session.undoDepth();
    try std.testing.expectError(error.BadFlag, metricLine("theme set --hover"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --hover gg0000"));
    try std.testing.expectError(error.BadFlag, metricLine("theme set --hover 12345"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set --hover FF00AA --bar 112233"));
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expectEqual(@as(?u32, null), session.theme.hover);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00");
    try metricApply(&session, "theme set --padding 6");
    const depth = session.undoDepth();
    try metricApply(&session, "theme set --hover FF00AA");
    try std.testing.expectEqual(depth + 1, session.undoDepth());
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), session.theme.unselected);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 0), session.theme.border);
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);

    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expect(std.mem.indexOf(u8, shown, "unselected CC0000\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, shown, "hover FF00AA\nfont builtin\n"));

    const held = session.undoDepth();
    try metricApply(&session, "theme set --hover FF00AA");
    try std.testing.expectEqual(held, session.undoDepth());
    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 00ff00 --glyph-selected FFFF00");
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.theme.glyph);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --padding 5 --radius 1 --border 2 --hover 123456");
    try std.testing.expectEqual(@as(?u32, 0xFF123456), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 5), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 1), session.theme.radius);
    try std.testing.expectEqual(@as(u32, 2), session.theme.border);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    var loaded = try layout.Session.init(std.testing.allocator);
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expectEqual(session.theme, loaded.theme);

    try session.apply(.undo);
    try std.testing.expectEqual(@as(?u32, 0xFFFF00AA), session.theme.hover);
    try std.testing.expectEqual(@as(u32, 0xFF00FF00), session.theme.glyph);
    try std.testing.expectEqual(@as(u32, 6), session.theme.padding);
    try std.testing.expectEqual(@as(u32, 0), session.theme.border);
    try std.testing.expectEqual(@as(u32, 0), session.theme.radius);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqual(session.theme, written.theme);

    const old =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-slot-hover-old", old);
    var aged = try layout.Session.init(std.testing.allocator);
    defer aged.deinit();
    try aged.loadTheme("/tmp/river-panels-slot-hover-old");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), aged.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), aged.theme.unselected);
    try std.testing.expectEqual(@as(?u32, null), aged.theme.hover);
    try std.testing.expectEqual(@as(u32, 0), aged.theme.border);
}

test "theme font loads a bdf face and one undo writes the previous face back" {
    const layout = @import("layout.zig");
    const face = "examples/tiny.bdf";

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-bdf-font/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-bdf-font-old");
    _ = std.os.linux.unlink("/tmp/river-panels-bdf-font-bad.bdf");
    _ = std.os.linux.unlink("/tmp/river-panels-bdf-font-missing-face");
    try session.loadTheme(store);

    const defaults = try session.themeText(session.gpa);
    defer session.gpa.free(defaults);
    try std.testing.expect(std.mem.endsWith(u8, defaults, "hover unselected\nfont builtin\n"));
    try std.testing.expect(session.font_path == null);

    const opened = session.undoDepth();
    try metricApply(&session, "theme set --font builtin");
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expectError(error.BadFlag, metricLine("theme set --font"));
    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-no-such-font.bdf"));
    try writeWhole("/tmp/river-panels-bdf-font-bad.bdf", "not a font\n");
    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-bdf-font-bad.bdf"));
    try std.testing.expectError(error.MissingFlag, metricLine("theme set --font examples/tiny.bdf --bar 112233"));
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expect(session.font_path == null);
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), session.theme.bar);

    try metricApply(&session, "theme set --font examples/tiny.bdf");
    try std.testing.expectEqual(opened + 1, session.undoDepth());
    try std.testing.expectEqualStrings(face, session.font_path.?);
    try std.testing.expectEqual(@as(u32, 0xFF2C2C2C), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 4), session.theme.padding);
    try std.testing.expectEqual(@as(?u32, null), session.theme.hover);
    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expect(std.mem.endsWith(u8, shown, "font examples/tiny.bdf\n"));

    const held = session.undoDepth();
    try metricApply(&session, "theme set --font examples/tiny.bdf");
    try std.testing.expectEqual(held, session.undoDepth());

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --font examples/tiny.bdf");
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    try std.testing.expectEqual(@as(u32, 0xFF00AA00), session.theme.selected);
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), session.theme.glyph);
    try std.testing.expectEqualStrings(face, session.font_path.?);

    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-no-such-font.bdf"));
    try std.testing.expectEqualStrings(face, session.font_path.?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    try metricApply(&session, "theme set --font builtin");
    try std.testing.expect(session.font_path == null);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    const cleared = try session.themeText(session.gpa);
    defer session.gpa.free(cleared);
    try std.testing.expect(std.mem.endsWith(u8, cleared, "font builtin\n"));

    var loaded = try layout.Session.init(std.testing.allocator);
    defer loaded.deinit();
    try loaded.loadTheme(store);
    try std.testing.expect(loaded.font_path == null);
    try std.testing.expectEqual(session.theme, loaded.theme);

    try session.apply(.undo);
    try std.testing.expectEqualStrings(face, session.font_path.?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqualStrings(face, written.font_path.?);
    try std.testing.expectEqual(session.theme, written.theme);

    const old =
        \\bar AA0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-bdf-font-old", old);
    var aged = try layout.Session.init(std.testing.allocator);
    defer aged.deinit();
    try aged.loadTheme("/tmp/river-panels-bdf-font-old");
    try std.testing.expectEqual(@as(u32, 0xFFAA0000), aged.theme.bar);
    try std.testing.expect(aged.font_path == null);

    const missing_face =
        \\bar BB0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\font /tmp/river-panels-no-such-font.bdf
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-bdf-font-missing-face", missing_face);
    var started = try layout.Session.init(std.testing.allocator);
    defer started.deinit();
    try started.loadTheme("/tmp/river-panels-bdf-font-missing-face");
    try std.testing.expectEqual(@as(u32, 0xFFBB0000), started.theme.bar);
    try std.testing.expect(started.font_path == null);
    const fell = try started.themeText(started.gpa);
    defer started.gpa.free(fell);
    try std.testing.expect(std.mem.endsWith(u8, fell, "font builtin\n"));
}

test "theme font loads a truetype or opentype face and one undo writes the previous face back" {
    const layout = @import("layout.zig");
    const ttf = "examples/tiny.ttf";
    const otf = "examples/tiny.otf";

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const store = "/tmp/river-panels-outline-font/theme";
    _ = std.os.linux.unlink(store);
    _ = std.os.linux.unlink("/tmp/river-panels-outline-font-junk");
    _ = std.os.linux.unlink("/tmp/river-panels-outline-font-bad-sfnt");
    _ = std.os.linux.unlink("/tmp/river-panels-outline-font-missing");
    try session.loadTheme(store);

    const opened = session.undoDepth();
    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-no-such-font.ttf"));
    try writeWhole("/tmp/river-panels-outline-font-junk", "not a font\n");
    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-outline-font-junk"));
    try writeWhole("/tmp/river-panels-outline-font-bad-sfnt", "\x00\x01\x00\x00not a font");
    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-outline-font-bad-sfnt"));
    try std.testing.expectEqual(opened, session.undoDepth());
    try std.testing.expect(session.font_path == null);

    try metricApply(&session, "theme set --font examples/tiny.ttf");
    try std.testing.expectEqual(opened + 1, session.undoDepth());
    try std.testing.expectEqualStrings(ttf, session.font_path.?);
    const shown = try session.themeText(session.gpa);
    defer session.gpa.free(shown);
    try std.testing.expect(std.mem.endsWith(u8, shown, "font examples/tiny.ttf\n"));

    const held = session.undoDepth();
    try metricApply(&session, "theme set --font examples/tiny.ttf");
    try std.testing.expectEqual(held, session.undoDepth());

    try std.testing.expectError(error.BadFont, metricApply(&session, "theme set --font /tmp/river-panels-outline-font-junk"));
    try std.testing.expectEqualStrings(ttf, session.font_path.?);

    try metricApply(&session, "theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00 --font examples/tiny.otf");
    try std.testing.expectEqualStrings(otf, session.font_path.?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    try metricApply(&session, "theme set --font builtin");
    try std.testing.expect(session.font_path == null);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);

    try session.apply(.undo);
    try std.testing.expectEqualStrings(otf, session.font_path.?);
    try std.testing.expectEqual(@as(u32, 0xFF112233), session.theme.bar);
    var written = try layout.Session.init(std.testing.allocator);
    defer written.deinit();
    try written.loadTheme(store);
    try std.testing.expectEqualStrings(otf, written.font_path.?);
    try std.testing.expectEqual(session.theme, written.theme);

    const missing =
        \\bar CC0000
        \\selected E6E6E6
        \\unselected 2C2C2C
        \\glyph E6E6E6
        \\glyph-selected 1A1A1A
        \\font /tmp/river-panels-no-such-font.ttf
        \\background none
        \\
    ;
    try writeWhole("/tmp/river-panels-outline-font-missing", missing);
    var started = try layout.Session.init(std.testing.allocator);
    defer started.deinit();
    try started.loadTheme("/tmp/river-panels-outline-font-missing");
    try std.testing.expectEqual(@as(u32, 0xFFCC0000), started.theme.bar);
    try std.testing.expect(started.font_path == null);
}

fn writeWhole(path: [*:0]const u8, bytes: []const u8) !void {
    const linux = std.os.linux;
    const opened = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    if (linux.errno(opened) != .SUCCESS) return error.BadImage;
    const fd: linux.fd_t = @intCast(opened);
    defer _ = linux.close(fd);
    const n = linux.write(fd, bytes.ptr, bytes.len);
    if (linux.errno(n) != .SUCCESS or n != bytes.len) return error.BadImage;
}

fn metricLine(line: []const u8) !void {
    const cli = @import("cli.zig");
    var buf: [256]u8 = undefined;
    _ = try cli.parseLine(line, &buf);
}

fn metricApply(session: *@import("layout.zig").Session, line: []const u8) !void {
    const cli = @import("cli.zig");
    var buf: [256]u8 = undefined;
    const action = try cli.parseLine(line, &buf);
    switch (action) {
        .layout => |cmd| try session.apply(cmd),
        else => return error.BadCommand,
    }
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
    std.testing.refAllDecls(@import("outline.zig"));
    std.testing.refAllDecls(@import("grants.zig"));
}
