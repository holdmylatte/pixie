# PX-10: Keep hosting images while Pixie is closed

- **Status:** blocked (needs delegate outbound messages in freenet-zig)
- **Priority:** P2
- **Area:** uploads delegate, page; freenet-zig
- **Effort:** M (here), plus the freenet-zig work
- **Depends on:** freenet-zig: delegate outbound requests (its AGENTS.md, "Not done")
- **Changes keys:** the list (uploads delegate): it changes in 1.2.0 anyway, so before that release it costs nothing extra

## Problem

Your uploads and saved images get a subscription only while the Pixie page is
open (`KEEP_ALIVE` = 10 uploads, `KEEP_ALIVE_KEPT` = 5 saved). Close the tab and
they're ordinary hosted copies again, first in line for eviction when nodes run
short of space; an image nobody asks for can disappear from the network.

## Context (freenet-core 0.2.155, read 2026-11-06)

- A delegate can subscribe to a contract: `OutboundDelegateMsg::SubscribeContractRequest`
  (`crates/core/src/wasm_runtime/delegate_subscriptions.rs`). It lasts across
  restarts, has no TTL and (for now) no unsubscribe; at most 256 per delegate
  (`MAX_CONTRACT_SUBSCRIPTIONS_PER_DELEGATE`). It counts as local demand, like a
  client's subscription (`contract.rs::record_delegate_demand`): last in line for
  eviction, renewed for as long as it lasts. Still not a hard pin.
- freenet-zig doesn't support delegate outbound messages yet, so Pixie's
  delegates (src/uploads.zig) can't send one.
- See AGENTS.md, Gotchas, "How a node keeps contracts".

## What to do

1. freenet-zig: delegate outbound messages, at least `SubscribeContractRequest`
   (a separate task there).
2. uploads delegate: subscribe when an upload or a saved image is added. Decide
   what to do about the 256 cap and the missing unsubscribe (recommend: the
   newest 256 entries; "Forget" can't unsubscribe until freenet-core can).
3. The page: say that your uploads and saved images stay hosted while your node
   runs, not only while Pixie is open; update "Save to your Pixie".

## Acceptance criteria

- On a real node: add an image, close every Pixie tab, restart the node; the
  node still lists a subscription to it.

## Notes

- Not a guarantee: a subscribed contract is still shed as a last resort when a
  node is over budget.
