//! uploads: Pixie's private list of the images it shared, kept on the user's
//! own node.
//!
//! The page can't use localStorage (it runs in a sandboxed iframe), so the
//! list lives in this delegate's secrets:
//!
//!     "up:<image key>"  ->  info (a short JSON string chosen by the page)
//!     "sk:<image key>"  ->  the secret (43 chars, base64url)   encrypted images only
//!
//! Any app that knows this delegate's key can message it (its code is embedded
//! in Pixie's page, so the key is public), including a page inside someone's
//! public image. So every request first checks that it comes from Pixie itself
//! (`d.requireApp()`): freenet-pack gives the delegate Pixie's app id as its
//! parameters, and the node attests the sender's id. Another app can't read,
//! overwrite or delete the list. Pixie's id comes from its signing key, so it
//! stays the same across Pixie builds and the list carries over; the page's
//! "Export list" and "Import list" move a list between different Pixie keys.
//!
//! Requests (text):
//!
//!     add <key> <secret|-> <info>   -> "ok"   (sets the info; a secret, once
//!                                              stored, is never dropped or replaced:
//!                                              "-" keeps it, another one fails)
//!     list                          -> one reply per image: "<key> <secret|-> <info>"
//!     remove <key>                  -> "ok" or "not found"   (forgets it here only;
//!                                                             the image stays on Freenet)
//!
//! Secrets belong to the delegate's key (its code hash and its parameters): a
//! rebuilt delegate can't see the old one's lists. Keep this file stable.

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
        .user_response => return, // Pixie never asks the user anything
        .unsupported => return, // lifecycle events etc.
    };
    try d.requireApp();
    const payload = app.payload;
    const secrets = d.secrets();

    if (std.mem.eql(u8, payload, "list")) {
        const info_prefix = "up:";
        for (try secrets.list(info_prefix)) |name| {
            if (!std.mem.startsWith(u8, name, info_prefix)) continue;
            const key = name[info_prefix.len..];
            if (!isKey(key)) continue;
            const info = (try secrets.get(name)) orelse continue;
            const stored = try secrets.get(try entryName(d.allocator, "sk:", key));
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
        const secret_name = try entryName(d.allocator, "sk:", key);
        // An encrypted image has exactly one secret (its key is derived from
        // the ciphertext), so an `add` never needs to change a stored one. A
        // pasted list that tried to would lose the image for good.
        if (!std.mem.eql(u8, secret, "-")) {
            if (!isSecret(secret)) return d.fail("not a secret");
            if (try secrets.get(secret_name)) |stored| {
                if (!std.mem.eql(u8, stored, secret)) return d.fail("this image already has another secret");
            } else try secrets.set(secret_name, secret);
        }
        try secrets.set(try entryName(d.allocator, "up:", key), info);
        return d.reply("ok");
    }

    if (std.mem.startsWith(u8, payload, "remove ")) {
        const key = payload["remove ".len..];
        if (!isKey(key)) return d.fail("not a contract key");
        const removed = secrets.remove(try entryName(d.allocator, "up:", key));
        _ = secrets.remove(try entryName(d.allocator, "sk:", key));
        return d.reply(if (removed) "ok" else "not found");
    }

    return d.fail("unknown request");
}

/// "<kind><key>", e.g. "up:4sh7…".
fn entryName(gpa: std.mem.Allocator, kind: []const u8, key: []const u8) ![]const u8 {
    return std.mem.concat(gpa, u8, &.{ kind, key });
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
/// Pixie's app id, which the build gives the delegate as its parameters; the
/// default test origin is the web app with this id.
const pixie_id: [32]u8 = @splat(7);
const pixie: t.SendOptions = .{ .parameters = &pixie_id };
const other_app: t.SendOptions = .{ .parameters = &pixie_id, .origin = .{ .web_app = @splat(9) } };
const refused = "this delegate only answers its own web app";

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
    try testing.expectEqualStrings("{\"t\":1}", t.secret("up:" ++ key_a).?);
    try testing.expectEqualStrings(secret_a, t.secret("sk:" ++ key_b).?);

    const listed = sorted(try t.ask(@This(), "list", pixie));
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expectEqualStrings(key_a ++ " - {\"t\":1}", listed[0]);
    try testing.expectEqualStrings(key_b ++ " " ++ secret_a ++ " {\"t\":2, \"note\":\"with spaces\"}", listed[1]);

    try testing.expectEqualStrings("ok", (try t.ask(@This(), "remove " ++ key_b, pixie))[0]);
    try testing.expect(t.secret("sk:" ++ key_b) == null); // the secret goes too
    try testing.expectEqualStrings("not found", (try t.ask(@This(), "remove " ++ key_b, pixie))[0]);
    try testing.expectEqual(@as(usize, 1), (try t.ask(@This(), "list", pixie)).len);
}

test "another app can't read, overwrite or delete Pixie's entries" {
    t.reset();
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " {\"t\":1}", pixie);

    try testing.expectEqualStrings(refused, try failure("list", other_app));
    try testing.expectEqualStrings(refused, try failure("remove " ++ key_a, other_app));
    try testing.expectEqualStrings(refused, try failure("add " ++ key_a ++ " - {\"t\":666}", other_app));

    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " {\"t\":1}", listed[0]);
}

test "only Pixie itself can use the list" {
    t.reset();
    // not a web app
    try testing.expectEqualStrings(refused, try failure("list", .{ .parameters = &pixie_id, .origin = .none }));
    try testing.expectEqualStrings(refused, try failure("add " ++ key_a ++ " - {}", .{ .parameters = &pixie_id, .origin = .none }));
    // a delegate without Pixie's id as parameters (for instance, Pixie's code registered by another app)
    try testing.expectEqualStrings(refused, try failure("list", .{}));
    try testing.expectEqualStrings(refused, try failure("list", .{ .parameters = &@as([32]u8, @splat(9)) }));
}

test "adding again replaces the info, never the secret" {
    t.reset();
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " old", pixie);
    _ = try t.ask(@This(), "add " ++ key_a ++ " - new", pixie); // "-" keeps the secret
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " new", (try t.ask(@This(), "list", pixie))[0]);
    _ = try t.ask(@This(), "add " ++ key_a ++ " " ++ secret_a ++ " newer", pixie); // the same secret is fine
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " newer", (try t.ask(@This(), "list", pixie))[0]);
    const other_secret = "B" ++ secret_a[1..];
    try testing.expectEqualStrings("this image already has another secret", try failure("add " ++ key_a ++ " " ++ other_secret ++ " x", pixie));
    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings(key_a ++ " " ++ secret_a ++ " newer", listed[0]);
    // public entries are replaced as before
    _ = try t.ask(@This(), "add " ++ key_b ++ " - old", pixie);
    _ = try t.ask(@This(), "add " ++ key_b ++ " - new", pixie);
    try testing.expectEqualStrings("new", t.secret("up:" ++ key_b).?);
}

test "empty list, and other secrets are ignored" {
    t.reset();
    try testing.expectEqual(@as(usize, 0), (try t.ask(@This(), "list", pixie)).len);
    try t.putSecret("something-else", "x");
    try t.putSecret("up:not-a-key", "x");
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
