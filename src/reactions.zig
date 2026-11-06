//! pixie_reactions: the reactions to a public Pixie image (PX-07).
//!
//! One instance per image: parameters = the image's 32-byte contract id, like
//! the view counter (src/views.zig). Encrypted images have no reactions.
//!
//! A reaction starts as a random 16-byte secret whose first byte says which
//! reaction it is (0 to `kinds` - 1; the public viewer shows ❤️ 👍 😂 😮 😢 🔥).
//! The contract stores its token, and taking the reaction back publishes the
//! secret itself, which only the one who reacted has (the viewer keeps it in
//! the node's `pixie_memory` delegate):
//!
//!     token  = kind (top byte) | the first 7 bytes of BLAKE3(secret)   (u64)
//!     state  "PXREACT2" | u32 BE n | n tokens (u64 BE, strictly increasing)
//!            | undo secrets (16 bytes each, strictly increasing)
//!     delta  u32 BE n | n tokens | undo secrets   (any order, repeats allowed)
//!
//! A reaction counts while its token is in the state and its secret isn't. A
//! token says nothing about who reacted; nobody but its owner can undo it.
//!
//! The merge is a pure function of every token and secret seen, so any order
//! of updates gives the same state:
//! - a secret brings its own token (an undo that arrives first still counts as
//!   given and taken back);
//! - each reaction keeps its lowest `max_per_kind` tokens, undone ones
//!   included (the lowest of a union is the lowest of the parts' lowest);
//! - a secret is kept only while its token is kept (a dropped token is dropped
//!   from every merge that includes it).
//! Pages show "1,000+" once a reaction is full. The state stays under 150 KB.
//!
//! Anyone can add tokens, so counts can be inflated, as with views: on a
//! permissionless network a casual counter is all an anonymous one can be. The
//! viewer stops casual repeats (`pixie_memory` remembers what this node gave).

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportContract(@This());
}

/// First bytes of the state.
pub const magic = "PXREACT2";
/// How many reactions there are. The public viewer's `REACTIONS` must have this many.
pub const kinds = 6;
/// Most tokens kept per reaction, undone ones included (pages show "1,000+"
/// from there). The viewer's `MAX_REACTIONS` must match.
pub const max_per_kind = 1000;
/// Most tokens (and most secrets) in a state, or in one delta.
pub const max_tokens = kinds * max_per_kind;
/// A secret's length.
pub const secret_len = 16;

/// The state of an image nobody reacted to yet (what the uploader creates).
pub const empty = magic ++ "\x00\x00\x00\x00";

const Secret = [secret_len]u8;

/// The reaction a token stands for.
pub fn kindOf(token: u64) u8 {
    return @intCast(token >> 56);
}

/// The token a secret stands for.
pub fn tokenOf(secret: Secret) u64 {
    const h = freenet.types.blake3(&.{&secret});
    return (@as(u64, secret[0]) << 56) | std.mem.readInt(u56, h[0..7], .big);
}

const Parts = struct {
    tokens: std.ArrayList(u64) = .empty,
    secrets: std.ArrayList(Secret) = .empty,
};

/// Reads `u32 n | n tokens | secrets` into `parts`, checking lengths and kinds only.
fn readBody(gpa: std.mem.Allocator, parts: *Parts, body: []const u8) !void {
    if (body.len < 4) return error.Invalid;
    const n = std.mem.readInt(u32, body[0..4], .big);
    if (n > max_tokens or body.len - 4 < 8 * @as(usize, n)) return error.Invalid;
    const rest = body[4 + 8 * @as(usize, n) ..];
    if (rest.len % secret_len != 0 or rest.len / secret_len > max_tokens) return error.Invalid;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const token = std.mem.readInt(u64, body[4 + 8 * i ..][0..8], .big);
        if (kindOf(token) >= kinds) return error.Invalid;
        try parts.tokens.append(gpa, token);
    }
    i = 0;
    while (i < rest.len) : (i += secret_len) {
        const secret = rest[i..][0..secret_len].*;
        if (secret[0] >= kinds) return error.Invalid;
        try parts.secrets.append(gpa, secret);
    }
}

fn readState(gpa: std.mem.Allocator, parts: *Parts, state: []const u8) !void {
    if (!std.mem.startsWith(u8, state, magic)) return error.Invalid;
    return readBody(gpa, parts, state[magic.len..]);
}

fn secretLess(_: void, a: Secret, b: Secret) bool {
    return std.mem.lessThan(u8, &a, &b);
}

fn tokenOrder(token: u64, other: u64) std.math.Order {
    return std.math.order(token, other);
}

/// The canonical state for everything in `parts` (see the top of this file).
fn normalize(gpa: std.mem.Allocator, parts: *Parts) ![]u8 {
    for (parts.secrets.items) |s| try parts.tokens.append(gpa, tokenOf(s)); // a secret brings its token
    const tokens = parts.tokens.items;
    std.mem.sort(u64, tokens, {}, std.sort.asc(u64));
    var per_kind: [kinds]usize = @splat(0);
    var n: usize = 0;
    for (tokens) |v| {
        if (n > 0 and tokens[n - 1] == v) continue;
        if (per_kind[kindOf(v)] == max_per_kind) continue; // full: its lowest are kept
        per_kind[kindOf(v)] += 1;
        tokens[n] = v;
        n += 1;
    }
    const kept = tokens[0..n];
    const secrets = parts.secrets.items;
    std.mem.sort(Secret, secrets, {}, secretLess);
    var m: usize = 0;
    for (secrets) |s| {
        if (m > 0 and std.mem.eql(u8, &secrets[m - 1], &s)) continue;
        if (std.sort.binarySearch(u64, kept, tokenOf(s), tokenOrder) == null) continue; // its token was dropped
        secrets[m] = s;
        m += 1;
    }
    const out = try gpa.alloc(u8, magic.len + 4 + 8 * n + secret_len * m);
    @memcpy(out[0..magic.len], magic);
    std.mem.writeInt(u32, out[magic.len..][0..4], @intCast(n), .big);
    for (kept, 0..) |v, i| std.mem.writeInt(u64, out[magic.len + 4 + 8 * i ..][0..8], v, .big);
    for (secrets[0..m], 0..) |s, i| @memcpy(out[magic.len + 4 + 8 * n + secret_len * i ..][0..secret_len], &s);
    return out;
}

/// Valid for a canonical state of an image's reactions (parameters: a 32-byte id):
/// exactly what `normalize` makes of it.
pub fn validateState(c: *freenet.Contract, state: []const u8, _: freenet.RelatedContracts) !freenet.ValidateResult {
    if (c.parameters.len != 32) return .invalid;
    var parts: Parts = .{};
    readState(c.allocator, &parts, state) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .invalid,
    };
    return if (std.mem.eql(u8, try normalize(c.allocator, &parts), state)) .valid else .invalid;
}

/// Everything in the state and the updates, normalized.
pub fn updateState(c: *freenet.Contract, state: []const u8, updates: *freenet.Updates) !freenet.UpdateResult {
    var parts: Parts = .{};
    readState(c.allocator, &parts, state) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidState,
    };
    while (try updates.next()) |u| {
        const ok = switch (u) {
            .state => |s| readState(c.allocator, &parts, s),
            .delta => |d| readBody(c.allocator, &parts, d),
            .state_and_delta => |x| blk: {
                readState(c.allocator, &parts, x.state) catch |err| break :blk err;
                break :blk readBody(c.allocator, &parts, x.delta);
            },
            else => return c.fail("this contract has no related contracts"),
        };
        ok catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidDelta,
        };
    }
    return .{ .new_state = try normalize(c.allocator, &parts) };
}

/// The state's hash.
pub fn summarizeState(c: *freenet.Contract, state: []const u8) ![]const u8 {
    return c.allocator.dupe(u8, &freenet.types.blake3(&.{state}));
}

/// In sync: nothing. Otherwise everything (merging is idempotent).
pub fn getStateDelta(_: *freenet.Contract, state: []const u8, summary: []const u8) ![]const u8 {
    if (std.mem.eql(u8, summary, &freenet.types.blake3(&.{state}))) return "";
    if (state.len < magic.len) return error.InvalidState;
    return state[magic.len..];
}

/// How many of each reaction a canonical state counts (given and not taken back).
pub fn counts(state: []const u8) [kinds]usize {
    var out: [kinds]usize = @splat(0);
    if (state.len < magic.len + 4) return out;
    const n = std.mem.readInt(u32, state[magic.len..][0..4], .big);
    var i: usize = 0;
    while (i < n) : (i += 1) out[state[magic.len + 4 + 8 * i]] += 1;
    var p: usize = magic.len + 4 + 8 * @as(usize, n);
    while (p + secret_len <= state.len) : (p += secret_len) out[state[p]] -= 1; // canonical: one secret per token
    return out;
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;
const test_gpa = freenet.abi.allocator;

const image_id: [32]u8 = @splat(0xab);

fn secretOf(kind: u8, n: u32) Secret {
    var s: Secret = @splat(0);
    s[0] = kind;
    std.mem.writeInt(u32, s[12..16], n, .big);
    return s;
}

fn tokenBytes(s: Secret) [8]u8 {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, tokenOf(s), .big);
    return b;
}

/// A delta: these reactions given, and these secrets published (taken back).
fn delta(given: []const Secret, undone: []const Secret) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var n: [4]u8 = undefined;
    std.mem.writeInt(u32, &n, @intCast(given.len), .big);
    try out.appendSlice(test_gpa, &n);
    for (given) |s| try out.appendSlice(test_gpa, &tokenBytes(s));
    for (undone) |s| try out.appendSlice(test_gpa, &s);
    return out.items;
}

fn apply(state: []const u8, updates: []const freenet.Update) ![]const u8 {
    return (try t.update(@This(), &image_id, state, updates)).ok.new_state;
}

fn validity(state: []const u8) !freenet.ValidateResult {
    return (try t.validate(@This(), &image_id, state, .{})).ok;
}

const heart1 = secretOf(0, 1);
const heart2 = secretOf(0, 2);
const laugh = secretOf(2, 3);
const fire = secretOf(5, 4);

test "the empty state, and only canonical states, are valid" {
    try testing.expectEqual(freenet.ValidateResult.valid, try validity(empty));
    const s = try apply(empty, &.{.{ .delta = try delta(&.{ heart1, fire }, &.{heart2}) }});
    try testing.expectEqual(freenet.ValidateResult.valid, try validity(s));
    try testing.expectEqual([kinds]usize{ 1, 0, 0, 0, 0, 1 }, counts(s));
    // anything else: tokens out of order, a secret without its token, junk, a short state
    var swapped = try test_gpa.dupe(u8, s);
    const a = magic.len + 4;
    std.mem.swap([8]u8, swapped[a..][0..8], swapped[a + 8 ..][0..8]);
    try testing.expectEqual(freenet.ValidateResult.invalid, try validity(swapped));
    try testing.expectEqual(freenet.ValidateResult.invalid, try validity(try std.mem.concat(test_gpa, u8, &.{ empty, &laugh })));
    try testing.expectEqual(freenet.ValidateResult.invalid, try validity(magic ++ "\x00\x00\x00\x01")); // says 1 token, has none
    try testing.expectEqual(freenet.ValidateResult.invalid, try validity("PXREACT1"));
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), "short", empty, .{})).ok);
}

test "give and take back; an undo that arrives first still counts as both" {
    const given = try apply(empty, &.{.{ .delta = try delta(&.{ heart1, heart2, laugh }, &.{}) }});
    try testing.expectEqual([kinds]usize{ 2, 0, 1, 0, 0, 0 }, counts(given));
    const undone = try apply(given, &.{.{ .delta = try delta(&.{}, &.{heart1}) }});
    try testing.expectEqual([kinds]usize{ 1, 0, 1, 0, 0, 0 }, counts(undone));
    // the same, the undo first
    const early = try apply(empty, &.{
        .{ .delta = try delta(&.{}, &.{heart1}) },
        .{ .delta = try delta(&.{ heart1, heart2, laugh }, &.{}) },
    });
    try testing.expectEqualSlices(u8, undone, early);
    // giving it again after the undo doesn't bring it back (a new reaction needs a new secret)
    try testing.expectEqualSlices(u8, undone, try apply(undone, &.{.{ .delta = try delta(&.{heart1}, &.{}) }}));
    // someone else's secret, published without the reaction: given and taken back, counts nothing
    try testing.expectEqual([kinds]usize{ 1, 0, 1, 0, 0, 0 }, counts(try apply(undone, &.{.{ .delta = try delta(&.{}, &.{fire}) }})));
}

test "any order of updates gives the same state" {
    const updates = [_]freenet.Update{
        .{ .delta = try delta(&.{ heart1, fire }, &.{}) },
        .{ .delta = try delta(&.{}, &.{heart1}) },
        .{ .delta = try delta(&.{ laugh, heart2 }, &.{laugh}) },
        .{ .state = try apply(empty, &.{.{ .delta = try delta(&.{heart2}, &.{}) }}) },
        .{ .delta = try delta(&.{fire}, &.{}) },
    };
    const want = try apply(empty, &updates);
    try testing.expectEqual([kinds]usize{ 1, 0, 0, 0, 0, 1 }, counts(want));
    // every rotation and the reverse, and each update applied to the state the others made
    for (0..updates.len) |r| {
        var order: [updates.len]freenet.Update = undefined;
        for (0..updates.len) |i| order[i] = updates[(i + r) % updates.len];
        try testing.expectEqualSlices(u8, want, try apply(empty, &order));
        std.mem.reverse(freenet.Update, &order);
        try testing.expectEqualSlices(u8, want, try apply(empty, &order));
        var s: []const u8 = empty;
        for (order) |u| s = try apply(s, &.{u});
        try testing.expectEqualSlices(u8, want, s);
    }
}

test "the cap keeps each reaction's lowest tokens, undone ones included, in any order" {
    // more hearts than fit, some taken back, and a laugh that isn't crowded out
    const many = try test_gpa.alloc(Secret, max_per_kind + 40);
    for (many, 0..) |*s, i| s.* = secretOf(0, @intCast(100 + i));
    const undos = many[0..60];
    const a = try apply(empty, &.{ .{ .delta = try delta(many, undos) }, .{ .delta = try delta(&.{laugh}, &.{}) } });
    const b = try apply(empty, &.{
        .{ .delta = try delta(&.{laugh}, many[30..60]) },
        .{ .delta = try delta(many[500..], &.{}) },
        .{ .delta = try delta(many[0..500], many[0..30]) },
    });
    try testing.expectEqualSlices(u8, a, b);
    try testing.expectEqual(freenet.ValidateResult.valid, try validity(a));
    const c = counts(a);
    try testing.expectEqual(@as(usize, 1), c[2]);
    // the kept hearts are the lowest 1,000 tokens; the undos among them count out
    try testing.expect(c[0] <= max_per_kind and c[0] >= max_per_kind - undos.len);
    try testing.expectEqual(@as(u32, max_per_kind + 1), std.mem.readInt(u32, a[magic.len..][0..4], .big));
}

test "bad deltas are rejected" {
    const res = try t.update(@This(), &image_id, empty, &.{.{ .delta = "odd" }});
    try testing.expectEqual(freenet.testing.ContractError.invalid_delta, res.err);
    const seventh = secretOf(kinds, 1);
    const bad_token = try t.update(@This(), &image_id, empty, &.{.{ .delta = try delta(&.{seventh}, &.{}) }});
    try testing.expectEqual(freenet.testing.ContractError.invalid_delta, bad_token.err);
    const bad_secret = try t.update(@This(), &image_id, empty, &.{.{ .delta = try delta(&.{}, &.{seventh}) }});
    try testing.expectEqual(freenet.testing.ContractError.invalid_delta, bad_secret.err);
    const ragged = try t.update(@This(), &image_id, empty, &.{.{ .delta = "\x00\x00\x00\x00" ++ "12345" }});
    try testing.expectEqual(freenet.testing.ContractError.invalid_delta, ragged.err);
}

test "sync: in-sync peers get nothing, others get everything" {
    const s = try apply(empty, &.{.{ .delta = try delta(&.{ heart1, fire }, &.{heart1}) }});
    const sum = (try t.summarize(@This(), &image_id, s)).ok;
    try testing.expectEqual(@as(usize, 0), (try t.delta(@This(), &image_id, s, sum)).ok.len);
    const d = (try t.delta(@This(), &image_id, s, "stale")).ok;
    const other = try apply(empty, &.{.{ .delta = try delta(&.{laugh}, &.{}) }});
    const caught_up = try apply(other, &.{.{ .delta = d }});
    try testing.expectEqualSlices(u8, try apply(s, &.{.{ .delta = try delta(&.{laugh}, &.{}) }}), caught_up);
}
