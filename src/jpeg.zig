//! Baseline JPEG (SOF0), 8-bit, one scan. Progressive JPEG is refused.
//! No library: Huffman, dequant, inverse DCT, and YCbCr live here.

const std = @import("std");

pub const Picture = struct {
    width: u32,
    height: u32,
    pixels: []u32,
};

const zigzag = [_]u8{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

const Huff = struct {
    present: bool = false,
    mincode: [17]i32 = @splat(-1),
    maxcode: [17]i32 = @splat(-1),
    valptr: [17]u8 = @splat(0),
    values: [256]u8 = @splat(0),
};

const Comp = struct {
    id: u8 = 0,
    h: u8 = 1,
    v: u8 = 1,
    tq: u8 = 0,
    td: u8 = 0,
    ta: u8 = 0,
    plane: []u8 = &.{},
    stride: u32 = 0,
};

const Bits = struct {
    data: []const u8,
    pos: usize,
    acc: u32 = 0,
    n: u8 = 0,

    fn bit(self: *Bits) !u1 {
        if (self.n == 0) {
            if (self.pos >= self.data.len) return error.BadImage;
            var byte = self.data[self.pos];
            self.pos += 1;
            if (byte == 0xFF) {
                if (self.pos >= self.data.len) return error.BadImage;
                const mark = self.data[self.pos];
                self.pos += 1;
                if (mark != 0) return error.BadImage;
                byte = 0xFF;
            }
            self.acc = byte;
            self.n = 8;
        }
        self.n -= 1;
        return @intCast((self.acc >> @as(u3, @intCast(self.n))) & 1);
    }

    fn alignByte(self: *Bits) void {
        self.n = 0;
    }

    fn marker(self: *Bits) !u8 {
        if (self.pos >= self.data.len or self.data[self.pos] != 0xFF) return error.BadImage;
        self.pos += 1;
        while (self.pos < self.data.len and self.data[self.pos] == 0xFF) self.pos += 1;
        if (self.pos >= self.data.len) return error.BadImage;
        const mark = self.data[self.pos];
        self.pos += 1;
        return mark;
    }
};

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) !Picture {
    if (bytes.len < 4 or bytes[0] != 0xFF or bytes[1] != 0xD8) return error.BadImage;
    var quant: [4][64]i32 = undefined;
    var quant_ok = [_]bool{ false, false, false, false };
    var huff: [2][4]Huff = undefined;
    var comps: [4]Comp = undefined;
    var ncomp: u8 = 0;
    var width: u32 = 0;
    var height: u32 = 0;
    var restart: u16 = 0;
    var saw_frame = false;
    var index: usize = 2;

    while (index < bytes.len) {
        if (bytes[index] != 0xFF) return error.BadImage;
        while (index < bytes.len and bytes[index] == 0xFF) index += 1;
        if (index >= bytes.len) return error.BadImage;
        const mark = bytes[index];
        index += 1;
        if (mark == 0xD8) return error.BadImage;
        if (mark == 0xD9) return error.BadImage;
        if (mark >= 0xD0 and mark <= 0xD7) return error.BadImage;
        if (index + 2 > bytes.len) return error.BadImage;
        const length = readU16(bytes[index..]);
        if (length < 2 or index + length > bytes.len) return error.BadImage;
        const body = bytes[index + 2 .. index + length];
        index += length;

        if (mark == 0xC0) {
            if (saw_frame) return error.BadImage;
            if (body.len < 6) return error.BadImage;
            if (body[0] != 8) return error.BadImage;
            height = readU16(body[1..]);
            width = readU16(body[3..]);
            ncomp = body[5];
            if (ncomp != 1 and ncomp != 3) return error.BadImage;
            if (width == 0 or height == 0 or width > 8192 or height > 8192) return error.BadImage;
            if (body.len < 6 + @as(usize, ncomp) * 3) return error.BadImage;
            var c: usize = 0;
            while (c < ncomp) : (c += 1) {
                const at = 6 + c * 3;
                const hv = body[at + 1];
                const h: u8 = hv >> 4;
                const v: u8 = hv & 0xF;
                if (h == 0 or v == 0 or h > 4 or v > 4) return error.BadImage;
                comps[c] = .{
                    .id = body[at],
                    .h = h,
                    .v = v,
                    .tq = body[at + 2],
                };
                if (comps[c].tq > 3) return error.BadImage;
            }
            saw_frame = true;
        } else if (mark == 0xC2 or (mark >= 0xC1 and mark <= 0xCF and mark != 0xC4)) {
            return error.BadImage;
        } else if (mark == 0xDB) {
            var at: usize = 0;
            while (at < body.len) {
                const info = body[at];
                at += 1;
                if (info >> 4 != 0) return error.BadImage;
                const id: usize = info & 0xF;
                if (id > 3 or at + 64 > body.len) return error.BadImage;
                var q: usize = 0;
                while (q < 64) : (q += 1) quant[id][zigzag[q]] = body[at + q];
                quant_ok[id] = true;
                at += 64;
            }
        } else if (mark == 0xC4) {
            var at: usize = 0;
            while (at < body.len) {
                if (at + 17 > body.len) return error.BadImage;
                const info = body[at];
                const class: usize = info >> 4;
                const id: usize = info & 0xF;
                if (class > 1 or id > 3) return error.BadImage;
                at += 1;
                var counts: [16]u8 = undefined;
                var total: usize = 0;
                var n: usize = 0;
                while (n < 16) : (n += 1) {
                    counts[n] = body[at + n];
                    total += counts[n];
                }
                at += 16;
                if (total > 256 or at + total > body.len) return error.BadImage;
                var table = Huff{};
                var code: i32 = 0;
                var k: usize = 0;
                n = 0;
                while (n < 16) : (n += 1) {
                    const len = n + 1;
                    if (counts[n] == 0) {
                        table.maxcode[len] = -1;
                    } else {
                        table.valptr[len] = @intCast(k);
                        table.mincode[len] = code;
                        table.maxcode[len] = code + @as(i32, counts[n]) - 1;
                        var s: usize = 0;
                        while (s < counts[n]) : (s += 1) {
                            table.values[k] = body[at + k];
                            k += 1;
                        }
                        code = table.maxcode[len] + 1;
                    }
                    code <<= 1;
                }
                at += total;
                table.present = true;
                huff[class][id] = table;
            }
        } else if (mark == 0xDD) {
            if (body.len != 2) return error.BadImage;
            restart = readU16(body);
        } else if (mark == 0xDA) {
            if (!saw_frame) return error.BadImage;
            return decodeScan(gpa, bytes, index, body, width, height, comps[0..ncomp], &quant, quant_ok, &huff, restart);
        } else if (mark == 0x01 or (mark >= 0xE0 and mark <= 0xEF) or mark == 0xFE) {
            continue;
        } else return error.BadImage;
    }
    return error.BadImage;
}

fn decodeScan(
    gpa: std.mem.Allocator,
    bytes: []const u8,
    entropy_at: usize,
    sos: []const u8,
    width: u32,
    height: u32,
    comps: []Comp,
    quant: *const [4][64]i32,
    quant_ok: [4]bool,
    huff: *const [2][4]Huff,
    restart: u16,
) !Picture {
    if (sos.len < 4) return error.BadImage;
    const in_scan = sos[0];
    if (in_scan != comps.len or sos.len < 1 + @as(usize, in_scan) * 2 + 3) return error.BadImage;
    if (sos[sos.len - 3] != 0 or sos[sos.len - 2] != 63 or sos[sos.len - 1] != 0) return error.BadImage;
    var order: [4]usize = undefined;
    var s: usize = 0;
    while (s < in_scan) : (s += 1) {
        const id = sos[1 + s * 2];
        const tables = sos[2 + s * 2];
        const found = findComp(comps, id) orelse return error.BadImage;
        comps[found].td = tables >> 4;
        comps[found].ta = tables & 0xF;
        if (comps[found].td > 3 or comps[found].ta > 3) return error.BadImage;
        if (!huff[0][comps[found].td].present or !huff[1][comps[found].ta].present) return error.BadImage;
        if (!quant_ok[comps[found].tq]) return error.BadImage;
        order[s] = found;
    }

    var max_h: u8 = 1;
    var max_v: u8 = 1;
    for (comps) |comp| {
        if (comp.h > max_h) max_h = comp.h;
        if (comp.v > max_v) max_v = comp.v;
    }
    const mcu_cols = (width + @as(u32, max_h) * 8 - 1) / (@as(u32, max_h) * 8);
    const mcu_rows = (height + @as(u32, max_v) * 8 - 1) / (@as(u32, max_v) * 8);

    for (comps) |*comp| {
        const pw = mcu_cols * comp.h * 8;
        const ph = mcu_rows * comp.v * 8;
        comp.stride = pw;
        comp.plane = try gpa.alloc(u8, pw * ph);
        @memset(comp.plane, 0);
    }
    errdefer for (comps) |comp| if (comp.plane.len > 0) gpa.free(comp.plane);

    var bits = Bits{ .data = bytes, .pos = entropy_at };
    var pred = [_]i32{ 0, 0, 0, 0 };
    var mcu_index: u32 = 0;
    var restart_n: u8 = 0;
    var my: u32 = 0;
    while (my < mcu_rows) : (my += 1) {
        var mx: u32 = 0;
        while (mx < mcu_cols) : (mx += 1) {
            if (restart != 0 and mcu_index != 0 and mcu_index % restart == 0) {
                bits.alignByte();
                const mark = try bits.marker();
                if (mark != 0xD0 + @as(u16, restart_n)) return error.BadImage;
                restart_n = (restart_n + 1) & 7;
                pred = [_]i32{ 0, 0, 0, 0 };
            }
            for (order[0..in_scan]) |ci| {
                const comp = comps[ci];
                var by: u32 = 0;
                while (by < comp.v) : (by += 1) {
                    var bx: u32 = 0;
                    while (bx < comp.h) : (bx += 1) {
                        var block: [64]i32 = @splat(0);
                        try decodeBlock(&bits, &huff[0][comp.td], &huff[1][comp.ta], &pred[ci], &block);
                        var n: usize = 0;
                        while (n < 64) : (n += 1) block[n] *= quant[comp.tq][n];
                        var samples: [64]u8 = undefined;
                        idct(&block, &samples);
                        const dx = (mx * comp.h + bx) * 8;
                        const dy = (my * comp.v + by) * 8;
                        var row: u32 = 0;
                        while (row < 8) : (row += 1) {
                            const dest = (dy + row) * comp.stride + dx;
                            @memcpy(comp.plane[dest .. dest + 8], samples[row * 8 ..][0..8]);
                        }
                    }
                }
            }
            mcu_index += 1;
        }
    }

    const count = try std.math.mul(usize, width, height);
    const pixels = try gpa.alloc(u32, count);
    errdefer gpa.free(pixels);
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        var x: u32 = 0;
        while (x < width) : (x += 1) {
            const yv = sample(comps[0], max_h, max_v, x, y);
            var red: i32 = yv;
            var green: i32 = yv;
            var blue: i32 = yv;
            if (comps.len == 3) {
                const cb: f64 = @floatFromInt(sample(comps[1], max_h, max_v, x, y) - 128);
                const cr: f64 = @floatFromInt(sample(comps[2], max_h, max_v, x, y) - 128);
                const yy: f64 = @floatFromInt(yv);
                red = @intFromFloat(@round(yy + 1.402 * cr));
                green = @intFromFloat(@round(yy - 0.344136 * cb - 0.714136 * cr));
                blue = @intFromFloat(@round(yy + 1.772 * cb));
            }
            pixels[y * width + x] = 0xFF000000 |
                (@as(u32, clampByte(red)) << 16) |
                (@as(u32, clampByte(green)) << 8) |
                clampByte(blue);
        }
    }
    for (comps) |comp| gpa.free(comp.plane);
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn findComp(comps: []Comp, id: u8) ?usize {
    for (comps, 0..) |comp, index| if (comp.id == id) return index;
    return null;
}

fn sample(comp: Comp, max_h: u8, max_v: u8, x: u32, y: u32) i32 {
    const sx = x * comp.h / max_h;
    const sy = y * comp.v / max_v;
    return comp.plane[sy * comp.stride + sx];
}

fn decodeBlock(bits: *Bits, dc: *const Huff, ac: *const Huff, pred: *i32, block: *[64]i32) !void {
    const cat = try huffSymbol(bits, dc);
    if (cat > 11) return error.BadImage;
    const diff = try receive(bits, cat);
    pred.* += diff;
    block[0] = pred.*;
    var k: usize = 1;
    while (k < 64) {
        const symbol = try huffSymbol(bits, ac);
        if (symbol == 0) break;
        if (symbol == 0xF0) {
            k += 16;
            if (k > 64) return error.BadImage;
            continue;
        }
        const run = symbol >> 4;
        const size = symbol & 0xF;
        if (size == 0 or size > 10) return error.BadImage;
        k += run;
        if (k > 63) return error.BadImage;
        block[zigzag[k]] = try receive(bits, size);
        k += 1;
    }
}

fn huffSymbol(bits: *Bits, table: *const Huff) !u8 {
    var code: i32 = 0;
    var len: usize = 1;
    while (len <= 16) : (len += 1) {
        code = (code << 1) | @as(i32, try bits.bit());
        if (table.maxcode[len] >= 0 and code <= table.maxcode[len]) {
            const index = @as(usize, table.valptr[len]) + @as(usize, @intCast(code - table.mincode[len]));
            if (index >= table.values.len) return error.BadImage;
            return table.values[index];
        }
    }
    return error.BadImage;
}

fn receive(bits: *Bits, length: u8) !i32 {
    if (length == 0) return 0;
    var value: i32 = 0;
    var n: u8 = 0;
    while (n < length) : (n += 1) value = (value << 1) | @as(i32, try bits.bit());
    const limit: i32 = @as(i32, 1) << @intCast(length - 1);
    if (value < limit) value -= (@as(i32, 1) << @intCast(length)) - 1;
    return value;
}

fn idct(block: *const [64]i32, out: *[64]u8) void {
    const pi = std.math.pi;
    var y: usize = 0;
    while (y < 8) : (y += 1) {
        var x: usize = 0;
        while (x < 8) : (x += 1) {
            var sum: f64 = 0;
            var v: usize = 0;
            while (v < 8) : (v += 1) {
                const cv: f64 = if (v == 0) 0.7071067811865476 else 1;
                const cosv = @cos((2 * @as(f64, @floatFromInt(y)) + 1) * @as(f64, @floatFromInt(v)) * pi / 16.0);
                var u: usize = 0;
                while (u < 8) : (u += 1) {
                    const cu: f64 = if (u == 0) 0.7071067811865476 else 1;
                    const cosu = @cos((2 * @as(f64, @floatFromInt(x)) + 1) * @as(f64, @floatFromInt(u)) * pi / 16.0);
                    sum += cu * cv * @as(f64, @floatFromInt(block[v * 8 + u])) * cosu * cosv;
                }
            }
            const level = @round(sum / 4.0) + 128.0;
            out[y * 8 + x] = clampByte(@intFromFloat(level));
        }
    }
}

fn clampByte(value: i32) u8 {
    if (value <= 0) return 0;
    if (value >= 255) return 255;
    return @intCast(value);
}

fn readU16(bytes: []const u8) u16 {
    return std.mem.readInt(u16, bytes[0..2], .big);
}
