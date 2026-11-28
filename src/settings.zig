//! settings: Pixie's own settings on the user's node, such as the switches
//! under the drop area (Encrypt, Keep the original file, Reactions), so they
//! stay as the user left them across reloads. The page can't use localStorage
//! (the shell runs it in a sandboxed frame), so they live here, as one short
//! text the page chooses (JSON):
//!
//!     "settings"  ->  "<text>"
//!
//! Requests (text), from Pixie only (`d.requireApp()`, as for the uploads list):
//!
//!     get          -> the stored text, or "" if nothing was saved
//!     set <text>   -> "ok"   (at most `max_text` bytes)
//!
//! Kept apart from the uploads delegate on purpose: changing that one's code
//! gives it a new key and an empty list. Losing these settings costs nothing
//! more than switches back at their defaults once.

const std = @import("std");
const freenet = @import("freenet");

comptime {
    freenet.exportDelegate(@This());
}

/// Longest settings text accepted.
pub const max_text = 256;

const name = "settings";

/// Handles one request from Pixie (see the top of this file).
pub fn handle(d: *freenet.Delegate, msg: freenet.Inbound) !void {
    const app = switch (msg) {
        .application => |a| a,
        .user_response, .contract_state, .unsupported => return,
    };
    try d.requireApp();
    const payload = app.payload;
    if (std.mem.eql(u8, payload, "get")) return d.reply((try d.secrets().get(name)) orelse "");
    if (std.mem.startsWith(u8, payload, "set ")) {
        const text = payload["set ".len..];
        if (text.len > max_text) return d.fail("settings must be at most 256 bytes");
        try d.secrets().set(name, text);
        return d.reply("ok");
    }
    return d.fail("unknown request");
}

// ---- tests ----------------------------------------------------------------

const t = freenet.testing;
const testing = std.testing;

const pixie_id: [32]u8 = @splat(7);
const pixie: t.SendOptions = .{ .parameters = &pixie_id };
const other_app: t.SendOptions = .{ .parameters = &pixie_id, .origin = .{ .web_app = @splat(9) } };

test "get what was set" {
    t.reset();
    try testing.expectEqualStrings("", (try t.ask(@This(), "get", pixie))[0]);
    try testing.expectEqualStrings("ok", (try t.ask(@This(), "set {\"e\":1,\"o\":0,\"r\":0}", pixie))[0]);
    try testing.expectEqualStrings("{\"e\":1,\"o\":0,\"r\":0}", (try t.ask(@This(), "get", pixie))[0]);
    try testing.expectEqualStrings("ok", (try t.ask(@This(), "set {\"e\":0}", pixie))[0]);
    try testing.expectEqualStrings("{\"e\":0}", (try t.ask(@This(), "get", pixie))[0]);
}

test "only Pixie, and not too long" {
    t.reset();
    _ = try t.ask(@This(), "set {\"e\":1}", pixie);
    const refused = "this delegate only answers its own web app";
    try testing.expectEqualStrings(refused, (try t.send(@This(), .{ .application = .{ .payload = "get" } }, other_app)).err);
    try testing.expectEqualStrings(refused, (try t.send(@This(), .{ .application = .{ .payload = "set {}" } }, other_app)).err);
    var too_long: [4 + max_text + 1]u8 = @splat('x');
    @memcpy(too_long[0..4], "set ");
    try testing.expectEqualStrings("settings must be at most 256 bytes", (try t.send(@This(), .{ .application = .{ .payload = &too_long } }, pixie)).err);
    try testing.expectEqualStrings("{\"e\":1}", (try t.ask(@This(), "get", pixie))[0]);
}
