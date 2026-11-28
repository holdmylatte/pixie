//! pixie_memory: what a node remembers about the public images opened on it
//! (PX-07 follow-up): whether it already counted a view, and the secret behind
//! each reaction it gave, so a reload neither counts the view again nor lets
//! the same reaction be given twice, and a reaction can be taken back later.
//!
//! The public viewer can't keep anything itself (the shell runs it in a
//! sandboxed frame without storage), so it carries this delegate's Wasm and
//! registers it on whatever node opens it (`{{memory_wasm}}`, filled in at build
//! time). Parameters: none, so every image page registers the same delegate.
//!
//! Any web app can message it, so it keeps one record per asking app: the node
//! attests the sender's contract id (`Origin.web_app`), and that id is the
//! record's name. A page can only read and change its own record (an image
//! page: its own image's), never another's. The record never leaves the node.
//!
//!     "img:<sender id, hex>"  ->  "<v>" then " <kind>:<secret hex>" per reaction
//!
//! `v` is 1 once this node counted a view of the image. A reaction's secret is
//! 16 bytes whose first byte is the reaction (src/reactions.zig: the contract
//! counts BLAKE3 of it, and publishing the secret takes the reaction back).
//!
//! Requests (text):
//!
//!     get                 -> "<v> <kind>:<hex> …" ("0" when there's nothing)
//!     react <kind> <hex>  -> "ok <hex>" (kept) or "had <hex>" (this reaction
//!                            already has a secret here: use that one)
//!     forget <kind>       -> "ok" (the reaction was taken back on the network)
//!     viewed              -> "ok"
//!
//! The secrets belong to this delegate's key (its code hash): a changed delegate
//! starts empty. Each image page carries its own delegate's Wasm, so images keep
//! using the one they were made with.

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportDelegate(@This());
}

/// Reactions this delegate keeps per image (src/reactions.zig's `kinds`; the
/// contract checks the real limit).
pub const max_kinds = 10;
/// A reaction's secret: 16 bytes as lowercase hex.
pub const secret_hex_len = 32;

const prefix = "img:";

const Record = struct {
    viewed: bool = false,
    secrets: [max_kinds]?[]const u8 = @splat(null),
};

/// Handles one request from a web app (see the top of this file).
pub fn handle(d: *freenet.Delegate, msg: freenet.Inbound) !void {
    const app = switch (msg) {
        .application => |a| a,
        .user_response, .contract_state, .unsupported => return,
    };
    const sender = switch (d.origin) {
        .web_app => |id| id,
        else => return d.fail("only a web app's page can use this delegate"),
    };
    const name = try std.mem.concat(d.allocator, u8, &.{ prefix, &std.fmt.bytesToHex(sender, .lower) });
    const secrets = d.secrets();
    var record = parse(try secrets.get(name));
    const payload = app.payload;

    if (std.mem.eql(u8, payload, "get")) return d.reply(try format(d.allocator, record));

    if (std.mem.eql(u8, payload, "viewed")) {
        if (!record.viewed) {
            record.viewed = true;
            try save(d, name, record);
        }
        return d.reply("ok");
    }

    if (std.mem.startsWith(u8, payload, "react ")) {
        var fields = std.mem.splitScalar(u8, payload["react ".len..], ' ');
        const kind = parseKind(fields.next() orelse "") orelse return d.fail("not a reaction");
        const secret = fields.next() orelse return d.fail("usage: react <kind> <secret hex>");
        if (fields.next() != null or !isSecret(secret, kind)) return d.fail("not a secret for this reaction");
        if (record.secrets[kind]) |had| return d.replyFmt("had {s}", .{had});
        record.secrets[kind] = secret;
        try save(d, name, record);
        return d.replyFmt("ok {s}", .{secret});
    }

    if (std.mem.startsWith(u8, payload, "forget ")) {
        const kind = parseKind(payload["forget ".len..]) orelse return d.fail("not a reaction");
        if (record.secrets[kind] != null) {
            record.secrets[kind] = null;
            try save(d, name, record);
        }
        return d.reply("ok");
    }

    return d.fail("unknown request");
}

fn parseKind(s: []const u8) ?usize {
    if (s.len != 1 or s[0] < '0' or s[0] > '9') return null;
    const kind: usize = s[0] - '0';
    return if (kind < max_kinds) kind else null;
}

/// 32 lowercase hex digits whose first byte is `kind` (the contract's rule).
fn isSecret(s: []const u8, kind: usize) bool {
    if (s.len != secret_hex_len) return false;
    for (s) |ch| switch (ch) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    const first = std.fmt.parseInt(u8, s[0..2], 16) catch return false;
    return first == kind;
}

/// A stored record; anything malformed is skipped (never fails a request).
fn parse(value: ?[]const u8) Record {
    var record: Record = .{};
    const text = value orelse return record;
    var items = std.mem.splitScalar(u8, text, ' ');
    record.viewed = std.mem.eql(u8, items.next() orelse "", "1");
    while (items.next()) |item| {
        if (item.len < 3 or item[1] != ':') continue;
        const kind = parseKind(item[0..1]) orelse continue;
        if (isSecret(item[2..], kind)) record.secrets[kind] = item[2..];
    }
    return record;
}

fn format(gpa: std.mem.Allocator, record: Record) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(gpa, if (record.viewed) '1' else '0');
    for (record.secrets, 0..) |secret, kind| if (secret) |s| try out.print(gpa, " {d}:{s}", .{ kind, s });
    return out.items;
}

/// Writes the record, or removes it when it holds nothing (one file less on the node).
fn save(d: *freenet.Delegate, name: []const u8, record: Record) !void {
    const text = try format(d.allocator, record);
    if (std.mem.eql(u8, text, "0")) {
        _ = d.secrets().remove(name);
        return;
    }
    try d.secrets().set(name, text);
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

const image_a: t.SendOptions = .{ .origin = .{ .web_app = @splat(0xaa) } };
const image_b: t.SendOptions = .{ .origin = .{ .web_app = @splat(0xbb) } };
const heart = "00112233445566778899aabbccddeeff";
const heart2 = "00ffeeddccbbaa998877665544332211";
const fire = "05112233445566778899aabbccddeeff";

fn ask(text: []const u8, opts: t.SendOptions) ![]const u8 {
    return (try t.ask(@This(), text, opts))[0];
}

fn failure(text: []const u8, opts: t.SendOptions) ![]const u8 {
    return (try t.send(@This(), .{ .application = .{ .payload = text } }, opts)).err;
}

test "a view is remembered once per image" {
    t.reset();
    try testing.expectEqualStrings("0", try ask("get", image_a));
    try testing.expectEqualStrings("ok", try ask("viewed", image_a));
    try testing.expectEqualStrings("1", try ask("get", image_a));
    try testing.expectEqualStrings("0", try ask("get", image_b)); // another image: its own record
}

test "a reaction keeps its first secret until it's forgotten" {
    t.reset();
    try testing.expectEqualStrings("ok " ++ heart, try ask("react 0 " ++ heart, image_a));
    try testing.expectEqualStrings("had " ++ heart, try ask("react 0 " ++ heart2, image_a)); // a second ❤️: the first one
    try testing.expectEqualStrings("ok " ++ fire, try ask("react 5 " ++ fire, image_a));
    try testing.expectEqualStrings("0 0:" ++ heart ++ " 5:" ++ fire, try ask("get", image_a));
    try testing.expectEqualStrings("ok", try ask("forget 0", image_a));
    try testing.expectEqualStrings("0 5:" ++ fire, try ask("get", image_a));
    try testing.expectEqualStrings("ok " ++ heart2, try ask("react 0 " ++ heart2, image_a)); // again, with a new secret
    // nothing left: the record goes
    _ = try ask("forget 0", image_a);
    _ = try ask("forget 5", image_a);
    try testing.expect(t.secret("img:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") == null);
}

test "pages can't see or change each other's records" {
    t.reset();
    _ = try ask("react 0 " ++ heart, image_a);
    _ = try ask("viewed", image_a);
    try testing.expectEqualStrings("0", try ask("get", image_b));
    _ = try ask("forget 0", image_b); // forgets nothing of image A's
    try testing.expectEqualStrings("1 0:" ++ heart, try ask("get", image_a));
}

test "bad requests and senders that aren't pages" {
    t.reset();
    try testing.expectEqualStrings("not a secret for this reaction", try failure("react 1 " ++ heart, image_a)); // a ❤️ secret for 👍
    try testing.expectEqualStrings("not a secret for this reaction", try failure("react 0 00112233", image_a));
    try testing.expectEqualStrings("not a secret for this reaction", try failure("react 0 00112233445566778899AABBCCDDEEFF", image_a));
    try testing.expectEqualStrings("not a reaction", try failure("react x " ++ heart, image_a));
    try testing.expectEqualStrings("unknown request", try failure("list", image_a));
    try testing.expectEqualStrings("only a web app's page can use this delegate", try failure("get", .{ .origin = .none }));
}
