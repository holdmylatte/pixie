//! pixie_sealed: the contract behind every encrypted Pixie image.
//!
//! The image is encrypted in the browser with a fresh random 32-byte secret
//! that only travels in the link's fragment (`.../#k=<base64url secret>`), so
//! the network only ever stores ciphertext. The state is a web app whose
//! archive holds the viewer page and the sealed image:
//!
//!     state     [u64 BE 0: no metadata][u64 BE archive len][archive]
//!     archive   tar in a stored (uncompressed-chunk) .xz: index.html + image.sealed
//!     sealed    "PXSEALv1" | nonce (12) | commit (32) | AES-256-GCM ciphertext | tag (16)
//!     plaintext [u32 BE inner len][inner JSON][image][zero padding]
//!     inner     exactly {"mime":"<type>","width":W,"height":H,"size":N} or
//!               {"mime":"<type>","width":W,"height":H,"size":N,"caption":C}
//!               (this key order, no spaces, C as JSON.stringify writes it and
//!               not empty), type one of common.formats, 1 <= W, H <= 16384,
//!               1 <= N <= 4 MiB, C at most 280 bytes of UTF-8 without control
//!               characters; the image starts like its type; every padding byte
//!               is zero. Readers must reject anything else (`open`,
//!               web/sealed.html and web/album.html do), so all readers show the
//!               same image and caption.
//!
//!     prk     = HKDF-Extract(salt = "", secret)                  (HKDF-SHA256)
//!     enc_key = HKDF-Expand(prk, "pixie-sealed v1 key", 32)
//!     commit  = HKDF-Expand(prk, "pixie-sealed v1 commit", 32)   (binds the ciphertext to one secret)
//!     AAD     = the first 52 bytes of `sealed` (magic, nonce, commit)
//!
//! (Not in the web app's metadata: the node's gateway refuses metadata over
//! 1 kB. The archive must be stored xz so the viewer can read it in plain JS,
//! without an LZMA decoder.)
//!
//! The plaintext is padded to a Padmé length, so the stored size reveals only
//! a size bucket (at most about 12% padding). The contract can't see inside the
//! ciphertext. It checks what it can: content address (parameters =
//! BLAKE3(state)), layout, a stored-xz archive holding exactly `image.sealed`
//! (header, a valid padded length within the limit) and `index.html`, which
//! must be **the pinned viewer**:
//! byte for byte the page built from web/sealed.html (`sealed_viewer`, generated
//! by tools/gen_page.zig). So opening any encrypted Pixie link runs that audited
//! page, which only fetches and decrypts its own image, never something an
//! uploader wrote. Readers must check the decrypted image themselves (`open`
//! does).
//!
//! As with pixie_image, any change to this file changes every new key, and so
//! does any change to the pinned viewer (web/sealed.html, or freenet.js inside it).

const std = @import("std");
const freenet = @import("freenet");
const addressed = @import("addressed.zig");
const archive = @import("archive.zig");
const common = @import("common.zig");
/// The pinned viewer page: `blake3` and `page` (generated at build time).
const pinned = @import("sealed_viewer");

comptime {
    freenet.exportContract(@This());
}

/// First bytes of `image.sealed` (format version 1).
pub const magic = "PXSEALv1";
/// Magic, nonce and key commitment: the clear, authenticated header.
pub const header_len = magic.len + 12 + 32;
/// AES-GCM tag length.
pub const tag_len = 16;
/// Largest padded plaintext: the image limit plus the most Padmé adds there.
pub const max_plain = common.max_image + (256 << 10);
/// Largest viewer page.
pub const max_page = common.max_page;
/// Largest state accepted (checked before hashing).
pub const max_state = max_plain + header_len + tag_len + max_page + (64 << 10);
/// The sealed image's file name in the archive.
pub const sealed_file = "image.sealed";
/// Smallest plaintext: the length prefix plus a little JSON.
const min_plain = 4 + 2;

/// Rounds `len` up to its Padmé bucket (https://lbarman.ch/blog/padme/):
/// the low bits are zeroed so only O(log log len) bits of the size leak.
pub fn padme(len: u64) u64 {
    if (len < 2) return len;
    const e: u6 = @intCast(63 - @clz(len)); // floor(log2 len)
    const s: u6 = @intCast(64 - @clz(@as(u64, e))); // floor(log2 e) + 1
    const mask = (@as(u64, 1) << (e - s)) - 1;
    return (len + mask) & ~mask;
}

/// The parts of `image.sealed`.
pub const Parts = struct {
    nonce: [12]u8,
    commit: [32]u8,
    /// Ciphertext followed by the 16-byte tag.
    sealed: []const u8,
};

/// Splits and checks a sealed image (`image.sealed`), without decrypting it.
pub fn parseSealed(blob: []const u8) error{InvalidImage}!Parts {
    if (blob.len < header_len + tag_len + min_plain) return error.InvalidImage;
    if (!std.mem.startsWith(u8, blob, magic)) return error.InvalidImage;
    const plain_len = blob.len - header_len - tag_len;
    if (plain_len > max_plain or padme(plain_len) != plain_len) return error.InvalidImage;
    return .{
        .nonce = blob[magic.len..][0..12].*,
        .commit = blob[magic.len + 12 ..][0..32].*,
        .sealed = blob[header_len..],
    };
}

/// Valid only for the hashed state, with empty metadata, the pinned viewer and a
/// well-formed `image.sealed` (padded length, within the limit).
pub fn validateState(c: *freenet.Contract, state: []const u8, related: freenet.RelatedContracts) !freenet.ValidateResult {
    if (state.len > max_state) return .invalid;
    switch (try addressed.validateState(c, state, related)) {
        .valid => {},
        else => return .invalid,
    }
    const layout = freenet.webapp.parseState(state) catch return .invalid;
    if (layout.metadata.len != 0) return .invalid;
    const files = archive.unpack(c.allocator, layout.archive, max_state) catch |err| switch (err) {
        error.InvalidArchive => return .invalid,
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (files.len != 2) return .invalid;
    const page = archive.find(files, "index.html") orelse return .invalid;
    const blob = archive.find(files, sealed_file) orelse return .invalid;
    if (!std.mem.eql(u8, &freenet.types.blake3(&.{page.data}), &pinned.blake3)) return .invalid; // not the pinned viewer
    _ = parseSealed(blob.data) catch return .invalid;
    return .valid;
}

// Immutable and content-addressed: see addressed.zig.

/// Accepts only the hashed state itself.
pub fn updateState(c: *freenet.Contract, state: []const u8, updates: *freenet.Updates) !freenet.UpdateResult {
    return addressed.updateState(c, state, updates);
}

/// The state's hash.
pub fn summarizeState(c: *freenet.Contract, state: []const u8) ![]const u8 {
    return addressed.summarizeState(c, state);
}

/// Nothing for an in-sync peer, otherwise the whole state.
pub fn getStateDelta(c: *freenet.Contract, state: []const u8, summary: []const u8) ![]const u8 {
    return addressed.getStateDelta(c, state, summary);
}

// ---- encryption (reference implementation; the browser uses WebCrypto) ----

const Hkdf = std.crypto.kdf.hkdf.HkdfSha256;
const Aes = std.crypto.aead.aes_gcm.Aes256Gcm;

/// The AES-256-GCM key and the key commitment derived from a secret.
pub const Keys = struct { enc: [32]u8, commit: [32]u8 };

/// HKDF-SHA256 (empty salt) of the link's secret.
pub fn deriveKeys(secret: [32]u8) Keys {
    const prk = Hkdf.extract("", &secret);
    var keys: Keys = undefined;
    Hkdf.expand(&keys.enc, "pixie-sealed v1 key", prk);
    Hkdf.expand(&keys.commit, "pixie-sealed v1 commit", prk);
    return keys;
}

/// Builds `image.sealed` for an image.
pub fn seal(gpa: std.mem.Allocator, secret: [32]u8, nonce: [12]u8, inner_json: []const u8, image: []const u8) ![]u8 {
    const keys = deriveKeys(secret);
    const plain_len: usize = @intCast(padme(4 + inner_json.len + image.len));
    const plain = try gpa.alloc(u8, plain_len);
    @memset(plain, 0);
    std.mem.writeInt(u32, plain[0..4], @intCast(inner_json.len), .big);
    @memcpy(plain[4..][0..inner_json.len], inner_json);
    @memcpy(plain[4 + inner_json.len ..][0..image.len], image);

    const out = try gpa.alloc(u8, header_len + plain_len + tag_len);
    @memcpy(out[0..magic.len], magic);
    @memcpy(out[magic.len..][0..12], &nonce);
    @memcpy(out[magic.len + 12 ..][0..32], &keys.commit);
    var tag: [tag_len]u8 = undefined;
    Aes.encrypt(out[header_len..][0..plain_len], &tag, plain, out[0..header_len], nonce, keys.enc);
    @memcpy(out[header_len + plain_len ..], &tag);
    return out;
}

/// A decrypted image: its inner JSON, the image file's bytes and its caption (empty: none).
pub const Opened = struct { inner_json: []const u8, image: []const u8, caption: []const u8 };

/// Decrypts an `image.sealed` made by `seal`. Fails with `error.WrongSecret` if the
/// secret doesn't belong to this image, `error.InvalidImage` for anything
/// malformed (including an image that doesn't match its inner JSON's type).
pub fn open(gpa: std.mem.Allocator, secret: [32]u8, blob: []const u8) !Opened {
    const h = try parseSealed(blob);
    const keys = deriveKeys(secret);
    if (!std.crypto.timing_safe.eql([32]u8, keys.commit, h.commit)) return error.WrongSecret;
    const plain = try gpa.alloc(u8, h.sealed.len - tag_len);
    const tag = h.sealed[plain.len..][0..tag_len].*;
    Aes.decrypt(plain, h.sealed[0..plain.len], tag, blob[0..header_len], h.nonce, keys.enc) catch return error.WrongSecret;

    const inner_len = std.mem.readInt(u32, plain[0..4], .big);
    if (inner_len > plain.len - 4) return error.InvalidImage;
    const inner_json = plain[4..][0..inner_len];
    const Inner = struct { mime: []const u8, width: u32, height: u32, size: u64, caption: []const u8 = "" };
    const inner = std.json.parseFromSliceLeaky(Inner, gpa, inner_json, .{}) catch return error.InvalidImage;
    if (inner.width == 0 or inner.width > common.max_side or inner.height == 0 or inner.height > common.max_side) return error.InvalidImage;
    if (inner.size == 0 or inner.size > common.max_image) return error.InvalidImage;
    if (!common.isPlainText(inner.caption, common.max_caption)) return error.InvalidImage;
    // Only the one form `seal` and the page write, so no reader can see other values.
    if (!std.mem.eql(u8, try innerJson(gpa, inner.mime, inner.width, inner.height, inner.size, inner.caption), inner_json)) return error.InvalidImage;
    const rest = plain[4 + inner_len ..];
    if (inner.size > rest.len) return error.InvalidImage;
    const img = rest[0..@intCast(inner.size)];
    if (!common.hasMagic(inner.mime, img)) return error.InvalidImage;
    for (rest[img.len..]) |b| if (b != 0) return error.InvalidImage;
    return .{ .inner_json = inner_json, .image = img, .caption = inner.caption };
}

/// The inner JSON in its one form (the page's `JSON.stringify` of
/// `{mime, width, height, size}`, plus `caption` if there is one).
pub fn innerJson(gpa: std.mem.Allocator, mime: []const u8, width: u32, height: u32, size: u64, caption: []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(gpa, "{{\"mime\":\"{s}\",\"width\":{d},\"height\":{d},\"size\":{d}", .{ mime, width, height, size });
    if (caption.len > 0) {
        try out.appendSlice(gpa, ",\"caption\":");
        try common.appendJsonString(gpa, &out, caption);
    }
    try out.append(gpa, '}');
    return out.items;
}

// ---- tests ----------------------------------------------------------------

test {
    _ = archive;
}

const t = freenet.testing;
const testing = std.testing;

const vec_secret: [32]u8 = blk: {
    var s: [32]u8 = undefined;
    for (&s, 0..) |*b, i| b.* = @intCast(i);
    break :blk s;
};
const vec_nonce: [12]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const vec_inner = "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21}";
const vec_image = "\x89PNG\r\n\x1a\nrest of a png";
// Computed independently with Python's `cryptography` (OpenSSL) from the
// format description at the top of this file.
const vec_commit = "25b8b82c9874ce529d9c035fa56f83751c0264a72b5b9cda0b2ad3a848c18950";
const vec_sealed = "50585345414c7631000102030405060708090a0b25b8b82c9874ce529d9c035fa56f83751c0264a72b5b9cda0b2ad3a848c1895010d64ddb0a8b3331e9f108603fe115301289fd5c92cfa8c2775730f5a7417b0afe945b3801a318cb090b91d0d08ab1557f275e2f8ef06b1c88acf8d02600ed96a998762df0eb21b882b8789ab327c9ec58d1b0e03bf6559f7bd2dfab3960cca9";

fn hex(gpa: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const out = try gpa.alloc(u8, bytes.len * 2);
    const digits = "0123456789abcdef";
    for (bytes, 0..) |b, i| {
        out[2 * i] = digits[b >> 4];
        out[2 * i + 1] = digits[b & 15];
    }
    return out;
}

const viewer = pinned.page;
const File = archive.File;

fn sealedState(gpa: std.mem.Allocator, metadata: []const u8, files: []const File) ![]u8 {
    return freenet.webapp.buildState(gpa, metadata, try archive.pack(gpa, files));
}

/// The pinned viewer plus `blob` as image.sealed: what a valid encrypted image holds.
fn goodFiles(blob: []const u8) [2]File {
    return .{ .{ .name = "index.html", .data = viewer }, .{ .name = sealed_file, .data = blob } };
}

fn expectValidity(want: freenet.ValidateResult, state_bytes: []const u8) !void {
    const p = freenet.types.blake3(&.{state_bytes});
    try testing.expectEqual(want, (try t.validate(@This(), &p, state_bytes, .{})).ok);
}

test "the pinned hash is the hash of the pinned page" {
    try testing.expectEqualSlices(u8, &pinned.blake3, &freenet.types.blake3(&.{pinned.page}));
}

test "padme: buckets, idempotent, small overhead" {
    try testing.expectEqual(@as(u64, 80), padme(76));
    try testing.expectEqual(@as(u64, 104), padme(100));
    try testing.expectEqual(@as(u64, 1024), padme(1000));
    try testing.expectEqual(@as(u64, 5120), padme(5000));
    try testing.expectEqual(@as(u64, 303104), padme(300000));
    var len: u64 = 2;
    while (len < 5_000_000) : (len += 7919) {
        const p = padme(len);
        try testing.expect(p >= len and padme(p) == p);
        try testing.expect((p - len) * 8 <= len); // under 12.5%
    }
}

test "seal matches the independent reference vector" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings(vec_commit, try hex(a, &deriveKeys(vec_secret).commit));
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner, vec_image);
    try testing.expectEqualStrings(vec_sealed, try hex(a, blob));
}

test "open: round trip, wrong secret, tampering" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner, vec_image);
    const opened = try open(a, vec_secret, blob);
    try testing.expectEqualStrings(vec_inner, opened.inner_json);
    try testing.expectEqualStrings(vec_image, opened.image);

    var other = vec_secret;
    other[0] ^= 1;
    try testing.expectError(error.WrongSecret, open(a, other, blob));

    const flipped = try a.dupe(u8, blob);
    flipped[header_len + 3] ^= 1; // ciphertext
    try testing.expectError(error.WrongSecret, open(a, vec_secret, flipped));
    const bad_nonce = try a.dupe(u8, blob);
    bad_nonce[magic.len] ^= 1; // header is authenticated
    try testing.expectError(error.WrongSecret, open(a, vec_secret, bad_nonce));
}

test "open: only the canonical inner form, within the limits, zero padding" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad_inner = [_][]const u8{
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"x\":1}", // extra key
        "{\"width\":1,\"mime\":\"image/png\",\"height\":1,\"size\":21}", // another order
        "{\"mime\":\"image/png\", \"width\":1,\"height\":1,\"size\":21}", // a space
        "{\"mime\":\"image/png\",\"width\":0,\"height\":1,\"size\":21}",
        "{\"mime\":\"image/png\",\"width\":1,\"height\":16385,\"size\":21}",
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":2.1e1}",
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"caption\":\"\"}", // an empty caption is written without it
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"caption\":\"a\",\"size\":21}", // order
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"caption\":\"\\u0041\"}", // another spelling of "A"
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"caption\":\"a\\nb\"}", // a control character
        "{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"caption\":1}",
    };
    for (bad_inner) |inner| {
        try testing.expectError(error.InvalidImage, open(a, vec_secret, try seal(a, vec_secret, vec_nonce, inner, vec_image)));
    }
    // data hidden in the padding
    const with_extra = try std.mem.concat(a, u8, &.{ vec_image, "hidden" });
    try testing.expectError(error.InvalidImage, open(a, vec_secret, try seal(a, vec_secret, vec_nonce, vec_inner, with_extra)));
}

test "open: captions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caption = "<b>\"Sea\"</b> \\ · ☀️ שלום";
    const inner = try innerJson(a, "image/png", 1, 1, vec_image.len, caption);
    try testing.expectEqualStrings("{\"mime\":\"image/png\",\"width\":1,\"height\":1,\"size\":21,\"caption\":\"<b>\\\"Sea\\\"</b> \\\\ · ☀️ שלום\"}", inner);
    const opened = try open(a, vec_secret, try seal(a, vec_secret, vec_nonce, inner, vec_image));
    try testing.expectEqualStrings(caption, opened.caption);
    try testing.expectEqualStrings(vec_image, opened.image);
    // without one: the old form, unchanged
    try testing.expectEqualStrings(vec_inner, try innerJson(a, "image/png", 1, 1, vec_image.len, ""));
    try testing.expectEqualStrings("", (try open(a, vec_secret, try seal(a, vec_secret, vec_nonce, vec_inner, vec_image))).caption);
    // the longest, and one byte more
    const longest: [common.max_caption]u8 = @splat('"');
    _ = try open(a, vec_secret, try seal(a, vec_secret, vec_nonce, try innerJson(a, "image/png", 1, 1, vec_image.len, &longest), vec_image));
    const too_long: [common.max_caption + 1]u8 = @splat('x');
    try testing.expectError(error.InvalidImage, open(a, vec_secret, try seal(a, vec_secret, vec_nonce, try innerJson(a, "image/png", 1, 1, vec_image.len, &too_long), vec_image)));
}

test "a well-formed encrypted image is valid" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner, vec_image);
    try expectValidity(.valid, try sealedState(a, "", &goodFiles(blob)));
}

test "invalid encrypted images" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blob = try seal(a, vec_secret, vec_nonce, vec_inner, vec_image);
    const page_file: File = .{ .name = "index.html", .data = viewer };
    const blob_file: File = .{ .name = sealed_file, .data = blob };

    // no metadata (the gateway caps it at 1 kB; the sealed image lives in the archive)
    try expectValidity(.invalid, try sealedState(a, "x", &goodFiles(blob)));

    // archive: exactly the viewer and image.sealed
    try expectValidity(.invalid, try sealedState(a, "", &.{page_file}));
    try expectValidity(.invalid, try sealedState(a, "", &.{blob_file}));
    try expectValidity(.invalid, try sealedState(a, "", &.{ page_file, blob_file, .{ .name = "image.png", .data = vec_image } }));
    try expectValidity(.invalid, try sealedState(a, "", &.{ page_file, .{ .name = "image.png", .data = blob } }));

    // the viewer must be the pinned one, byte for byte
    try expectValidity(.invalid, try sealedState(a, "", &.{ .{ .name = "index.html", .data = "<script>track()</script>" }, blob_file }));
    const almost = try a.dupe(u8, viewer);
    almost[almost.len - 2] ^= 1;
    try expectValidity(.invalid, try sealedState(a, "", &.{ .{ .name = "index.html", .data = almost }, blob_file }));

    // the sealed image: header and padding
    const wrong_magic = try a.dupe(u8, blob);
    wrong_magic[0] = 'X';
    try expectValidity(.invalid, try sealedState(a, "", &goodFiles(wrong_magic)));
    try expectValidity(.invalid, try sealedState(a, "", &goodFiles(blob[0 .. blob.len - 1]))); // 79 isn't a Padmé length
    try expectValidity(.invalid, try sealedState(a, "", &goodFiles("PXSEALv1"))); // too short
    try expectValidity(.invalid, try sealedState(a, "", &goodFiles("")));

    // and the content address
    const s = try sealedState(a, "", &goodFiles(blob));
    const wrong = freenet.types.blake3(&.{"x"});
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &wrong, s, .{})).ok);
}

test "an encrypted image can never change" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try sealedState(a, "", &goodFiles(try seal(a, vec_secret, vec_nonce, vec_inner, vec_image)));
    const p = freenet.types.blake3(&.{s});
    try testing.expectEqualSlices(u8, s, (try t.update(@This(), &p, s, &.{.{ .state = s }})).ok.new_state);
    const replaced = try t.update(@This(), &p, s, &.{.{ .state = "other" }});
    try testing.expectEqualStrings("state does not match the contract's hash", replaced.err.invalid_update_with_info);
}
