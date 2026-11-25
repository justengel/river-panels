const std = @import("std");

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
