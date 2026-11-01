//! pixie_image: the contract behind every Pixie image.
//!
//! One instance per image. Its state is a normal Freenet web app, so the node
//! serves it at `/v1/contract/web/<key>/` (the page) and
//! `/v1/contract/web/<key>/image.<ext>` (the raw image):
//!
//!     [u64 BE metadata length][metadata: JSON][u64 BE archive length][archive: tar.xz]
//!
//!     metadata  {"pixie":1,"file":"image.webp","mime":"image/webp","width":W,"height":H,"size":N}
//!     archive   exactly two files: index.html (the viewer) and `file` (N bytes),
//!               in the strict stored-xz/ustar form archive.zig accepts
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
//! Every change to this file (or to the library code it uses, or the Zig
//! version) changes the contract's code hash and therefore every new image
//! key. Old images keep working under the old code; just don't change it
//! casually.

const std = @import("std");
const freenet = @import("freenet");
const addressed = @import("addressed.zig");
const archive = @import("archive.zig");
const common = @import("common.zig");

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
pub const max_side = 16384;

/// The metadata JSON. All fields are required; unknown fields are rejected.
pub const Metadata = struct {
    pixie: u32,
    file: []const u8,
    mime: []const u8,
    width: u32,
    height: u32,
    size: u64,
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

    // archive: exactly index.html and the image, nothing else
    const files = archive.unpack(gpa, layout.archive, max_state) catch |err| return invalidUnlessOom(err);
    if (files.len != 2) return error.InvalidImage;
    const page = archive.find(files, "index.html") orelse return error.InvalidImage;
    const image = archive.find(files, meta.file) orelse return error.InvalidImage;
    if (page.data.len > max_page) return error.InvalidImage;
    if (image.data.len != meta.size) return error.InvalidImage;
    if (!common.hasMagic(meta.mime, image.data)) return error.InvalidImage;

    return .{ .metadata = meta, .page = page.data, .image = image.data };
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
const viewer = "<!doctype html><img src=\"image.webp\">";

fn metaJson(gpa: std.mem.Allocator, file: []const u8, mime: []const u8, size: usize) ![]const u8 {
    return gpa.print("{{\"pixie\":1,\"file\":\"{s}\",\"mime\":\"{s}\",\"width\":2,\"height\":3,\"size\":{d}}}", .{ file, mime, size });
}

fn makeState(gpa: std.mem.Allocator, metadata: []const u8, files: []const archive.File) ![]u8 {
    return freenet.webapp.buildState(gpa, metadata, try archive.pack(gpa, files));
}

/// A valid image state with the given parts.
fn imageState(gpa: std.mem.Allocator, file: []const u8, mime: []const u8, data: []const u8) ![]u8 {
    return makeState(gpa, try metaJson(gpa, file, mime, data.len), &.{
        .{ .name = "index.html", .data = viewer },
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
    try testing.expectEqualStrings(viewer, img.page);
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
        .{ .name = "index.html", .data = viewer },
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
    const page_file: archive.File = .{ .name = "index.html", .data = viewer };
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
        .{ .name = "index.html", .data = viewer },
        .{ .name = "image.webp", .data = fake_webp },
    }));
    // the same metadata at exactly max_metadata is fine
    try expectValidity(.valid, try makeState(a, long_meta[0..max_metadata], &.{
        .{ .name = "index.html", .data = viewer },
        .{ .name = "image.webp", .data = fake_webp },
    }));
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
