//! Content-addressed contracts: the contract's parameters are BLAKE3(state), so
//! its key commits to the exact bytes and the state can never change. Shared by
//! `pixie_image` and `pixie_sealed` (it has no exports of its own: see "Never
//! import one contract file from another" in AGENTS.md).
//!
//! freenet-zig's web container used to work this way; it is now a signed,
//! updatable site contract, and an image must not be updatable.

const std = @import("std");
const freenet = @import("freenet");

/// Parameters are the BLAKE3 hash of the state.
pub fn matches(params: []const u8, state: []const u8) bool {
    if (params.len != 32) return false;
    return std.mem.eql(u8, params, &freenet.types.blake3(&.{state}));
}

/// Valid only for the state the parameters hash to, and only if it has the
/// web-app layout.
pub fn validateState(c: *freenet.Contract, state: []const u8, _: freenet.RelatedContracts) !freenet.ValidateResult {
    if (!matches(c.parameters, state)) return .invalid;
    _ = freenet.webapp.parseState(state) catch return .invalid;
    return .valid;
}

/// Accepts only the one state the parameters hash to. Deltas are either empty
/// ("nothing new") or the whole state (see `getStateDelta`).
pub fn updateState(c: *freenet.Contract, state: []const u8, updates: *freenet.Updates) !freenet.UpdateResult {
    var new_state = state;
    while (try updates.next()) |u| {
        const candidate = switch (u) {
            .state => |s| s,
            .delta => |d| if (d.len == 0) continue else d,
            .state_and_delta => |x| x.state,
            else => return c.fail("related contracts are not used by this contract"),
        };
        if (!matches(c.parameters, candidate)) return c.fail("state does not match the contract's hash");
        new_state = candidate;
    }
    return .{ .new_state = new_state };
}

/// The summary is the state's hash (= the parameters for a valid state).
pub fn summarizeState(c: *freenet.Contract, state: []const u8) ![]const u8 {
    const h = freenet.types.blake3(&.{state});
    return c.allocator.dupe(u8, &h);
}

/// Peer has this exact state: nothing to send; otherwise send all of it.
pub fn getStateDelta(_: *freenet.Contract, state: []const u8, summary: []const u8) ![]const u8 {
    const h = freenet.types.blake3(&.{state});
    return if (std.mem.eql(u8, summary, &h)) "" else state;
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

/// This file's functions, as a contract the testing harness can call.
const self = @This();
const Contract = struct {
    pub const validateState = self.validateState;
    pub const updateState = self.updateState;
    pub const summarizeState = self.summarizeState;
    pub const getStateDelta = self.getStateDelta;
};

/// [u64 BE 0: no metadata][u64 BE 5]["hello"]: a well-formed layout
const site = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5 } ++ "hello".*;

fn siteParams() [32]u8 {
    return freenet.types.blake3(&.{&site});
}

test "valid only for the hashed, well-formed state" {
    const p = siteParams();
    try testing.expectEqual(freenet.ValidateResult.valid, (try t.validate(Contract, &p, &site, .{})).ok);
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(Contract, &p, site[1..], .{})).ok);
    // right hash but not a web-app layout
    const junk = "junk";
    const jp = freenet.types.blake3(&.{junk});
    try testing.expectEqual(freenet.ValidateResult.invalid, (try t.validate(Contract, &jp, junk, .{})).ok);
}

test "updates: only the same state is accepted" {
    const p = siteParams();
    const same = try t.update(Contract, &p, &site, &.{.{ .state = &site }});
    try testing.expectEqualSlices(u8, &site, same.ok.new_state);
    const empty = try t.update(Contract, &p, &site, &.{.{ .delta = "" }});
    try testing.expectEqualSlices(u8, &site, empty.ok.new_state);
    const other = try t.update(Contract, &p, &site, &.{.{ .state = "evil" }});
    try testing.expectEqualStrings("state does not match the contract's hash", other.err.invalid_update_with_info);
}

test "sync: in-sync peers get an empty delta" {
    const p = siteParams();
    const sum = (try t.summarize(Contract, &p, &site)).ok;
    try testing.expectEqualSlices(u8, &p, sum);
    try testing.expectEqual(@as(usize, 0), (try t.delta(Contract, &p, &site, sum)).ok.len);
    try testing.expectEqualSlices(u8, &site, (try t.delta(Contract, &p, &site, "stale")).ok);
}
