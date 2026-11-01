//! uploads: the list of images you shared, kept privately on your own node.
//!
//! The page can't use localStorage (it runs in a sandboxed iframe), so the
//! list lives in this delegate's secrets:
//!
//!     "up:<image key>"  ->  info (a short JSON string chosen by the page)
//!     "sk:<image key>"  ->  origin (32 bytes) ++ secret (43 chars, base64url)   encrypted images only
//!
//! Requests (text):
//!
//!     add <key> <secret|-> <info>   -> "ok"
//!     list                          -> one reply per image: "<key> <secret|-|locked> <info>"
//!     remove <key>                  -> "ok" or "not found"   (forgets it here only;
//!                                                             the image stays on Freenet)
//!
//! An encrypted image's secret is its decryption key. Any app that knows this
//! delegate's key could message it, so a secret is bound to the origin that
//! stored it: the web app (contract id, attested by the node) that sent `add`.
//! `list` hands the secret back only to that same app; others see "locked".
//! A new Pixie build is a new web app, so it sees older secrets as locked.
//!
//! Secrets belong to the delegate's code hash: a rebuilt delegate can't see
//! the old one's list. Keep this file stable.

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportDelegate(@This());
}

const info_prefix = "up:";
const secret_prefix = "sk:";
/// Longest info string accepted.
pub const max_info = 512;
/// Length of a base64url-encoded 32-byte secret, without padding.
pub const secret_len = 43;

pub fn handle(d: *freenet.Delegate, msg: freenet.Inbound) !void {
    const app = switch (msg) {
        .application => |a| a,
        .unsupported => return, // lifecycle events etc.
    };
    const payload = app.payload;
    const secrets = d.secrets();

    if (std.mem.eql(u8, payload, "list")) {
        for (try secrets.list(info_prefix)) |name| {
            if (!std.mem.startsWith(u8, name, info_prefix)) continue;
            const key = name[info_prefix.len..];
            const info = (try secrets.get(name)) orelse continue;
            const stored = try secrets.get(try std.mem.concat(d.allocator, u8, &.{ secret_prefix, key }));
            const secret: []const u8 = if (stored) |s|
                (if (s.len == 32 + secret_len and isOrigin(d.origin, s[0..32])) s[32..] else "locked")
            else
                "-";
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
        const secret_name = try std.mem.concat(d.allocator, u8, &.{ secret_prefix, key });
        if (std.mem.eql(u8, secret, "-")) {
            _ = secrets.remove(secret_name);
        } else {
            if (!isSecret(secret)) return d.fail("not a secret");
            const origin = switch (d.origin) {
                .web_app => |id| id,
                else => return d.fail("only a web app can store secrets"),
            };
            try secrets.set(secret_name, try std.mem.concat(d.allocator, u8, &.{ &origin, secret }));
        }
        try secrets.set(try std.mem.concat(d.allocator, u8, &.{ info_prefix, key }), info);
        return d.reply("ok");
    }

    if (std.mem.startsWith(u8, payload, "remove ")) {
        const key = payload["remove ".len..];
        if (!isKey(key)) return d.fail("not a contract key");
        const removed = secrets.remove(try std.mem.concat(d.allocator, u8, &.{ info_prefix, key }));
        _ = secrets.remove(try std.mem.concat(d.allocator, u8, &.{ secret_prefix, key }));
        return d.reply(if (removed) "ok" else "not found");
    }

    return d.fail("unknown request");
}

fn isOrigin(origin: freenet.Origin, id: *const [32]u8) bool {
    return switch (origin) {
        .web_app => |own| std.mem.eql(u8, &own, id),
        else => false,
    };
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
const pixie: t.SendOptions = .{ .origin = .{ .web_app = @splat(7) } };
const other_app: t.SendOptions = .{ .origin = .{ .web_app = @splat(9) } };

fn sorted(lines: []const []const u8) []const []const u8 {
    const copy = freenet.abi.allocator.dupe([]const u8, lines) catch unreachable;
    std.mem.sort([]const u8, copy, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return copy;
}

test "public images: add, list, remove" {
    t.reset();
    try testing.expectEqualStrings("ok", (try t.ask(@This(), "add " ++ key_a ++ " - {\"t\":1}", pixie))[0]);
    try testing.expectEqualStrings("ok", (try t.ask(@This(), "add " ++ key_b ++ " - {\"t\":2, \"note\":\"with spaces\"}", pixie))[0]);
    try testing.expectEqualStrings("{\"t\":1}", t.secret("up:" ++ key_a).?);

    const listed = sorted(try t.ask(@This(), "list", pixie));
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expectEqualStrings(key_a ++ " - {\"t\":1}", listed[0]);
    try testing.expectEqualStrings(key_b ++ " - {\"t\":2, \"note\":\"with spaces\"}", listed[1]);

    try testing.expectEqualStrings("ok", (try t.ask(@This(), "remove " ++ key_a, pixie))[0]);
    try testing.expectEqualStrings("not found", (try t.ask(@This(), "remove " ++ key_a, pixie))[0]);
    try testing.expectEqual(@as(usize, 1), (try t.ask(@This(), "list", pixie)).len);
}

test "encrypted images: the secret goes back only to the app that stored it" {
    t.reset();
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " {\"t\":1,\"e\":1}", pixie);
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " {\"t\":1,\"e\":1}", (try t.ask(@This(), "list", pixie))[0]);
    try testing.expectEqualStrings(key_a ++ " locked {\"t\":1,\"e\":1}", (try t.ask(@This(), "list", other_app))[0]);
    try testing.expectEqualStrings(key_a ++ " locked {\"t\":1,\"e\":1}", (try t.ask(@This(), "list", .{ .origin = .none }))[0]);

    // removing forgets the secret too
    _ = try t.ask(@This(), "remove " ++ key_a, pixie);
    try testing.expect(t.secret("sk:" ++ key_a) == null);
}

test "only a web app can store a secret" {
    t.reset();
    const res = try t.send(@This(), .{ .application = .{ .payload = "add " ++ key_a ++ " " ++ secret_a ++ " {}" } }, .{ .origin = .none });
    try testing.expectEqualStrings("only a web app can store secrets", res.err);
    try testing.expect(t.secret("up:" ++ key_a) == null);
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
    for (cases) |case| {
        const res = try t.send(@This(), .{ .application = .{ .payload = case.payload } }, pixie);
        try testing.expectEqualStrings(case.err, res.err);
    }
    const long_info: [max_info + 1]u8 = @splat('x');
    const long_res = try t.send(@This(), .{ .application = .{ .payload = "add " ++ key_a ++ " - " ++ long_info } }, pixie);
    try testing.expectEqualStrings("info must be 1 to 512 bytes", long_res.err);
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
