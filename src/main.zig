//! Print a layout after a script of sentences. There is no display.

const std = @import("std");
const layout = @import("layout.zig");
const parse = @import("parse.zig");

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    const path = args.next() orelse {
        try writeUsage(init.io);
        std.process.exit(1);
    };
    if (args.next() != null) {
        try writeUsage(init.io);
        std.process.exit(1);
    }

    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(1 << 20));
    defer init.gpa.free(text);

    var session = try layout.Session.init(init.gpa);
    defer session.deinit();
    try applyScript(&session, text, init.io, init.gpa);

    var allocating: std.Io.Writer.Allocating = .init(init.gpa);
    defer allocating.deinit();
    try session.writeLayout(layout.default_output, &allocating.writer);
    try std.Io.File.stdout().writeStreamingAll(init.io, allocating.written());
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

        const cmd = parse.parse(line) catch |err| {
            try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(err), line });
            return err;
        };
        session.apply(cmd) catch |err| switch (err) {
            error.Pinned => try report(io, gpa, "line {}: refused to close (pinned): {s}\n", .{ current, line }),
            else => |left| {
                try report(io, gpa, "line {}: {s}: {s}\n", .{ current, @errorName(left), line });
                return left;
            },
        };
    }
}

fn report(io: std.Io, gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
    var allocating: std.Io.Writer.Allocating = .init(gpa);
    defer allocating.deinit();
    try allocating.writer.print(fmt, args);
    try std.Io.File.stderr().writeStreamingAll(io, allocating.written());
}

fn writeUsage(io: std.Io) !void {
    try std.Io.File.stderr().writeStreamingAll(io, "usage: river-panels <script>\n");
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
        const cmd = try parse.parse(line);
        session.apply(cmd) catch |err| switch (err) {
            error.Pinned => {
                refused += 1;
                continue;
            },
            else => return err,
        };
    }
    try std.testing.expectEqual(@as(usize, 1), refused);

    const dump = try session.dump(layout.default_output);
    defer std.testing.allocator.free(dump);
    const needles = [_][]const u8{
        "workspace 1 focused",
        "workspace 2",
        "split columns 50%",
        "edge=left",
        "label=vertical-text",
        "names=vertical",
        "collapsed",
        "Notes pinned",
        "parent=Firefox dialog",
        "at 100,80 400x280",
        "Terminal",
        "arranged workspace 1",
    };
    for (needles) |needle| {
        try std.testing.expect(std.mem.find(u8, dump, needle) != null);
    }
}
