//! Structured commands for the layout.
//!
//! Flags are stable and the list is columns or JSON. Titles keep the case
//! they are given. This file does not call a model.

const std = @import("std");
const layout = @import("layout.zig");
const grants = @import("grants.zig");

pub const ListRequest = struct {
    workspaces: bool = false,
    outputs: bool = false,
    json: bool = false,
};

pub const Share = union(enum) {
    output: layout.OutputId,
    window: []const u8,
    show,
    stop,
};

pub const Action = union(enum) {
    layout: layout.Command,
    list: ListRequest,
    grant: grants.Command,
    /// Print the colors. This is not a layout edit.
    theme_show,
    theme_background: layout.BackgroundRequest,
    /// Named bar + desk colors. Still overridable with `theme set`.
    theme_preset: layout.ThemePreset,
    /// Offer one whole output. Not saved and not an undo step.
    share: Share,
    /// Commands started with the session. Not an undo step.
    startup: layout.Startup,
    /// Replace, show, or restore the four session keys. Not an undo step.
    bind: layout.BindCommand,
    /// A still of one output. Not saved and not an undo step.
    screenshot: layout.Screenshot,
    /// Quiet seconds before the desk locks. Not an undo step.
    idle: layout.IdleCommand,
};

pub const Invocation = struct {
    session: ?[]const u8 = null,
    json: bool = false,
    live: bool = false,
    script: ?[]const u8 = null,
    action: ?Action = null,
    command: []const []const u8 = &.{},
};

pub fn parseLine(line: []const u8, buf: []u8) error{ BadCommand, MissingFlag, BadFlag }!Action {
    const trimmed = std.mem.trim(u8, line, " \t\r");
    if (startupAdd(trimmed)) |command| {
        if (command.len == 0 or std.mem.indexOfAny(u8, command, "\r\n") != null) return error.BadFlag;
        return .{ .startup = .{ .add = command } };
    }
    var tokens: [24][]const u8 = undefined;
    const n = try tokenize(std.mem.trim(u8, line, " \t\r"), buf, &tokens);
    if (n == 0) return error.BadCommand;
    return parseTokens(tokens[0..n]);
}

pub fn parseInvocation(args: []const []const u8, buf: []u8) error{ BadCommand, MissingFlag, BadFlag }!Invocation {
    _ = buf;
    var invocation = Invocation{};
    var i: usize = 0;
    while (i < args.len) {
        if (std.mem.eql(u8, args[i], "--json")) {
            invocation.json = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, args[i], "--live")) {
            invocation.live = true;
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, args[i], "--session")) {
            if (i + 1 >= args.len) return error.MissingFlag;
            invocation.session = args[i + 1];
            i += 2;
            continue;
        }
        if (std.mem.eql(u8, args[i], "run")) {
            if (i + 1 >= args.len) return error.MissingFlag;
            invocation.script = args[i + 1];
            i += 2;
            continue;
        }
        break;
    }
    if (invocation.script != null and i != args.len) return error.BadCommand;
    if (invocation.script == null and i == args.len) return error.BadCommand;
    if (i != args.len) {
        invocation.command = args[i..];
        invocation.action = try parseTokens(invocation.command);
    }
    return invocation;
}

pub fn writeList(session: *const layout.Session, output: layout.Rect, json: bool, gpa: std.mem.Allocator) ![]u8 {
    return session.writePanels(output, json, gpa);
}

pub fn writeWorkspaces(session: *const layout.Session, json: bool, gpa: std.mem.Allocator) ![]u8 {
    return session.writeWorkspaces(json, gpa);
}

pub fn writeOutputs(session: *const layout.Session, json: bool, gpa: std.mem.Allocator) ![]u8 {
    return session.writeOutputs(json, gpa);
}

/// Apply a share command. `show` returns the offer. The others return `ok`.
pub fn runShare(session: *layout.Session, cmd: Share, gpa: std.mem.Allocator) ![]u8 {
    switch (cmd) {
        .show => return session.shareText(gpa),
        .output => |id| try session.shareOutput(id),
        .window => |name| try session.shareWindow(name),
        .stop => try session.shareStop(),
    }
    return gpa.dupe(u8, "ok\n");
}

/// The remainder after `session startup --add`, or null when the line is a different command.
fn startupAdd(line: []const u8) ?[]const u8 {
    const words = [_][]const u8{ "session", "startup", "--add" };
    var i: usize = 0;
    for (words) |word| {
        while (i < line.len and line[i] == ' ') i += 1;
        if (!std.mem.startsWith(u8, line[i..], word)) return null;
        i += word.len;
        if (i < line.len and line[i] != ' ') return null;
    }
    while (i < line.len and line[i] == ' ') i += 1;
    return line[i..];
}

fn tokenize(text: []const u8, buf: []u8, out: *[24][]const u8) error{BadCommand}!usize {
    var i: usize = 0;
    var n: usize = 0;
    var used: usize = 0;
    while (i < text.len) {
        while (i < text.len and text[i] == ' ') i += 1;
        if (i >= text.len) break;
        if (n == out.len) return error.BadCommand;
        if (text[i] == '"') {
            i += 1;
            const start = used;
            while (i < text.len and text[i] != '"') {
                var byte = text[i];
                if (byte == '\\') {
                    if (i + 1 >= text.len) return error.BadCommand;
                    i += 1;
                    byte = text[i];
                }
                if (used >= buf.len) return error.BadCommand;
                buf[used] = byte;
                used += 1;
                i += 1;
            }
            if (i >= text.len) return error.BadCommand;
            i += 1;
            out[n] = buf[start..used];
            n += 1;
        } else {
            const start = i;
            while (i < text.len and text[i] != ' ') i += 1;
            out[n] = text[start..i];
            n += 1;
        }
    }
    return n;
}

fn parseTokens(toks: []const []const u8) error{ BadCommand, MissingFlag, BadFlag }!Action {
    if (toks.len == 0) return error.BadCommand;
    if (eql(toks[0], "undo")) {
        if (toks.len != 1) return error.BadCommand;
        return .{ .layout = .undo };
    }
    if (eql(toks[0], "layout")) {
        if (toks.len != 2) return error.BadCommand;
        if (eql(toks[1], "save")) return .{ .layout = .save_layout };
        if (eql(toks[1], "clear")) return .{ .layout = .clear_layout };
        return error.BadCommand;
    }
    if (eql(toks[0], "list")) {
        try only(toks[1..], &.{"json"});
        return .{ .list = .{ .json = boolean(toks[1..], "json") } };
    }
    if (eql(toks[0], "theme")) {
        if (toks.len < 2) return error.BadCommand;
        if (eql(toks[1], "show")) {
            try only(toks[2..], &.{});
            return .theme_show;
        }
        if (eql(toks[1], "preset")) {
            if (toks.len != 3) return error.BadCommand;
            if (eql(toks[2], "herdr")) return .{ .theme_preset = .herdr };
            if (eql(toks[2], "classic")) return .{ .theme_preset = .classic };
            return error.BadFlag;
        }
        if (eql(toks[1], "background")) {
            try only(toks[2..], &.{ "color", "image" });
            const color = try flag(toks[2..], "color");
            const image = try flag(toks[2..], "image");
            if (color != null and image != null) return error.BadFlag;
            if (color) |text| return .{ .theme_background = .{ .color = try rgb(text) } };
            if (image) |path| return .{ .theme_background = .{ .image = path } };
            return error.MissingFlag;
        }
        if (eql(toks[1], "set")) {
            try only(toks[2..], &.{ "bar", "selected", "unselected", "glyph", "glyph-selected", "bar-size", "padding", "gap", "label-size", "radius", "border", "border-color", "hover", "font" });
            const bar = try flag(toks[2..], "bar");
            const selected = try flag(toks[2..], "selected");
            const unselected = try flag(toks[2..], "unselected");
            const glyph_color = try flag(toks[2..], "glyph");
            const glyph_selected = try flag(toks[2..], "glyph-selected");
            const any_color = bar != null or selected != null or unselected != null or glyph_color != null or glyph_selected != null;
            const all_color = bar != null and selected != null and unselected != null and glyph_color != null and glyph_selected != null;
            if (any_color and !all_color) return error.MissingFlag;
            const bar_size = try metric(toks[2..], "bar-size");
            const padding = try metric(toks[2..], "padding");
            const gap = try metric(toks[2..], "gap");
            const label_size = try metric(toks[2..], "label-size");
            const radius = try span(toks[2..], "radius");
            const border = try span(toks[2..], "border");
            const border_color = try flag(toks[2..], "border-color");
            const hover = try flag(toks[2..], "hover");
            const font = try flag(toks[2..], "font");
            if (!any_color and bar_size == null and padding == null and gap == null and label_size == null and radius == null and border == null and border_color == null and hover == null and font == null) return error.MissingFlag;
            var edit: layout.ThemeEdit = .{
                .bar_size = bar_size,
                .padding = padding,
                .gap = gap,
                .label_size = label_size,
                .radius = radius,
                .border = border,
            };
            if (bar) |text| edit.bar = try rgb(text);
            if (selected) |text| edit.selected = try rgb(text);
            if (unselected) |text| edit.unselected = try rgb(text);
            if (glyph_color) |text| edit.glyph = try rgb(text);
            if (glyph_selected) |text| edit.glyph_selected = try rgb(text);
            if (border_color) |text| edit.border_color = try rgb(text);
            if (hover) |text| edit.hover = try rgb(text);
            if (font) |text| edit.font = if (eql(text, "builtin")) .builtin else .{ .path = text };
            return .{ .layout = .{ .set_theme = edit } };
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "split")) {
        if (toks.len >= 2 and eql(toks[1], "ratio")) {
            try only(toks[2..], &.{ "percent", "node" });
            const percent = try number(try required(toks[2..], "percent"));
            if (percent < 1 or percent > 99) return error.BadFlag;
            const node: ?layout.NodeId = if (try flag(toks[2..], "node")) |text| try number(text) else null;
            return .{ .layout = .{ .set_ratio = .{ .node = node, .ratio_bps = @intCast(percent * 100) } } };
        }
        try only(toks[1..], &.{"direction"});
        const dir = try required(toks[1..], "direction");
        return .{ .layout = .{ .split = .{ .toward = splitDir(dir) orelse return error.BadFlag } } };
    }
    if (eql(toks[0], "tabs")) {
        if (toks.len < 2) return error.BadCommand;
        const rest = toks[2..];
        if (eql(toks[1], "place")) {
            try only(rest, &.{ "edge", "name" });
            const edge = tabEdge(try required(rest, "edge")) orelse return error.BadFlag;
            return .{ .layout = .{ .place_tab = .{ .target = try targetOf(rest), .edge = edge } } };
        }
        if (eql(toks[1], "label")) {
            try only(rest, &.{"mode"});
            return .{ .layout = .{ .change_label_mode = labelMode(try required(rest, "mode")) orelse return error.BadFlag } };
        }
        if (eql(toks[1], "names")) {
            try only(rest, &.{"orientation"});
            const mode = nameOrientation(try required(rest, "orientation")) orelse return error.BadFlag;
            return .{ .layout = .{ .change_name_orientation = mode } };
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "grant")) {
        if (toks.len < 2) return error.BadCommand;
        if (eql(toks[1], "add")) {
            const rest = toks[2..];
            try only(rest, &.{ "holder", "allow", "subject" });
            const allow = grantPower(try required(rest, "allow")) orelse return error.BadFlag;
            const holder = try required(rest, "holder");
            const subject = try required(rest, "subject");
            if (holder.len == 0 or subject.len == 0) return error.BadFlag;
            return .{ .grant = .{ .add = .{ .holder = holder, .allow = allow, .subject = subject } } };
        }
        if (eql(toks[1], "revoke")) {
            try only(toks[2..], &.{"id"});
            return .{ .grant = .{ .revoke = try number(try required(toks[2..], "id")) } };
        }
        if (eql(toks[1], "confirm")) {
            try only(toks[2..], &.{});
            return .{ .grant = .confirm };
        }
        if (eql(toks[1], "list")) {
            try only(toks[2..], &.{});
            return .{ .grant = .list };
        }
        if (eql(toks[1], "panel")) {
            try only(toks[2..], &.{});
            return .{ .grant = .panel };
        }
        if (eql(toks[1], "show")) {
            try only(toks[2..], &.{});
            return .{ .grant = .show };
        }
        if (eql(toks[1], "watch")) {
            try only(toks[2..], &.{});
            return .{ .grant = .watch };
        }
        if (eql(toks[1], "see")) {
            try only(toks[2..], &.{"subject"});
            return .{ .grant = .{ .see = try flag(toks[2..], "subject") } };
        }
        if (eql(toks[1], "capture")) {
            try only(toks[2..], &.{"subject"});
            return .{ .grant = .{ .capture = try required(toks[2..], "subject") } };
        }
        if (eql(toks[1], "type")) {
            try only(toks[2..], &.{"subject"});
            return .{ .grant = .{ .type_into = try required(toks[2..], "subject") } };
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "visit")) {
        if (toks.len >= 2 and eql(toks[1], "end")) {
            const rest = toks[2..];
            try only(rest, &.{"name"});
            return .{ .layout = .{ .visit_end = try targetOf(rest) } };
        }
        try only(toks[1..], &.{"name"});
        return .{ .layout = .{ .visit = try targetOf(toks[1..]) } };
    }
    if (eql(toks[0], "session")) {
        if (toks.len < 2) return error.BadCommand;
        if (eql(toks[1], "password")) {
            try only(toks[2..], &.{"password"});
            const phrase = try required(toks[2..], "password");
            if (phrase.len == 0) return error.BadFlag;
            return .{ .layout = .{ .set_passphrase = phrase } };
        }
        if (eql(toks[1], "lock")) {
            try only(toks[2..], &.{});
            return .{ .layout = .lock_screen };
        }
        if (eql(toks[1], "unlock")) {
            try only(toks[2..], &.{"password"});
            return .{ .layout = .{ .unlock = try required(toks[2..], "password") } };
        }
        if (eql(toks[1], "share")) {
            if (toks.len < 3) return error.BadCommand;
            if (eql(toks[2], "show")) {
                try only(toks[3..], &.{});
                return .{ .share = .show };
            }
            if (eql(toks[2], "stop")) {
                try only(toks[3..], &.{});
                return .{ .share = .stop };
            }
            try only(toks[2..], &.{ "output", "window" });
            const output = try flag(toks[2..], "output");
            const window = try flag(toks[2..], "window");
            if (output != null and window != null) return error.BadFlag;
            if (output) |text| return .{ .share = .{ .output = try number(text) } };
            if (window) |name| {
                if (name.len == 0) return error.BadFlag;
                return .{ .share = .{ .window = name } };
            }
            return error.MissingFlag;
        }
        if (eql(toks[1], "screenshot")) {
            if (toks.len < 3) return error.BadCommand;
            try only(toks[2..], &.{ "output", "file" });
            const file = try required(toks[2..], "file");
            if (file.len == 0) return error.BadFlag;
            return .{ .screenshot = .{
                .output = try number(try required(toks[2..], "output")),
                .path = file,
            } };
        }
        if (eql(toks[1], "idle")) {
            if (toks.len < 3) return error.BadCommand;
            if (eql(toks[2], "--show")) {
                if (toks.len != 3) return error.BadFlag;
                return .{ .idle = .show };
            }
            if (!eql(toks[2], "--seconds")) return error.BadFlag;
            if (toks.len < 4) return error.MissingFlag;
            if (toks.len != 4) return error.BadFlag;
            return .{ .idle = .{ .seconds = try number(toks[3]) } };
        }
        if (eql(toks[1], "startup")) {
            if (toks.len < 3) return error.BadCommand;
            if (eql(toks[2], "--list")) {
                if (toks.len != 3) return error.BadCommand;
                return .{ .startup = .list };
            }
            if (eql(toks[2], "--remove")) {
                if (toks.len < 4) return error.MissingFlag;
                if (toks.len != 4) return error.BadCommand;
                const index = try number(toks[3]);
                if (index == 0) return error.BadFlag;
                return .{ .startup = .{ .remove = index } };
            }
            return error.BadCommand;
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "output")) {
        if (toks.len < 2) return error.BadCommand;
        if (eql(toks[1], "list")) {
            try only(toks[2..], &.{"json"});
            return .{ .list = .{ .outputs = true, .json = boolean(toks[2..], "json") } };
        }
        if (eql(toks[1], "scale")) {
            try only(toks[2..], &.{ "id", "factor" });
            const factor = try number(try required(toks[2..], "factor"));
            if (factor == 0) return error.BadFlag;
            return .{ .layout = .{ .set_output_factor = .{
                .output = try number(try required(toks[2..], "id")),
                .factor = factor,
            } } };
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "workspace")) {
        if (toks.len < 2) return error.BadCommand;
        if (eql(toks[1], "list")) {
            try only(toks[2..], &.{"json"});
            return .{ .list = .{ .workspaces = true, .json = boolean(toks[2..], "json") } };
        }
        if (eql(toks[1], "use")) {
            try only(toks[2..], &.{"id"});
            return .{ .layout = .{ .focus_workspace = try number(try required(toks[2..], "id")) } };
        }
        if (eql(toks[1], "next")) {
            try only(toks[2..], &.{});
            return .{ .layout = .{ .cycle_workspace = .next } };
        }
        if (eql(toks[1], "previous")) {
            try only(toks[2..], &.{});
            return .{ .layout = .{ .cycle_workspace = .previous } };
        }
        return error.BadCommand;
    }
    if (eql(toks[0], "bind")) return parseBind(toks);
    if (!eql(toks[0], "panel") or toks.len < 2) return error.BadCommand;
    const verb = toks[1];
    const rest = toks[2..];
    if (eql(verb, "add") or eql(verb, "open")) {
        try only(rest, &.{ "name", "edge", "float" });
        const edge_text = try flag(rest, "edge");
        const edge = if (edge_text) |text| tabEdge(text) orelse return error.BadFlag else null;
        return .{ .layout = .{ .new_window = .{
            .title = try required(rest, "name"),
            .edge = edge,
            .floating = boolean(rest, "float"),
        } } };
    }
    if (eql(verb, "close")) return .{ .layout = .{ .close = try plainTarget(rest) } };
    if (eql(verb, "pin")) return .{ .layout = .{ .pin = try plainTarget(rest) } };
    if (eql(verb, "unpin")) return .{ .layout = .{ .unpin = try plainTarget(rest) } };
    if (eql(verb, "flyout")) return .{ .layout = .{ .flyout = try plainTarget(rest) } };
    if (eql(verb, "dock")) return .{ .layout = .{ .dock = try plainTarget(rest) } };
    if (eql(verb, "collapse")) return .{ .layout = .{ .collapse = try plainTarget(rest) } };
    if (eql(verb, "expand")) return .{ .layout = .{ .expand = try plainTarget(rest) } };
    if (eql(verb, "maximize")) return .{ .layout = .{ .maximize = try plainTarget(rest) } };
    if (eql(verb, "next")) {
        try only(rest, &.{});
        return .{ .layout = .{ .cycle_panel = .next } };
    }
    if (eql(verb, "previous")) {
        try only(rest, &.{});
        return .{ .layout = .{ .cycle_panel = .previous } };
    }
    if (eql(verb, "focus")) {
        try only(rest, &.{"name"});
        return .{ .layout = .{ .focus = .{ .title = try required(rest, "name") } } };
    }
    if (eql(verb, "restore")) {
        try only(rest, &.{});
        return .{ .layout = .unmaximize };
    }
    if (eql(verb, "move")) {
        if (try flag(rest, "pane")) |pane| {
            try only(rest, &.{ "pane", "name" });
            if (!eql(pane, "focused")) return error.BadFlag;
            return .{ .layout = .{ .move_to_pane = .{ .target = try targetOf(rest) } } };
        }
        if (try flag(rest, "output")) |text| {
            try only(rest, &.{ "output", "name" });
            return .{ .layout = .{ .move_to_output = .{
                .target = try targetOf(rest),
                .output = try number(text),
            } } };
        }
        try only(rest, &.{ "workspace", "name" });
        return .{ .layout = .{ .move_to_workspace = .{
            .target = try targetOf(rest),
            .workspace = try number(try required(rest, "workspace")),
        } } };
    }
    if (eql(verb, "icon")) {
        try only(rest, &.{ "image", "name" });
        const image = try required(rest, "image");
        if (image.len == 0) return error.BadFlag;
        return .{ .layout = .{ .set_icon_image = .{
            .target = try targetOf(rest),
            .path = if (eql(image, "none")) null else image,
        } } };
    }
    if (eql(verb, "float")) {
        try only(rest, &.{ "name", "x", "y", "width", "height" });
        const x = try flag(rest, "x");
        const y = try flag(rest, "y");
        const width = try flag(rest, "width");
        const height = try flag(rest, "height");
        const rect = if (x == null and y == null and width == null and height == null)
            layout.Rect{ .x = 80, .y = 60, .width = 480, .height = 320 }
        else if (x != null and y != null and width != null and height != null)
            layout.Rect{
                .x = intOf(i32, x.?) catch return error.BadFlag,
                .y = intOf(i32, y.?) catch return error.BadFlag,
                .width = intOf(u32, width.?) catch return error.BadFlag,
                .height = intOf(u32, height.?) catch return error.BadFlag,
            }
        else
            return error.BadFlag;
        return .{ .layout = .{ .place = .{ .target = try targetOf(rest), .rect = rect } } };
    }
    return error.BadCommand;
}

fn plainTarget(rest: []const []const u8) !layout.Target {
    try only(rest, &.{"name"});
    return targetOf(rest);
}

fn targetOf(toks: []const []const u8) !layout.Target {
    if (try flag(toks, "name")) |name| {
        if (name.len == 0) return error.BadFlag;
        return .{ .title = name };
    }
    return .focused;
}

fn required(toks: []const []const u8, name: []const u8) ![]const u8 {
    return (try flag(toks, name)) orelse error.MissingFlag;
}

fn flag(toks: []const []const u8, name: []const u8) error{BadFlag}!?[]const u8 {
    var found: ?[]const u8 = null;
    var i: usize = 0;
    while (i < toks.len) : (i += 1) {
        if (!std.mem.startsWith(u8, toks[i], "--")) continue;
        if (!eql(toks[i][2..], name)) continue;
        if (i + 1 >= toks.len or std.mem.startsWith(u8, toks[i + 1], "--")) return error.BadFlag;
        if (found != null) return error.BadFlag;
        found = toks[i + 1];
        i += 1;
    }
    return found;
}

fn boolean(toks: []const []const u8, name: []const u8) bool {
    for (toks) |tok| {
        if (tok.len < 3 or !std.mem.startsWith(u8, tok, "--")) continue;
        if (eql(tok[2..], name)) return true;
    }
    return false;
}

fn only(toks: []const []const u8, allowed: []const []const u8) error{ BadCommand, BadFlag }!void {
    var i: usize = 0;
    while (i < toks.len) : (i += 1) {
        if (!std.mem.startsWith(u8, toks[i], "--") or toks[i].len == 2) return error.BadCommand;
        const key = toks[i][2..];
        if (!allowedHas(allowed, key)) return error.BadFlag;
        if (eql(key, "float") or eql(key, "json")) continue;
        if (i + 1 >= toks.len or std.mem.startsWith(u8, toks[i + 1], "--")) return error.BadFlag;
        i += 1;
    }
}

fn allowedHas(allowed: []const []const u8, key: []const u8) bool {
    for (allowed) |item| if (eql(item, key)) return true;
    return false;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn splitDir(text: []const u8) ?layout.SplitToward {
    if (eql(text, "up")) return .above;
    if (eql(text, "down")) return .below;
    if (eql(text, "left")) return .left;
    if (eql(text, "right")) return .right;
    return null;
}

fn tabEdge(text: []const u8) ?layout.TabEdge {
    if (eql(text, "top")) return .top;
    if (eql(text, "bottom")) return .bottom;
    if (eql(text, "left")) return .left;
    if (eql(text, "right")) return .right;
    return null;
}

fn labelMode(text: []const u8) ?layout.LabelMode {
    if (eql(text, "name")) return .name;
    if (eql(text, "icon")) return .icon;
    if (eql(text, "id")) return .id;
    if (eql(text, "vertical-text")) return .vertical_text;
    return null;
}

fn nameOrientation(text: []const u8) ?layout.NameOrientation {
    if (eql(text, "horizontal")) return .horizontal;
    if (eql(text, "vertical")) return .vertical;
    return null;
}

fn grantPower(text: []const u8) ?layout.GrantPower {
    if (eql(text, "see")) return .see;
    if (eql(text, "capture")) return .capture;
    if (eql(text, "type")) return .type;
    if (eql(text, "folder")) return .folder;
    if (eql(text, "full")) return .full;
    if (eql(text, "manage")) return .manage;
    return null;
}

fn rgb(text: []const u8) error{BadFlag}!u32 {
    if (text.len != 6) return error.BadFlag;
    var value: u32 = 0;
    for (text) |byte| {
        const nibble: u32 = switch (byte) {
            '0'...'9' => byte - '0',
            'a'...'f' => byte - 'a' + 10,
            'A'...'F' => byte - 'A' + 10,
            else => return error.BadFlag,
        };
        value = (value << 4) | nibble;
    }
    return 0xFF000000 | value;
}

fn metric(toks: []const []const u8, name: []const u8) error{BadFlag}!?u32 {
    const text = try flag(toks, name) orelse return null;
    const n = try number(text);
    if (n == 0) return error.BadFlag;
    return n;
}

fn span(toks: []const []const u8, name: []const u8) error{BadFlag}!?u32 {
    const text = try flag(toks, name) orelse return null;
    return try number(text);
}

fn number(text: []const u8) error{BadFlag}!u32 {
    return intOf(u32, text);
}

fn intOf(comptime T: type, text: []const u8) error{BadFlag}!T {
    if (text.len == 0) return error.BadFlag;
    return std.fmt.parseInt(T, text, 10) catch error.BadFlag;
}

fn parseBind(toks: []const []const u8) !Action {
    if (toks.len < 2) return error.BadCommand;
    if (eql(toks[1], "list")) {
        if (toks.len != 2) return error.BadCommand;
        return .{ .bind = .list };
    }
    if (eql(toks[1], "reset")) {
        if (toks.len != 2) return error.BadCommand;
        return .{ .bind = .reset };
    }
    if (!eql(toks[1], "set")) return error.BadCommand;
    var action: ?layout.BindAction = null;
    var key: ?u32 = null;
    var modifiers: u32 = 0;
    var index: usize = 2;
    while (index < toks.len) : (index += 1) {
        const tok = toks[index];
        if (eql(tok, "--shift")) {
            if (modifiers & 1 != 0) return error.BadFlag;
            modifiers |= 1;
        } else if (eql(tok, "--ctrl")) {
            if (modifiers & 4 != 0) return error.BadFlag;
            modifiers |= 4;
        } else if (eql(tok, "--mod1")) {
            if (modifiers & 8 != 0) return error.BadFlag;
            modifiers |= 8;
        } else if (eql(tok, "--logo")) {
            if (modifiers & 64 != 0) return error.BadFlag;
            modifiers |= 64;
        } else if (eql(tok, "--action")) {
            if (action != null) return error.BadFlag;
            index += 1;
            if (index >= toks.len) return error.BadFlag;
            action = layout.bindActionOf(toks[index]) orelse return error.BadFlag;
        } else if (eql(tok, "--key")) {
            if (key != null) return error.BadFlag;
            index += 1;
            if (index >= toks.len) return error.BadFlag;
            key = layout.keysymOf(toks[index]) orelse return error.BadFlag;
        } else return error.BadFlag;
    }
    return .{ .bind = .{ .set = .{
        .action = action orelse return error.MissingFlag,
        .keysym = key orelse return error.MissingFlag,
        .modifiers = modifiers,
    } } };
}

const screen = layout.Rect{ .x = 0, .y = 0, .width = 800, .height = 600 };

fn applyLine(session: *layout.Session, line: []const u8) !void {
    var buf: [256]u8 = undefined;
    const action = try parseLine(line, &buf);
    switch (action) {
        .list, .theme_show => {},
        .theme_background => |request| try session.applyBackground(request),
        .theme_preset => |name| try session.applyPreset(name),
        .layout => |cmd| try session.apply(cmd),
        .share => |cmd| {
            const text = try runShare(session, cmd, std.testing.allocator);
            std.testing.allocator.free(text);
        },
        .grant => |cmd| {
            var allocating: std.Io.Writer.Allocating = .init(std.testing.allocator);
            defer allocating.deinit();
            try grants.apply(session, screen, cmd, &allocating.writer, -1);
        },
        .startup, .bind, .screenshot, .idle => {},
    }
}

test "flags add, open, split, and place a tab" {
    var buf: [128]u8 = undefined;
    const added = try parseLine("panel add --name Firefox", &buf);
    try std.testing.expectEqualStrings("Firefox", added.layout.new_window.title);
    try std.testing.expect(added.layout.new_window.edge == null);

    const opened = try parseLine("panel open --name \"My Notes\" --edge left", &buf);
    try std.testing.expectEqualStrings("My Notes", opened.layout.new_window.title);
    try std.testing.expectEqual(layout.TabEdge.left, opened.layout.new_window.edge.?);

    const split = try parseLine("split --direction up", &buf);
    try std.testing.expectEqual(layout.SplitToward.above, split.layout.split.toward);
    const down = try parseLine("split --direction down", &buf);
    try std.testing.expectEqual(layout.SplitToward.below, down.layout.split.toward);

    const placed = try parseLine("tabs place --edge bottom --name Terminal", &buf);
    try std.testing.expectEqualStrings("Terminal", placed.layout.place_tab.target.title);
    try std.testing.expectEqual(layout.TabEdge.bottom, placed.layout.place_tab.edge);

    try std.testing.expectError(error.BadCommand, parseLine("new window Firefox", &buf));
    try std.testing.expectError(error.MissingFlag, parseLine("panel add", &buf));
    try std.testing.expectError(error.BadFlag, parseLine("split --direction sideways", &buf));

    const ratio = try parseLine("split ratio --percent 70", &buf);
    try std.testing.expectEqual(@as(u16, 7000), ratio.layout.set_ratio.ratio_bps);
    try std.testing.expect(ratio.layout.set_ratio.node == null);
    const named = try parseLine("split ratio --node 3 --percent 30", &buf);
    try std.testing.expectEqual(@as(?layout.NodeId, 3), named.layout.set_ratio.node);
    try std.testing.expectEqual(@as(u16, 3000), named.layout.set_ratio.ratio_bps);
    try std.testing.expectError(error.BadFlag, parseLine("split ratio --percent 0", &buf));
    try std.testing.expectError(error.BadFlag, parseLine("split ratio --percent 100", &buf));
    try std.testing.expectError(error.MissingFlag, parseLine("split ratio", &buf));

    const theme = try parseLine("theme set --bar 112233 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00", &buf);
    try std.testing.expectEqual(@as(?u32, 0xFF112233), theme.layout.set_theme.bar);
    try std.testing.expectEqual(@as(?u32, 0xFF00AA00), theme.layout.set_theme.selected);
    try std.testing.expectEqual(@as(?u32, 0xFFCC0000), theme.layout.set_theme.unselected);
    try std.testing.expectEqual(@as(?u32, 0xFF0000FF), theme.layout.set_theme.glyph);
    try std.testing.expectEqual(@as(?u32, 0xFFFFFF00), theme.layout.set_theme.glyph_selected);
    try std.testing.expect(theme.layout.set_theme.bar_size == null);
    try std.testing.expect(try parseLine("theme show", &buf) == .theme_show);
    try std.testing.expectError(error.BadFlag, parseLine("theme set --bar gg0000 --selected 00aa00 --unselected CC0000 --glyph 0000ff --glyph-selected FFFF00", &buf));
    try std.testing.expectError(error.MissingFlag, parseLine("theme set --bar 112233", &buf));
    const herdr = try parseLine("theme preset herdr", &buf);
    try std.testing.expectEqual(layout.ThemePreset.herdr, herdr.theme_preset);
    const classic = try parseLine("theme preset classic", &buf);
    try std.testing.expectEqual(layout.ThemePreset.classic, classic.theme_preset);
    try std.testing.expectError(error.BadFlag, parseLine("theme preset neon", &buf));

    const fill = try parseLine("theme background --color ff00ff", &buf);
    try std.testing.expectEqual(@as(u32, 0xFFFF00FF), fill.theme_background.color);
    const picture = try parseLine("theme background --image /tmp/desk.ppm", &buf);
    try std.testing.expectEqualStrings("/tmp/desk.ppm", picture.theme_background.image);
    try std.testing.expectError(error.BadFlag, parseLine("theme background --color ff00ff --image /tmp/desk.ppm", &buf));
    try std.testing.expectError(error.MissingFlag, parseLine("theme background", &buf));
}

test "two edges of one pane show up in the column list and in json" {
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try applyLine(&session, "panel add --name Firefox");
    try applyLine(&session, "panel add --name Terminal");
    try applyLine(&session, "tabs place --edge left --name Terminal");

    const columns = try writeList(&session, screen, false, std.testing.allocator);
    defer std.testing.allocator.free(columns);
    try std.testing.expect(std.mem.startsWith(u8, columns, "id workspace pane edge x y w h pinned collapsed floating focused name\n"));
    try std.testing.expect(std.mem.indexOf(u8, columns, "1 1 1 top 28 28 772 572 0 0 0 0 Firefox\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, columns, "2 1 1 left 28 28 772 572 0 0 0 1 Terminal\n") != null);

    const json = try writeList(&session, screen, true, std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\":\"Terminal\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"edge\":\"left\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"focused\":true") != null);
}

test "pin, float, collapse, and workspace are flagged commands" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("Notes", (try parseLine("panel pin --name Notes", &buf)).layout.pin.title);
    try std.testing.expect((try parseLine("panel close", &buf)).layout.close == .focused);
    try std.testing.expect((try parseLine("panel expand", &buf)).layout.expand == .focused);
    try std.testing.expect((try parseLine("panel collapse --name Notes", &buf)).layout.collapse.title.len > 0);
    try std.testing.expectEqualStrings("Firefox", (try parseLine("panel flyout --name Firefox", &buf)).layout.flyout.title);
    try std.testing.expect((try parseLine("panel dock", &buf)).layout.dock == .focused);
    try std.testing.expect((try parseLine("undo", &buf)).layout == .undo);
    try std.testing.expect((try parseLine("list", &buf)) == .list);
    try std.testing.expect((try parseLine("list --json", &buf)) == .list);

    const floated = try parseLine("panel float --name Save --x 100 --y 80 --width 400 --height 280", &buf);
    try std.testing.expectEqual(layout.Rect{ .x = 100, .y = 80, .width = 400, .height = 280 }, floated.layout.place.rect);
    try std.testing.expectEqualStrings("Save", floated.layout.place.target.title);

    const moved = try parseLine("panel move --workspace 2 --name Terminal", &buf);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 2), moved.layout.move_to_workspace.workspace);
    try std.testing.expectEqualStrings("Terminal", moved.layout.move_to_workspace.target.title);
    try std.testing.expectEqualStrings("Terminal", (try parseLine("panel move --pane focused --name Terminal", &buf)).layout.move_to_pane.target.title);
    try std.testing.expectError(error.BadFlag, parseLine("panel move --pane left --name Terminal", &buf));
    try std.testing.expectEqualStrings("Terminal", (try parseLine("visit --name Terminal", &buf)).layout.visit.title);
    try std.testing.expectEqualStrings("Terminal", (try parseLine("visit end --name Terminal", &buf)).layout.visit_end.title);
    try std.testing.expect((try parseLine("visit end", &buf)).layout.visit_end == .focused);

    const made = try parseLine("panel add --name Save --float", &buf);
    try std.testing.expect(made.layout.new_window.floating);
    try std.testing.expectEqualStrings("Save", made.layout.new_window.title);

    try std.testing.expectEqual(@as(layout.WorkspaceId, 2), (try parseLine("workspace use --id 2", &buf)).layout.focus_workspace);
    try std.testing.expectEqual(layout.LabelMode.vertical_text, (try parseLine("tabs label --mode vertical-text", &buf)).layout.change_label_mode);
    try std.testing.expectEqual(layout.LabelMode.icon, (try parseLine("tabs label --mode icon", &buf)).layout.change_label_mode);
    try std.testing.expectEqual(layout.LabelMode.id, (try parseLine("tabs label --mode id", &buf)).layout.change_label_mode);
}

test "a script pins, floats, collapses, and moves between workspaces" {
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const script =
        \\panel add --name Firefox
        \\panel add --name Terminal
        \\tabs place --edge left --name Terminal
        \\panel pin --name Terminal
        \\panel close --name Terminal
        \\panel collapse --name Firefox
        \\panel add --name Save --float
        \\panel float --name Save --x 100 --y 80 --width 400 --height 280
        \\workspace use --id 2
        \\panel add --name Notes
        \\panel move --workspace 1 --name Notes
    ;
    var refused: usize = 0;
    var start: usize = 0;
    while (start < script.len) {
        const end = std.mem.indexOfScalar(u8, script[start..], '\n') orelse script.len - start;
        const line = std.mem.trim(u8, script[start..][0..end], " \t\r");
        start += end + 1;
        if (line.len == 0) continue;
        applyLine(&session, line) catch |err| switch (err) {
            error.Pinned => {
                refused += 1;
                continue;
            },
            else => return err,
        };
    }
    try std.testing.expectEqual(@as(usize, 1), refused);
    try std.testing.expect(session.findTitle("Terminal") != null);
    const columns = try writeList(&session, screen, false, std.testing.allocator);
    defer std.testing.allocator.free(columns);
    try std.testing.expect(std.mem.indexOf(u8, columns, "100 108 400 252") != null);
    try std.testing.expect(std.mem.indexOf(u8, columns, " 1 Notes\n") != null);
    try std.testing.expect(session.findTitle("Terminal") != null);
}

test "an invocation is a script, a saved session, or one command" {
    var buf: [64]u8 = undefined;
    const script = [_][]const u8{ "--json", "run", "examples/desk.panels" };
    const from_file = try parseInvocation(&script, &buf);
    try std.testing.expect(from_file.json);
    try std.testing.expectEqualStrings("examples/desk.panels", from_file.script.?);
    try std.testing.expect(from_file.action == null);

    const once = [_][]const u8{ "--session", "desk.log", "panel", "add", "--name", "My Notes", "--edge", "left" };
    const command = try parseInvocation(&once, &buf);
    try std.testing.expectEqualStrings("desk.log", command.session.?);
    try std.testing.expectEqualStrings("My Notes", command.action.?.layout.new_window.title);
    try std.testing.expectEqual(layout.TabEdge.left, command.action.?.layout.new_window.edge.?);

    const live = [_][]const u8{ "--live", "split", "--direction", "right" };
    const sent = try parseInvocation(&live, &buf);
    try std.testing.expect(sent.live);
    try std.testing.expectEqual(layout.SplitToward.right, sent.action.?.layout.split.toward);

    const bare = [_][]const u8{"list"};
    try std.testing.expect((try parseInvocation(&bare, &buf)).action.? == .list);
    try std.testing.expectError(error.BadCommand, parseInvocation(&[_][]const u8{}, &buf));
    try std.testing.expectError(error.BadCommand, parseInvocation(&[_][]const u8{ "run", "desk.panels", "list" }, &buf));
}

fn focusedTitle(columns: []const u8) ?[]const u8 {
    var line_start: usize = 0;
    while (line_start < columns.len) {
        const line_end = std.mem.findScalarPos(u8, columns, line_start, '\n') orelse columns.len;
        const line = columns[line_start..line_end];
        line_start = line_end + 1;
        var rest = line;
        var count: usize = 0;
        var focused: []const u8 = "";
        while (count < 12 and rest.len > 0) {
            const cut = std.mem.findScalar(u8, rest, ' ') orelse rest.len;
            if (count == 11) focused = rest[0..cut];
            count += 1;
            rest = if (cut == rest.len) "" else rest[cut + 1 ..];
        }
        if (count == 12 and std.mem.eql(u8, focused, "1")) return rest;
    }
    return null;
}

test "workspace list names every workspace, including an empty one" {
    var buf: [64]u8 = undefined;
    try std.testing.expect((try parseLine("workspace list", &buf)) == .list);
    try std.testing.expect((try parseLine("workspace list --json", &buf)) == .list);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 2), (try parseLine("workspace use --id 2", &buf)).layout.focus_workspace);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    const empty = try writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("id current panels\n1 1 0\n", empty);

    try applyLine(&session, "panel add --name Firefox");
    try applyLine(&session, "panel add --name Terminal");
    try applyLine(&session, "workspace use --id 2");
    try applyLine(&session, "panel add --name Notes");
    try applyLine(&session, "workspace use --id 3");
    const columns = try writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(columns);
    try std.testing.expect(std.mem.startsWith(u8, columns, "id current panels\n"));
    try std.testing.expect(std.mem.indexOf(u8, columns, "1 0 2\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, columns, "2 0 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, columns, "3 1 0\n") != null);

    const json = try writeWorkspaces(&session, true, std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"id\":3,\"current\":true,\"panels\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"id\":1,\"current\":false,\"panels\":2") != null);

    try applyLine(&session, "panel move --workspace 1 --name Notes");
    const moved = try writeWorkspaces(&session, false, std.testing.allocator);
    defer std.testing.allocator.free(moved);
    try std.testing.expect(std.mem.indexOf(u8, moved, "2 0 0\n") != null);
}

test "panel next and previous stay in the current workspace" {
    var buf: [64]u8 = undefined;
    try std.testing.expect((try parseLine("panel next", &buf)).layout == .cycle_panel);
    try std.testing.expect((try parseLine("panel previous", &buf)).layout.cycle_panel == .previous);
    try std.testing.expect((try parseLine("workspace next", &buf)).layout == .cycle_workspace);
    try std.testing.expect((try parseLine("workspace previous", &buf)).layout.cycle_workspace == .previous);

    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try applyLine(&session, "panel add --name Firefox");
    try applyLine(&session, "panel add --name Terminal");
    try applyLine(&session, "tabs place --edge left --name Terminal");
    try applyLine(&session, "panel add --name Save --float");

    var columns = try writeList(&session, screen, false, std.testing.allocator);
    try std.testing.expectEqualStrings("Save", focusedTitle(columns).?);
    std.testing.allocator.free(columns);

    try applyLine(&session, "panel next");
    columns = try writeList(&session, screen, false, std.testing.allocator);
    try std.testing.expectEqualStrings("Firefox", focusedTitle(columns).?);
    std.testing.allocator.free(columns);

    try applyLine(&session, "panel previous");
    columns = try writeList(&session, screen, false, std.testing.allocator);
    try std.testing.expectEqualStrings("Save", focusedTitle(columns).?);
    std.testing.allocator.free(columns);

    try applyLine(&session, "panel previous");
    columns = try writeList(&session, screen, false, std.testing.allocator);
    try std.testing.expectEqualStrings("Terminal", focusedTitle(columns).?);
    std.testing.allocator.free(columns);

    try applyLine(&session, "workspace use --id 2");
    try applyLine(&session, "panel add --name Notes");
    try applyLine(&session, "workspace use --id 1");
    try applyLine(&session, "panel next");
    columns = try writeList(&session, screen, false, std.testing.allocator);
    const focused = focusedTitle(columns).?;
    try std.testing.expect(!std.mem.eql(u8, focused, "Notes"));
    std.testing.allocator.free(columns);

    try applyLine(&session, "workspace use --id 3");
    try std.testing.expectError(error.NoFocusedWindow, applyLine(&session, "panel next"));
}

test "workspace next and previous wrap by id" {
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try applyLine(&session, "workspace use --id 2");
    try applyLine(&session, "workspace use --id 4");
    try applyLine(&session, "workspace previous");
    var columns = try writeWorkspaces(&session, false, std.testing.allocator);
    try std.testing.expect(std.mem.indexOf(u8, columns, "2 1 0\n") != null);
    std.testing.allocator.free(columns);

    try applyLine(&session, "workspace next");
    columns = try writeWorkspaces(&session, false, std.testing.allocator);
    try std.testing.expect(std.mem.indexOf(u8, columns, "4 1 0\n") != null);
    std.testing.allocator.free(columns);

    try applyLine(&session, "workspace next");
    columns = try writeWorkspaces(&session, false, std.testing.allocator);
    try std.testing.expect(std.mem.indexOf(u8, columns, "1 1 0\n") != null);
    std.testing.allocator.free(columns);

    try applyLine(&session, "workspace previous");
    columns = try writeWorkspaces(&session, false, std.testing.allocator);
    try std.testing.expect(std.mem.indexOf(u8, columns, "4 1 0\n") != null);
    std.testing.allocator.free(columns);
}

test "grant panel is one command" {
    var buf: [64]u8 = undefined;
    const action = try parseLine("grant panel", &buf);
    try std.testing.expect(action.grant == .panel);
}
