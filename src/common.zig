//! Limits and image formats shared by Pixie's contracts. (Kept out of the
//! contract files: importing one contract file from another would also pull
//! in its `exportContract`, giving the Wasm module two sets of exports.)

const std = @import("std");

/// Largest image file. The page's `PIXIE_MAX_IMAGE` must match.
pub const max_image = 4 << 20;
/// Largest viewer page (`index.html`; it inlines freenet.js, about 27 KB).
pub const max_page = 128 << 10;
/// Largest width or height of an image. The page's `MAX_SIDE` must match.
pub const max_side = 16384;

pub const Format = struct { file: []const u8, mime: []const u8 };

/// The image files a Pixie image may contain.
pub const formats = [_]Format{
    .{ .file = "image.webp", .mime = "image/webp" },
    .{ .file = "image.png", .mime = "image/png" },
    .{ .file = "image.jpg", .mime = "image/jpeg" },
    .{ .file = "image.gif", .mime = "image/gif" },
    .{ .file = "image.avif", .mime = "image/avif" },
};

pub fn findFormat(file: []const u8) ?Format {
    for (formats) |f| {
        if (std.mem.eql(u8, f.file, file)) return f;
    }
    return null;
}

/// Whether `data` starts like a file of type `mime`.
pub fn hasMagic(mime: []const u8, data: []const u8) bool {
    const eql = std.mem.eql;
    if (eql(u8, mime, "image/webp")) return data.len >= 12 and eql(u8, data[0..4], "RIFF") and eql(u8, data[8..12], "WEBP");
    if (eql(u8, mime, "image/png")) return std.mem.startsWith(u8, data, "\x89PNG\r\n\x1a\n");
    if (eql(u8, mime, "image/jpeg")) return std.mem.startsWith(u8, data, "\xff\xd8\xff");
    if (eql(u8, mime, "image/gif")) return std.mem.startsWith(u8, data, "GIF87a") or std.mem.startsWith(u8, data, "GIF89a");
    if (eql(u8, mime, "image/avif")) return data.len >= 12 and eql(u8, data[4..8], "ftyp") and
        (eql(u8, data[8..12], "avif") or eql(u8, data[8..12], "avis"));
    return false;
}

test "magic bytes" {
    const testing = std.testing;
    try testing.expect(hasMagic("image/webp", "RIFF\x10\x00\x00\x00WEBPVP8 "));
    try testing.expect(!hasMagic("image/webp", "\x89PNG\r\n\x1a\nxxxx"));
    try testing.expect(hasMagic("image/png", "\x89PNG\r\n\x1a\nxxxx"));
    try testing.expect(hasMagic("image/jpeg", "\xff\xd8\xff\xe0rest"));
    try testing.expect(hasMagic("image/gif", "GIF89a..."));
    try testing.expect(hasMagic("image/avif", "\x00\x00\x00\x1cftypavif"));
    try testing.expect(!hasMagic("image/avif", "\x00\x00\x00\x1cftypheic"));
    try testing.expect(!hasMagic("image/bmp", "BM"));
    try testing.expectEqualStrings("image/jpeg", findFormat("image.jpg").?.mime);
    try testing.expect(findFormat("image.bmp") == null);
}
