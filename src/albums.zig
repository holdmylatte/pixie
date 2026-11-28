//! albums: the signing keys of the user's albums (PX-02), kept on their own
//! node. One Ed25519 key per album, so albums can't be linked by their key; an
//! album's id is BLAKE3(pixie_album code hash || its public key) (src/album.zig).
//!
//! **Losing a key freezes its album for good**, and a rebuilt delegate (any
//! change to this file, to freenet-zig, or the Zig version) is a new delegate
//! with empty secrets: its keys come over only through a `previous albums` line
//! in release/hashes.txt and the page's carry-over (`export`/`import`). So this
//! delegate is small and generic, knows nothing of album contents, and should
//! rarely change.
//!
//! Like uploads, it answers only Pixie itself (`d.requireApp()`): its code is in
//! Pixie's page, so its key is public, and without the check any app could ask it
//! to sign, or for a seed.
//!
//!     "album:<public key, 64 lowercase hex>"  ->  seed (32 bytes)
//!
//! Requests (text):
//!
//!     create                               -> public key (64 hex) of a new album key
//!     sign <public key> <version> <hash>   -> signature (128 hex) over
//!                                             "pixie-album v1" | version u32 BE | hash
//!                                             (version 1 to 2^32-1 in decimal, hash
//!                                             = BLAKE3 of the album's archive, 64 hex)
//!     list                                 -> one reply per album: its public key
//!     export <public key>                  -> its seed (64 hex): for the carry-over
//!                                             and "Export list"
//!     import <seed>                        -> its public key (importing a key that is
//!                                             already here changes nothing)
//!     remove <public key>                  -> "ok" or "not found" (the album can't be
//!                                             changed any more)
//!
//! It builds the signed message itself, so it signs album versions and nothing
//! else. The bytes must stay those of `signedMessage` in src/album.zig (its test
//! vector, and this file's, pin them).

const std = @import("std");
const freenet = @import("freenet");

const Ed25519 = std.crypto.sign.Ed25519;

comptime {
    freenet.exportDelegate(@This());
}

/// What every signed message starts with (`sign_domain` in src/album.zig).
pub const sign_domain = "pixie-album v1";

/// Prefix of every key's name.
const prefix = "album:";

/// Handles one request from Pixie (see the top of this file).
pub fn handle(d: *freenet.Delegate, msg: freenet.Inbound) !void {
    const app = switch (msg) {
        .application => |a| a,
        .user_response => return, // nothing here asks the user
        .contract_state => return, // nor asks for a contract (getContract)
        .unsupported => return, // lifecycle events etc.
    };
    try d.requireApp();
    var words = std.mem.splitScalar(u8, app.payload, ' ');
    const command = words.next().?;
    const arg1 = words.next();
    const arg2 = words.next();
    const arg3 = words.next();
    if (words.next() != null) return d.fail("too many arguments");
    const secrets = d.secrets();

    if (std.mem.eql(u8, command, "create")) {
        if (arg1 != null) return d.fail("usage: create");
        var seed: [32]u8 = undefined;
        try freenet.random.bytes(&seed);
        const public = try store(d, seed);
        return d.replyFmt("{x}", .{&public});
    }

    if (std.mem.eql(u8, command, "list")) {
        if (arg1 != null) return d.fail("usage: list");
        for (try secrets.list(prefix)) |name| {
            if (!std.mem.startsWith(u8, name, prefix)) continue;
            const public = parseHex(name[prefix.len..]) orelse continue;
            if (try storedSeed(d, public) == null) continue; // not a seed of this key
            try d.replyFmt("{x}", .{&public});
        }
        return;
    }

    if (std.mem.eql(u8, command, "sign")) {
        const public = parseHex(arg1 orelse "") orelse return d.fail("usage: sign <public key> <version> <hash>");
        const version = std.fmt.parseInt(u32, arg2 orelse "", 10) catch return d.fail("the version is 1 to 4294967295");
        if (version == 0 or !std.mem.eql(u8, arg2.?, try std.fmt.allocPrint(d.allocator, "{d}", .{version}))) {
            return d.fail("the version is 1 to 4294967295");
        }
        const hash = parseHex(arg3 orelse "") orelse return d.fail("the hash is 64 lowercase hex characters");
        const seed = try storedSeed(d, public) orelse return d.fail("no such album");
        const kp = Ed25519.KeyPair.generateDeterministic(seed) catch return d.fail("bad key");
        const message = signedMessage(version, hash);
        const signature = kp.sign(&message, null) catch return d.fail("signing failed");
        return d.replyFmt("{x}", .{&signature.toBytes()});
    }

    if (std.mem.eql(u8, command, "export")) {
        const public = parseHex(arg1 orelse "") orelse return d.fail("usage: export <public key>");
        if (arg2 != null) return d.fail("usage: export <public key>");
        const seed = try storedSeed(d, public) orelse return d.fail("no such album");
        return d.replyFmt("{x}", .{&seed});
    }

    if (std.mem.eql(u8, command, "import")) {
        const seed = parseHex(arg1 orelse "") orelse return d.fail("usage: import <seed>");
        if (arg2 != null) return d.fail("usage: import <seed>");
        const public = try store(d, seed);
        return d.replyFmt("{x}", .{&public});
    }

    if (std.mem.eql(u8, command, "remove")) {
        const public = parseHex(arg1 orelse "") orelse return d.fail("usage: remove <public key>");
        if (arg2 != null) return d.fail("usage: remove <public key>");
        return d.reply(if (secrets.remove(try entryName(d.allocator, public))) "ok" else "not found");
    }

    return d.fail("unknown request");
}

/// What an album's key signs: domain, version (u32 BE), BLAKE3 of the archive.
pub fn signedMessage(version: u32, archive_hash: [32]u8) [sign_domain.len + 4 + 32]u8 {
    var out: [sign_domain.len + 4 + 32]u8 = undefined;
    @memcpy(out[0..sign_domain.len], sign_domain);
    std.mem.writeInt(u32, out[sign_domain.len..][0..4], version, .big);
    @memcpy(out[sign_domain.len + 4 ..], &archive_hash);
    return out;
}

/// Saves `seed` under its public key (unchanged if it's already there).
fn store(d: *freenet.Delegate, seed: [32]u8) ![32]u8 {
    const kp = Ed25519.KeyPair.generateDeterministic(seed) catch return d.fail("bad key");
    const public = kp.public_key.toBytes();
    try d.secrets().set(try entryName(d.allocator, public), &seed);
    return public;
}

/// The seed of the album with this public key, if it's here and really its seed.
fn storedSeed(d: *freenet.Delegate, public: [32]u8) !?[32]u8 {
    const value = (try d.secrets().get(try entryName(d.allocator, public))) orelse return null;
    if (value.len != 32) return null;
    const seed = value[0..32].*;
    const kp = Ed25519.KeyPair.generateDeterministic(seed) catch return null;
    if (!std.mem.eql(u8, &kp.public_key.toBytes(), &public)) return null;
    return seed;
}

/// "album:<64 lowercase hex>".
fn entryName(gpa: std.mem.Allocator, public: [32]u8) ![]const u8 {
    return std.fmt.allocPrint(gpa, prefix ++ "{x}", .{&public});
}

/// 32 bytes as exactly 64 lowercase hex characters (one spelling per key).
fn parseHex(text: []const u8) ?[32]u8 {
    if (text.len != 64) return null;
    for (text) |ch| if (!((ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f'))) return null;
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch return null;
    return out;
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

/// Pixie's app id, which the build gives the delegate as its parameters; the
/// default test origin is the web app with this id.
const pixie_id: [32]u8 = @splat(7);
const pixie: t.SendOptions = .{ .parameters = &pixie_id };
const other_app: t.SendOptions = .{ .parameters = &pixie_id, .origin = .{ .web_app = @splat(9) } };
const refused = "this delegate only answers its own web app";

const seed7 = "0707070707070707070707070707070707070707070707070707070707070707";
// From src/album.zig's vector (Python `cryptography`): seed 7×32, version 3, hash 32 × 0xab.
const public7 = "ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c";
const signature7 = "283c5f9e0cd8d49a97aedf4d9e486b65dd3a839755884289d51b27fd9214442859efdfcbd9a776e53278e43bd67ee307290c3a095d49dba1e35b2f2c11e6120b";
const hash_ab = "abababababababababababababababababababababababababababababababab";

fn failure(payload: []const u8, opts: t.SendOptions) ![]const u8 {
    return (try t.send(@This(), .{ .application = .{ .payload = payload } }, opts)).err;
}

fn one(payload: []const u8) ![]const u8 {
    const replies = try t.ask(@This(), payload, pixie);
    try testing.expectEqual(@as(usize, 1), replies.len);
    return replies[0];
}

var counter: u8 = 0;
fn countingRandom(buf: []u8) void {
    counter +%= 1;
    @memset(buf, counter);
}

test "the same signature as album.zig's independent vector" {
    t.reset();
    try testing.expectEqualStrings(public7, try one("import " ++ seed7));
    try testing.expectEqualStrings(signature7, try one("sign " ++ public7 ++ " 3 " ++ hash_ab));
}

test "create, list, sign, export, import, remove" {
    t.reset();
    t.setRandom(countingRandom);
    const a = try testing.allocator.dupe(u8, try one("create"));
    defer testing.allocator.free(a);
    const b = try testing.allocator.dupe(u8, try one("create"));
    defer testing.allocator.free(b);
    try testing.expect(!std.mem.eql(u8, a, b)); // a new key per album
    try testing.expectEqual(@as(usize, 32), t.secret(try std.fmt.allocPrint(freenet.abi.allocator, "album:{s}", .{a})).?.len);

    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 2), listed.len);

    // the signature checks out with the public key, over the album message
    const sig_hex = try one(try std.fmt.allocPrint(freenet.abi.allocator, "sign {s} 4294967295 {s}", .{ a, hash_ab }));
    var sig: [64]u8 = undefined;
    _ = try std.fmt.hexToBytes(&sig, sig_hex);
    const public = parseHex(a).?;
    try Ed25519.Signature.fromBytes(sig).verify(&signedMessage(4294967295, @splat(0xab)), try Ed25519.PublicKey.fromBytes(public));

    // export, remove, import: the same key again
    const seed = try testing.allocator.dupe(u8, try one(try std.fmt.allocPrint(freenet.abi.allocator, "export {s}", .{a})));
    defer testing.allocator.free(seed);
    try testing.expectEqualStrings("ok", try one(try std.fmt.allocPrint(freenet.abi.allocator, "remove {s}", .{a})));
    try testing.expectEqualStrings("not found", try one(try std.fmt.allocPrint(freenet.abi.allocator, "remove {s}", .{a})));
    try testing.expectEqualStrings("no such album", try failure(try std.fmt.allocPrint(freenet.abi.allocator, "sign {s} 1 {s}", .{ a, hash_ab }), pixie));
    try testing.expectEqualStrings(a, try one(try std.fmt.allocPrint(freenet.abi.allocator, "import {s}", .{seed})));
    try testing.expectEqualStrings(a, try one(try std.fmt.allocPrint(freenet.abi.allocator, "import {s}", .{seed}))); // again: no change
    try testing.expectEqual(@as(usize, 2), (try t.ask(@This(), "list", pixie)).len);
}

test "another app can't use the keys" {
    t.reset();
    _ = try one("import " ++ seed7);
    for ([_][]const u8{ "create", "list", "sign " ++ public7 ++ " 3 " ++ hash_ab, "export " ++ public7, "import " ++ seed7, "remove " ++ public7 }) |payload| {
        try testing.expectEqualStrings(refused, try failure(payload, other_app));
        try testing.expectEqualStrings(refused, try failure(payload, .{ .parameters = &pixie_id, .origin = .none }));
        try testing.expectEqualStrings(refused, try failure(payload, .{}));
    }
    try testing.expectEqual(@as(usize, 1), (try t.ask(@This(), "list", pixie)).len);
}

test "list skips anything that isn't an album key" {
    t.reset();
    _ = try one("import " ++ seed7);
    try t.putSecret("something-else", "x");
    try t.putSecret("album:not-hex", &@as([32]u8, @splat(1)));
    try t.putSecret("album:" ++ hash_ab, &@as([32]u8, @splat(1))); // a seed that isn't this key's
    try t.putSecret("album:" ++ hash_ab[0..62] ++ "cd", "short");
    const listed = try t.ask(@This(), "list", pixie);
    try testing.expectEqual(@as(usize, 1), listed.len);
    try testing.expectEqualStrings(public7, listed[0]);
    try testing.expectEqualStrings("no such album", try failure("sign " ++ hash_ab ++ " 1 " ++ hash_ab, pixie));
}

test "bad requests fail with a message" {
    t.reset();
    _ = try one("import " ++ seed7);
    const upper = "EA4A6C63E29C520ABEF5507B132EC5F9954776AEBEBE7B92421EEA691446D22C";
    const cases = [_]struct { payload: []const u8, err: []const u8 }{
        .{ .payload = "hello", .err = "unknown request" },
        .{ .payload = "", .err = "unknown request" },
        .{ .payload = "create now", .err = "usage: create" },
        .{ .payload = "list all", .err = "usage: list" },
        .{ .payload = "sign", .err = "usage: sign <public key> <version> <hash>" },
        .{ .payload = "sign " ++ upper ++ " 1 " ++ hash_ab, .err = "usage: sign <public key> <version> <hash>" },
        .{ .payload = "sign " ++ public7 ++ " 0 " ++ hash_ab, .err = "the version is 1 to 4294967295" },
        .{ .payload = "sign " ++ public7 ++ " 4294967296 " ++ hash_ab, .err = "the version is 1 to 4294967295" },
        .{ .payload = "sign " ++ public7 ++ " 01 " ++ hash_ab, .err = "the version is 1 to 4294967295" },
        .{ .payload = "sign " ++ public7 ++ " +1 " ++ hash_ab, .err = "the version is 1 to 4294967295" },
        .{ .payload = "sign " ++ public7 ++ " 1 abc", .err = "the hash is 64 lowercase hex characters" },
        .{ .payload = "sign " ++ public7 ++ " 1 " ++ hash_ab ++ " more", .err = "too many arguments" },
        .{ .payload = "export", .err = "usage: export <public key>" },
        .{ .payload = "import 07", .err = "usage: import <seed>" },
        .{ .payload = "remove x", .err = "usage: remove <public key>" },
    };
    for (cases) |case| try testing.expectEqualStrings(case.err, try failure(case.payload, pixie));
}

test "the signed message" {
    const m = signedMessage(3, @splat(0xab));
    try testing.expectEqualStrings("pixie-album v1", m[0..14]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 3 }, m[14..18]);
    try testing.expectEqualSlices(u8, &@as([32]u8, @splat(0xab)), m[18..]);
}
