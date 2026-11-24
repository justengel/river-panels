//! Fixed sentences for the layout commands.
//!
//! Matching is case-insensitive and does not call a model. Titles keep the
//! case of the input line, and the returned command borrows that line.

const std = @import("std");
const layout = @import("layout.zig");

pub fn parse(line: []const u8) error{ UnknownSentence, BadSentence }!layout.Command {
    const raw = trim(line);
    if (raw.len == 0) return error.BadSentence;

    if (exact(raw, "undo")) return .undo;
    if (exact(raw, "unmaximize") or exact(raw, "restore")) return .unmaximize;

    if (verb(raw, "unpin")) |target| return .{ .unpin = target };
    if (verb(raw, "pin")) |target| return .{ .pin = target };
    if (verb(raw, "expand")) |target| return .{ .expand = target };
    if (verb(raw, "collapse")) |target| return .{ .collapse = target };
    if (verb(raw, "close")) |target| return .{ .close = target };
    if (verb(raw, "maximize")) |target| return .{ .maximize = target };
    if (verb(raw, "focus")) |target| return .{ .focus = target };

    if (strip(raw, "split ")) |rest| {
        const toward = splitToward(rest) orelse return error.BadSentence;
        return .{ .split = .{ .toward = toward } };
    }

    if (strip(raw, "tab bar on the ") orelse strip(raw, "tabs on the ") orelse strip(raw, "edge ")) |rest| {
        const edge = tabEdge(rest) orelse return error.BadSentence;
        return .{ .change_edge = edge };
    }

    if (exact(raw, "vertical text") or
        exact(raw, "labels as vertical text") or
        exact(raw, "label mode vertical text") or
        exact(raw, "label mode vertical-text"))
    {
        return .{ .change_label_mode = .vertical_text };
    }
    if (exact(raw, "labels as icons") or exact(raw, "label mode icon")) {
        return .{ .change_label_mode = .icon };
    }
    if (exact(raw, "labels as names") or exact(raw, "label mode name")) {
        return .{ .change_label_mode = .name };
    }
    if (exact(raw, "names vertical")) return .{ .change_name_orientation = .vertical };
    if (exact(raw, "names horizontal")) return .{ .change_name_orientation = .horizontal };
    if (strip(raw, "name orientation ")) |rest| {
        const orientation = nameOrientation(rest) orelse return error.BadSentence;
        return .{ .change_name_orientation = orientation };
    }

    if (strip(raw, "new windows ")) |rest| {
        if (exact(rest, "tab") or exact(rest, "as tabs")) return .{ .set_new_window_rule = .tab };
        if (exact(rest, "split") or exact(rest, "as a split")) return .{ .set_new_window_rule = .split };
        if (exact(rest, "float") or exact(rest, "as floats")) return .{ .set_new_window_rule = .float };
        return error.BadSentence;
    }
    if (strip(raw, "new dialog ")) |rest| {
        const at = findLast(rest, " of ") orelse return error.BadSentence;
        const title = trim(rest[0..at]);
        const parent = trim(rest[at + " of ".len ..]);
        if (title.len == 0 or parent.len == 0) return error.BadSentence;
        return .{ .new_window = .{ .title = title, .parent = .{ .title = parent } } };
    }
    if (strip(raw, "new window ")) |rest| {
        if (rest.len == 0) return error.BadSentence;
        return .{ .new_window = .{ .title = rest } };
    }

    if (strip(raw, "place ")) |rest| {
        if (startsWith(rest, "at ")) {
            return .{ .place = .{ .target = .focused, .rect = try rectOf(trim(rest["at ".len..])) } };
        }
        const at = findLast(rest, " at ") orelse return error.BadSentence;
        const title = trim(rest[0..at]);
        if (title.len == 0) return error.BadSentence;
        return .{ .place = .{
            .target = .{ .title = title },
            .rect = try rectOf(trim(rest[at + " at ".len ..])),
        } };
    }

    if (strip(raw, "retitle ")) |rest| {
        if (startsWith(rest, "to ")) {
            const title = trim(rest["to ".len..]);
            if (title.len == 0) return error.BadSentence;
            return .{ .retitle = .{ .target = .focused, .title = title } };
        }
        const at = findLast(rest, " to ") orelse return error.BadSentence;
        const old = trim(rest[0..at]);
        const title = trim(rest[at + " to ".len ..]);
        if (old.len == 0 or title.len == 0) return error.BadSentence;
        return .{ .retitle = .{ .target = .{ .title = old }, .title = title } };
    }

    if (strip(raw, "move ")) |rest| {
        if (startsWith(rest, "to workspace ")) {
            return .{ .move_to_workspace = .{
                .target = .focused,
                .workspace = try number(trim(rest["to workspace ".len..])),
            } };
        }
        const at = findLast(rest, " to workspace ") orelse return error.BadSentence;
        const title = trim(rest[0..at]);
        if (title.len == 0) return error.BadSentence;
        return .{ .move_to_workspace = .{
            .target = .{ .title = title },
            .workspace = try number(trim(rest[at + " to workspace ".len ..])),
        } };
    }

    if (strip(raw, "select tab ")) |rest| {
        const index = try number(rest);
        if (index == 0) return error.BadSentence;
        return .{ .select_tab = index - 1 };
    }
    if (strip(raw, "set icon ") orelse strip(raw, "icon ")) |rest| {
        if (rest.len == 0) return error.BadSentence;
        return .{ .set_icon = .{ .target = .focused, .icon = rest } };
    }

    return error.UnknownSentence;
}

fn verb(raw: []const u8, name: []const u8) ?layout.Target {
    if (exact(raw, name)) return .focused;
    if (raw.len <= name.len or !startsWith(raw, name) or raw[name.len] != ' ') return null;
    return targetOf(trim(raw[name.len + 1 ..]));
}

fn targetOf(rest: []const u8) layout.Target {
    if (rest.len == 0 or exact(rest, "this")) return .focused;
    return .{ .title = rest };
}

fn splitToward(rest: []const u8) ?layout.SplitToward {
    if (exact(rest, "horizontally") or exact(rest, "horizontal")) return .right;
    if (exact(rest, "vertically") or exact(rest, "vertical")) return .below;
    if (exact(rest, "left")) return .left;
    if (exact(rest, "right")) return .right;
    if (exact(rest, "above") or exact(rest, "up")) return .above;
    if (exact(rest, "below") or exact(rest, "down")) return .below;
    return null;
}

fn tabEdge(rest: []const u8) ?layout.TabEdge {
    if (exact(rest, "top")) return .top;
    if (exact(rest, "bottom")) return .bottom;
    if (exact(rest, "left")) return .left;
    if (exact(rest, "right")) return .right;
    return null;
}

fn nameOrientation(rest: []const u8) ?layout.NameOrientation {
    if (exact(rest, "horizontal")) return .horizontal;
    if (exact(rest, "vertical")) return .vertical;
    return null;
}

fn rectOf(text: []const u8) error{BadSentence}!layout.Rect {
    var it = std.mem.tokenizeAny(u8, text, " \t");
    const xs = it.next() orelse return error.BadSentence;
    const ys = it.next() orelse return error.BadSentence;
    const ws = it.next() orelse return error.BadSentence;
    const hs = it.next() orelse return error.BadSentence;
    if (it.next() != null) return error.BadSentence;
    return .{
        .x = std.fmt.parseInt(i32, xs, 10) catch return error.BadSentence,
        .y = std.fmt.parseInt(i32, ys, 10) catch return error.BadSentence,
        .width = std.fmt.parseInt(u32, ws, 10) catch return error.BadSentence,
        .height = std.fmt.parseInt(u32, hs, 10) catch return error.BadSentence,
    };
}

fn number(text: []const u8) error{BadSentence}!u32 {
    if (text.len == 0) return error.BadSentence;
    return std.fmt.parseInt(u32, text, 10) catch return error.BadSentence;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

fn exact(text: []const u8, lower: []const u8) bool {
    return std.ascii.eqlIgnoreCase(text, lower);
}

fn startsWith(text: []const u8, lower: []const u8) bool {
    if (text.len < lower.len) return false;
    return std.ascii.eqlIgnoreCase(text[0..lower.len], lower);
}

fn findLast(text: []const u8, lower: []const u8) ?usize {
    if (lower.len == 0 or text.len < lower.len) return null;
    var index = text.len - lower.len;
    while (true) {
        if (startsWith(text[index..], lower)) return index;
        if (index == 0) return null;
        index -= 1;
    }
}

fn strip(text: []const u8, lower: []const u8) ?[]const u8 {
    if (!startsWith(text, lower)) return null;
    return trim(text[lower.len..]);
}

test "sentences cover the layout edits" {
    const split = try parse("SPLIT Below");
    try std.testing.expectEqual(layout.SplitToward.below, split.split.toward);

    const horizontal = try parse("split horizontally");
    try std.testing.expectEqual(layout.SplitToward.right, horizontal.split.toward);

    const edge = try parse("tab bar on the left");
    try std.testing.expectEqual(layout.TabEdge.left, edge.change_edge);
    const edge_word = try parse("edge bottom");
    try std.testing.expectEqual(layout.TabEdge.bottom, edge_word.change_edge);

    try std.testing.expectEqual(layout.LabelMode.vertical_text, (try parse("vertical text")).change_label_mode);
    try std.testing.expectEqual(layout.LabelMode.icon, (try parse("labels as icons")).change_label_mode);
    try std.testing.expectEqual(layout.LabelMode.name, (try parse("label mode name")).change_label_mode);
    try std.testing.expectEqual(layout.NameOrientation.vertical, (try parse("names vertical")).change_name_orientation);
    try std.testing.expectEqual(layout.NameOrientation.horizontal, (try parse("name orientation horizontal")).change_name_orientation);

    try std.testing.expectEqual(layout.NewWindowRule.split, (try parse("new windows split")).set_new_window_rule);
    try std.testing.expectEqual(layout.NewWindowRule.float, (try parse("new windows as floats")).set_new_window_rule);

    const created = try parse("new window My Notes");
    try std.testing.expectEqualStrings("My Notes", created.new_window.title);

    const dialog = try parse("new dialog Save of Firefox");
    try std.testing.expectEqualStrings("Save", dialog.new_window.title);
    try std.testing.expectEqualStrings("Firefox", dialog.new_window.parent.?.title);

    const placed = try parse("place Save at 100 80 400 280");
    try std.testing.expectEqualStrings("Save", placed.place.target.title);
    try std.testing.expectEqual(layout.Rect{ .x = 100, .y = 80, .width = 400, .height = 280 }, placed.place.rect);

    const moved = try parse("move Terminal to workspace 2");
    try std.testing.expectEqualStrings("Terminal", moved.move_to_workspace.target.title);
    try std.testing.expectEqual(@as(layout.WorkspaceId, 2), moved.move_to_workspace.workspace);

    try std.testing.expectEqualStrings("Browser", (try parse("retitle Firefox to Browser")).retitle.title);
    try std.testing.expectEqual(@as(usize, 1), (try parse("select tab 2")).select_tab);
    try std.testing.expect(parse("undo") catch unreachable == .undo);

    try std.testing.expectError(error.UnknownSentence, parse("please tidy the desk"));
    try std.testing.expectError(error.BadSentence, parse("new dialog Save"));
    try std.testing.expectError(error.BadSentence, parse("place at no"));
    try std.testing.expectError(error.BadSentence, parse("select tab 0"));
}

test "a sentence pins, refuses close, and undo puts the title back" {
    var session = try layout.Session.init(std.testing.allocator);
    defer session.deinit();
    try session.apply(try parse("new window Firefox"));
    try session.apply(try parse("pin this"));
    try std.testing.expectError(error.Pinned, session.apply(try parse("close")));
    try session.apply(try parse("retitle to Browser"));
    try std.testing.expect(session.findTitle("Browser") != null);
    try session.apply(try parse("undo"));
    try std.testing.expect(session.findTitle("Firefox") != null);
    const text = try session.dump(layout.default_output);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.find(u8, text, "Firefox") != null);
    try std.testing.expect(std.mem.find(u8, text, "pinned") != null);
}
