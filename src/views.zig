//! pixie_views: the view counter of a public Pixie image.
//!
//! One instance per image: parameters = the image's 32-byte contract id. The
//! viewer page adds one random 8-byte token per page view, so a token says
//! nothing about who viewed. Encrypted images have no counter.
//!
//!     state  "PXVIEWS1" ++ tokens (u64 BE, strictly increasing)
//!     delta  tokens (u64 BE, any order, duplicates allowed)
//!
//! Merging is a set union, so it's commutative and idempotent. The set is
//! capped at `max_tokens` by keeping the lowest tokens, which is still
//! order-independent; pages show "10,000+" from then on. The state stays
//! under 80 KB.
//!
//! Anyone can add tokens, so a count can be inflated; it's a casual counter,
//! like every open counter on a permissionless network. Since the lowest
//! tokens win, adding the tokens 0..9999 freezes a counter at "10,000+":
//! later (random) views are all higher and get dropped.

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportContract(@This());
}

/// First bytes of a counter's state.
pub const magic = "PXVIEWS1";
/// Most tokens a counter keeps (pages show "10,000+" from there).
pub const max_tokens = 10_000;

/// The state of a counter with no views yet (what the uploader creates).
pub const empty = magic;

fn readTokens(gpa: std.mem.Allocator, out: *std.ArrayList(u64), bytes: []const u8) !void {
    if (bytes.len % 8 != 0 or bytes.len / 8 > max_tokens) return error.InvalidDelta;
    var i: usize = 0;
    while (i < bytes.len) : (i += 8) try out.append(gpa, std.mem.readInt(u64, bytes[i..][0..8], .big));
}

/// Parses a state, requiring the canonical form (sorted, unique, capped).
fn readState(gpa: std.mem.Allocator, out: *std.ArrayList(u64), state: []const u8) !void {
    if (!std.mem.startsWith(u8, state, magic)) return error.InvalidState;
    const start = out.items.len;
    readTokens(gpa, out, state[magic.len..]) catch |err|
        return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidState;
    const got = out.items[start..];
    var i: usize = 1;
    while (i < got.len) : (i += 1) if (got[i - 1] >= got[i]) return error.InvalidState;
}

/// Sorts, removes duplicates, keeps the lowest `max_tokens`, serializes.
fn serialize(gpa: std.mem.Allocator, tokens: []u64) ![]u8 {
    std.mem.sort(u64, tokens, {}, std.sort.asc(u64));
    var n: usize = 0;
    for (tokens) |v| {
        if (n > 0 and tokens[n - 1] == v) continue;
        tokens[n] = v;
        n += 1;
    }
    n = @min(n, max_tokens);
    const out = try gpa.alloc(u8, magic.len + 8 * n);
    @memcpy(out[0..magic.len], magic);
    for (tokens[0..n], 0..) |v, i| std.mem.writeInt(u64, out[magic.len + 8 * i ..][0..8], v, .big);
    return out;
}

/// Valid for a canonical state (sorted, unique, capped) of a counter whose
/// parameters are a 32-byte image id.
pub fn validateState(c: *freenet.Contract, state: []const u8, _: freenet.RelatedContracts) !freenet.ValidateResult {
    if (c.parameters.len != 32) return .invalid;
    var tokens: std.ArrayList(u64) = .empty;
    readState(c.allocator, &tokens, state) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .invalid,
    };
    return .valid;
}

/// Set union of the state and every update, capped at the lowest `max_tokens`.
pub fn updateState(c: *freenet.Contract, state: []const u8, updates: *freenet.Updates) !freenet.UpdateResult {
    var tokens: std.ArrayList(u64) = .empty;
    try readState(c.allocator, &tokens, state);
    while (try updates.next()) |u| switch (u) {
        .state => |s| try readState(c.allocator, &tokens, s),
        .delta => |d| try readTokens(c.allocator, &tokens, d),
        .state_and_delta => |x| {
            try readState(c.allocator, &tokens, x.state);
            try readTokens(c.allocator, &tokens, x.delta);
        },
        else => return c.fail("this contract has no related contracts"),
    };
    return .{ .new_state = try serialize(c.allocator, tokens.items) };
}

/// The state's hash.
pub fn summarizeState(c: *freenet.Contract, state: []const u8) ![]const u8 {
    return c.allocator.dupe(u8, &freenet.types.blake3(&.{state}));
}

/// In sync: nothing. Otherwise every token (merging is idempotent).
pub fn getStateDelta(_: *freenet.Contract, state: []const u8, summary: []const u8) ![]const u8 {
    if (std.mem.eql(u8, summary, &freenet.types.blake3(&.{state}))) return "";
    if (state.len < magic.len) return error.InvalidState;
    return state[magic.len..];
}

/// The number of views a state records (`max_tokens` means "at least").
pub fn count(state: []const u8) usize {
    return if (state.len < magic.len) 0 else (state.len - magic.len) / 8;
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

const image_id: [32]u8 = @splat(0xab);

fn token(v: u64) [8]u8 {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, v, .big);
    return b;
}

// comptime-known tokens as pointers (like string literals), so `++` with
// them gives a string pointer that coerces to `[]const u8`
const tk1 = &token(1);
const tk3 = &token(3);
const tk4 = &token(4);
const tk5 = &token(5);
const tk6 = &token(6);
const tk7 = &token(7);
const tk8 = &token(8);
const tk9 = &token(9);

test "validate: canonical states only, parameters are an id" {
    try testing.expectEqual(freenet.ValidateResult.valid, (try t.validate(@This(), &image_id, empty, .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.valid, (try t.validate(@This(), &image_id, empty ++ tk1 ++ tk5, .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &image_id, empty ++ tk5 ++ tk1, .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &image_id, empty ++ tk5 ++ tk5, .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &image_id, empty ++ "abc", .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), &image_id, "hello", .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(@This(), "short", empty, .{})).ok);
}

test "a view adds one token; repeats and reorderings don't matter" {
    const d1: freenet.Update = .{ .delta = tk7 };
    const d2: freenet.Update = .{ .delta = tk3 ++ tk9 };
    const d3: freenet.Update = .{ .state = empty ++ tk1 ++ tk3 };
    const orders = [_][]const freenet.Update{
        &.{ d1, d2, d3 }, &.{ d3, d2, d1 }, &.{ d2, d1, d3 }, &.{ d1, d1, d3, d2, d2 },
    };
    for (orders) |order| {
        const s = (try t.update(@This(), &image_id, empty, order)).ok.new_state;
        try testing.expectEqualSlices(u8, empty ++ tk1 ++ tk3 ++ tk7 ++ tk9, s);
        try testing.expectEqual(@as(usize, 4), count(s));
    }
}

test "the cap keeps the lowest tokens, in any order" {
    const gpa = freenet.abi.allocator;
    const many = try gpa.alloc(u8, 8 * (max_tokens + 5));
    for (0..max_tokens + 5) |i| @memcpy(many[8 * i ..][0..8], &token(1000 + i));
    const low: freenet.Update = .{ .delta = tk1 };
    const a = (try t.update(@This(), &image_id, empty, &.{
        .{ .delta = many[0 .. 8 * max_tokens] },
        .{ .delta = many[8 * max_tokens ..] },
        low,
    })).ok.new_state;
    const b = (try t.update(@This(), &image_id, empty, &.{
        low,
        .{ .delta = many[8 * 5 ..] },
        .{ .delta = many[0 .. 8 * 5] },
    })).ok.new_state;
    try testing.expectEqualSlices(u8, a, b);
    try testing.expectEqual(@as(usize, max_tokens), count(a));
    try testing.expectEqualSlices(u8, tk1, a[magic.len..][0..8]);
}

test "bad deltas are rejected" {
    const res = try t.update(@This(), &image_id, empty, &.{.{ .delta = "odd" }});
    try testing.expectEqual(freenet.contract.ContractError.invalid_delta, res.err);
    // more tokens than a counter can hold, in one delta
    const too_many = try freenet.abi.allocator.alloc(u8, 8 * (max_tokens + 1));
    @memset(too_many, 1);
    const res_many = try t.update(@This(), &image_id, empty, &.{.{ .delta = too_many }});
    try testing.expectEqual(freenet.contract.ContractError.invalid_delta, res_many.err);
}

test "sync: in-sync peers get nothing, others get every token" {
    const s = empty ++ tk4 ++ tk8;
    const sum = (try t.summarize(@This(), &image_id, s)).ok;
    try testing.expectEqual(@as(usize, 0), (try t.delta(@This(), &image_id, s, sum)).ok.len);
    const d = (try t.delta(@This(), &image_id, s, "stale")).ok;
    const caught_up = (try t.update(@This(), &image_id, empty ++ tk6, &.{.{ .delta = d }})).ok.new_state;
    try testing.expectEqualSlices(u8, empty ++ tk4 ++ tk6 ++ tk8, caught_up);
}
