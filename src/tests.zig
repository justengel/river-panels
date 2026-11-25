const std = @import("std");

test "the wayland session entry starts river-panels" {
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "share/wayland-sessions/river-panels.desktop", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Name=River Panels\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Exec=river -c \"river-panels session\"\n") != null);
}

test {
    std.testing.refAllDecls(@import("layout.zig"));
    std.testing.refAllDecls(@import("cli.zig"));
    std.testing.refAllDecls(@import("main.zig"));
    std.testing.refAllDecls(@import("river.zig"));
    std.testing.refAllDecls(@import("chrome.zig"));
    std.testing.refAllDecls(@import("session.zig"));
    std.testing.refAllDecls(@import("wire.zig"));
    std.testing.refAllDecls(@import("grants.zig"));
}
