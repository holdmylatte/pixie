//! uploads: each Pixie build's private list of the images it shared, kept on
//! the user's own node.
//!
//! The page can't use localStorage (it runs in a sandboxed iframe), so the
//! list lives in this delegate's secrets, namespaced by the web app asking:
//!
//!     "<origin>:up:<image key>"  ->  info (a short JSON string chosen by the page)
//!     "<origin>:sk:<image key>"  ->  the secret (43 chars, base64url)   encrypted images only
//!
//! `<origin>` is the hex contract id of the web app that sent the request, as
//! attested by the node. Any app that knows this delegate's key can message it
//! (its code is embedded in Pixie's page, so the key is public), including a page
//! inside someone's public image. So every request works only on the caller's
//! own entries: another app can't read, overwrite or delete Pixie's list. Only
//! web apps may use it at all.
//!
//! A new Pixie build is a new web app with a new, empty list; the page has
//! "Export list" and "Import list" to carry entries over.
//!
//! Requests (text):
//!
//!     add <key> <secret|-> <info>   -> "ok"
//!     list                          -> one reply per image: "<key> <secret|-> <info>"
//!     remove <key>                  -> "ok" or "not found"   (forgets it here only;
//!                                                             the image stays on Freenet)
//!
//! Secrets belong to the delegate's code hash: a rebuilt delegate can't see
//! the old one's lists. Keep this file stable.

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportDelegate(@This());
}

/// Longest info string accepted.
pub const max_info = 512;
/// Length of a base64url-encoded 32-byte secret, without padding.
pub const secret_len = 43;

/// Handles one request from a web app (see the top of this file).
pub fn handle(d: *freenet.Delegate, msg: freenet.Inbound) !void {
    const app = switch (msg) {
        .application => |a| a,
        .unsupported => return, // lifecycle events etc.
    };
    const origin = switch (d.origin) {
        .web_app => |id| id,
        else => return d.fail("only a web app can use this list"),
    };
    const ns = try d.allocator.print("{s}:", .{&std.fmt.bytesToHex(origin, .lower)});
    const payload = app.payload;
    const secrets = d.secrets();

    if (std.mem.eql(u8, payload, "list")) {
        const info_prefix = try entryName(d.allocator, ns, "up:", "");
        for (try secrets.list(info_prefix)) |name| {
            if (!std.mem.startsWith(u8, name, info_prefix)) continue;
            const key = name[info_prefix.len..];
            if (!isKey(key)) continue;
            const info = (try secrets.get(name)) orelse continue;
            const stored = try secrets.get(try entryName(d.allocator, ns, "sk:", key));
            const secret: []const u8 = if (stored) |s| (if (isSecret(s)) s else "-") else "-";
            try d.replyFmt("{s} {s} {s}", .{ key, secret, info });
        }
        return;
    }

    if (std.mem.startsWith(u8, payload, "add ")) {
        var fields = std.mem.splitScalar(u8, payload["add ".len..], ' ');
        const key = fields.next() orelse "";
        const secret = fields.next() orelse return d.fail("usage: add <key> <secret|-> <info>");
        const info = fields.rest();
        if (!isKey(key)) return d.fail("not a contract key");
        if (info.len == 0 or info.len > max_info) return d.fail("info must be 1 to 512 bytes");
        const secret_name = try entryName(d.allocator, ns, "sk:", key);
        if (std.mem.eql(u8, secret, "-")) {
            _ = secrets.remove(secret_name);
        } else {
            if (!isSecret(secret)) return d.fail("not a secret");
            try secrets.set(secret_name, secret);
        }
        try secrets.set(try entryName(d.allocator, ns, "up:", key), info);
        return d.reply("ok");
    }

    if (std.mem.startsWith(u8, payload, "remove ")) {
        const key = payload["remove ".len..];
        if (!isKey(key)) return d.fail("not a contract key");
        const removed = secrets.remove(try entryName(d.allocator, ns, "up:", key));
        _ = secrets.remove(try entryName(d.allocator, ns, "sk:", key));
        return d.reply(if (removed) "ok" else "not found");
    }

    return d.fail("unknown request");
}

/// "<origin>:<kind><key>", e.g. "ab12…:up:4sh7…".
fn entryName(gpa: std.mem.Allocator, ns: []const u8, kind: []const u8, key: []const u8) ![]const u8 {
    return std.mem.concat(gpa, u8, &.{ ns, kind, key });
}

/// A base58 contract key as Freenet prints it (32 bytes -> 32..44 chars).
fn isKey(s: []const u8) bool {
    if (s.len < 32 or s.len > 44) return false;
    for (s) |ch| switch (ch) {
        '1'...'9', 'A'...'H', 'J'...'N', 'P'...'Z', 'a'...'k', 'm'...'z' => {},
        else => return false,
    };
    return true;
}

/// 32 bytes in unpadded base64url.
fn isSecret(s: []const u8) bool {
    if (s.len != secret_len) return false;
    for (s) |ch| switch (ch) {
        'A'...'Z', 'a'...'z', '0'...'9', '-', '_' => {},
        else => return false,
    };
    return true;
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

const key_a = "4sh72F4UHCnYvD3XWZWe5MN5aG5d6Kq7UyJxzAkYRpDN";
const key_b = "9AfwQa1KLqNu8gTjqkFXgHjKq5FrhRrD2nNyZ9VmCEw";
const secret_a = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"; // bytes 0..31
const pixie_id: [32]u8 = @splat(7);
const pixie: t.SendOptions = .{ .origin = .{ .web_app = pixie_id } };
const other_app: t.SendOptions = .{ .origin = .{ .web_app = @splat(9) } };
/// The secret-name prefix of `pixie`'s entries: hex(pixie_id) ++ ":".
const pixie_ns = "0707070707070707070707070707070707070707070707070707070707070707:";

fn sorted(lines: []const []const u8) []const []const u8 {
    const copy = freenet.abi.allocator.dupe([]const u8, lines) catch unreachable;
    std.mem.sort([]const u8, copy, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return copy;
}

fn failure(payload: []const u8, opts: t.SendOptions) ![]const u8 {
    return (try t.send(@This(), .{ .application = .{ .payload = payload } }, opts)).err;
}

test "add, list, remove" {
    t.reset();
    try testing.expectEqualStrings("ok", (try t.ask(@This(), "add " ++ key_a ++ " - {\"t\":1}", pixie))[0]);
    const add_b = "add " ++ key_b ++ " " ++ secret_a ++ " {\"t\":2, \"note\":\"with spaces\"}";
    try testing.expectEqualStrings("ok", (try t.ask(@This(), add_b, pixie))[0]);
    try testing.expectEqualStrings("{\"t\":1}", t.secret(pixie_ns ++ "up:" ++ key_a).?);
    try testing.expectEqualStrings(secret_a, t.secret(pixie_ns ++ "sk:" ++ key_b).?);

    const listed = sorted(try t.ask(@This(), "list", pixie));
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expectEqualStrings(key_a ++ " - {\"t\":1}", listed[0]);
    try testing.expectEqualStrings(key_b ++ " " ++ secret_a ++ " {\"t\":2, \"note\":\"with spaces\"}", listed[1]);

    try testing.expectEqualStrings("ok", (try t.ask(@This(), "remove " ++ key_b, pixie))[0]);
    try testing.expect(t.secret(pixie_ns ++ "sk:" ++ key_b) == null); // the secret goes too
    try testing.expectEqualStrings("not found", (try t.ask(@This(), "remove " ++ key_b, pixie))[0]);
    try testing.expectEqual(@as(usize, 1), (try t.ask(@This(), "list", pixie)).len);
}

test "another app can't read, overwrite or delete Pixie's entries" {
    t.reset();
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " {\"t\":1}", pixie);

    try testing.expectEqual(@as(usize, 0), (try t.ask(@This(), "list", other_app)).len);
    try testing.expectEqualStrings("not found", (try t.ask(@This(), "remove " ++ key_a, other_app))[0]);
    _ = try t.ask(@This(), "add " ++ key_a ++ " - {\"t\":666}", other_app); // goes into its own list

    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " {\"t\":1}", listed[0]);
    try testing.expectEqualStrings(key_a ++ " - {\"t\":666}", (try t.ask(@This(), "list", other_app))[0]);
}

test "only web apps can use the list" {
    t.reset();
    try testing.expectEqualStrings("only a web app can use this list", try failure("list", .{ .origin = .none }));
    try testing.expectEqualStrings("only a web app can use this list", try failure("add " ++ key_a ++ " - {}", .{ .origin = .none }));
}

test "adding again replaces the entry" {
    t.reset();
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " old", pixie);
    _ = try t.ask(@This(), "add " ++ key_a ++ " - new", pixie);
    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings(key_a ++ " - new", listed[0]);
}

test "empty list, and other secrets are ignored" {
    t.reset();
    try testing.expectEqual(@as(usize, 0), (try t.ask(@This(), "list", pixie)).len);
    try t.putSecret("something-else", "x");
    try t.putSecret(pixie_ns ++ "up:not-a-key", "x");
    try testing.expectEqual(@as(usize, 0), (try t.ask(@This(), "list", pixie)).len);
}

test "bad requests fail with a message" {
    t.reset();
    const cases = [_]struct { payload: []const u8, err: []const u8 }{
        .{ .payload = "hello", .err = "unknown request" },
        .{ .payload = "add " ++ key_a, .err = "usage: add <key> <secret|-> <info>" },
        .{ .payload = "add not-a-key - {}", .err = "not a contract key" },
        .{ .payload = "add " ++ key_a ++ " - ", .err = "info must be 1 to 512 bytes" },
        .{ .payload = "add " ++ key_a ++ " short {}", .err = "not a secret" },
        .{ .payload = "remove 0OIl0OIl0OIl0OIl0OIl0OIl0OIl0OIl", .err = "not a contract key" },
    };
    for (cases) |case| try testing.expectEqualStrings(case.err, try failure(case.payload, pixie));
    const long_info = &@as([max_info + 1]u8, @splat('x'));
    try testing.expectEqualStrings("info must be 1 to 512 bytes", try failure("add " ++ key_a ++ " - " ++ long_info, pixie));
}

test "the test namespace is hex(origin) and a colon" {
    const want = comptime std.fmt.bytesToHex(pixie_id, .lower) ++ ":".*;
    try testing.expectEqualStrings(pixie_ns, &want);
}

test "keys and secrets" {
    try testing.expect(isKey(key_a));
    try testing.expect(isKey(key_b));
    try testing.expect(!isKey("short"));
    try testing.expect(!isKey(key_a ++ "1")); // 45 chars
    try testing.expect(!isKey("0" ++ key_a[1..])); // '0' is not base58
    try testing.expect(isSecret(secret_a));
    try testing.expect(!isSecret(secret_a ++ "A"));
    try testing.expect(!isSecret("+" ++ secret_a[1..])); // base64, not base64url
}
