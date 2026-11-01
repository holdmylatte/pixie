//! Reads the archive inside a web-app state (tar.xz), for the contracts'
//! checks. Strict: only regular files, no duplicate names.

const std = @import("std");

pub const File = struct { name: []const u8, data: []const u8 };

pub const Error = error{ InvalidArchive, OutOfMemory };

fn invalidUnlessOom(err: anyerror) Error {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidArchive;
}

/// The files in `archive`. `max_total` bounds the unpacked tar.
pub fn unpack(gpa: std.mem.Allocator, archive: []const u8, max_total: usize) Error![]const File {
    var in: std.Io.Reader = .fixed(archive);
    var dec = std.compress.xz.Decompress.init(&in, gpa, &.{}) catch |err| return invalidUnlessOom(err);
    defer dec.deinit();
    const tar_bytes = dec.reader.allocRemaining(gpa, .limited(max_total)) catch |err| return invalidUnlessOom(err);

    var tar_in: std.Io.Reader = .fixed(tar_bytes);
    var name_buf: [256]u8 = undefined;
    var link_buf: [256]u8 = undefined;
    var it: std.tar.Iterator = .init(&tar_in, .{ .file_name_buffer = &name_buf, .link_name_buffer = &link_buf });
    var files: std.ArrayList(File) = .empty;
    while (it.next() catch return error.InvalidArchive) |f| {
        if (f.kind != .file) return error.InvalidArchive;
        for (files.items) |seen| {
            if (std.mem.eql(u8, seen.name, f.name)) return error.InvalidArchive;
        }
        const name = try gpa.dupe(u8, f.name); // f.name points into name_buf
        var content: std.Io.Writer.Allocating = .init(gpa);
        it.streamRemaining(f, &content.writer) catch |err| return invalidUnlessOom(err);
        try files.append(gpa, .{ .name = name, .data = content.written() });
    }
    return files.items;
}

/// Whether `xz` stores its data in LZMA2 "uncompressed" chunks only, as
/// Pixie (and freenet-zig's `webapp.xzStore`) writes it. Such an archive can be
/// read without an LZMA decoder, which the encrypted viewer relies on. Checks
/// only the chunk structure of the first block; call it on an archive that
/// `unpack` accepted.
pub fn isStoredXz(xz: []const u8) bool {
    if (xz.len < 13) return false;
    var pos: usize = 12 + (@as(usize, xz[12]) + 1) * 4; // stream header, then the block header
    while (pos < xz.len) {
        switch (xz[pos]) {
            0x00 => return true, // end of the LZMA2 data
            0x01, 0x02 => { // uncompressed chunk: 2-byte size - 1, then the bytes
                if (xz.len - pos < 3) return false;
                const n = ((@as(usize, xz[pos + 1]) << 8) | xz[pos + 2]) + 1;
                pos += 3 + n;
            },
            else => return false, // an LZMA (compressed) chunk
        }
    }
    return false;
}

/// The file called `name`, if present.
pub fn find(files: []const File, name: []const u8) ?File {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

// ---- tests ----------------------------------------------------------------

const testing = std.testing;
const webapp = @import("freenet").webapp;

test "unpack returns the files in order" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const archive = try webapp.xzStore(a, try webapp.tar(a, &.{
        .{ .name = "index.html", .data = "<p>hi</p>" },
        .{ .name = "image.png", .data = "png bytes" },
    }));
    const files = try unpack(a, archive, 1 << 20);
    try testing.expectEqual(@as(usize, 2), files.len);
    try testing.expectEqualStrings("index.html", files[0].name);
    try testing.expectEqualStrings("png bytes", find(files, "image.png").?.data);
    try testing.expect(find(files, "nope") == null);
}

test "isStoredXz: what xzStore writes, not compressed chunks" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]usize{ 1, 65536, 65537, 200_000 }) |len| {
        const data = try a.alloc(u8, len);
        @memset(data, 'x');
        try testing.expect(isStoredXz(try webapp.xzStore(a, data)));
    }
    const xz = try webapp.xzStore(a, "hello");
    const compressed = try a.dupe(u8, xz);
    compressed[24] = 0xe0; // first chunk's control byte -> "LZMA chunk, reset everything"
    try testing.expect(!isStoredXz(compressed));
    try testing.expect(!isStoredXz(xz[0..20]));
    try testing.expect(!isStoredXz(""));
}

test "duplicates, junk and oversized archives are rejected" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dup = try webapp.xzStore(a, try webapp.tar(a, &.{
        .{ .name = "a", .data = "1" },
        .{ .name = "a", .data = "2" },
    }));
    try testing.expectError(error.InvalidArchive, unpack(a, dup, 1 << 20));
    try testing.expectError(error.InvalidArchive, unpack(a, "not xz at all", 1 << 20));
    const big = try webapp.xzStore(a, try webapp.tar(a, &.{.{ .name = "a", .data = &@as([4096]u8, @splat('x')) }}));
    try testing.expectError(error.InvalidArchive, unpack(a, big, 1024));
}
