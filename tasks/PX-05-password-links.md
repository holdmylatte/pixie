# PX-05: Password-protected encrypted links

- **Status:** open (parked)
- **Priority:** P3 (lowest; don't start without asking the user)
- **Area:** contracts, viewers, page
- **Effort:** M
- **Depends on:** nothing
- **Changes keys:** adds a new kind of encrypted image (a new contract, or a new sealed format version)

## Problem

An encrypted link carries its key (`#k=…`), so the link *is* the secret: posting
it anywhere public reveals the image. Sometimes you want to post the link openly
and give the password to a few people separately.

## Context

- Today: random 32-byte secret, HKDF-SHA256 to an AES-256-GCM key and a key
  commitment (`src/sealed.zig:143`–`:184`; the page's `pixieSealedKeys`,
  `web/index.html:331`; the viewer's `deriveKeys`, `web/sealed.html:55`).
- The encrypted viewer is pinned by hash (`sealed_viewer`), so any viewer change
  is a new pixie_sealed code.

## What to do

1. Format: `"PXSEALv2"` (or a new contract `pixie_locked`) with a salt and KDF
   parameters in the clear: secret = KDF(password, salt).
2. KDF: PBKDF2-SHA256 is in WebCrypto, so no Wasm. Choose the iteration count
   (recommend ≥ 600,000, OWASP's current figure) and store it in the header so
   it can grow. The contract checks the count is at least the minimum.
3. Link: `…/#p` (ask for a password) instead of `#k=`. The viewer shows a
   password field; wrong password → "wrong password" (the key commitment
   catches it before decrypting).
4. Page: "Protect with a password" option under Encrypt, with a strength hint.
5. Keep the reference implementation and a test vector in Zig, like `seal`.

## Acceptance criteria

- The right password opens the image; a wrong one says so; no request leaves the
  page except its own GET.
- Test vector cross-checked between Zig and the page (as for `PXSEALv1`).
- Padmé padding still applies.

## Notes

- Anyone with the link can try passwords offline as fast as their hardware
  allows: weak passwords will fall. The page must say so.
- Decide whether the list stores the password (convenient) or only the derived
  secret (recommend: the derived secret; same as today's entries).

## Parked (2026-11-06)

The user's decision: not now, lowest priority. A password link is too close to
the encrypted link people already have (both keep an image private); offering
both would confuse people. Open questions, if it ever comes back: what the list
keeps (the password, or only the derived key) and the link form (plain, or
`#p`). Both were asked and left open.
