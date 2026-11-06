# Pixie issues

Every task has a file in this folder with the problem, context (file and line
pointers), steps, and acceptance criteria. This list is sorted by importance.

**Priorities**

- **P0:** settle before the next release.
- **P1:** important features and fixes.
- **P2:** later.

**Statuses:** open · in progress · blocked · done

**Keys.** Each task says which keys it changes. A change to a contract, a pinned
viewer (`web/viewer.html`, `web/sealed.html`, freenet.js) or the uploads delegate
changes keys (AGENTS.md, "Releases"). Old links keep working, but batch such
changes into one release where you can: PX-01, PX-04 and PX-07 all change the
public viewer.

## Open

| ID | Task | Priority | Status | Area | Effort | Changes keys |
|---|---|---|---|---|---|---|
| [PX-01](PX-01-keep-alive-for-viewers.md) | "Keep this image alive" for people who view it | P1 | in progress | viewers, page | M | new public images |
| [PX-02](PX-02-albums.md) | Albums | P1 | in progress | contracts, viewers, uploads delegate, page | L | new contract |
| [PX-03](PX-03-share-several-at-once.md) | Share several images at once | P1 | in progress | page | S–M | no |
| [PX-04](PX-04-captions-and-alt-text.md) | Captions and alt text | P2 | open | contracts, viewers, page | M | new public images |
| [PX-05](PX-05-password-links.md) | Password-protected encrypted links | P2 | open | contracts, viewers, page | M | new kind of encrypted image |
| [PX-06](PX-06-crop-rotate-resize.md) | Crop, rotate and resize before sharing | P2 | open | page | M | no |
| [PX-07](PX-07-comments-and-reactions.md) | Comments and reactions | P2 | open | contracts, viewers, page | L | new public images, new contract |

### Next

1. PX-03 (page only, quick) and PX-01 (helps images survive on the network).
2. PX-02, the big one: write its format into AGENTS.md first.

## Done

| ID | Task | Priority |
|---|---|---|

## Adding a task

Copy [TEMPLATE.md](TEMPLATE.md) to `PX-NN-short-name.md` with the next free
number, fill it in, and add a row above in priority order. When a task's status
changes, update both its file and its row here.
