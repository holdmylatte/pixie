//! pixie_image: the contract behind every Pixie image.
//!
//! One instance per image. Its state is a normal Freenet web app, so the node
//! serves it at `/v1/contract/web/<key>/` (the page) and
//! `/v1/contract/web/<key>/image.<ext>` (the raw image):
//!
//!     [u64 BE metadata length][metadata: JSON][u64 BE archive length][archive: tar.xz]
//!
//!     metadata  {"pixie":1,"file":"image.webp","mime":"image/webp","width":W,"height":H,"size":N}
//!               plus, optionally, "caption":C (at most 280 bytes of UTF-8, no
//!               control characters; shown under the image and used as its alt text)
//!               and "reactions":false (the owner turned reactions off, PX-07)
//!     archive   exactly two files: index.html (the viewer) and `file` (N bytes),
//!               in the strict stored-xz/ustar form archive.zig accepts
//!     index.html  the public viewer (web/viewer.html, `public_viewer`) with this
//!               image's values filled in: byte for byte what `renderViewer` gives
//!
//! Like the library's web container it is content-addressed: parameters =
//! BLAKE3(state), so an image can never be changed or replaced. On top of
//! that it checks that the state really is a Pixie image (the archive holds
//! the image the metadata describes, with matching magic bytes, within the
//! size limits). Anything that finds a contract with this code can rely on
//! that, which is what lets other apps, such as River, show Pixie images
//! inline. Width and height are what the uploader measured; they are not
//! checked by decoding.
//!
//! The page is pinned too: anyone opening a pixie_image link runs the one
//! viewer built from web/viewer.html, never a page an uploader wrote (which
//! could pose as Pixie, phish for the upload list, or report who opened it).
//!
//! Every change to this file (or to the library code it uses, or the Zig
//! version) changes the contract's code hash and therefore every new image
//! key. Old images keep working under the old code; just don't change it
//! casually.

const std = @import("std");
const freenet = @import("freenet");
const addressed = @import("addressed.zig");
const archive = @import("archive.zig");
const common = @import("common.zig");
/// The public viewer template: `template` (generated at build time).
const public_viewer = @import("public_viewer");

comptime {
    freenet.exportContract(@This());
}

/// Largest image file (see common.zig).
pub const max_image = common.max_image;
/// Largest viewer page (see common.zig).
pub const max_page = common.max_page;
/// Largest metadata JSON. (The node's gateway refuses web-app metadata over 1 kB.)
pub const max_metadata = 1024;
/// Largest state: image + page + room for tar/xz framing and metadata.
pub const max_state = max_image + max_page + (64 << 10);
/// Largest width or height accepted in the metadata.
pub const max_side = common.max_side;
/// Longest caption, in bytes of UTF-8 (see common.zig).
pub const max_caption = common.max_caption;

/// The metadata JSON. All fields but `caption` are required; unknown fields are
/// rejected. Images from before captions have none, and still parse.
pub const Metadata = struct {
    pixie: u32,
    file: []const u8,
    mime: []const u8,
    width: u32,
    height: u32,
    size: u64,
    /// Empty: no caption.
    caption: []const u8 = "",
    /// Whether the page offers reactions (the uploader's "Reactions" switch).
    reactions: bool = true,
};

/// A parsed public image.
pub const Image = struct {
    metadata: Metadata,
    /// `index.html`
    page: []const u8,
    /// The image file's bytes.
    image: []const u8,
};

/// `InvalidImage` for anything malformed.
pub const Error = error{ InvalidImage, OutOfMemory };

fn invalidUnlessOom(err: anyerror) Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidImage;
}

/// Checks that `state` is a well-formed Pixie image and returns its parts.
/// Does not check the hash (that's `validateState`'s job).
pub fn parse(gpa: std.mem.Allocator, state: []const u8) Error!Image {
    if (state.len > max_state) return error.InvalidImage;
    const layout = freenet.webapp.parseState(state) catch return error.InvalidImage;

    // metadata
    if (layout.metadata.len == 0 or layout.metadata.len > max_metadata) return error.InvalidImage;
    const meta = std.json.parseFromSliceLeaky(Metadata, gpa, layout.metadata, .{}) catch |err| return invalidUnlessOom(err);
    if (meta.pixie != 1) return error.InvalidImage;
    const format = common.findFormat(meta.file) orelse return error.InvalidImage;
    if (!std.mem.eql(u8, meta.mime, format.mime)) return error.InvalidImage;
    if (meta.width == 0 or meta.width > max_side or meta.height == 0 or meta.height > max_side) return error.InvalidImage;
    if (meta.size == 0 or meta.size > max_image) return error.InvalidImage;
    if (!common.isPlainText(meta.caption, max_caption)) return error.InvalidImage;

    // archive: exactly index.html and the image, nothing else
    const files = archive.unpack(gpa, layout.archive, max_state) catch |err| return invalidUnlessOom(err);
    if (files.len != 2) return error.InvalidImage;
    const page = archive.find(files, "index.html") orelse return error.InvalidImage;
    const image = archive.find(files, meta.file) orelse return error.InvalidImage;
    if (page.data.len > max_page) return error.InvalidImage;
    if (image.data.len != meta.size) return error.InvalidImage;
    if (!common.hasMagic(meta.mime, image.data)) return error.InvalidImage;
    if (!std.mem.eql(u8, page.data, try renderViewer(gpa, meta))) return error.InvalidImage; // not the pinned viewer

    return .{ .metadata = meta, .page = page.data, .image = image.data };
}

/// The viewer page for an image: the pinned template with `{{file}}`,
/// `{{width}}`, `{{height}}`, `{{size}}`, `{{kind}}`, `{{caption}}`, `{{alt}}` and
/// `{{reactions}}` ("true" or "false") filled in from `meta`, exactly as the
/// uploader's `pixieFill` does it. The
/// caption is HTML-escaped (`common.htmlEscape`); `{{alt}}` is the caption, or
/// `common.default_alt` without one.
pub fn renderViewer(gpa: std.mem.Allocator, meta: Metadata) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest: []const u8 = public_viewer.template;
    while (std.mem.indexOf(u8, rest, "{{")) |start| {
        try out.appendSlice(gpa, rest[0..start]);
        const after = rest[start + 2 ..];
        const len = std.mem.indexOf(u8, after, "}}") orelse return error.InvalidImage;
        const name = after[0..len];
        const value = if (std.mem.eql(u8, name, "file"))
            meta.file
        else if (std.mem.eql(u8, name, "width"))
            try gpa.print("{d}", .{meta.width})
        else if (std.mem.eql(u8, name, "height"))
            try gpa.print("{d}", .{meta.height})
        else if (std.mem.eql(u8, name, "size"))
            try sizeText(gpa, meta.size)
        else if (std.mem.eql(u8, name, "kind"))
            try std.ascii.allocUpperString(gpa, meta.file["image.".len..])
        else if (std.mem.eql(u8, name, "caption"))
            try common.htmlEscape(gpa, meta.caption)
        else if (std.mem.eql(u8, name, "alt"))
            (if (meta.caption.len == 0) common.default_alt else try common.htmlEscape(gpa, meta.caption))
        else if (std.mem.eql(u8, name, "reactions"))
            (if (meta.reactions) "true" else "false")
        else
            return error.InvalidImage; // tools/gen_page.zig allows no others
        try out.appendSlice(gpa, value);
        rest = after[len + 2 ..];
    }
    try out.appendSlice(gpa, rest);
    return out.items;
}

/// A size as the uploader's `pixieSize` writes it: "N bytes", "N KB"
/// (`Math.round(n / 1024)`) or "N.N MB" (`(n / 2^20).toFixed(1)`). Both divide
/// exactly in binary, so these integer forms round the same way (halves up).
pub fn sizeText(gpa: std.mem.Allocator, n: u64) error{OutOfMemory}![]u8 {
    if (n < 1024) return gpa.print("{d} bytes", .{n});
    if (n < 1 << 20) return gpa.print("{d} KB", .{(n + 512) / 1024});
    const tenths = (n * 10 + (1 << 19)) >> 20;
    return gpa.print("{d}.{d} MB", .{ tenths / 10, tenths % 10 });
}

/// Valid only for the state the parameters hash to, and only if `parse` accepts it.
pub fn validateState(c: *freenet.Contract, state: []const u8, related: freenet.RelatedContracts) !freenet.ValidateResult {
    if (state.len > max_state) return .invalid; // before hashing megabytes
    switch (try addressed.validateState(c, state, related)) {
        .valid => {},
        else => return .invalid,
    }
    _ = parse(c.allocator, state) catch |err| switch (err) {
        error.InvalidImage => return .invalid,
        error.OutOfMemory => return error.OutOfMemory,
    };
    return .valid;
}

// An image never changes, so syncing is content-addressed (see addressed.zig):
// only the one hashed state is accepted, the summary is the hash, and a delta
// is empty or the whole state.

/// Accepts only the hashed state itself (see `addressed.updateState`).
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

// ---- tests ----------------------------------------------------------------

test {
    _ = archive;
    _ = common;
}

const t = freenet.testing;

test {
    _ = addressed; // run its tests too
}
const testing = std.testing;

/// The smallest thing that passes for a WebP file (24 bytes).
const fake_webp = "RIFF\x10\x00\x00\x00WEBPVP8 \x04\x00\x00\x00abcd";
const fake_png = "\x89PNG\r\n\x1a\n" ++ "rest of a png";
/// Same length as `fake_webp`, but a PNG signature.
const not_webp = "\x89PNG\r\n\x1a\n" ++ "0123456789abcdef";

fn metaJson(gpa: std.mem.Allocator, file: []const u8, mime: []const u8, size: usize) ![]const u8 {
    return gpa.print("{{\"pixie\":1,\"file\":\"{s}\",\"mime\":\"{s}\",\"width\":2,\"height\":3,\"size\":{d}}}", .{ file, mime, size });
}

fn makeState(gpa: std.mem.Allocator, metadata: []const u8, files: []const archive.File) ![]u8 {
    return freenet.webapp.buildState(gpa, metadata, try archive.pack(gpa, files));
}

/// The pinned viewer page for an image with metaJson's values.
fn viewerFor(gpa: std.mem.Allocator, file: []const u8, mime: []const u8, size: usize) ![]u8 {
    return renderViewer(gpa, .{ .pixie = 1, .file = file, .mime = mime, .width = 2, .height = 3, .size = size });
}

/// A valid image state with the given parts.
fn imageState(gpa: std.mem.Allocator, file: []const u8, mime: []const u8, data: []const u8) ![]u8 {
    return makeState(gpa, try metaJson(gpa, file, mime, data.len), &.{
        .{ .name = "index.html", .data = try viewerFor(gpa, file, mime, data.len) },
        .{ .name = file, .data = data },
    });
}

fn expectValidity(want: freenet.ValidateResult, state_bytes: []const u8) !void {
    const p = freenet.types.blake3(&.{state_bytes});
    try testing.expectEqual(want, (try t.validate(@This(), &p, state_bytes, .{})).ok);
}

test "a well-formed image is valid, and parse returns its parts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try imageState(a, "image.webp", "image/webp", fake_webp);
    try expectValidity(.valid, s);

    const img = try parse(a, s);
    try testing.expectEqualStrings("image.webp", img.metadata.file);
    try testing.expectEqual(@as(u32, 2), img.metadata.width);
    try testing.expectEqualStrings(try viewerFor(a, "image.webp", "image/webp", fake_webp.len), img.page);
    try testing.expectEqualSlices(u8, fake_webp, img.image);

    try expectValidity(.valid, try imageState(a, "image.png", "image/png", fake_png));
}

test "the parameters must be the state's hash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const s = try imageState(arena.allocator(), "image.webp", "image/webp", fake_webp);
    const wrong = freenet.types.blake3(&.{"something else"});
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &wrong, s, .{})).ok);
}

test "metadata must describe the image exactly" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files: []const archive.File = &.{
        .{ .name = "index.html", .data = try viewerFor(a, "image.webp", "image/webp", fake_webp.len) },
        .{ .name = "image.webp", .data = fake_webp },
    };
    const bad = [_][]const u8{
        "", // none
        "not json",
        try metaJson(a, "image.webp", "image/webp", fake_webp.len + 1), // wrong size
        try metaJson(a, "image.webp", "image/png", fake_webp.len), // mime doesn't fit the file name
        try metaJson(a, "image.bmp", "image/bmp", fake_webp.len), // unsupported format
        "{\"pixie\":2,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":24}",
        "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":0,\"height\":3,\"size\":24}",
        "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":99999,\"size\":24}",
        "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3}", // missing field
        "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":24,\"x\":1}", // unknown field
    };
    for (bad) |m| try expectValidity(.invalid, try makeState(a, m, files));
    // the same files with correct metadata are fine
    try expectValidity(.valid, try makeState(a, try metaJson(a, "image.webp", "image/webp", fake_webp.len), files));
}

test "the archive holds exactly the page and the image" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try metaJson(a, "image.webp", "image/webp", fake_webp.len);
    const page_file: archive.File = .{ .name = "index.html", .data = try viewerFor(a, "image.webp", "image/webp", fake_webp.len) };
    const image_file: archive.File = .{ .name = "image.webp", .data = fake_webp };
    const bad = [_][]const archive.File{
        &.{image_file}, // no page
        &.{page_file}, // no image
        &.{ page_file, image_file, .{ .name = "extra.js", .data = "alert(1)" } },
        &.{ page_file, image_file, image_file }, // duplicate
        &.{ page_file, .{ .name = "image.webp", .data = not_webp } }, // right size, not a WebP
    };
    for (bad) |files| try expectValidity(.invalid, try makeState(a, m, files));
}

test "garbage and oversized states are invalid" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectValidity(.invalid, "");
    try expectValidity(.invalid, "hello");
    // a web-app layout whose archive isn't xz
    try expectValidity(.invalid, try freenet.webapp.buildState(a, try metaJson(a, "image.webp", "image/webp", 24), "not xz"));
    // over the state limit: rejected before anything else
    const huge = try a.alloc(u8, max_state + 1);
    @memset(huge, 0);
    try expectValidity(.invalid, huge);
    // an image over max_image
    const big = try a.alloc(u8, max_image + 1);
    @memset(big, 0);
    @memcpy(big[0..fake_webp.len], fake_webp);
    try expectValidity(.invalid, try imageState(a, "image.webp", "image/webp", big));
    // a viewer page over max_page
    const long_page = try a.alloc(u8, max_page + 1);
    @memset(long_page, 'x');
    try expectValidity(.invalid, try makeState(a, try metaJson(a, "image.webp", "image/webp", fake_webp.len), &.{
        .{ .name = "index.html", .data = long_page },
        .{ .name = "image.webp", .data = fake_webp },
    }));
    // metadata over max_metadata (valid JSON, padded with spaces)
    const long_meta = try a.alloc(u8, max_metadata + 1);
    @memset(long_meta, ' ');
    const meta_json = try metaJson(a, "image.webp", "image/webp", fake_webp.len);
    @memcpy(long_meta[0..meta_json.len], meta_json);
    try expectValidity(.invalid, try makeState(a, long_meta, &.{
        .{ .name = "index.html", .data = try viewerFor(a, "image.webp", "image/webp", fake_webp.len) },
        .{ .name = "image.webp", .data = fake_webp },
    }));
    // the same metadata at exactly max_metadata is fine
    try expectValidity(.valid, try makeState(a, long_meta[0..max_metadata], &.{
        .{ .name = "index.html", .data = try viewerFor(a, "image.webp", "image/webp", fake_webp.len) },
        .{ .name = "image.webp", .data = fake_webp },
    }));
}

test "the page must be the pinned viewer with this image's values" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try metaJson(a, "image.webp", "image/webp", fake_webp.len);
    const page = try viewerFor(a, "image.webp", "image/webp", fake_webp.len);
    try testing.expect(std.mem.indexOf(u8, page, "{{") == null);
    try testing.expect(std.mem.indexOf(u8, page, "src=\"image.webp\" width=\"2\" height=\"3\"") != null);
    try testing.expect(std.mem.indexOf(u8, page, "<li>2 × 3</li><li>24 bytes</li><li class=\"kind\">WEBP</li>") != null);
    const image_file: archive.File = .{ .name = "image.webp", .data = fake_webp };
    const wrong = [_][]const u8{
        "<!doctype html><script>alert(1)</script>", // someone else's page
        try std.mem.concat(a, u8, &.{ page, "\n" }), // one byte more
        try viewerFor(a, "image.png", "image/png", fake_webp.len), // another image's values
        try viewerFor(a, "image.webp", "image/webp", fake_webp.len + 1),
    };
    for (wrong) |w| try expectValidity(.invalid, try makeState(a, m, &.{ .{ .name = "index.html", .data = w }, image_file }));
    try expectValidity(.valid, try makeState(a, m, &.{ .{ .name = "index.html", .data = page }, image_file }));
}

/// Metadata as the uploader writes it (JSON.stringify), with a caption.
fn captionMeta(gpa: std.mem.Allocator, caption: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(gpa, "{{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":{d},\"caption\":", .{fake_webp.len});
    try common.appendJsonString(gpa, &out, caption);
    try out.append(gpa, '}');
    return out.items;
}

/// A captioned image: `metadata` as given, the page rendered for `caption`.
fn captionState(gpa: std.mem.Allocator, metadata: []const u8, caption: []const u8) ![]u8 {
    const page = try renderViewer(gpa, .{ .pixie = 1, .file = "image.webp", .mime = "image/webp", .width = 2, .height = 3, .size = fake_webp.len, .caption = caption });
    return makeState(gpa, metadata, &.{ .{ .name = "index.html", .data = page }, .{ .name = "image.webp", .data = fake_webp } });
}

test "captions: shown as text, used as alt, checked" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // without one: the default alt, an empty caption element
    const plain = try viewerFor(a, "image.webp", "image/webp", fake_webp.len);
    try testing.expect(std.mem.indexOf(u8, plain, "alt=\"" ++ common.default_alt ++ "\"") != null);

    const nasty = "<script>alert(\"hi\")</script> & 'quotes' · ☀️ שלום עולם \\";
    const s = try captionState(a, try captionMeta(a, nasty), nasty);
    try expectValidity(.valid, s);
    const img = try parse(a, s);
    try testing.expectEqualStrings(nasty, img.metadata.caption);
    const escaped = "&lt;script&gt;alert(&quot;hi&quot;)&lt;/script&gt; &amp; 'quotes' · ☀️ שלום עולם \\";
    try testing.expect(std.mem.indexOf(u8, img.page, "alt=\"" ++ escaped ++ "\"") != null);
    try testing.expect(std.mem.indexOf(u8, img.page, ">" ++ escaped ++ "</") != null);
    try testing.expect(std.mem.indexOf(u8, img.page, "<script>alert") == null);

    // the longest caption, all quotes (the longest JSON): metadata still under the gateway's 1 kB
    const longest: [max_caption]u8 = @splat('"');
    const long_meta = try captionMeta(a, &longest);
    try testing.expect(long_meta.len < max_metadata);
    try expectValidity(.valid, try captionState(a, long_meta, &longest));
    // the longest in bytes of UTF-8: 70 four-byte emoji
    var emoji_list: std.ArrayList(u8) = .empty;
    for (0..max_caption / 4) |_| try emoji_list.appendSlice(a, "\u{1F600}");
    const emoji = emoji_list.items;
    try expectValidity(.valid, try captionState(a, try captionMeta(a, emoji), emoji));

    // too long, control characters, a page for another caption
    const too_long: [max_caption + 1]u8 = @splat('x');
    try expectValidity(.invalid, try captionState(a, try captionMeta(a, &too_long), &too_long));
    const emoji_x = try std.mem.concat(a, u8, &.{ emoji, "x" });
    try expectValidity(.invalid, try captionState(a, try captionMeta(a, emoji_x), emoji_x));
    for ([_][]const u8{ "a\\nb", "a\\tb", "a\\u007fb", "a\\u0000b" }) |escaped_control| {
        const m = try captionMeta(a, "a");
        const with_control = try std.mem.replaceOwned(u8, a, m, "\"caption\":\"a\"", try std.mem.concat(a, u8, &.{ "\"caption\":\"", escaped_control, "\"" }));
        const decoded = try std.json.parseFromSliceLeaky(Metadata, a, with_control, .{});
        try expectValidity(.invalid, try captionState(a, with_control, decoded.caption));
    }
    try expectValidity(.invalid, try captionState(a, try captionMeta(a, "one"), "two"));
    try expectValidity(.invalid, try captionState(a, try metaJson(a, "image.webp", "image/webp", fake_webp.len), "a caption")); // page has one, metadata doesn't
    try expectValidity(.invalid, try captionState(a, try captionMeta(a, "a caption"), "")); // and the other way round
    try expectValidity(.invalid, try captionState(a, "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":24,\"caption\":1}", ""));
}

test "reactions can be turned off, and the page says so" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const on = try viewerFor(a, "image.webp", "image/webp", fake_webp.len);
    try testing.expect(std.mem.indexOf(u8, on, "const REACTIONS_ON = true;") != null);
    const meta = "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":24,\"reactions\":false}";
    const off = try renderViewer(a, .{ .pixie = 1, .file = "image.webp", .mime = "image/webp", .width = 2, .height = 3, .size = fake_webp.len, .reactions = false });
    try testing.expect(std.mem.indexOf(u8, off, "const REACTIONS_ON = false;") != null);
    const image_file: archive.File = .{ .name = "image.webp", .data = fake_webp };
    try expectValidity(.valid, try makeState(a, meta, &.{ .{ .name = "index.html", .data = off }, image_file }));
    // the page must match the flag both ways
    try expectValidity(.invalid, try makeState(a, meta, &.{ .{ .name = "index.html", .data = on }, image_file }));
    try expectValidity(.invalid, try makeState(a, try metaJson(a, "image.webp", "image/webp", fake_webp.len), &.{ .{ .name = "index.html", .data = off }, image_file }));
    try expectValidity(.invalid, try makeState(a, "{\"pixie\":1,\"file\":\"image.webp\",\"mime\":\"image/webp\",\"width\":2,\"height\":3,\"size\":24,\"reactions\":0}", &.{ .{ .name = "index.html", .data = off }, image_file }));
}

test "sizes are written like the uploader's pixieSize" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // expected values from JavaScript (JavaScriptCore), for the same n
    const cases = [_]struct { u64, []const u8 }{
        .{ 1, "1 bytes" },          .{ 1023, "1023 bytes" },     .{ 1024, "1 KB" },
        .{ 1535, "1 KB" },          .{ 1536, "2 KB" },           .{ 1048063, "1023 KB" },
        .{ 1048064, "1024 KB" },    .{ 1048575, "1024 KB" },     .{ 1048576, "1.0 MB" },
        .{ 1101004, "1.0 MB" },     .{ 1101005, "1.1 MB" },      .{ 1572864, "1.5 MB" },
        .{ 4194304, "4.0 MB" },     .{ 4141875, "3.9 MB" },      .{ 4141876, "4.0 MB" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[1], try sizeText(a, c[0]));
}

test "an image can never change" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try imageState(a, "image.webp", "image/webp", fake_webp);
    const other = try imageState(a, "image.png", "image/png", fake_png);
    const p = freenet.types.blake3(&.{s});
    try testing.expectEqualSlices(u8, s, (try t.update(@This(), &p, s, &.{.{ .state = s }})).ok.new_state);
    const replaced = try t.update(@This(), &p, s, &.{.{ .state = other }});
    try testing.expectEqualStrings("state does not match the contract's hash", replaced.err.invalid_update_with_info);
}

test "sync: in-sync peers exchange nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const s = try imageState(arena.allocator(), "image.webp", "image/webp", fake_webp);
    const p = freenet.types.blake3(&.{s});
    const sum = (try t.summarize(@This(), &p, s)).ok;
    try testing.expectEqualSlices(u8, &p, sum);
    try testing.expectEqual(@as(usize, 0), (try t.delta(@This(), &p, s, sum)).ok.len);
    try testing.expectEqualSlices(u8, s, (try t.delta(@This(), &p, s, "stale")).ok);
}
