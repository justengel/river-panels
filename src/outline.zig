//! In-tree TrueType and OpenType scaler. No system font library.
//!
//! The em square is rasterized into the label box, so a title uses the same
//! cell as the built-in 5 by 7 face. Coverage is nonzero winding of the
//! flattened outline. A pixel is ink when its center is inside.

const std = @import("std");

pub const Font = struct {
    bytes: []u8,

    pub fn deinit(self: *Font, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
        self.bytes = &.{};
    }

    pub fn clone(self: Font, gpa: std.mem.Allocator) !Font {
        return .{ .bytes = try gpa.dupe(u8, self.bytes) };
    }
};

pub fn isOutline(bytes: []const u8) bool {
    if (bytes.len < 4) return false;
    const magic = std.mem.readInt(u32, bytes[0..4], .big);
    return magic == 0x00010000 or magic == 0x74727565 or magic == 0x4F54544F;
}

pub fn load(gpa: std.mem.Allocator, bytes: []const u8) !Font {
    if (describe(bytes) == null) return error.BadFont;
    return .{ .bytes = try gpa.dupe(u8, bytes) };
}

/// One bit per pixel, row-major, or null when the face has no such character.
pub fn raster(gpa: std.mem.Allocator, bytes: []const u8, code: u8, width: u32, height: u32) !?[]u8 {
    if (width == 0 or height == 0) return null;
    const count = std.math.mul(usize, width, height) catch return null;
    if (count > (1 << 20)) return null;
    const info = describe(bytes) orelse return null;
    const gid = glyphOf(info, code) orelse return null;
    if (gid == 0) return null;
    const contours = loadGlyph(gpa, info, gid, 0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    } orelse return null;
    defer freeContours(gpa, contours);
    const mask = try gpa.alloc(u8, count);
    @memset(mask, 0);
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        var col: u32 = 0;
        while (col < width) : (col += 1) {
            const fx = (@as(f64, @floatFromInt(col)) + 0.5) / @as(f64, @floatFromInt(width)) * @as(f64, @floatFromInt(info.units));
            const fy = @as(f64, @floatFromInt(info.units)) - (@as(f64, @floatFromInt(row)) + 0.5) / @as(f64, @floatFromInt(height)) * @as(f64, @floatFromInt(info.units));
            if (covers(contours, fx, fy)) mask[@as(usize, row) * width + col] = 1;
        }
    }
    return mask;
}

pub const Placed = struct {
    /// Square em mask, row-major, 0 empty and 1 ink.
    mask: []u8,
    em: u32,
    /// Horizontal advance in pixels.
    advance: u32,
};

/// Rasterize one character so its cap height is `cap_px`. The mask is the em
/// square. The advance comes from hmtx, or the em when that table is absent.
/// Null when the face has no such character.
pub fn place(gpa: std.mem.Allocator, bytes: []const u8, code: u8, cap_px: u32) !?Placed {
    if (cap_px == 0) return null;
    const info = describe(bytes) orelse return null;
    const gid = glyphOf(info, code) orelse return null;
    if (gid == 0) return null;
    const cap = capUnits(bytes, info.units);
    const em_px64 = (@as(u64, cap_px) * info.units + cap / 2) / cap;
    if (em_px64 == 0 or em_px64 > 256) return null;
    const em_px: u32 = @intCast(em_px64);
    const mask = (try raster(gpa, bytes, code, em_px, em_px)) orelse return null;
    errdefer gpa.free(mask);
    const adv_units = hAdvance(bytes, gid, info.units);
    const advance64 = (@as(u64, adv_units) * em_px + info.units / 2) / info.units;
    const advance: u32 = @intCast(@max(advance64, 1));
    return .{ .mask = mask, .em = em_px, .advance = advance };
}

fn namedTable(bytes: []const u8, tag: []const u8) ?[]const u8 {
    if (bytes.len < 12 or !isOutline(bytes)) return null;
    const ntables = ru16(bytes, 4) orelse return null;
    if (ntables == 0 or ntables > 64) return null;
    return findTable(bytes, ntables, tag);
}

fn capUnits(bytes: []const u8, units: u16) u16 {
    const os2 = namedTable(bytes, "OS/2") orelse return capFallback(units);
    if (os2.len < 90) return capFallback(units);
    const version = ru16(os2, 0) orelse return capFallback(units);
    if (version < 2) return capFallback(units);
    const cap = ru16(os2, 88) orelse return capFallback(units);
    if (cap == 0 or cap > units) return capFallback(units);
    return cap;
}

fn capFallback(units: u16) u16 {
    const scaled = units * 7 / 10;
    return if (scaled == 0) units else scaled;
}

fn hAdvance(bytes: []const u8, gid: u16, units: u16) u16 {
    const hhea = namedTable(bytes, "hhea") orelse return units;
    if (hhea.len < 36) return units;
    const nmetrics = ru16(hhea, 34) orelse return units;
    if (nmetrics == 0) return units;
    const hmtx = namedTable(bytes, "hmtx") orelse return units;
    const index: usize = if (gid < nmetrics) gid else nmetrics - 1;
    const at = index * 4;
    if (hmtx.len < at + 2) return units;
    const adv = ru16(hmtx, at) orelse return units;
    return if (adv == 0) 1 else adv;
}

const Info = struct {
    bytes: []const u8,
    units: u16,
    cmap: []const u8,
    glyphs: u16,
    glyf: ?[]const u8 = null,
    loca: ?[]const u8 = null,
    loca_long: bool = false,
    cff: ?[]const u8 = null,
};

const Pt = struct { x: f64, y: f64 };

fn describe(bytes: []const u8) ?Info {
    if (bytes.len < 12 or !isOutline(bytes)) return null;
    const ntables = ru16(bytes, 4) orelse return null;
    if (ntables == 0 or ntables > 64) return null;
    if (12 + @as(usize, ntables) * 16 > bytes.len) return null;
    const head = findTable(bytes, ntables, "head") orelse return null;
    if (head.len < 54) return null;
    if ((ru32(head, 12) orelse return null) != 0x5F0F3CF5) return null;
    const units = ru16(head, 18) orelse return null;
    if (units < 16 or units > 16384) return null;
    const loca_fmt = ri16(head, 50) orelse return null;
    const maxp = findTable(bytes, ntables, "maxp") orelse return null;
    if (maxp.len < 6) return null;
    const glyphs = ru16(maxp, 4) orelse return null;
    if (glyphs == 0) return null;
    const cmap = findTable(bytes, ntables, "cmap") orelse return null;
    const sub = unicodeCmap(cmap) orelse return null;
    const glyf = findTable(bytes, ntables, "glyf");
    const loca = findTable(bytes, ntables, "loca");
    const cff = findTable(bytes, ntables, "CFF ");
    if (glyf != null and loca != null) {
        const loc = loca.?;
        const stride: usize = if (loca_fmt == 1) 4 else 2;
        if (loca_fmt != 0 and loca_fmt != 1) return null;
        const need = (@as(usize, glyphs) + 1) * stride;
        if (loc.len < need) return null;
        var prev: usize = 0;
        var i: usize = 0;
        while (i <= glyphs) : (i += 1) {
            const off = locaAt(loc, loca_fmt == 1, @intCast(i)) orelse return null;
            if (off < prev or off > glyf.?.len) return null;
            prev = off;
        }
        return .{
            .bytes = bytes,
            .units = units,
            .cmap = sub,
            .glyphs = glyphs,
            .glyf = glyf,
            .loca = loc,
            .loca_long = loca_fmt == 1,
        };
    }
    if (cff) |table| {
        if (!cffReadable(table)) return null;
        return .{
            .bytes = bytes,
            .units = units,
            .cmap = sub,
            .glyphs = glyphs,
            .cff = table,
        };
    }
    return null;
}

fn findTable(bytes: []const u8, ntables: u16, tag: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < ntables) : (i += 1) {
        const at = 12 + i * 16;
        if (!std.mem.eql(u8, bytes[at..][0..4], tag)) continue;
        const off = ru32(bytes, at + 8) orelse return null;
        const len = ru32(bytes, at + 12) orelse return null;
        const end = std.math.add(usize, off, len) catch return null;
        if (end > bytes.len) return null;
        return bytes[off..end];
    }
    return null;
}

fn unicodeCmap(cmap: []const u8) ?[]const u8 {
    if (cmap.len < 4) return null;
    const n = ru16(cmap, 2) orelse return null;
    if (4 + @as(usize, n) * 8 > cmap.len) return null;
    var best: ?[]const u8 = null;
    var rank: u8 = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const rec = 4 + i * 8;
        const plat = ru16(cmap, rec) orelse return null;
        const enc = ru16(cmap, rec + 2) orelse return null;
        const off = ru32(cmap, rec + 4) orelse return null;
        const sub = cmapSlice(cmap, off) orelse continue;
        if (sub.len < 2) continue;
        const fmt = ru16(sub, 0) orelse continue;
        const next: u8 = blk: {
            if (fmt == 12 and ((plat == 0 and enc == 4) or (plat == 3 and enc == 10))) break :blk 4;
            if (fmt == 4 and ((plat == 0 and (enc == 3 or enc == 4)) or (plat == 3 and enc == 1))) break :blk 3;
            if (fmt == 4 or fmt == 12 or fmt == 6 or fmt == 0) break :blk 1;
            break :blk 0;
        };
        if (next > rank) {
            rank = next;
            best = sub;
        }
    }
    return best;
}

fn cmapSlice(cmap: []const u8, off: usize) ?[]const u8 {
    if (off + 6 > cmap.len) return null;
    const fmt = ru16(cmap, off) orelse return null;
    const len: usize = if (fmt == 12 or fmt == 13)
        (ru32(cmap, off + 4) orelse return null)
    else
        (ru16(cmap, off + 2) orelse return null);
    const end = std.math.add(usize, off, len) catch return null;
    if (end > cmap.len) return null;
    return cmap[off..end];
}

fn glyphOf(info: Info, code: u32) ?u16 {
    if (info.cmap.len < 2) return null;
    const fmt = ru16(info.cmap, 0) orelse return null;
    if (fmt == 4) return gid4(info.cmap, code);
    if (fmt == 12) return gid12(info.cmap, code);
    if (fmt == 6) return gid6(info.cmap, code);
    if (fmt == 0) return gid0(info.cmap, code);
    return null;
}

fn gid4(sub: []const u8, code: u32) ?u16 {
    if (code > 0xFFFF or sub.len < 14) return null;
    const segs2 = ru16(sub, 6) orelse return null;
    if (segs2 == 0 or segs2 % 2 != 0) return null;
    const segs = segs2 / 2;
    const end_at: usize = 14;
    const start_at = end_at + segs2 + 2;
    const delta_at = start_at + segs2;
    const offset_at = delta_at + segs2;
    if (offset_at + segs2 > sub.len) return null;
    var i: usize = 0;
    while (i < segs) : (i += 1) {
        const end = ru16(sub, end_at + i * 2) orelse return null;
        if (code > end) continue;
        const start = ru16(sub, start_at + i * 2) orelse return null;
        if (code < start) return 0;
        const delta = ri16(sub, delta_at + i * 2) orelse return null;
        const roff = ru16(sub, offset_at + i * 2) orelse return null;
        if (roff == 0) return @intCast((@as(i32, @intCast(code)) + delta) & 0xFFFF);
        const pos = offset_at + i * 2 + @as(usize, roff) + @as(usize, @intCast(code - start)) * 2;
        if (pos + 2 > sub.len) return null;
        const id = ru16(sub, pos) orelse return null;
        if (id == 0) return 0;
        return @intCast((@as(i32, id) + delta) & 0xFFFF);
    }
    return 0;
}

fn gid12(sub: []const u8, code: u32) ?u16 {
    if (sub.len < 16) return null;
    const groups = ru32(sub, 12) orelse return null;
    var i: usize = 0;
    while (i < groups) : (i += 1) {
        const at = 16 + i * 12;
        if (at + 12 > sub.len) return null;
        const start = ru32(sub, at) orelse return null;
        const end = ru32(sub, at + 4) orelse return null;
        const base = ru32(sub, at + 8) orelse return null;
        if (code < start) return 0;
        if (code <= end) {
            const id = base + (code - start);
            if (id > 0xFFFF) return null;
            return @intCast(id);
        }
    }
    return 0;
}

fn gid6(sub: []const u8, code: u32) ?u16 {
    if (sub.len < 10 or code > 0xFFFF) return null;
    const first = ru16(sub, 6) orelse return null;
    const count = ru16(sub, 8) orelse return null;
    if (code < first or code >= @as(u32, first) + count) return 0;
    const at = 10 + @as(usize, @intCast(code - first)) * 2;
    if (at + 2 > sub.len) return null;
    return ru16(sub, at);
}

fn gid0(sub: []const u8, code: u32) ?u16 {
    if (code > 255 or sub.len < 6 + code + 1) return null;
    return sub[6 + code];
}

fn locaAt(loca: []const u8, long: bool, id: u16) ?usize {
    if (long) {
        const at = @as(usize, id) * 4;
        if (at + 4 > loca.len) return null;
        return ru32(loca, at);
    }
    const at = @as(usize, id) * 2;
    if (at + 2 > loca.len) return null;
    return @as(usize, ru16(loca, at) orelse return null) * 2;
}

fn glyphSlice(info: Info, id: u16) ?[]const u8 {
    const loca = info.loca orelse return null;
    const glyf = info.glyf orelse return null;
    if (id >= info.glyphs) return null;
    const a = locaAt(loca, info.loca_long, id) orelse return null;
    const b = locaAt(loca, info.loca_long, id + 1) orelse return null;
    if (b < a or b > glyf.len) return null;
    return glyf[a..b];
}

fn loadGlyph(gpa: std.mem.Allocator, info: Info, gid: u16, depth: u8) error{ BadFont, OutOfMemory }!?[][]Pt {
    if (depth > 8 or gid >= info.glyphs) return null;
    if (info.glyf == null) {
        const cff = info.cff orelse return null;
        return try cffGlyph(gpa, cff, gid);
    }
    const slice = glyphSlice(info, gid) orelse return error.BadFont;
    if (slice.len == 0) return try gpa.alloc([]Pt, 0);
    if (slice.len < 10) return error.BadFont;
    const n = ri16(slice, 0) orelse return error.BadFont;
    if (n < 0) return compound(gpa, info, slice, depth);
    if (n == 0) return try gpa.alloc([]Pt, 0);
    return try simple(gpa, slice, @intCast(n));
}

fn simple(gpa: std.mem.Allocator, data: []const u8, contours_n: u16) ![][]Pt {
    if (contours_n > 256) return error.BadFont;
    const ends_at: usize = 10;
    const ends_len = @as(usize, contours_n) * 2;
    if (ends_at + ends_len + 2 > data.len) return error.BadFont;
    const instr = ru16(data, ends_at + ends_len) orelse return error.BadFont;
    var p: usize = ends_at + ends_len + 2;
    if (p + instr > data.len) return error.BadFont;
    p += instr;
    const last = ru16(data, ends_at + ends_len - 2) orelse return error.BadFont;
    const npts: usize = @as(usize, last) + 1;
    if (npts > 4096) return error.BadFont;
    var flags: std.ArrayList(u8) = .empty;
    defer flags.deinit(gpa);
    while (flags.items.len < npts) {
        if (p >= data.len) return error.BadFont;
        const flag = data[p];
        p += 1;
        try flags.append(gpa, flag);
        if (flag & 8 != 0) {
            if (p >= data.len) return error.BadFont;
            const rep = data[p];
            p += 1;
            var k: u8 = 0;
            while (k < rep and flags.items.len < npts) : (k += 1) try flags.append(gpa, flag);
        }
    }
    var xs: std.ArrayList(i32) = .empty;
    defer xs.deinit(gpa);
    var ys: std.ArrayList(i32) = .empty;
    defer ys.deinit(gpa);
    var x: i32 = 0;
    for (flags.items) |flag| {
        const dx = try coord(data, &p, flag, 2, 16);
        x += dx;
        try xs.append(gpa, x);
    }
    var y: i32 = 0;
    for (flags.items) |flag| {
        const dy = try coord(data, &p, flag, 4, 32);
        y += dy;
        try ys.append(gpa, y);
    }
    var contours: std.ArrayList([]Pt) = .empty;
    errdefer {
        for (contours.items) |pts| gpa.free(pts);
        contours.deinit(gpa);
    }
    var begin: usize = 0;
    var c: usize = 0;
    while (c < contours_n) : (c += 1) {
        const end = ru16(data, ends_at + c * 2) orelse return error.BadFont;
        const stop = @as(usize, end) + 1;
        if (stop <= begin or stop > npts) return error.BadFont;
        var raw: std.ArrayList(Raw) = .empty;
        defer raw.deinit(gpa);
        var i = begin;
        while (i < stop) : (i += 1) {
            try raw.append(gpa, .{
                .x = @floatFromInt(xs.items[i]),
                .y = @floatFromInt(ys.items[i]),
                .on = flags.items[i] & 1 != 0,
            });
        }
        const line = try polyline(gpa, raw.items);
        errdefer gpa.free(line);
        if (line.len >= 3) try contours.append(gpa, line) else gpa.free(line);
        begin = stop;
    }
    return try contours.toOwnedSlice(gpa);
}

const Raw = struct { x: f64, y: f64, on: bool };

fn coord(data: []const u8, p: *usize, flag: u8, short_bit: u8, same_bit: u8) !i32 {
    if (flag & short_bit != 0) {
        if (p.* >= data.len) return error.BadFont;
        var value: i32 = data[p.*];
        p.* += 1;
        if (flag & same_bit == 0) value = -value;
        return value;
    }
    if (flag & same_bit != 0) return 0;
    if (p.* + 2 > data.len) return error.BadFont;
    const value = ri16(data, p.*) orelse return error.BadFont;
    p.* += 2;
    return value;
}

fn polyline(gpa: std.mem.Allocator, raw: []const Raw) ![]Pt {
    if (raw.len == 0) return try gpa.alloc(Pt, 0);
    var expanded: std.ArrayList(Raw) = .empty;
    defer expanded.deinit(gpa);
    for (raw, 0..) |curr, i| {
        try expanded.append(gpa, curr);
        const next = raw[(i + 1) % raw.len];
        if (!curr.on and !next.on) {
            try expanded.append(gpa, .{
                .x = (curr.x + next.x) / 2.0,
                .y = (curr.y + next.y) / 2.0,
                .on = true,
            });
        }
    }
    var origin: usize = 0;
    while (origin < expanded.items.len and !expanded.items[origin].on) : (origin += 1) {}
    if (origin == expanded.items.len) return try gpa.alloc(Pt, 0);
    var poly: std.ArrayList(Pt) = .empty;
    errdefer poly.deinit(gpa);
    const first = expanded.items[origin];
    try poly.append(gpa, .{ .x = first.x, .y = first.y });
    var i: usize = 0;
    while (i < expanded.items.len) {
        const here = expanded.items[(origin + i) % expanded.items.len];
        const b = expanded.items[(origin + i + 1) % expanded.items.len];
        if (b.on) {
            try poly.append(gpa, .{ .x = b.x, .y = b.y });
            i += 1;
        } else {
            const c = expanded.items[(origin + i + 2) % expanded.items.len];
            try flattenQuad(gpa, &poly, .{ .x = here.x, .y = here.y }, .{ .x = b.x, .y = b.y }, .{ .x = c.x, .y = c.y }, 0);
            i += 2;
        }
    }
    dropClose(&poly);
    return try poly.toOwnedSlice(gpa);
}

fn compound(gpa: std.mem.Allocator, info: Info, data: []const u8, depth: u8) !?[][]Pt {
    var contours: std.ArrayList([]Pt) = .empty;
    errdefer {
        for (contours.items) |pts| gpa.free(pts);
        contours.deinit(gpa);
    }
    var p: usize = 10;
    var more = true;
    while (more) {
        if (p + 4 > data.len) return error.BadFont;
        const flags = ru16(data, p) orelse return error.BadFont;
        const gid = ru16(data, p + 2) orelse return error.BadFont;
        p += 4;
        var dx: f64 = 0;
        var dy: f64 = 0;
        if (flags & 1 != 0) {
            if (p + 4 > data.len) return error.BadFont;
            dx = @floatFromInt(ri16(data, p) orelse return error.BadFont);
            dy = @floatFromInt(ri16(data, p + 2) orelse return error.BadFont);
            p += 4;
        } else {
            if (p + 2 > data.len) return error.BadFont;
            dx = @floatFromInt(@as(i8, @bitCast(data[p])));
            dy = @floatFromInt(@as(i8, @bitCast(data[p + 1])));
            p += 2;
        }
        var a: f64 = 1;
        var b: f64 = 0;
        var c: f64 = 0;
        var d: f64 = 1;
        if (flags & 8 != 0) {
            const s = f2(data, p) orelse return error.BadFont;
            a = s;
            d = s;
            p += 2;
        } else if (flags & 64 != 0) {
            a = f2(data, p) orelse return error.BadFont;
            d = f2(data, p + 2) orelse return error.BadFont;
            p += 4;
        } else if (flags & 128 != 0) {
            a = f2(data, p) orelse return error.BadFont;
            b = f2(data, p + 2) orelse return error.BadFont;
            c = f2(data, p + 4) orelse return error.BadFont;
            d = f2(data, p + 6) orelse return error.BadFont;
            p += 8;
        }
        if (flags & 2 == 0) {
            for (contours.items) |pts| gpa.free(pts);
            contours.deinit(gpa);
            return null;
        }
        const child = try loadGlyph(gpa, info, gid, depth + 1) orelse {
            for (contours.items) |pts| gpa.free(pts);
            contours.deinit(gpa);
            return null;
        };
        defer freeContours(gpa, child);
        for (child) |pts| {
            const copy = try gpa.alloc(Pt, pts.len);
            for (pts, 0..) |pt, n| {
                copy[n] = .{
                    .x = a * pt.x + b * pt.y + dx,
                    .y = c * pt.x + d * pt.y + dy,
                };
            }
            contours.append(gpa, copy) catch |err| {
                gpa.free(copy);
                return err;
            };
        }
        more = flags & 32 != 0;
    }
    return try contours.toOwnedSlice(gpa);
}

fn f2(data: []const u8, i: usize) ?f64 {
    const v = ri16(data, i) orelse return null;
    return @as(f64, @floatFromInt(v)) / 16384.0;
}

fn flattenQuad(gpa: std.mem.Allocator, poly: *std.ArrayList(Pt), p0: Pt, p1: Pt, p2: Pt, depth: u8) error{OutOfMemory}!void {
    const dx = p2.x - p0.x;
    const dy = p2.y - p0.y;
    const cross = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
    const len2 = dx * dx + dy * dy;
    const tol = 8.0;
    if (depth >= 16 or cross * cross <= tol * tol * len2 or len2 == 0) {
        try poly.append(gpa, p2);
        return;
    }
    const a = Pt{ .x = (p0.x + p1.x) / 2.0, .y = (p0.y + p1.y) / 2.0 };
    const b = Pt{ .x = (p1.x + p2.x) / 2.0, .y = (p1.y + p2.y) / 2.0 };
    const mid = Pt{ .x = (a.x + b.x) / 2.0, .y = (a.y + b.y) / 2.0 };
    try flattenQuad(gpa, poly, p0, a, mid, depth + 1);
    try flattenQuad(gpa, poly, mid, b, p2, depth + 1);
}

fn flattenCubic(gpa: std.mem.Allocator, poly: *std.ArrayList(Pt), p0: Pt, p1: Pt, p2: Pt, p3: Pt, depth: u8) error{OutOfMemory}!void {
    const dx = p3.x - p0.x;
    const dy = p3.y - p0.y;
    const c1 = (p1.x - p0.x) * dy - (p1.y - p0.y) * dx;
    const c2 = (p2.x - p0.x) * dy - (p2.y - p0.y) * dx;
    const len2 = dx * dx + dy * dy;
    const tol = 8.0;
    const far = @max(c1 * c1, c2 * c2);
    if (depth >= 16 or far <= tol * tol * len2 or len2 == 0) {
        try poly.append(gpa, p3);
        return;
    }
    const a = midPt(p0, p1);
    const b = midPt(p1, p2);
    const c = midPt(p2, p3);
    const d = midPt(a, b);
    const e = midPt(b, c);
    const f = midPt(d, e);
    try flattenCubic(gpa, poly, p0, a, d, f, depth + 1);
    try flattenCubic(gpa, poly, f, e, c, p3, depth + 1);
}

fn midPt(a: Pt, b: Pt) Pt {
    return .{ .x = (a.x + b.x) / 2.0, .y = (a.y + b.y) / 2.0 };
}

fn dropClose(poly: *std.ArrayList(Pt)) void {
    if (poly.items.len < 2) return;
    const a = poly.items[0];
    const b = poly.items[poly.items.len - 1];
    if (@abs(a.x - b.x) < 0.01 and @abs(a.y - b.y) < 0.01) poly.shrinkRetainingCapacity(poly.items.len - 1);
}

fn covers(contours: []const []Pt, x: f64, y: f64) bool {
    var wind: i32 = 0;
    for (contours) |pts| wind += winding(pts, x, y);
    return wind != 0;
}

fn winding(pts: []const Pt, x: f64, y: f64) i32 {
    if (pts.len < 3) return 0;
    var w: i32 = 0;
    var i: usize = 0;
    while (i < pts.len) : (i += 1) {
        const a = pts[i];
        const b = pts[(i + 1) % pts.len];
        if (a.y <= y) {
            if (b.y > y and left(a, b, x, y) > 0) w += 1;
        } else if (b.y <= y and left(a, b, x, y) < 0) {
            w -= 1;
        }
    }
    return w;
}

fn left(a: Pt, b: Pt, x: f64, y: f64) f64 {
    return (b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y);
}

fn freeContours(gpa: std.mem.Allocator, contours: [][]Pt) void {
    for (contours) |pts| gpa.free(pts);
    gpa.free(contours);
}

const Index = struct {
    bytes: []const u8,
    count: usize,
    offsize: u8,
    offs: usize,
    data: usize,
};

fn readIndex(bytes: []const u8, at: *usize) ?Index {
    if (at.* + 2 > bytes.len) return null;
    const count = ru16(bytes, at.*) orelse return null;
    at.* += 2;
    if (count == 0) return .{ .bytes = bytes, .count = 0, .offsize = 1, .offs = 0, .data = at.* };
    if (at.* >= bytes.len) return null;
    const offsize = bytes[at.*];
    at.* += 1;
    if (offsize < 1 or offsize > 4) return null;
    const offs = at.*;
    const offs_len = (@as(usize, count) + 1) * offsize;
    if (offs + offs_len > bytes.len) return null;
    at.* = offs + offs_len;
    const last = readOff(bytes, offs + @as(usize, count) * offsize, offsize) orelse return null;
    if (last < 1) return null;
    const data_len = last - 1;
    if (at.* + data_len > bytes.len) return null;
    const data = at.*;
    at.* += data_len;
    return .{ .bytes = bytes, .count = count, .offsize = offsize, .offs = offs, .data = data };
}

fn indexBlob(index: Index, i: usize) ?[]const u8 {
    if (i >= index.count) return null;
    const a = readOff(index.bytes, index.offs + i * index.offsize, index.offsize) orelse return null;
    const b = readOff(index.bytes, index.offs + (i + 1) * index.offsize, index.offsize) orelse return null;
    if (a < 1 or b < a) return null;
    const from = index.data + (a - 1);
    const to = index.data + (b - 1);
    if (to > index.bytes.len) return null;
    return index.bytes[from..to];
}

fn readOff(bytes: []const u8, at: usize, size: u8) ?usize {
    if (at + size > bytes.len) return null;
    var value: usize = 0;
    var i: usize = 0;
    while (i < size) : (i += 1) value = (value << 8) | bytes[at + i];
    return value;
}

fn cffReadable(cff: []const u8) bool {
    return charstring(cff, 0) != null or cffCount(cff) != null;
}

fn cffCount(cff: []const u8) ?usize {
    var at = cffStart(cff) orelse return null;
    _ = readIndex(cff, &at) orelse return null;
    const top = readIndex(cff, &at) orelse return null;
    if (top.count == 0) return null;
    const dict = indexBlob(top, 0) orelse return null;
    const off = dictInt(dict, 17) orelse return null;
    if (off >= cff.len) return null;
    var cursor: usize = off;
    const chars = readIndex(cff, &cursor) orelse return null;
    if (chars.count == 0) return null;
    return chars.count;
}

fn cffStart(cff: []const u8) ?usize {
    if (cff.len < 4) return null;
    const hdr: usize = cff[2];
    if (hdr < 4 or hdr > cff.len) return null;
    return hdr;
}

fn charstring(cff: []const u8, gid: u16) ?[]const u8 {
    var at = cffStart(cff) orelse return null;
    _ = readIndex(cff, &at) orelse return null;
    const top = readIndex(cff, &at) orelse return null;
    const dict = indexBlob(top, 0) orelse return null;
    const off = dictInt(dict, 17) orelse return null;
    if (off >= cff.len) return null;
    var cursor: usize = off;
    const chars = readIndex(cff, &cursor) orelse return null;
    return indexBlob(chars, gid);
}

fn dictInt(dict: []const u8, wanted: u8) ?usize {
    var p: usize = 0;
    var stack: [32]i32 = undefined;
    var n: usize = 0;
    while (p < dict.len) {
        const b = dict[p];
        if (b == 28) {
            if (p + 3 > dict.len or n == stack.len) return null;
            stack[n] = ri16(dict, p + 1) orelse return null;
            n += 1;
            p += 3;
        } else if (b == 29) {
            if (p + 5 > dict.len or n == stack.len) return null;
            stack[n] = ri32(dict, p + 1) orelse return null;
            n += 1;
            p += 5;
        } else if (b == 30) {
            p += 1;
            while (p < dict.len) {
                const nib = dict[p];
                p += 1;
                if (nib & 0x0F == 0x0F or nib >> 4 == 0x0F) break;
            }
            if (n == stack.len) return null;
            stack[n] = 0;
            n += 1;
        } else if (b >= 32 and b <= 246) {
            if (n == stack.len) return null;
            stack[n] = @as(i32, b) - 139;
            n += 1;
            p += 1;
        } else if (b >= 247 and b <= 250) {
            if (p + 2 > dict.len or n == stack.len) return null;
            const b0: i32 = b;
            const b1: i32 = dict[p + 1];
            stack[n] = (b0 - 247) * 256 + b1 + 108;
            n += 1;
            p += 2;
        } else if (b >= 251 and b <= 254) {
            if (p + 2 > dict.len or n == stack.len) return null;
            const b0: i32 = b;
            const b1: i32 = dict[p + 1];
            stack[n] = -(b0 - 251) * 256 - b1 - 108;
            n += 1;
            p += 2;
        } else if (b == 12) {
            if (p + 2 > dict.len) return null;
            p += 2;
            n = 0;
        } else {
            if (b == wanted and n >= 1 and stack[n - 1] >= 0) return @intCast(stack[n - 1]);
            p += 1;
            n = 0;
        }
    }
    return null;
}

const Builder = struct {
    gpa: std.mem.Allocator,
    x: f64 = 0,
    y: f64 = 0,
    cur: std.ArrayList(Pt) = .empty,
    contours: std.ArrayList([]Pt) = .empty,

    fn move(self: *Builder, dx: f64, dy: f64) !void {
        try self.finish();
        self.x += dx;
        self.y += dy;
        try self.cur.append(self.gpa, .{ .x = self.x, .y = self.y });
    }

    fn line(self: *Builder, dx: f64, dy: f64) !void {
        self.x += dx;
        self.y += dy;
        try self.cur.append(self.gpa, .{ .x = self.x, .y = self.y });
    }

    fn curve(self: *Builder, dx1: f64, dy1: f64, dx2: f64, dy2: f64, dx3: f64, dy3: f64) !void {
        const p0 = Pt{ .x = self.x, .y = self.y };
        const p1 = Pt{ .x = p0.x + dx1, .y = p0.y + dy1 };
        const p2 = Pt{ .x = p1.x + dx2, .y = p1.y + dy2 };
        const p3 = Pt{ .x = p2.x + dx3, .y = p2.y + dy3 };
        try flattenCubic(self.gpa, &self.cur, p0, p1, p2, p3, 0);
        self.x = p3.x;
        self.y = p3.y;
    }

    fn finish(self: *Builder) !void {
        dropClose(&self.cur);
        if (self.cur.items.len >= 3) {
            const owned = try self.cur.toOwnedSlice(self.gpa);
            self.contours.append(self.gpa, owned) catch |err| {
                self.gpa.free(owned);
                return err;
            };
        } else {
            self.cur.clearRetainingCapacity();
        }
    }
};

fn cffGlyph(gpa: std.mem.Allocator, cff: []const u8, gid: u16) ![][]Pt {
    const cs = charstring(cff, gid) orelse return error.BadFont;
    var builder = Builder{ .gpa = gpa };
    defer builder.cur.deinit(gpa);
    errdefer {
        for (builder.contours.items) |pts| gpa.free(pts);
        builder.contours.deinit(gpa);
    }
    try interpret(&builder, cs);
    try builder.finish();
    return try builder.contours.toOwnedSlice(gpa);
}

fn interpret(builder: *Builder, cs: []const u8) !void {
    var p: usize = 0;
    var stack: [48]f64 = undefined;
    var n: usize = 0;
    var first = true;
    var hints: usize = 0;
    while (p < cs.len) {
        const b = cs[p];
        if (b == 255) {
            if (p + 5 > cs.len or n == stack.len) return error.BadFont;
            const v = ri32(cs, p + 1) orelse return error.BadFont;
            stack[n] = @as(f64, @floatFromInt(v)) / 65536.0;
            n += 1;
            p += 5;
        } else if (b == 28) {
            if (p + 3 > cs.len or n == stack.len) return error.BadFont;
            stack[n] = @floatFromInt(ri16(cs, p + 1) orelse return error.BadFont);
            n += 1;
            p += 3;
        } else if (b >= 32 and b <= 246) {
            if (n == stack.len) return error.BadFont;
            stack[n] = @floatFromInt(@as(i32, b) - 139);
            n += 1;
            p += 1;
        } else if (b >= 247 and b <= 250) {
            if (p + 2 > cs.len or n == stack.len) return error.BadFont;
            const b0: i32 = b;
            const b1: i32 = cs[p + 1];
            stack[n] = @floatFromInt((b0 - 247) * 256 + b1 + 108);
            n += 1;
            p += 2;
        } else if (b >= 251 and b <= 254) {
            if (p + 2 > cs.len or n == stack.len) return error.BadFont;
            const b0: i32 = b;
            const b1: i32 = cs[p + 1];
            stack[n] = @floatFromInt(-(b0 - 251) * 256 - b1 - 108);
            n += 1;
            p += 2;
        } else if (b == 12) {
            return error.BadFont;
        } else {
            p += 1;
            switch (b) {
                1, 3, 18, 23 => {
                    if (first and n % 2 == 1) dropStack(&stack, &n);
                    first = false;
                    if (n % 2 != 0) return error.BadFont;
                    hints += n / 2;
                    n = 0;
                },
                14 => {
                    try builder.finish();
                    return;
                },
                21 => {
                    if (first and n == 3) dropStack(&stack, &n);
                    first = false;
                    if (n < 2) return error.BadFont;
                    try builder.move(stack[n - 2], stack[n - 1]);
                    n = 0;
                },
                22 => {
                    if (first and n == 2) dropStack(&stack, &n);
                    first = false;
                    if (n < 1) return error.BadFont;
                    try builder.move(stack[n - 1], 0);
                    n = 0;
                },
                4 => {
                    if (first and n == 2) dropStack(&stack, &n);
                    first = false;
                    if (n < 1) return error.BadFont;
                    try builder.move(0, stack[n - 1]);
                    n = 0;
                },
                5 => {
                    if (first and n % 2 == 1) dropStack(&stack, &n);
                    first = false;
                    if (n % 2 != 0) return error.BadFont;
                    var i: usize = 0;
                    while (i + 1 < n) : (i += 2) try builder.line(stack[i], stack[i + 1]);
                    n = 0;
                },
                6, 7 => {
                    if (first and n > 1) dropStack(&stack, &n);
                    first = false;
                    var horizontal = b == 6;
                    for (stack[0..n]) |value| {
                        if (horizontal) try builder.line(value, 0) else try builder.line(0, value);
                        horizontal = !horizontal;
                    }
                    n = 0;
                },
                8 => {
                    if (first and n % 2 == 1) dropStack(&stack, &n);
                    first = false;
                    if (n % 6 != 0) return error.BadFont;
                    var i: usize = 0;
                    while (i + 5 < n) : (i += 6) {
                        try builder.curve(stack[i], stack[i + 1], stack[i + 2], stack[i + 3], stack[i + 4], stack[i + 5]);
                    }
                    n = 0;
                },
                19, 20 => {
                    if (first and n % 2 == 1) dropStack(&stack, &n);
                    first = false;
                    if (n % 2 != 0) return error.BadFont;
                    hints += n / 2;
                    n = 0;
                    if (hints > 4096) return error.BadFont;
                    const nbytes = (hints + 7) / 8;
                    if (p + nbytes > cs.len) return error.BadFont;
                    p += nbytes;
                },
                else => return error.BadFont,
            }
        }
    }
}

fn dropStack(stack: *[48]f64, n: *usize) void {
    if (n.* == 0) return;
    var i: usize = 1;
    while (i < n.*) : (i += 1) stack[i - 1] = stack[i];
    n.* -= 1;
}

fn ru16(bytes: []const u8, i: usize) ?u16 {
    if (i + 2 > bytes.len) return null;
    return std.mem.readInt(u16, bytes[i..][0..2], .big);
}

fn ru32(bytes: []const u8, i: usize) ?usize {
    if (i + 4 > bytes.len) return null;
    return std.mem.readInt(u32, bytes[i..][0..4], .big);
}

fn ri16(bytes: []const u8, i: usize) ?i16 {
    if (i + 2 > bytes.len) return null;
    return std.mem.readInt(i16, bytes[i..][0..2], .big);
}

fn ri32(bytes: []const u8, i: usize) ?i32 {
    if (i + 4 > bytes.len) return null;
    return std.mem.readInt(i32, bytes[i..][0..4], .big);
}

test "nonzero fill covers the inside of a quadratic hump" {
    var poly: std.ArrayList(Pt) = .empty;
    defer poly.deinit(std.testing.allocator);
    try poly.append(std.testing.allocator, .{ .x = 0, .y = 0 });
    try flattenQuad(std.testing.allocator, &poly, .{ .x = 0, .y = 0 }, .{ .x = 500, .y = 1000 }, .{ .x = 1000, .y = 0 }, 0);
    dropClose(&poly);
    try std.testing.expect(winding(poly.items, 500, 100) != 0);
    try std.testing.expect(winding(poly.items, 500, 800) == 0);
}

test "tiny outline fixtures rasterize the em bar into the label box" {
    const ttf = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "examples/tiny.ttf", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(ttf);
    const otf = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "examples/tiny.otf", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(otf);
    const face = (try raster(std.testing.allocator, ttf, 'F', 5, 7)).?;
    defer std.testing.allocator.free(face);
    try std.testing.expect(face[0] == 0);
    try std.testing.expect(face[1] == 1);
    try std.testing.expect((try raster(std.testing.allocator, ttf, 'T', 5, 7)) == null);
    const open = (try raster(std.testing.allocator, otf, 'F', 5, 7)).?;
    defer std.testing.allocator.free(open);
    try std.testing.expectEqualSlices(u8, face, open);
}

test "place scales the cap and still finds a missing character" {
    const ttf = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "examples/tiny.ttf", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(ttf);
    const small = (try place(std.testing.allocator, ttf, 'F', 7)).?;
    defer std.testing.allocator.free(small.mask);
    const big = (try place(std.testing.allocator, ttf, 'F', 14)).?;
    defer std.testing.allocator.free(big.mask);
    try std.testing.expect(big.em > small.em);
    try std.testing.expect(big.advance >= small.advance);
    try std.testing.expect(small.mask.len == small.em * small.em);
    var ink: usize = 0;
    for (small.mask) |bit| ink += bit;
    try std.testing.expect(ink > 0);
    try std.testing.expect((try place(std.testing.allocator, ttf, 'T', 7)) == null);
}
