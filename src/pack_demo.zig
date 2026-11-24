//! Pack the layout engine and the panel page into one HTML file.

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    const wasm_path = args.next() orelse return error.MissingArg;
    const template_path = args.next() orelse return error.MissingArg;
    const out_path = args.next() orelse return error.MissingArg;

    const wasm = try std.Io.Dir.cwd().readFileAlloc(init.io, wasm_path, init.gpa, .limited(64 << 20));
    defer init.gpa.free(wasm);
    const template = try std.Io.Dir.cwd().readFileAlloc(init.io, template_path, init.gpa, .limited(1 << 20));
    defer init.gpa.free(template);

    const marker = "__WASM_BASE64__";
    const at = std.mem.find(u8, template, marker) orelse return error.MissingMarker;
    const enc_len = std.base64.standard.Encoder.calcSize(wasm.len);
    const enc = try init.gpa.alloc(u8, enc_len);
    defer init.gpa.free(enc);
    const written = std.base64.standard.Encoder.encode(enc, wasm);

    var file = try openOut(init.io, out_path);
    defer file.close(init.io);
    try file.writeStreamingAll(init.io, template[0..at]);
    try file.writeStreamingAll(init.io, written);
    try file.writeStreamingAll(init.io, template[at + marker.len ..]);
}

fn openOut(io: std.Io, path: []const u8) !std.Io.File {
    if (std.fs.path.isAbsolute(path)) return std.Io.Dir.createFileAbsolute(io, path, .{});
    return std.Io.Dir.cwd().createFile(io, path, .{});
}
