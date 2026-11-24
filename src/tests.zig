const std = @import("std");

test {
    std.testing.refAllDecls(@import("layout.zig"));
    std.testing.refAllDecls(@import("parse.zig"));
    std.testing.refAllDecls(@import("main.zig"));
}
