//! pixie-gen-page: builds the uploader page and the viewer pins from their
//! parts. Run by build.zig.
//!
//!   pixie-gen-page <index.html> <viewer.html> <sealed.html> <album.html> <freenet.js>
//!                  <build.zig.zon> <pixie_views.wasm> <pixie_reactions.wasm> <pixie_memory.wasm> <app_id.txt>
//!                  <out.html> <out_sealed.zig> <out_public.zig> <out_album.zig>
//!
//! Each image carries a viewer page, which the uploader writes into the
//! image's archive. The viewers need freenet.js, so:
//!
//! 1. in viewer.html, sealed.html and album.html, `<script src="pixie:freenet.js"></script>`
//!    is replaced with the inlined client;
//! 2. `{{views_code}}` in viewer.html becomes the pixie_views code hash (hex
//!    BLAKE3 of its Wasm), so the public viewer finds its counter, `{{reactions_code}}`
//!    the pixie_reactions code hash (its reactions, PX-07), `{{memory_wasm}}` and
//!    `{{memory_code}}` the pixie_memory delegate (base64 Wasm and code hash: the
//!    page registers it to remember views and reactions on the node), and
//!    `{{pixie_app}}` becomes Pixie's own id (base58, from freenet-zig's
//!    `addAppId`), so its "Share your own images" link and its logo go to the real
//!    Pixie. album.html (its items open through Pixie) and sealed.html get Pixie's
//!    id the same way, wherever `{{pixie_app}}` appears;
//! 3. the viewers go into index.html, in place of `<!-- pixie:templates -->`,
//!    as a JSON script block: `<script type="application/json" id="pixie-templates">`
//!    with `{"viewer", "sealed", "sealed_blake3", "views_code", "reactions_code",
//!    "album", "album_blake3"}`. `<`, `>` and `&` are escaped as \u003c etc., so nothing
//!    inside can end the block early;
//! 4. the `.version` from build.zig.zon goes into index.html in place of
//!    `<!-- pixie:version -->`, as it is (e.g. "1.0.0");
//! 5. `out_sealed.zig` gets the encrypted viewer's exact bytes and BLAKE3 hash.
//!    The pixie_sealed contract imports it as `sealed_viewer` and accepts only
//!    that page, so every encrypted link runs the same audited viewer;
//! 6. `out_public.zig` gets the public viewer template (with freenet.js and the
//!    views code hash in place). The pixie_image contract imports it as
//!    `public_viewer`, fills in the image's own values and accepts only that
//!    page, so every public link runs the same viewer too;
//! 7. `out_album.zig` gets the album page's exact bytes and BLAKE3 hash, for
//!    pixie_album (as `album_viewer`), like the encrypted viewer's.
//!
//! The uploader's own `<script src="freenet.js"></script>` is left alone for
//! freenet-pack.
//!
//! It also refuses inputs that would break a page later: a freenet.js that could
//! end or confuse an inline script block, an unknown `{{placeholder}}` in a
//! viewer once freenet.js is inlined (sealed.html and album.html may have none
//! left: they are pinned as they are), and viewers that won't fit the contracts'
//! page limit.

const std = @import("std");
const Io = std.Io;
const common = @import("common");

const client_tag = "<script src=\"pixie:freenet.js\"></script>";
const templates_marker = "<!-- pixie:templates -->";
const version_marker = "<!-- pixie:version -->";
const max_file = 16 * 1024 * 1024;
/// The `{{name}}` placeholders the uploader (pixieFill) and pixie_image
/// (`renderViewer`) fill in viewer.html, from the image's metadata.
const placeholders = [_][]const u8{ "file", "width", "height", "size", "kind", "caption", "alt", "reactions" };
/// Filled in here, at build time.
const views_code_marker = "{{views_code}}";
const reactions_code_marker = "{{reactions_code}}";
const memory_wasm_marker = "{{memory_wasm}}";
const memory_code_marker = "{{memory_code}}";
const app_marker = "{{pixie_app}}";
/// Room left in `common.max_page` for the filled-in placeholder values: the
/// caption twice (`{{caption}}`, `{{alt}}`), HTML-escaped (`&quot;` is 6 bytes),
/// and the short values.
const fill_room = 2 * 6 * common.max_caption + 1024;


pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 15) {
        std.debug.print("usage: pixie-gen-page <index.html> <viewer.html> <sealed.html> <album.html> <freenet.js> " ++
            "<build.zig.zon> <pixie_views.wasm> <pixie_reactions.wasm> <pixie_memory.wasm> <app_id.txt> <out.html> <out_sealed.zig> <out_public.zig> <out_album.zig>\n", .{});
        return error.InvalidArgs;
    }
    const cwd = Io.Dir.cwd();
    var inputs: [10][]u8 = undefined;
    for (&inputs, args[1..11]) |*data, path| {
        data.* = cwd.readFileAlloc(io, path, arena, .limited(max_file)) catch |err| {
            std.debug.print("pixie-gen-page: cannot read {s}: {t}\n", .{ path, err });
            return err;
        };
    }
    const out = generate(arena, .{
        .index = inputs[0],
        .viewer = inputs[1],
        .sealed = inputs[2],
        .album = inputs[3],
        .client = inputs[4],
        .zon = inputs[5],
        .views_wasm = inputs[6],
        .reactions_wasm = inputs[7],
        .memory_wasm = inputs[8],
        .app_id_file = inputs[9],
    }) catch |err| {
        std.debug.print("pixie-gen-page: {t}\n", .{err});
        return err;
    };
    try cwd.writeFile(io, .{ .sub_path = args[11], .data = out.index });
    try cwd.writeFile(io, .{ .sub_path = args[12], .data = out.pin });
    try cwd.writeFile(io, .{ .sub_path = args[13], .data = out.public });
    try cwd.writeFile(io, .{ .sub_path = args[14], .data = out.album });
}

pub const Error = error{
    MissingTemplatesMarker,
    MissingVersionMarker,
    MissingVersion,
    InvalidVersion,
    MissingClientTag,
    MissingViewsCode,
    MissingReactionsCode,
    MissingMemory,
    MissingAppLink,
    InvalidAppId,
    ClientContainsScriptEnd,
    ClientContainsCommentStart,
    UnknownPlaceholder,
    ViewerTooLarge,
    InvalidUtf8,
} || std.mem.Allocator.Error;

pub const Output = struct {
    /// The uploader page.
    index: []u8,
    /// Zig source: `pub const blake3: [32]u8` and `pub const page`.
    pin: []u8,
    /// Zig source: `pub const template` (the public viewer, placeholders left
    /// for the image's values).
    public: []u8,
    /// Zig source: `pub const blake3: [32]u8` and `pub const page` (the album page).
    album: []u8,
};

pub const Inputs = struct {
    index: []const u8,
    viewer: []const u8,
    sealed: []const u8,
    album: []const u8,
    client: []const u8,
    zon: []const u8,
    views_wasm: []const u8,
    reactions_wasm: []const u8,
    memory_wasm: []const u8,
    app_id_file: []const u8,
};

pub fn generate(gpa: std.mem.Allocator, in: Inputs) Error!Output {
    const index = in.index;
    const viewer = in.viewer;
    const sealed = in.sealed;
    const client = in.client;
    const zon = in.zon;
    const views_wasm = in.views_wasm;
    const app_id_file = in.app_id_file;
    if (std.mem.count(u8, index, templates_marker) != 1) return error.MissingTemplatesMarker;
    if (std.mem.count(u8, index, version_marker) != 1) return error.MissingVersionMarker;
    const version = try zonVersion(zon);
    if (containsScriptEnd(client)) return error.ClientContainsScriptEnd;
    // `<!--` inside a script block switches the HTML parser into its "escaped"
    // states, where a later `<script` changes where the block ends.
    if (std.mem.indexOf(u8, client, "<!--") != null) return error.ClientContainsCommentStart;
    const inline_client = try std.mem.concat(gpa, u8, &.{ "<script>\n", client, "\n</script>" });

    const views_code = std.fmt.bytesToHex(blake3(views_wasm), .lower); // freenet's code hash
    const viewer_inlined = try withClient(gpa, viewer, inline_client);
    if (std.mem.count(u8, viewer_inlined, views_code_marker) != 1) return error.MissingViewsCode;
    const with_counter = try std.mem.replaceOwned(u8, gpa, viewer_inlined, views_code_marker, &views_code);
    const reactions_code = std.fmt.bytesToHex(blake3(in.reactions_wasm), .lower);
    if (std.mem.count(u8, with_counter, reactions_code_marker) != 1) return error.MissingReactionsCode;
    const with_reactions = try std.mem.replaceOwned(u8, gpa, with_counter, reactions_code_marker, &reactions_code);
    // The memory delegate: its Wasm (base64, so the page can register it) and code hash.
    if (std.mem.count(u8, with_reactions, memory_wasm_marker) != 1 or std.mem.count(u8, with_reactions, memory_code_marker) != 1) return error.MissingMemory;
    const memory_b64 = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(in.memory_wasm.len));
    _ = std.base64.standard.Encoder.encode(memory_b64, in.memory_wasm);
    const memory_code = std.fmt.bytesToHex(blake3(in.memory_wasm), .lower);
    const with_memory = try std.mem.replaceOwned(u8, gpa, with_reactions, memory_wasm_marker, memory_b64);
    const with_views = try std.mem.replaceOwned(u8, gpa, with_memory, memory_code_marker, &memory_code);
    const app_id = try appId(app_id_file);
    // Pixie's id, in every link to Pixie (the "Share your own images" link at least,
    // and the logo); the encrypted viewer's links to Pixie are optional.
    if (std.mem.count(u8, with_views, app_marker) == 0) return error.MissingAppLink;
    const viewer_page = try std.mem.replaceOwned(u8, gpa, with_views, app_marker, app_id);
    const sealed_page = try std.mem.replaceOwned(u8, gpa, try withClient(gpa, sealed, inline_client), app_marker, app_id);
    const album_inlined = try withClient(gpa, in.album, inline_client);
    if (std.mem.count(u8, album_inlined, app_marker) == 0) return error.MissingAppLink;
    const album_page = try std.mem.replaceOwned(u8, gpa, album_inlined, app_marker, app_id);
    // Checked after inlining, so a `{{` inside freenet.js is caught too.
    try checkPlaceholders(viewer_page, &placeholders);
    try checkPlaceholders(sealed_page, &.{});
    try checkPlaceholders(album_page, &.{});
    // The browser gets the page back from JSON as a string and re-encodes it
    // as UTF-8; that only reproduces these exact bytes (and the pinned hash)
    // if they are valid UTF-8.
    if (!isUtf8(viewer_page) or !isUtf8(sealed_page) or !isUtf8(album_page)) return error.InvalidUtf8;
    if (viewer_page.len > common.max_page - fill_room) return error.ViewerTooLarge;
    if (sealed_page.len > common.max_page or album_page.len > common.max_page) return error.ViewerTooLarge;
    const hash = blake3(sealed_page);
    const album_hash = blake3(album_page);

    var json: std.ArrayList(u8) = .empty;
    try json.appendSlice(gpa, "<script type=\"application/json\" id=\"pixie-templates\">{\"viewer\":");
    try appendJsonString(gpa, &json, viewer_page);
    try json.appendSlice(gpa, ",\"sealed\":");
    try appendJsonString(gpa, &json, sealed_page);
    try json.appendSlice(gpa, ",\"sealed_blake3\":\"");
    try appendHex(gpa, &json, &hash);
    try json.appendSlice(gpa, "\",\"views_code\":\"");
    try json.appendSlice(gpa, &views_code);
    try json.appendSlice(gpa, "\",\"reactions_code\":\"");
    try json.appendSlice(gpa, &reactions_code);
    try json.appendSlice(gpa, "\",\"album\":");
    try appendJsonString(gpa, &json, album_page);
    try json.appendSlice(gpa, ",\"album_blake3\":\"");
    try appendHex(gpa, &json, &album_hash);
    try json.appendSlice(gpa, "\"}</script>");

    const pin = try pinSource(gpa,
        \\//! Generated by tools/gen_page.zig from web/sealed.html (with freenet.js
        \\//! inlined). Do not edit. pixie_sealed accepts only this viewer page.
        \\
    , "/// The viewer page every encrypted image carries, byte for byte.\n", hash, sealed_page);
    const album_pin = try pinSource(gpa,
        \\//! Generated by tools/gen_page.zig from web/album.html (with freenet.js
        \\//! inlined and Pixie's id filled in). Do not edit. pixie_album accepts only
        \\//! this album page.
        \\
    , "/// The page every album carries, byte for byte.\n", album_hash, album_page);

    var public: std.ArrayList(u8) = .empty;
    try public.appendSlice(gpa,
        \\//! Generated by tools/gen_page.zig from web/viewer.html (with freenet.js
        \\//! inlined and the pixie_views and pixie_reactions code hashes and Pixie's id
        \\//! filled in). Do not edit.
        \\//! pixie_image fills in {{file}}, {{width}}, {{height}}, {{size}}, {{kind}},
        \\//! {{caption}}, {{alt}} and {{reactions}}
        \\//! from an image's metadata and accepts only the page that gives.
        \\
        \\/// The public viewer template.
        \\pub const template = 
    );
    try appendZigString(gpa, &public, viewer_page);
    try public.appendSlice(gpa, ";\n");

    const with_templates = try std.mem.replaceOwned(u8, gpa, index, templates_marker, json.items);
    return .{
        .index = try std.mem.replaceOwned(u8, gpa, with_templates, version_marker, version),
        .pin = pin,
        .public = public.items,
        .album = album_pin,
    };
}

/// A pinned page as Zig source: `header`, the hash as `blake3`, `page_doc`, the
/// bytes as `page`.
fn pinSource(gpa: std.mem.Allocator, header: []const u8, page_doc: []const u8, hash: [32]u8, page: []const u8) Error![]u8 {
    var pin: std.ArrayList(u8) = .empty;
    try pin.appendSlice(gpa, header);
    try pin.appendSlice(gpa, "\n/// BLAKE3 of `page`.\npub const blake3 = [32]u8{");
    for (hash, 0..) |b, i| {
        try pin.appendSlice(gpa, if (i == 0) " 0x" else ", 0x");
        try appendHex(gpa, &pin, &.{b});
    }
    try pin.appendSlice(gpa, " };\n\n");
    try pin.appendSlice(gpa, page_doc);
    try pin.appendSlice(gpa, "pub const page = ");
    try appendZigString(gpa, &pin, page);
    try pin.appendSlice(gpa, ";\n");
    return pin.items;
}

/// The `.version = "..."` string of a build.zig.zon. Only the characters of a
/// semantic version are allowed, so it can go into HTML as it is.
fn zonVersion(zon: []const u8) Error![]const u8 {
    const key = ".version = \"";
    const start = (std.mem.indexOf(u8, zon, key) orelse return error.MissingVersion) + key.len;
    const len = std.mem.indexOfScalar(u8, zon[start..], '"') orelse return error.MissingVersion;
    const version = zon[start..][0..len];
    if (version.len == 0) return error.InvalidVersion;
    for (version) |c| switch (c) {
        '0'...'9', 'a'...'z', 'A'...'Z', '.', '-', '+' => {},
        else => return error.InvalidVersion,
    };
    return version;
}

/// Pixie's id from `addAppId`'s file: a base58 contract id (32 bytes as 32 to
/// 44 characters), so it can go into the link as it is.
fn appId(file: []const u8) Error![]const u8 {
    const id = std.mem.trim(u8, file, " \t\r\n");
    if (id.len < 32 or id.len > 44) return error.InvalidAppId;
    for (id) |c| switch (c) {
        '1'...'9', 'A'...'H', 'J'...'N', 'P'...'Z', 'a'...'k', 'm'...'z' => {},
        else => return error.InvalidAppId,
    };
    return id;
}

/// Every `{{name}}` in `page` must be one of `allowed`.
fn checkPlaceholders(page: []const u8, allowed: []const []const u8) Error!void {
    var rest = page;
    while (std.mem.indexOf(u8, rest, "{{")) |start| {
        const after = rest[start + 2 ..];
        const len = std.mem.indexOf(u8, after, "}}") orelse return error.UnknownPlaceholder;
        const name = after[0..len];
        for (allowed) |a| {
            if (std.mem.eql(u8, a, name)) break;
        } else return error.UnknownPlaceholder;
        rest = after[len + 2 ..];
    }
}

fn withClient(gpa: std.mem.Allocator, page: []const u8, inline_client: []const u8) Error![]u8 {
    if (std.mem.count(u8, page, client_tag) != 1) return error.MissingClientTag;
    return std.mem.replaceOwned(u8, gpa, page, client_tag, inline_client);
}

/// Whether `s` contains `</script`, in any letter case (as an HTML parser matches it).
fn containsScriptEnd(s: []const u8) bool {
    const needle = "</script";
    if (s.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= s.len) : (i += 1) {
        var j: usize = 0;
        while (j < needle.len) : (j += 1) {
            const c = s[i + j];
            const lower = if (c >= 'A' and c <= 'Z') c + ('a' - 'A') else c;
            if (lower != needle[j]) break;
        }
        if (j == needle.len) return true;
    }
    return false;
}

/// Strict UTF-8 check: no overlong forms, no surrogates, nothing above U+10FFFF.
fn isUtf8(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        const n: usize = switch (c) {
            0x00...0x7f => 1,
            0xc2...0xdf => 2,
            0xe0...0xef => 3,
            0xf0...0xf4 => 4,
            else => return false,
        };
        if (n > s.len - i) return false;
        for (s[i + 1 .. i + n]) |cont| {
            if ((cont & 0xc0) != 0x80) return false;
        }
        if (n >= 3) {
            const c1 = s[i + 1];
            const overlong = (c == 0xe0 and c1 < 0xa0) or (c == 0xf0 and c1 < 0x90);
            const out_of_range = (c == 0xed and c1 > 0x9f) or (c == 0xf4 and c1 > 0x8f); // surrogates, > U+10FFFF
            if (overlong or out_of_range) return false;
        }
        i += n;
    }
    return true;
}

/// BLAKE3, the same way freenet-zig's types.zig computes it.
fn blake3(data: []const u8) [32]u8 {
    var h = std.crypto.hash.Blake3.init(.{});
    h.update(data);
    var out: [32]u8 = undefined;
    h.final(&out);
    return out;
}

const hex_digits = "0123456789abcdef";

fn appendHex(gpa: std.mem.Allocator, out: *std.ArrayList(u8), bytes: []const u8) std.mem.Allocator.Error!void {
    for (bytes) |b| try out.appendSlice(gpa, &.{ hex_digits[b >> 4], hex_digits[b & 15] });
}

/// A JSON string literal that is also safe inside an HTML <script> block.
fn appendJsonString(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) std.mem.Allocator.Error!void {
    try out.append(gpa, '"');
    for (s) |c| switch (c) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        '\r' => try out.appendSlice(gpa, "\\r"),
        '\t' => try out.appendSlice(gpa, "\\t"),
        '<', '>', '&', 0...8, 11, 12, 14...0x1f, 0x7f => {
            try out.appendSlice(gpa, &.{ '\\', 'u', '0', '0', hex_digits[c >> 4], hex_digits[c & 15] });
        },
        else => try out.append(gpa, c),
    };
    try out.append(gpa, '"');
}

/// A Zig string literal with exactly these bytes (anything outside printable
/// ASCII as \xNN).
fn appendZigString(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) std.mem.Allocator.Error!void {
    try out.append(gpa, '"');
    for (s) |c| switch (c) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        0x20...0x21, 0x23...0x5b, 0x5d...0x7e => try out.append(gpa, c),
        else => try out.appendSlice(gpa, &.{ '\\', 'x', hex_digits[c >> 4], hex_digits[c & 15] }),
    };
    try out.append(gpa, '"');
}

// ---- tests ----------------------------------------------------------------

const testing = std.testing;

test "json strings are safe inside a script block" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(u8) = .empty;
    try appendJsonString(arena.allocator(), &out, "<script>\"a\\b\"</script>\n\t&\x01é");
    try testing.expectEqualStrings("\"\\u003cscript\\u003e\\\"a\\\\b\\\"\\u003c/script\\u003e\\n\\t\\u0026\\u0001é\"", out.items);
}

test "script-end and UTF-8 checks" {
    try testing.expect(containsScriptEnd("x</script>"));
    try testing.expect(containsScriptEnd("x</ScRiPt"));
    try testing.expect(!containsScriptEnd("x<script></scrip"));
    try testing.expect(!containsScriptEnd(""));
    try testing.expect(isUtf8("plain ascii"));
    try testing.expect(isUtf8("Decrypting… 2048 × 1365 · ✦ 😀"));
    try testing.expect(!isUtf8("\xff"));
    try testing.expect(!isUtf8("\xc3")); // truncated
    try testing.expect(!isUtf8("\xc0\xaf")); // overlong
    try testing.expect(!isUtf8("\xed\xa0\x80")); // surrogate
    try testing.expect(!isUtf8("\xf4\x90\x80\x80")); // above U+10FFFF
}

test "zig strings reproduce the bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(u8) = .empty;
    try appendZigString(arena.allocator(), &out, "a\"b\\c\nd\té\x00");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\x09\\xc3\\xa9\\x00\"", out.items);
}

test "version from build.zig.zon" {
    try testing.expectEqualStrings("1.0.0", try zonVersion(".{\n    .name = .pixie,\n    .version = \"1.0.0\",\n}"));
    try testing.expectError(error.MissingVersion, zonVersion(".{ .name = .pixie }"));
    try testing.expectError(error.InvalidVersion, zonVersion(".{ .version = \"<b>\" }"));
}

test "generate inlines the client and the templates, and pins the encrypted viewer" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const index = "<body><!-- pixie:version --><!-- pixie:templates --><script src=\"freenet.js\"></script></body>";
    const zon = ".{ .version = \"1.0.0\" }";
    const viewer = "<p>{{file}}</p><i>{{views_code}}</i><b>{{reactions_code}}{{memory_wasm}}{{memory_code}}</b><a href=\"/{{pixie_app}}/\"></a>" ++ client_tag;
    const sealed = "<p>secret</p>" ++ client_tag;
    const wasm = "\x00asm fake";
    const rwasm = "\x00asm reactions";
    const mwasm = "\x00asm memory";
    const app = "11111111111111111111111111111111\n"; // 32 zero bytes, with addAppId's file ending
    const album = "<a href=\"/{{pixie_app}}/\">album</a>" ++ client_tag;
    const out = try generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "var x = 1;", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album });
    const views_hex = std.fmt.bytesToHex(blake3(wasm), .lower);
    const reactions_hex = std.fmt.bytesToHex(blake3(rwasm), .lower);
    const memory_hex = std.fmt.bytesToHex(blake3(mwasm), .lower);

    const sealed_page = "<p>secret</p><script>\nvar x = 1;\n</script>";
    const hash = blake3(sealed_page);
    const hash_hex = std.fmt.bytesToHex(hash, .lower);
    const album_page = "<a href=\"/11111111111111111111111111111111/\">album</a><script>\nvar x = 1;\n</script>";
    const album_hex = std.fmt.bytesToHex(blake3(album_page), .lower);
    const expected = try std.mem.concat(a, u8, &.{
        "<body>1.0.0<script type=\"application/json\" id=\"pixie-templates\">{\"viewer\":\"\\u003cp\\u003e{{file}}\\u003c/p\\u003e\\u003ci\\u003e",
        &views_hex,
        "\\u003c/i\\u003e\\u003cb\\u003e",
        &reactions_hex,
        "AGFzbSBtZW1vcnk=",
        &memory_hex,
        "\\u003c/b\\u003e\\u003ca href=\\\"/11111111111111111111111111111111/\\\"\\u003e\\u003c/a\\u003e\\u003cscript\\u003e\\nvar x = 1;\\n\\u003c/script\\u003e\"," ++
            "\"sealed\":\"\\u003cp\\u003esecret\\u003c/p\\u003e\\u003cscript\\u003e\\nvar x = 1;\\n\\u003c/script\\u003e\"," ++
            "\"sealed_blake3\":\"",
        &hash_hex,
        "\",\"views_code\":\"",
        &views_hex,
        "\",\"reactions_code\":\"",
        &reactions_hex,
        "\",\"album\":\"\\u003ca href=\\\"/11111111111111111111111111111111/\\\"\\u003ealbum\\u003c/a\\u003e\\u003cscript\\u003e\\nvar x = 1;\\n\\u003c/script\\u003e\",\"album_blake3\":\"",
        &album_hex,
        "\"}</script><script src=\"freenet.js\"></script></body>",
    });
    try testing.expectEqualStrings(expected, out.index);
    try testing.expect(std.mem.indexOf(u8, out.pin, "pub const page = \"<p>secret</p><script>\\nvar x = 1;\\n</script>\";") != null);
    try testing.expect(std.mem.indexOf(u8, out.pin, "pub const blake3 = [32]u8{ 0x") != null);
    try testing.expect(std.mem.startsWith(u8, out.pin, "//! Generated by tools/gen_page.zig from web/sealed.html (with freenet.js\n//! inlined). Do not edit. pixie_sealed accepts only this viewer page.\n\n/// BLAKE3 of `page`.\npub const blake3 = [32]u8{ 0x"));
    try testing.expect(std.mem.endsWith(u8, out.pin, " };\n\n/// The viewer page every encrypted image carries, byte for byte.\npub const page = \"<p>secret</p><script>\\nvar x = 1;\\n</script>\";\n"));
    try testing.expect(std.mem.indexOf(u8, out.album, "pub const page = \"<a href=\\\"/11111111111111111111111111111111/\\\">album</a><script>\\nvar x = 1;\\n</script>\";") != null);
    try testing.expect(std.mem.indexOf(u8, out.album, "pixie_album accepts only") != null);
    const public_line = try std.mem.concat(a, u8, &.{ "pub const template = \"<p>{{file}}</p><i>", &views_hex, "</i><b>", &reactions_hex, "AGFzbSBtZW1vcnk=", &memory_hex, "</b><a href=\\\"/11111111111111111111111111111111/\\\"></a><script>\\nvar x = 1;\\n</script>\";" });
    try testing.expect(std.mem.indexOf(u8, out.public, public_line) != null);

    try testing.expectError(error.MissingTemplatesMarker, generate(a, .{ .index = "<body><!-- pixie:version --></body>", .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingVersionMarker, generate(a, .{ .index = "<body><!-- pixie:templates --></body>", .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingVersion, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = ".{}", .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingClientTag, generate(a, .{ .index = index, .viewer = "<p>no tag</p>", .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.ClientContainsScriptEnd, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "x = '</SCRIPT>'", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.InvalidUtf8, generate(a, .{ .index = index, .viewer = viewer, .sealed = "\xff" ++ client_tag, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.ClientContainsCommentStart, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "x = '<!--'", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.UnknownPlaceholder, generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{memory_wasm}}{{memory_code}}{{pixie_app}}{{nope}}" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.UnknownPlaceholder, generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{memory_wasm}}{{memory_code}}{{pixie_app}}{{file" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.UnknownPlaceholder, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "x = '{{back}}'", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album })); // in freenet.js
    try testing.expectError(error.MissingViewsCode, generate(a, .{ .index = index, .viewer = "<p>{{file}}</p>" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingMemory, generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{memory_code}}<a href=\"/{{pixie_app}}/\"></a>" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingReactionsCode, generate(a, .{ .index = index, .viewer = "{{views_code}}<a href=\"/{{pixie_app}}/\"></a>" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingReactionsCode, generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{reactions_code}}{{memory_wasm}}{{memory_code}}{{pixie_app}}" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.MissingAppLink, generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{memory_wasm}}{{memory_code}}" ++ client_tag, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    try testing.expectError(error.InvalidAppId, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = "short", .album = album }));
    try testing.expectError(error.InvalidAppId, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = "0OIl0OIl0OIl0OIl0OIl0OIl0OIl0OIl", .album = album }));
    try testing.expectError(error.InvalidAppId, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = "\"><script>x</script>11111111111111111111", .album = album }));
    try testing.expectError(error.MissingAppLink, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = "<p>no link</p>" ++ client_tag }));
    // Pixie's id wherever it appears (a logo and a "Share your own images" link)
    const twice = try generate(a, .{ .index = index, .viewer = "{{views_code}}{{reactions_code}}{{memory_wasm}}{{memory_code}}<a href=\"/{{pixie_app}}/\">logo</a>{{pixie_app}}" ++ client_tag, .sealed = "<a href=\"/{{pixie_app}}/\">Pixie</a>" ++ client_tag, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = "{{pixie_app}}{{pixie_app}}" ++ client_tag });
    try testing.expect(std.mem.indexOf(u8, twice.album, "{{") == null and std.mem.count(u8, twice.album, "11111111111111111111111111111111") == 2);
    try testing.expect(std.mem.indexOf(u8, twice.public, "logo</a>11111111111111111111111111111111") != null);
    try testing.expect(std.mem.indexOf(u8, twice.pin, "<a href=\\\"/11111111111111111111111111111111/\\\">Pixie</a>") != null);
    try testing.expectError(error.UnknownPlaceholder, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = "{{pixie_app}}{{file}}" ++ client_tag }));
    try testing.expectError(error.MissingClientTag, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = "{{pixie_app}}" }));
    try testing.expectError(error.UnknownPlaceholder, generate(a, .{ .index = index, .viewer = viewer, .sealed = "{{file}}" ++ client_tag, .client = "", .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
    const big = try a.alloc(u8, common.max_page);
    @memset(big, 'x');
    try testing.expectError(error.ViewerTooLarge, generate(a, .{ .index = index, .viewer = viewer, .sealed = sealed, .client = big, .zon = zon, .views_wasm = wasm, .reactions_wasm = rwasm, .memory_wasm = mwasm, .app_id_file = app, .album = album }));
}

test "placeholders" {
    try checkPlaceholders("{{file}} and {{kind}}", &placeholders);
    try checkPlaceholders("no placeholders, just { and }", &.{});
    try testing.expectError(error.UnknownPlaceholder, checkPlaceholders("{{}}", &placeholders));
    try testing.expectError(error.UnknownPlaceholder, checkPlaceholders("{{file}}{{x}}", &placeholders));
}
