//! pixie-release: checks the built modules against release/hashes.txt and
//! writes previous.js for the uploader page. Run by `zig build`.
//!
//!   pixie-release (release|test) <hashes.txt> <out.js> <name>=<module.wasm>...
//!
//! A module's Freenet key is a hash of its Wasm, so a changed module is a new
//! contract or delegate (AGENTS.md, "Releases"). hashes.txt records each
//! module's code hash as released on the real network (`current <name>
//! <hash>`), and the uploads delegates and pixie_image contracts of earlier
//! releases, newest first (`previous <module> <hash> <note>`, for the modules in `with_previous`).
//!
//! A release build (`zig build -Drelease`) fails when a module doesn't match
//! its `current` line, and says what the change means, so no release changes a
//! key by accident. A test build doesn't check; if its uploads delegate (or
//! pixie_image) isn't the released one, the released one is listed first among
//! the previous ones, so a test build behaves the way the release will. The
//! uploader page asks the previous delegates for their entries (`carryOver`),
//! and accepts images made by any of the pixie_image builds ("Keep this image").

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Blake3 = std.crypto.hash.Blake3;

const Hex = [64]u8;

/// The modules that can have `previous` lines, and the list each one becomes in previous.js.
const with_previous = [_]struct { name: []const u8, js: []const u8, about: []const u8 }{
    .{ .name = "uploads", .js = "PIXIE_PREVIOUS_UPLOADS", .about = "uploads delegates (the page carries their entries over: carryOver)" },
    .{ .name = "pixie_image", .js = "PIXIE_PREVIOUS_IMAGES", .about = "pixie_image contracts (the page accepts their images for \"Keep this image\")" },
    .{ .name = "pixie_sealed", .js = "PIXIE_PREVIOUS_SEALED", .about = "pixie_sealed contracts (the page opens their images for an album: #open=)" },
    .{ .name = "albums", .js = "PIXIE_PREVIOUS_ALBUMS_DELEGATES", .about = "albums delegates (the page carries their album keys over)" },
    .{ .name = "pixie_album", .js = "PIXIE_PREVIOUS_ALBUM_CODES", .about = "pixie_album contracts (the page finds the keys of their albums)" },
};

const Registry = struct {
    current: std.StringArrayHashMapUnmanaged(Hex) = .empty,
    /// Per module in `with_previous`, newest first, as in the file.
    previous: [with_previous.len]std.ArrayList(Hex) = @splat(.empty),
};

fn previousIndex(name: []const u8) ?usize {
    for (with_previous, 0..) |m, i| if (std.mem.eql(u8, m.name, name)) return i;
    return null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 5 or !(std.mem.eql(u8, args[1], "release") or std.mem.eql(u8, args[1], "test"))) {
        std.debug.print("usage: pixie-release (release|test) <hashes.txt> <out.js> <name>=<module.wasm>...\n", .{});
        return error.InvalidArgs;
    }
    const release = std.mem.eql(u8, args[1], "release");
    const registry_path = args[2];
    const text = try Io.Dir.cwd().readFileAlloc(init.io, registry_path, arena, .limited(1024 * 1024));
    const reg = parse(arena, text) catch |err| {
        std.debug.print("{s}: {t}\n", .{ registry_path, err });
        std.process.exit(1);
    };

    var ok = true;
    var names: std.ArrayList([]const u8) = .empty;
    var built: [with_previous.len]?Hex = @splat(null);
    for (args[4..]) |arg| {
        const eq = std.mem.indexOfScalar(u8, arg, '=') orelse return error.InvalidArgs;
        const name = arg[0..eq];
        try names.append(arena, name);
        const wasm = try Io.Dir.cwd().readFileAlloc(init.io, arg[eq + 1 ..], arena, .limited(64 * 1024 * 1024));
        const hash = codeHash(wasm);
        if (previousIndex(name)) |i| built[i] = hash;
        const released = reg.current.get(name);
        if (released != null and std.mem.eql(u8, &hash, &released.?)) continue;
        if (!release) continue; // a test build: silent (Zig shows any output as a failed step)
        if (released) |r| {
            std.debug.print("\n{s} changed: built {s}, released {s}.\n{s}\n", .{ name, &hash, &r, meaning(name) });
        } else {
            std.debug.print("{s}: no `current {s}` line. Add `current {s} {s}`.\n", .{ registry_path, name, name, &hash });
        }
        ok = false;
    }
    for (reg.current.keys()) |name| {
        for (names.items) |n| {
            if (std.mem.eql(u8, n, name)) break;
        } else {
            std.debug.print("{s}: `current {s}` names no module of this build.\n", .{ registry_path, name });
            ok = false;
        }
    }
    if (!ok) {
        std.debug.print("\nEdit {s} (see AGENTS.md, \"Releases\"), then build again.\n", .{registry_path});
        std.process.exit(1);
    }

    try Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[3], .data = try previousJs(arena, reg, built) });
}

/// previous.js: per module in `with_previous`, the code hashes of earlier
/// releases, newest first. A test build whose module isn't the released one
/// gets the released one first.
fn previousJs(gpa: Allocator, reg: Registry, built: [with_previous.len]?Hex) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    try out.writer.writeAll("// Generated by tools/release.zig from release/hashes.txt: code hashes of earlier releases, newest first.\n");
    for (with_previous, 0..) |m, i| {
        var previous: std.ArrayList(Hex) = .empty;
        if (reg.current.get(m.name)) |released| {
            if (built[i] != null and !std.mem.eql(u8, &built[i].?, &released)) try previous.append(gpa, released);
        }
        try previous.appendSlice(gpa, reg.previous[i].items);
        try out.writer.print("\n// The {s}.\nconst {s} = [\n", .{ m.about, m.js });
        for (previous.items) |h| try out.writer.print("  \"{s}\",\n", .{&h});
        try out.writer.writeAll("];\n");
    }
    return out.written();
}

/// What a changed module means for the people using Pixie.
fn meaning(name: []const u8) []const u8 {
    const eq = std.mem.eql;
    if (eq(u8, name, "uploads")) return
    \\The uploads delegate is new, with empty storage. Users' lists (with the keys of
    \\their encrypted images) carry over only from delegates listed as
    \\`previous uploads`: turn the `current uploads` line into
    \\`previous uploads <released hash> <note>` above the older ones, and add
    \\`current uploads <built hash>`.
    ;
    if (eq(u8, name, "albums")) return
    \\The albums delegate is new, with empty storage, and an album whose key isn't
    \\carried over can never be changed again. Turn the `current albums` line into
    \\`previous albums <released hash> <note>` above the older ones, and add
    \\`current albums <built hash>`.
    ;
    if (eq(u8, name, "pixie_album")) return
    \\Albums made from now on get ids under the new code. Albums already made keep
    \\their code, and their owners can still change them. If the change is
    \\intended, set `current pixie_album <built hash>`.
    ;
    if (eq(u8, name, "pixie_reactions")) return
    \\Reactions get new ids. Public images shared from now on take reactions under the
    \\new code; older ones keep theirs on their own pages. If that's fine, set
    \\`current pixie_reactions <built hash>`.
    ;
    if (eq(u8, name, "pixie_memory")) return
    \\The memory delegate inside public image pages (src/memory.zig) changed: images
    \\shared from now on carry the new one, which starts empty (nodes remember nothing
    \\for them yet). Older images keep theirs. If that's fine, set
    \\`current pixie_memory <built hash>`.
    ;
    if (eq(u8, name, "settings")) return
    \\The settings delegate is new, with empty storage: Pixie's switches go back to
    \\their defaults once (nothing else is lost). Set `current settings <built hash>`.
    ;
    if (eq(u8, name, "site")) return
    \\The web container (from freenet-zig, or a different Zig version) changed, so
    \\Pixie gets a new id: a new URL, and every delegate a new key. The previous
    \\uploads delegates answer only the old id, so users' lists wouldn't carry over.
    \\Undo the freenet-zig or Zig change.
    ;
    if (eq(u8, name, "pixie_views")) return
    \\View counters get new ids. Public images shared from now on count under the new
    \\code; older ones keep counting on their own pages, but the list in this build
    \\shows no count for them. If that's fine, set `current pixie_views <built hash>`.
    ;
    return
    \\Images shared from now on get keys under the new code. Images already shared
    \\keep working: each one carries the code it was made with. If the change is
    \\intended, set the `current` line to the built hash.
    ;
}

fn codeHash(wasm: []const u8) Hex {
    var h: [32]u8 = undefined;
    Blake3.hash(wasm, &h, .{});
    return std.fmt.bytesToHex(h, .lower);
}

fn parseHash(word: []const u8) error{BadHash}!Hex {
    if (word.len != 64) return error.BadHash;
    for (word) |c| if (!((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))) return error.BadHash;
    return word[0..64].*;
}

/// A mistake in the registry (quiet in tests, which make them on purpose).
fn complain(comptime fmt: []const u8, args: anytype) void {
    if (!@import("builtin").is_test) std.debug.print(fmt, args);
}

fn parse(gpa: Allocator, text: []const u8) !Registry {
    var reg: Registry = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const kind = words.next().?;
        const name = words.next() orelse "";
        const hash = parseHash(words.next() orelse "") catch {
            complain("line {d}: a hash is 64 lowercase hex characters\n", .{number});
            return error.InvalidRegistry;
        };
        if (std.mem.eql(u8, kind, "current")) {
            if (words.next() != null) {
                complain("line {d}: `current <name> <hash>` takes no note\n", .{number});
                return error.InvalidRegistry;
            }
            const entry = try reg.current.getOrPut(gpa, name);
            if (entry.found_existing) {
                complain("line {d}: a second `current {s}`\n", .{ number, name });
                return error.InvalidRegistry;
            }
            entry.value_ptr.* = hash;
        } else if (std.mem.eql(u8, kind, "previous") and previousIndex(name) != null) {
            const list = &reg.previous[previousIndex(name).?];
            for (list.items) |h| if (std.mem.eql(u8, &h, &hash)) {
                complain("line {d}: this previous {s} is listed twice\n", .{ number, name });
                return error.InvalidRegistry;
            };
            try list.append(gpa, hash);
        } else {
            complain("line {d}: expected `current <name> <hash>` or `previous uploads|pixie_image|pixie_sealed|albums|pixie_album <hash> <note>`\n", .{number});
            return error.InvalidRegistry;
        }
    }
    for (with_previous, 0..) |m, i| if (reg.current.get(m.name)) |c| for (reg.previous[i].items) |h| if (std.mem.eql(u8, &h, &c)) {
        complain("the current {s} is also listed as a previous one\n", .{m.name});
        return error.InvalidRegistry;
    };
    return reg;
}

test "parse: current and previous lines, comments, mistakes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h1: [64]u8 = @splat('1');
    const h2: [64]u8 = @splat('2');
    const reg = try parse(a, "# released\ncurrent uploads " ++ h1 ++ "\n\nprevious uploads " ++ h2 ++ " 1.0.0\nprevious pixie_image " ++ h1 ++ " 1.0.0\n");
    try std.testing.expectEqualStrings(&h1, &reg.current.get("uploads").?);
    try std.testing.expectEqual(1, reg.previous[previousIndex("uploads").?].items.len);
    try std.testing.expectEqual(1, reg.previous[previousIndex("pixie_image").?].items.len);
    try std.testing.expectError(error.InvalidRegistry, parse(a, "current uploads " ++ @as([64]u8, @splat('A')) ++ "\n"));
    try std.testing.expectError(error.InvalidRegistry, parse(a, "current uploads " ++ h1 ++ "\ncurrent uploads " ++ h2 ++ "\n"));
    try std.testing.expectError(error.InvalidRegistry, parse(a, "current uploads " ++ h1 ++ "\nprevious uploads " ++ h1 ++ "\n"));
    try std.testing.expectError(error.InvalidRegistry, parse(a, "previous pixie_views " ++ h1 ++ "\n"));
    _ = try parse(a, "previous albums " ++ h1 ++ " 1.3.0\n");
    try std.testing.expectError(error.InvalidRegistry, parse(a, "previous pixie_image " ++ h1 ++ "\nprevious pixie_image " ++ h1 ++ "\n"));
    try std.testing.expectError(error.InvalidRegistry, parse(a, "current pixie_image " ++ h1 ++ "\nprevious pixie_image " ++ h1 ++ "\n"));
}

test "previousJs: newest first, and the released module first in a test build" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h1: [64]u8 = @splat('1');
    const h2: [64]u8 = @splat('2');
    const h3: [64]u8 = @splat('3');
    const h4: [64]u8 = @splat('4');
    const reg = try parse(a, "current uploads " ++ h1 ++ "\nprevious uploads " ++ h2 ++ "\ncurrent pixie_image " ++ h3 ++ "\n");
    const js = try previousJs(a, reg, .{ h1, h3, null, null, null }); // the released build (no albums yet)
    try std.testing.expect(std.mem.indexOf(u8, js, &h1) == null);
    try std.testing.expect(std.mem.indexOf(u8, js, "PIXIE_PREVIOUS_UPLOADS = [\n  \"" ++ h2 ++ "\",\n];\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, js, "PIXIE_PREVIOUS_IMAGES = [\n];\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, js, "PIXIE_PREVIOUS_ALBUMS_DELEGATES = [\n];\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, js, "PIXIE_PREVIOUS_ALBUM_CODES = [\n];\n") != null);
    const test_js = try previousJs(a, reg, .{ h4, h4, h4, h4, h4 }); // all changed
    try std.testing.expect(std.mem.indexOf(u8, test_js, "PIXIE_PREVIOUS_UPLOADS = [\n  \"" ++ h1 ++ "\",\n  \"" ++ h2 ++ "\",\n];\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, test_js, "PIXIE_PREVIOUS_IMAGES = [\n  \"" ++ h3 ++ "\",\n];\n") != null);
}
