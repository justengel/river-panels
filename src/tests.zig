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
        try std.testing.expectEqualStrings("id width height panels\n1 800 600 1\n", listed);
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
    try std.testing.expectEqualStrings("id width height panels\n1 800 600 1\n2 1280 720 0\n", columns);
    const json = try cli.writeOutputs(&session, true, std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"id\":1,\"width\":800,\"height\":600,\"panels\":1}") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"id\":2,\"width\":1280,\"height\":720,\"panels\":0}") != null);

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
    try std.testing.expectEqualStrings("id width height panels\n1 800 600 0\n2 1280 720 1\n", moved);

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
    try std.testing.expectEqualStrings("id width height panels\n1 800 600 1\n2 1280 720 0\n", undone);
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
    try std.testing.expectEqualStrings("id width height panels\n1 800 600 1\n2 1280 720 0\n", still);
    const desks_after = try cli.writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(desks_after);
    try std.testing.expect(std.mem.startsWith(u8, desks_after, "id current panels\n"));
    try std.testing.expect(std.mem.indexOf(u8, desks_after, "1 0 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, desks_after, "2 1 0\n") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, desks_after, "id current panels\n"));

    try session.noteOutput(3, 640, 480);
    const empty = try cli.writeOutputs(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(empty);
    try std.testing.expect(std.mem.indexOf(u8, empty, "3 640 480 0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, empty, "1 800 600 1\n") != null);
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
