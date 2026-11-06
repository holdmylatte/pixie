//! pixie_album: an album of Pixie images. Unlike an image it can change: its
//! owner signs new versions with the album's own Ed25519 key, which the
//! `albums` delegate keeps on the owner's node (one key per album, so albums
//! can't be linked by their key). The state is a web app, so the node serves
//! the album page at the album's key:
//!
//!     params     the album's Ed25519 public key (32 bytes)
//!     state      [u64 BE meta len][meta][u64 BE archive len][archive]
//!     meta       "PXALBUM1" | version u32 BE | signature 64           (76 bytes)
//!     signature  Ed25519 by params over "pixie-album v1" | version u32 BE | BLAKE3(archive)
//!     archive    tar in a stored xz (archive.zig), exactly: index.html, the pinned
//!                album viewer (BLAKE3 == album_viewer.blake3), and album.json
//!                (a public album) or album.sealed (an encrypted one)
//!     album.json exactly {"pixie_album":1,"title":T,"items":[{"key":K,"file":F,"width":W,"height":H},…]}
//!
//!     album.sealed  "PXALBMv1" | nonce 12 | commit 32 | AES-256-GCM(plaintext) | tag 16
//!     plaintext     [u32 BE inner len][inner][zero padding], length = a Padmé bucket
//!     inner         exactly {"title":T,"items":[{"key":K,"secret":S},…]}
//!     prk     = HKDF-Extract(salt = "", album secret)                 (HKDF-SHA256)
//!     enc_key = HKDF-Expand(prk, "pixie-album v1 key", 32)
//!     commit  = HKDF-Expand(prk, "pixie-album v1 commit", 32)
//!     AAD     = the first 52 bytes of album.sealed (magic, nonce, commit)
//!
//! "Exactly" means byte for byte the form `albumJson` / `innerJson` write (the
//! page's JSON.stringify of the same object gives the same bytes): this key
//! order, no spaces, strings escaped only for `"` and `\`. T is 0 to 200 bytes
//! of UTF-8 without control characters; 0 to 1000 items; K a contract id in
//! base58 (32 bytes, one spelling), no key twice; F `image.<ext>` of
//! common.formats; 1 <= W, H <= 16384; S an encrypted image's secret (43
//! base64url characters, canonical). A public album holds public images only,
//! an encrypted album encrypted images only.
//!
//! The signed message is Pixie's own, not freenet-zig's web container's
//! (`version ‖ archive`): the delegate signs a 32-byte hash, not a whole
//! archive, and its keys can't be made to sign anything without the album
//! prefix. A state is valid if it is well formed and signed by params; an update
//! wins if its version is higher (as in the web container). The contract can't
//! see inside album.sealed: it checks the header and the Padmé length; readers
//! check the rest (`open` does). It can't check that the items are Pixie images
//! either (it only sees keys), so the album page opens them through Pixie,
//! which checks (AGENTS.md, "Formats").
//!
//! Like the images, any change to this file, or to the pinned album viewer,
//! changes the code and so the id of every new album. Albums already made keep
//! their code, and their owners can still update them.

const std = @import("std");
const freenet = @import("freenet");
const archive = @import("archive.zig");
const common = @import("common.zig");
/// The pinned album page: `blake3` and `page` (generated at build time).
const pinned = @import("album_viewer");

comptime {
    freenet.exportContract(@This());
}

const Ed25519 = std.crypto.sign.Ed25519;

/// First bytes of the metadata (format version 1).
pub const meta_magic = "PXALBUM1";
/// The metadata: magic, version, signature.
pub const meta_len = meta_magic.len + 4 + Ed25519.Signature.encoded_length;
/// What every signed message starts with.
pub const sign_domain = "pixie-album v1";
/// The signed message: domain, version, BLAKE3(archive).
pub const signed_len = sign_domain.len + 4 + 32;

/// First bytes of album.sealed (format version 1).
pub const sealed_magic = "PXALBMv1";
/// Magic, nonce and key commitment: the clear, authenticated header.
pub const header_len = sealed_magic.len + 12 + 32;
/// AES-GCM tag length.
pub const tag_len = 16;

pub const json_file = "album.json";
pub const sealed_file = "album.sealed";

/// Most items in an album.
pub const max_items = 1000;
/// Longest title, in bytes of UTF-8.
pub const max_title = 200;
/// Largest album.json: 1000 items of at most 104 bytes, and the title.
pub const max_json = 128 << 10;
/// Largest padded plaintext of album.sealed: 1000 items of at most 112 bytes, the
/// title, and what Padmé adds there.
pub const max_plain = 160 << 10;
/// Largest album page.
pub const max_page = common.max_page;
/// Largest state accepted (checked before anything else).
pub const max_state = 16 + meta_len + max_page + max_plain + header_len + tag_len + (64 << 10);
/// Smallest plaintext: the length prefix and `{"title":"","items":[]}`.
const min_plain = 4 + 23;

/// `InvalidAlbum` for anything malformed, `BadSignature` for a well-formed state
/// not signed by the album's key.
pub const Error = error{ InvalidAlbum, BadSignature, OutOfMemory };

fn invalidUnlessOom(err: anyerror) Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidAlbum;
}

// ---- the signed state ----

pub const Meta = struct { version: u32, signature: [64]u8 };

/// Reads the 76-byte metadata. Version 0 is never valid.
pub fn parseMeta(meta: []const u8) error{InvalidAlbum}!Meta {
    if (meta.len != meta_len or !std.mem.startsWith(u8, meta, meta_magic)) return error.InvalidAlbum;
    const version = std.mem.readInt(u32, meta[meta_magic.len..][0..4], .big);
    if (version == 0) return error.InvalidAlbum;
    return .{ .version = version, .signature = meta[meta_magic.len + 4 ..][0..64].* };
}

/// The metadata for `version` and `signature`.
pub fn encodeMeta(version: u32, signature: [64]u8) [meta_len]u8 {
    var out: [meta_len]u8 = undefined;
    @memcpy(out[0..meta_magic.len], meta_magic);
    std.mem.writeInt(u32, out[meta_magic.len..][0..4], version, .big);
    @memcpy(out[meta_magic.len + 4 ..], &signature);
    return out;
}

/// What the album's key signs for `version` of an archive with this BLAKE3 hash.
/// (The albums delegate builds the same bytes; the test vector below pins them.)
pub fn signedMessage(version: u32, archive_hash: [32]u8) [signed_len]u8 {
    var out: [signed_len]u8 = undefined;
    @memcpy(out[0..sign_domain.len], sign_domain);
    std.mem.writeInt(u32, out[sign_domain.len..][0..4], version, .big);
    @memcpy(out[sign_domain.len + 4 ..], &archive_hash);
    return out;
}

/// The album's public key from the contract's parameters, or null.
pub fn publicKey(params: []const u8) ?Ed25519.PublicKey {
    if (params.len != 32) return null;
    return Ed25519.PublicKey.fromBytes(params[0..32].*) catch null;
}

/// The version of a state, without checking anything else (for a state that
/// was validated before).
pub fn stateVersion(state: []const u8) error{InvalidAlbum}!u32 {
    const layout = freenet.webapp.parseState(state) catch return error.InvalidAlbum;
    return (try parseMeta(layout.metadata)).version;
}

/// A checked album: its version, and either the public album or the sealed blob.
pub const Parsed = struct {
    version: u32,
    content: union(enum) { public: Album, sealed: []const u8 },
};

/// Checks everything the contract can: layout, metadata, signature by `key`,
/// archive, pinned page, and album.json or album.sealed's header and length.
pub fn parse(gpa: std.mem.Allocator, key: Ed25519.PublicKey, state: []const u8) Error!Parsed {
    if (state.len > max_state) return error.InvalidAlbum;
    const layout = freenet.webapp.parseState(state) catch return error.InvalidAlbum;
    const meta = try parseMeta(layout.metadata);

    // the signature first: nothing else is read from a state its owner didn't sign
    const message = signedMessage(meta.version, freenet.types.blake3(&.{layout.archive}));
    var verifier = Ed25519.Signature.fromBytes(meta.signature).verifier(key) catch return error.BadSignature;
    verifier.update(&message);
    verifier.verifyStrict() catch return error.BadSignature; // as freenet-zig's web container

    const files = archive.unpack(gpa, layout.archive, max_state) catch |err| return invalidUnlessOom(err);
    if (files.len != 2) return error.InvalidAlbum;
    const page = archive.find(files, "index.html") orelse return error.InvalidAlbum;
    if (!std.mem.eql(u8, &freenet.types.blake3(&.{page.data}), &pinned.blake3)) return error.InvalidAlbum; // not the pinned page
    if (archive.find(files, json_file)) |f| {
        return .{ .version = meta.version, .content = .{ .public = try parseAlbumJson(gpa, f.data) } };
    }
    const blob = archive.find(files, sealed_file) orelse return error.InvalidAlbum;
    _ = try parseSealed(blob.data);
    return .{ .version = meta.version, .content = .{ .sealed = blob.data } };
}

/// The complete state for `version` of `archive_bytes`, signed with `key_pair`
/// (the reference for tests; the page asks the albums delegate to sign).
pub fn signState(gpa: std.mem.Allocator, key_pair: Ed25519.KeyPair, version: u32, archive_bytes: []const u8) ![]u8 {
    const message = signedMessage(version, freenet.types.blake3(&.{archive_bytes}));
    const signature = try key_pair.sign(&message, null);
    return freenet.webapp.buildState(gpa, &encodeMeta(version, signature.toBytes()), archive_bytes);
}

// ---- album.json ----

pub const Item = struct { key: []const u8, file: []const u8, width: u32, height: u32 };
pub const Album = struct { pixie_album: u32, title: []const u8, items: []const Item };

/// Checks album.json: the one canonical form, valid values, no key twice.
pub fn parseAlbumJson(gpa: std.mem.Allocator, json: []const u8) Error!Album {
    if (json.len > max_json) return error.InvalidAlbum;
    const album = std.json.parseFromSliceLeaky(Album, gpa, json, .{}) catch |err| return invalidUnlessOom(err);
    if (album.pixie_album != 1) return error.InvalidAlbum;
    try checkTitle(album.title);
    if (album.items.len > max_items) return error.InvalidAlbum;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (album.items) |item| {
        _ = decodeKey(item.key) orelse return error.InvalidAlbum;
        _ = common.findFormat(item.file) orelse return error.InvalidAlbum;
        if (item.width == 0 or item.width > common.max_side or item.height == 0 or item.height > common.max_side) return error.InvalidAlbum;
        if ((try seen.getOrPut(gpa, item.key)).found_existing) return error.InvalidAlbum;
    }
    if (!std.mem.eql(u8, try albumJson(gpa, album.title, album.items), json)) return error.InvalidAlbum;
    return album;
}

/// album.json, in its one canonical form (the page's JSON.stringify of
/// `{pixie_album: 1, title, items: [{key, file, width, height}]}` gives the same bytes).
pub fn albumJson(gpa: std.mem.Allocator, title: []const u8, items: []const Item) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(gpa, "{\"pixie_album\":1,\"title\":");
    try jsonString(gpa, &out, title);
    try out.appendSlice(gpa, ",\"items\":[");
    for (items, 0..) |item, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"key\":\"{s}\",\"file\":\"{s}\",\"width\":{d},\"height\":{d}}}", .{ item.key, item.file, item.width, item.height });
    }
    try out.appendSlice(gpa, "]}");
    return out.items;
}

/// A title: valid UTF-8 without control characters, at most `max_title` bytes.
fn checkTitle(title: []const u8) error{InvalidAlbum}!void {
    if (title.len > max_title or !std.unicode.utf8ValidateSlice(title)) return error.InvalidAlbum;
    for (title) |b| if (b < 0x20 or b == 0x7f) return error.InvalidAlbum;
}

/// A JSON string as JSON.stringify writes one without control characters:
/// only `"` and `\` escaped.
fn jsonString(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) error{OutOfMemory}!void {
    try out.append(gpa, '"');
    for (s) |b| {
        if (b == '"' or b == '\\') try out.append(gpa, '\\');
        try out.append(gpa, b);
    }
    try out.append(gpa, '"');
}

const base58_alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

/// A contract id written in base58, if `text` is one: 32 bytes, in the one
/// spelling Freenet prints (so no two strings name the same key).
pub fn decodeKey(text: []const u8) ?[32]u8 {
    if (text.len < 32 or text.len > 44) return null;
    var out: [32]u8 = @splat(0);
    for (text) |ch| {
        var carry: u32 = @intCast(std.mem.indexOfScalar(u8, base58_alphabet, ch) orelse return null);
        var i: usize = out.len;
        while (i > 0) {
            i -= 1;
            carry += @as(u32, out[i]) * 58;
            out[i] = @truncate(carry);
            carry >>= 8;
        }
        if (carry != 0) return null; // more than 32 bytes
    }
    var buf: [44]u8 = undefined;
    if (!std.mem.eql(u8, freenet.types.encodeBase58(&buf, &out), text)) return null;
    return out;
}

// ---- album.sealed ----

/// Rounds `len` up to its Padmé bucket (https://lbarman.ch/blog/padme/). The
/// same function as `padme` in sealed.zig and `pixiePadme` in the page (this file
/// can't import sealed.zig: see AGENTS.md, "Gotchas").
pub fn padme(len: u64) u64 {
    if (len < 2) return len;
    const e: u6 = @intCast(63 - @clz(len)); // floor(log2 len)
    const s: u6 = @intCast(64 - @clz(@as(u64, e))); // floor(log2 e) + 1
    const mask = (@as(u64, 1) << (e - s)) - 1;
    return (len + mask) & ~mask;
}

/// The parts of album.sealed.
pub const Parts = struct {
    nonce: [12]u8,
    commit: [32]u8,
    /// Ciphertext followed by the 16-byte tag.
    sealed: []const u8,
};

/// Splits and checks album.sealed, without decrypting it.
pub fn parseSealed(blob: []const u8) error{InvalidAlbum}!Parts {
    if (blob.len < header_len + tag_len + min_plain) return error.InvalidAlbum;
    if (!std.mem.startsWith(u8, blob, sealed_magic)) return error.InvalidAlbum;
    const plain_len = blob.len - header_len - tag_len;
    if (plain_len > max_plain or padme(plain_len) != plain_len) return error.InvalidAlbum;
    return .{
        .nonce = blob[sealed_magic.len..][0..12].*,
        .commit = blob[sealed_magic.len + 12 ..][0..32].*,
        .sealed = blob[header_len..],
    };
}

// ---- the contract ----

/// Valid only for a well-formed album signed by the parameters' key.
pub fn validateState(c: *freenet.Contract, state: []const u8, _: freenet.RelatedContracts) !freenet.ValidateResult {
    const key = publicKey(c.parameters) orelse return .invalid;
    _ = parse(c.allocator, key, state) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidAlbum, error.BadSignature => return .invalid,
    };
    return .valid;
}

/// Takes the newest valid album among the updates. Deltas are either empty
/// ("nothing new") or a whole state (see `getStateDelta`).
pub fn updateState(c: *freenet.Contract, state: []const u8, updates: *freenet.Updates) !freenet.UpdateResult {
    const key = publicKey(c.parameters) orelse return c.fail("parameters must be the album's 32-byte Ed25519 public key");
    var current = state;
    var version: u32 = if (state.len == 0) 0 else stateVersion(state) catch return c.fail("the current state is not an album");
    while (try updates.next()) |u| {
        const candidate = switch (u) {
            .state => |s| s,
            .delta => |d| if (d.len == 0) continue else d,
            .state_and_delta => |x| x.state,
            else => return c.fail("related contracts are not used by this contract"),
        };
        const v = (parse(c.allocator, key, candidate) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadSignature => return c.fail("signature verification failed"),
            error.InvalidAlbum => return c.fail("not a valid album"),
        }).version;
        if (v == version and std.mem.eql(u8, candidate, current)) continue; // already have it
        if (v <= version) return c.fail("the new version must be higher than the current one");
        current = candidate;
        version = v;
    }
    return .{ .new_state = current };
}

/// The summary is the version, u32 BE (empty for no state).
pub fn summarizeState(c: *freenet.Contract, state: []const u8) ![]const u8 {
    if (state.len == 0) return "";
    const out = try c.allocator.alloc(u8, 4);
    std.mem.writeInt(u32, out[0..4], try stateVersion(state), .big);
    return out;
}

/// A peer on an older (or no) version gets the whole state; otherwise nothing.
pub fn getStateDelta(_: *freenet.Contract, state: []const u8, summary: []const u8) ![]const u8 {
    if (state.len == 0) return "";
    const theirs: u32 = switch (summary.len) {
        0 => 0,
        4 => std.mem.readInt(u32, summary[0..4], .big),
        else => return error.InvalidDelta,
    };
    return if (try stateVersion(state) > theirs) state else "";
}

// ---- encryption (reference implementation; the browser uses WebCrypto) ----

const Hkdf = std.crypto.kdf.hkdf.HkdfSha256;
const Aes = std.crypto.aead.aes_gcm.Aes256Gcm;

/// The AES-256-GCM key and the key commitment derived from an album secret.
pub const Keys = struct { enc: [32]u8, commit: [32]u8 };

/// HKDF-SHA256 (empty salt) of the album link's secret.
pub fn deriveKeys(secret: [32]u8) Keys {
    const prk = Hkdf.extract("", &secret);
    var keys: Keys = undefined;
    Hkdf.expand(&keys.enc, "pixie-album v1 key", prk);
    Hkdf.expand(&keys.commit, "pixie-album v1 commit", prk);
    return keys;
}

pub const SealedItem = struct { key: []const u8, secret: []const u8 };
const Inner = struct { title: []const u8, items: []const SealedItem };

/// The inner JSON of an encrypted album, in its one canonical form.
pub fn innerJson(gpa: std.mem.Allocator, title: []const u8, items: []const SealedItem) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(gpa, "{\"title\":");
    try jsonString(gpa, &out, title);
    try out.appendSlice(gpa, ",\"items\":[");
    for (items, 0..) |item, i| {
        if (i > 0) try out.append(gpa, ',');
        try out.print(gpa, "{{\"key\":\"{s}\",\"secret\":\"{s}\"}}", .{ item.key, item.secret });
    }
    try out.appendSlice(gpa, "]}");
    return out.items;
}

/// Builds album.sealed.
pub fn seal(gpa: std.mem.Allocator, secret: [32]u8, nonce: [12]u8, inner_json: []const u8) ![]u8 {
    const keys = deriveKeys(secret);
    const plain_len: usize = @intCast(padme(4 + inner_json.len));
    const plain = try gpa.alloc(u8, plain_len);
    @memset(plain, 0);
    std.mem.writeInt(u32, plain[0..4], @intCast(inner_json.len), .big);
    @memcpy(plain[4..][0..inner_json.len], inner_json);

    const out = try gpa.alloc(u8, header_len + plain_len + tag_len);
    @memcpy(out[0..sealed_magic.len], sealed_magic);
    @memcpy(out[sealed_magic.len..][0..12], &nonce);
    @memcpy(out[sealed_magic.len + 12 ..][0..32], &keys.commit);
    var tag: [tag_len]u8 = undefined;
    Aes.encrypt(out[header_len..][0..plain_len], &tag, plain, out[0..header_len], nonce, keys.enc);
    @memcpy(out[header_len + plain_len ..], &tag);
    return out;
}

/// A decrypted album.
pub const Opened = struct { title: []const u8, items: []const SealedItem };

/// Decrypts album.sealed. `error.WrongSecret` if the secret isn't this album's,
/// `error.InvalidAlbum` for anything else readers must refuse: another form of
/// the inner JSON, bad values, a key twice, data in the padding.
pub fn open(gpa: std.mem.Allocator, secret: [32]u8, blob: []const u8) !Opened {
    const h = try parseSealed(blob);
    const keys = deriveKeys(secret);
    if (!std.crypto.timing_safe.eql([32]u8, keys.commit, h.commit)) return error.WrongSecret;
    const plain = try gpa.alloc(u8, h.sealed.len - tag_len);
    const tag = h.sealed[plain.len..][0..tag_len].*;
    Aes.decrypt(plain, h.sealed[0..plain.len], tag, blob[0..header_len], h.nonce, keys.enc) catch return error.WrongSecret;

    const inner_len = std.mem.readInt(u32, plain[0..4], .big);
    if (inner_len > plain.len - 4) return error.InvalidAlbum;
    const json = plain[4..][0..inner_len];
    for (plain[4 + inner_len ..]) |b| if (b != 0) return error.InvalidAlbum;
    const inner = std.json.parseFromSliceLeaky(Inner, gpa, json, .{}) catch |err| return invalidUnlessOom(err);
    try checkTitle(inner.title);
    if (inner.items.len > max_items) return error.InvalidAlbum;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (inner.items) |item| {
        _ = decodeKey(item.key) orelse return error.InvalidAlbum;
        if (!isSecret(item.secret)) return error.InvalidAlbum;
        if ((try seen.getOrPut(gpa, item.key)).found_existing) return error.InvalidAlbum;
    }
    if (!std.mem.eql(u8, try innerJson(gpa, inner.title, inner.items), json)) return error.InvalidAlbum;
    return .{ .title = inner.title, .items = inner.items };
}

/// An encrypted image's secret: 32 bytes in unpadded base64url, canonical (the
/// last character carries 4 bits, so its 2 low bits must be zero).
pub fn isSecret(s: []const u8) bool {
    if (s.len != 43) return false;
    for (s) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return false;
    return std.mem.indexOfScalar(u8, "AEIMQUYcgkosw048", s[42]) != null;
}

// ---- tests ----------------------------------------------------------------

test {
    _ = archive;
}

const t = freenet.testing;
const testing = std.testing;
const File = archive.File;

fn keyPair(seed_byte: u8) !Ed25519.KeyPair {
    return Ed25519.KeyPair.generateDeterministic(@splat(seed_byte));
}

fn hex(gpa: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(gpa, "{x}", .{bytes});
}

/// Some contract ids, as base58.
fn keyText(gpa: std.mem.Allocator, n: usize) ![]const u8 {
    const buf = try gpa.alloc(u8, 44);
    return freenet.types.encodeBase58(buf, &freenet.types.blake3(&.{std.mem.asBytes(&n)}));
}

/// The pinned page plus `name` holding `data`: a valid album's archive.
fn albumArchive(gpa: std.mem.Allocator, name: []const u8, data: []const u8) ![]u8 {
    return archive.pack(gpa, &.{ .{ .name = "index.html", .data = pinned.page }, .{ .name = name, .data = data } });
}

/// A public album with `n` items, signed by key 1 as `version`.
fn publicState(gpa: std.mem.Allocator, version: u32, title: []const u8, n: usize) ![]u8 {
    const items = try gpa.alloc(Item, n);
    for (items, 0..) |*item, i| item.* = .{ .key = try keyText(gpa, i), .file = "image.webp", .width = 640, .height = 480 };
    return signState(gpa, try keyPair(1), version, try albumArchive(gpa, json_file, try albumJson(gpa, title, items)));
}

fn expectValidity(want: freenet.ValidateResult, params: []const u8, state: []const u8) !void {
    try testing.expectEqual(want, (try t.validate(@This(), params, state, .{})).ok);
}

/// The parameters of an album owned by key 1 (publicState's signer).
fn ownerKey() ![32]u8 {
    return (try keyPair(1)).public_key.toBytes();
}

test "the pinned hash is the hash of the pinned page" {
    try testing.expectEqualSlices(u8, &pinned.blake3, &freenet.types.blake3(&.{pinned.page}));
}

// Computed independently with Python's `cryptography` (OpenSSL) from the format
// description at the top of this file: Ed25519 seed 7×32 signing
// "pixie-album v1" | version 3 | 32 bytes of 0xab.
const vec_sign_public = "ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c";
const vec_sign_signature = "283c5f9e0cd8d49a97aedf4d9e486b65dd3a839755884289d51b27fd9214442859efdfcbd9a776e53278e43bd67ee307290c3a095d49dba1e35b2f2c11e6120b";

test "the signed message matches the independent reference vector" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kp = try keyPair(7);
    try testing.expectEqualStrings(vec_sign_public, try hex(a, &kp.public_key.toBytes()));
    const message = signedMessage(3, @splat(0xab));
    const want_message = "pixie-album v1" ++ [_]u8{ 0, 0, 0, 3 } ++ @as([32]u8, @splat(0xab));
    try testing.expectEqualSlices(u8, want_message, &message);
    try testing.expectEqualStrings(vec_sign_signature, try hex(a, &(try kp.sign(&message, null)).toBytes()));
}

test "a well-formed public album is valid, and parse returns it" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try publicState(a, 1, "Trip \"to\" the \\sea\\ · ☀️ שלום", 3);
    try expectValidity(.valid, &owner, s);
    const parsed = try parse(a, publicKey(&owner).?, s);
    try testing.expectEqual(@as(u32, 1), parsed.version);
    try testing.expectEqualStrings("Trip \"to\" the \\sea\\ · ☀️ שלום", parsed.content.public.title);
    try testing.expectEqual(@as(usize, 3), parsed.content.public.items.len);
    // empty, and full
    try expectValidity(.valid, &owner, try publicState(a, 2, "", 0));
    try expectValidity(.valid, &owner, try publicState(a, 3, &@as([max_title]u8, @splat('x')), max_items));
}

test "only the owner's signature, on this very archive and version" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try publicState(a, 5, "mine", 2);

    const other = (try keyPair(2)).public_key.toBytes();
    try expectValidity(.invalid, &other, s);
    try testing.expectError(error.BadSignature, parse(a, publicKey(&other).?, s));

    // a signature over another version
    const layout = try freenet.webapp.parseState(s);
    const meta = try parseMeta(layout.metadata);
    const replayed = try freenet.webapp.buildState(a, &encodeMeta(6, meta.signature), layout.archive);
    try testing.expectError(error.BadSignature, parse(a, publicKey(&owner).?, replayed));

    // a changed archive
    const tampered = try a.dupe(u8, s);
    tampered[tampered.len - 40] ^= 1;
    try expectValidity(.invalid, &owner, tampered);

    // a signature over the web container's message (version ‖ archive) isn't one
    const container = try freenet.webapp.signState(a, try keyPair(1), 5, layout.archive);
    try expectValidity(.invalid, &owner, container);

    // parameters
    try expectValidity(.invalid, "short", s);
    try expectValidity(.invalid, &@as([32]u8, @splat(0xff)), s); // not a curve point
}

test "metadata: magic, length, version above 0" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const arch = try albumArchive(a, json_file, try albumJson(a, "", &.{}));
    const kp = try keyPair(1);
    const zero = try signState(a, kp, 0, arch);
    try expectValidity(.invalid, &owner, zero);
    const good = try signState(a, kp, 1, arch);
    const layout = try freenet.webapp.parseState(good);
    const longer = try std.mem.concat(a, u8, &.{ layout.metadata, "x" });
    try expectValidity(.invalid, &owner, try freenet.webapp.buildState(a, longer, arch));
    var wrong_magic = layout.metadata[0..meta_len].*;
    wrong_magic[0] = 'X';
    try expectValidity(.invalid, &owner, try freenet.webapp.buildState(a, &wrong_magic, arch));
    try expectValidity(.invalid, &owner, "");
}

test "the archive: the pinned page and exactly one album file" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kp = try keyPair(1);
    const json = try albumJson(a, "t", &.{});
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner);
    const page: File = .{ .name = "index.html", .data = pinned.page };
    const bad = [_][]const File{
        &.{page}, // no album
        &.{.{ .name = json_file, .data = json }}, // no page
        &.{ .{ .name = "index.html", .data = "<script>track()</script>" }, .{ .name = json_file, .data = json } },
        &.{ page, .{ .name = json_file, .data = json }, .{ .name = sealed_file, .data = blob } }, // both
        &.{ page, .{ .name = json_file, .data = json }, .{ .name = "extra.js", .data = "alert(1)" } },
        &.{ page, .{ .name = "album.txt", .data = json } },
    };
    for (bad) |files| try expectValidity(.invalid, &owner, try signState(a, kp, 1, try archive.pack(a, files)));
    // a compressed or otherwise non-canonical archive never gets that far: archive.zig's tests
    try expectValidity(.valid, &owner, try signState(a, kp, 1, try archive.pack(a, &.{ page, .{ .name = sealed_file, .data = blob } })));
}

test "album.json: only the canonical form and valid values" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const k0 = try keyText(a, 0);
    const k1 = try keyText(a, 1);
    const good = try std.fmt.allocPrint(a, "{{\"pixie_album\":1,\"title\":\"a\",\"items\":[{{\"key\":\"{s}\",\"file\":\"image.png\",\"width\":1,\"height\":16384}}]}}", .{k0});
    _ = try parseAlbumJson(a, good);
    const item = struct {
        fn f(al: std.mem.Allocator, key: []const u8, file: []const u8, w: u32, h: u32) ![]const u8 {
            return std.fmt.allocPrint(al, "{{\"pixie_album\":1,\"title\":\"\",\"items\":[{{\"key\":\"{s}\",\"file\":\"{s}\",\"width\":{d},\"height\":{d}}}]}}", .{ key, file, w, h });
        }
    }.f;
    var zero_key: [44]u8 = undefined;
    const ones = freenet.types.encodeBase58(&zero_key, &@as([32]u8, @splat(0))); // 32 × '1', a real (if unlikely) key
    _ = try parseAlbumJson(a, try item(a, ones, "image.webp", 1, 1));
    const bad = [_][]const u8{
        "",
        "{}",
        "{\"pixie_album\":2,\"title\":\"\",\"items\":[]}",
        "{\"pixie_album\":1,\"items\":[],\"title\":\"\"}", // order
        "{\"pixie_album\":1, \"title\":\"\",\"items\":[]}", // a space
        "{\"pixie_album\":1,\"title\":\"\",\"items\":[],\"x\":1}", // extra field
        "{\"pixie_album\":1,\"title\":\"\\u0041\",\"items\":[]}", // another spelling of "A"
        "{\"pixie_album\":1,\"title\":\"a\\nb\",\"items\":[]}", // a control character
        "{\"pixie_album\":1,\"title\":\"\\ud800\",\"items\":[]}", // a lone surrogate
        "{\"pixie_album\":1,\"title\":\"\xff\",\"items\":[]}", // not UTF-8
        try std.fmt.allocPrint(a, "{{\"pixie_album\":1,\"title\":\"{s}\",\"items\":[]}}", .{&@as([max_title + 1]u8, @splat('x'))}),
        try item(a, k0, "image.bmp", 1, 1),
        try item(a, k0, "index.html", 1, 1),
        try item(a, k0, "image.webp", 0, 1),
        try item(a, k0, "image.webp", 1, 16385),
        try item(a, "not-a-key", "image.webp", 1, 1),
        try item(a, try std.mem.concat(a, u8, &.{ "1", k0 }), "image.webp", 1, 1), // another spelling of the key
        try item(a, &@as([44]u8, @splat('z')), "image.webp", 1, 1), // over 32 bytes
        try std.fmt.allocPrint(a, "{{\"pixie_album\":1,\"title\":\"\",\"items\":[{{\"key\":\"{s}\",\"file\":\"image.png\",\"width\":1,\"height\":1}},{{\"key\":\"{s}\",\"file\":\"image.png\",\"width\":1,\"height\":1}}]}}", .{ k1, k1 }), // twice
    };
    for (bad, 0..) |json, i| {
        if (parseAlbumJson(a, json)) |_| {
            std.debug.print("accepted bad album.json #{d}\n", .{i});
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.InvalidAlbum, err);
    }
    // over the item limit
    try testing.expectError(error.InvalidAlbum, parse(a, publicKey(&owner).?, try publicState(a, 1, "", max_items + 1)));
}

test "decodeKey: round trip, one spelling" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..50) |n| {
        const id = freenet.types.blake3(&.{&.{@as(u8, @intCast(n))}});
        var buf: [44]u8 = undefined;
        try testing.expectEqualSlices(u8, &id, &decodeKey(freenet.types.encodeBase58(&buf, &id)).?);
    }
    try testing.expect(decodeKey(&@as([32]u8, @splat('0'))) == null); // not in the alphabet
    try testing.expect(decodeKey(try keyText(a, 1)) != null);
}

test "padme: buckets as in sealed.zig" {
    try testing.expectEqual(@as(u64, 80), padme(76));
    try testing.expectEqual(@as(u64, 104), padme(100));
    try testing.expectEqual(@as(u64, 1024), padme(1000));
    try testing.expectEqual(@as(u64, 5120), padme(5000));
    try testing.expectEqual(@as(u64, 303104), padme(300000));
}

const vec_secret: [32]u8 = blk: {
    var s: [32]u8 = undefined;
    for (&s, 0..) |*b, i| b.* = @intCast(i);
    break :blk s;
};
const vec_nonce: [12]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const vec_inner = "{\"title\":\"Trip\",\"items\":[{\"key\":\"11111111111111111111111111111111\",\"secret\":\"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8\"}]}";
// Computed independently with Python's `cryptography` (OpenSSL) from the format
// description at the top of this file.
const vec_commit = "aa2059d71122ae2219e2b4998457840e791172283fc802841685c530b26881d0";
const vec_sealed = "5058414c424d7631000102030405060708090a0baa2059d71122ae2219e2b4998457840e791172283fc802841685c530b26881d0296fd030367fdcf69b362784ba0a1b1b0b26ca808fcb963c2a09869ab78f4600f3dc92925010ec1597126a4fe82c39cde09bd2b78c2287e88aca3223a835248e4022a229ffd5644caabecfb8a3fd1f3e37f024f81753d6f1bc270013715232893a12d5c16f36878c56196f2d667decb9446237527953a714b4f7f1445890691eddb0f0d5f02a1200b6140c736329b894";

test "seal matches the independent reference vector" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings(vec_commit, try hex(a, &deriveKeys(vec_secret).commit));
    try testing.expectEqualStrings(vec_sealed, try hex(a, try seal(a, vec_secret, vec_nonce, vec_inner)));
}

test "open: round trip, wrong secret, tampering" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner);
    const opened = try open(a, vec_secret, blob);
    try testing.expectEqualStrings("Trip", opened.title);
    try testing.expectEqual(@as(usize, 1), opened.items.len);
    try testing.expectEqualStrings("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", opened.items[0].secret);

    var other = vec_secret;
    other[0] ^= 1;
    try testing.expectError(error.WrongSecret, open(a, other, blob));
    const flipped = try a.dupe(u8, blob);
    flipped[header_len + 3] ^= 1;
    try testing.expectError(error.WrongSecret, open(a, vec_secret, flipped));
    const bad_nonce = try a.dupe(u8, blob);
    bad_nonce[sealed_magic.len] ^= 1; // the header is authenticated
    try testing.expectError(error.WrongSecret, open(a, vec_secret, bad_nonce));
    // an encrypted image's secret doesn't open an album, and the other way round
    try testing.expectError(error.InvalidAlbum, open(a, vec_secret, try std.mem.concat(a, u8, &.{ "PXSEALv1", blob[8..] })));
}

test "open: only the canonical inner form and valid values" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const k = "11111111111111111111111111111111";
    const s = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
    const bad = [_][]const u8{
        "{\"items\":[],\"title\":\"\"}",
        "{\"title\":\"\",\"items\":[],\"x\":1}",
        "{\"title\":\"\", \"items\":[]}",
        "{\"title\":\"\\u0041\",\"items\":[]}",
        "{\"title\":\"\",\"items\":[{\"key\":\"" ++ k ++ "\",\"secret\":\"" ++ s[0..42] ++ "\"}]}", // short secret
        "{\"title\":\"\",\"items\":[{\"key\":\"" ++ k ++ "\",\"secret\":\"" ++ s[0..42] ++ "9\"}]}", // non-canonical last char
        "{\"title\":\"\",\"items\":[{\"key\":\"" ++ k ++ "\",\"secret\":\"" ++ s ++ "\"},{\"key\":\"" ++ k ++ "\",\"secret\":\"" ++ s ++ "\"}]}", // twice
        "{\"title\":\"\",\"items\":[{\"key\":\"x\",\"secret\":\"" ++ s ++ "\"}]}",
    };
    for (bad) |inner| try testing.expectError(error.InvalidAlbum, open(a, vec_secret, try seal(a, vec_secret, vec_nonce, inner)));

    // data hidden in the padding
    const blob = try seal(a, vec_secret, vec_nonce, "{\"title\":\"\",\"items\":[]}");
    const opened = try open(a, vec_secret, blob);
    try testing.expectEqual(@as(usize, 0), opened.items.len);
    const keys = deriveKeys(vec_secret);
    const plain = try a.alloc(u8, blob.len - header_len - tag_len);
    @memset(plain, 0);
    std.mem.writeInt(u32, plain[0..4], 23, .big);
    @memcpy(plain[4..][0..23], "{\"title\":\"\",\"items\":[]}");
    plain[plain.len - 1] = 1;
    const hidden = try a.dupe(u8, blob);
    var tag: [tag_len]u8 = undefined;
    Aes.encrypt(hidden[header_len..][0..plain.len], &tag, plain, hidden[0..header_len], vec_nonce, keys.enc);
    @memcpy(hidden[header_len + plain.len ..], &tag);
    try testing.expectError(error.InvalidAlbum, open(a, vec_secret, hidden));
}

test "a well-formed encrypted album is valid; its header and length are checked" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kp = try keyPair(1);
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner);
    try expectValidity(.valid, &owner, try signState(a, kp, 1, try albumArchive(a, sealed_file, blob)));
    const wrong_magic = try a.dupe(u8, blob);
    wrong_magic[0] = 'X';
    try expectValidity(.invalid, &owner, try signState(a, kp, 1, try albumArchive(a, sealed_file, wrong_magic)));
    try expectValidity(.invalid, &owner, try signState(a, kp, 1, try albumArchive(a, sealed_file, blob[0 .. blob.len - 1]))); // not a Padmé length
    try expectValidity(.invalid, &owner, try signState(a, kp, 1, try albumArchive(a, sealed_file, sealed_magic)));
}

test "updates: only newer versions signed by the owner" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v1 = try publicState(a, 1, "one", 1);
    const v2 = try publicState(a, 2, "two", 2);
    const v3 = try publicState(a, 3, "three", 3);

    try testing.expectEqualSlices(u8, v2, (try t.update(@This(), &owner, v1, &.{.{ .state = v2 }})).ok.new_state);
    try testing.expectEqualSlices(u8, v1, (try t.update(@This(), &owner, v1, &.{.{ .state = v1 }})).ok.new_state);
    try testing.expectEqualSlices(u8, v1, (try t.update(@This(), &owner, v1, &.{.{ .delta = "" }})).ok.new_state);
    try testing.expectEqualSlices(u8, v2, (try t.update(@This(), &owner, v1, &.{.{ .delta = v2 }})).ok.new_state);
    try testing.expectEqualSlices(u8, v3, (try t.update(@This(), &owner, v1, &.{ .{ .state = v2 }, .{ .state = v3 } })).ok.new_state);
    try testing.expectEqualSlices(u8, v1, (try t.update(@This(), &owner, "", &.{.{ .state = v1 }})).ok.new_state);

    const rollback = try t.update(@This(), &owner, v2, &.{.{ .state = v1 }});
    try testing.expectEqualStrings("the new version must be higher than the current one", rollback.err.invalid_update_with_info);
    const rival = try publicState(a, 2, "rival", 0);
    const conflict = try t.update(@This(), &owner, v2, &.{.{ .state = rival }});
    try testing.expectEqualStrings("the new version must be higher than the current one", conflict.err.invalid_update_with_info);

    const forged = try signState(a, try keyPair(2), 99, (try freenet.webapp.parseState(v3)).archive);
    const refused = try t.update(@This(), &owner, v1, &.{.{ .state = forged }});
    try testing.expectEqualStrings("signature verification failed", refused.err.invalid_update_with_info);
    const junk = try t.update(@This(), &owner, v1, &.{.{ .state = "junk" }});
    try testing.expectEqualStrings("not a valid album", junk.err.invalid_update_with_info);
}

test "sync: summaries are versions, and only older peers get the state" {
    const owner = try ownerKey();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v2 = try publicState(a, 2, "two", 1);
    const v1 = try publicState(a, 1, "one", 1);
    const summary = (try t.summarize(@This(), &owner, v2)).ok;
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 2 }, summary);
    try testing.expectEqual(@as(usize, 0), (try t.summarize(@This(), &owner, "")).ok.len);
    try testing.expectEqual(@as(usize, 0), (try t.delta(@This(), &owner, v2, summary)).ok.len);
    try testing.expectEqualSlices(u8, v2, (try t.delta(@This(), &owner, v2, (try t.summarize(@This(), &owner, v1)).ok)).ok);
    try testing.expectEqualSlices(u8, v2, (try t.delta(@This(), &owner, v2, "")).ok);
    try testing.expectEqual(freenet.testing.ContractError.invalid_delta, (try t.delta(@This(), &owner, v2, "junk!")).err); // not 4 bytes
}

test "sizes: a full album fits the limits" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // the longest public item, and the longest title (every byte an escaped quote)
    const items = try a.alloc(Item, max_items);
    for (items) |*item| item.* = .{ .key = &@as([44]u8, @splat('z')), .file = "image.avif", .width = 16384, .height = 16384 };
    try testing.expect((try albumJson(a, &@as([max_title]u8, @splat('"')), items)).len <= max_json);
    const sealed_items = try a.alloc(SealedItem, max_items);
    for (sealed_items) |*item| item.* = .{ .key = &@as([44]u8, @splat('z')), .secret = &@as([43]u8, @splat('A')) };
    try testing.expect(padme(4 + (try innerJson(a, &@as([max_title]u8, @splat('"')), sealed_items)).len) <= max_plain);
}
