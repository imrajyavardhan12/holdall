# Roadmap

Each milestone ships something usable on its own.

## v0.1 — Core loop

Built. Two checks need doing by hand before it counts as done, marked below.

- [x] Menu-bar app (no Dock icon), launch at login
- [x] Shake-to-open during any content drag, three sensitivities; optional modifier-key trigger
- [x] Floating, non-activating shelf on every Space and over full-screen apps
- [x] Drop files, file promises, images, text, web links; non-file content saved as real files
- [x] Drag items back out; shelf closes after a move, stays after a copy
- [x] Recent-shelf archive with bookmark-based restore that follows moved files
- [x] Liquid Glass shelf (macOS 26+), Glass/Clear styles, blurred fallback on macOS 14–15
- [x] Content previews: Quick Look thumbnails for files and images; page title and preview image for links
- [x] Link artwork by quality (preview image, site badge, or plain icon)
- [x] Pictures dropped as bytes named from their alt text or source file; duplicates on a shelf pointed out
- [x] Browser drags: inline image bytes preferred over file promises; promise timeout with fallback
- [x] Item pile: newest in front, older items fanned at alternating angles, photo-card previews, drop-in spring
- [x] Drop feedback: animated accent ring with glow, pile lift, "Drop to Add" caption, flash on drop
- [x] Count badge, hover-only close button, fade in/out, dimmed pile while dragging out; Reduce Motion respected
- [ ] Manual QA pass on real drags (Finder ✅, Safari ✅, Brave ✅, Photos, Mail)
- [ ] Verify quarantine attributes on materialized files never trigger Gatekeeper prompts when opened
  (debug build on macOS 27, 2026-10-22: the sandbox quarantines every file Holdall writes, and a quarantined
  `.webloc` and `.txt` open without a prompt; ADR 0007 lists what is still to check, including a downloaded
  release build and a link file AirDropped to another Mac)
- [x] App icon and menu-bar glyph, drawn in code (ADR 0014)

## v0.2 — Shelf ergonomics

- [x] Item list: expands the shelf in place into a grid or list with Quick Look, rename (Holdall-created items),
  remove, reveal in Finder, open, copy, drag-out of single items, and read-only folder browsing (ADR 0006)
- [x] Pin, rename and color shelves; recent and pinned shelves in the menu (ADR 0010)
- [x] Dock shelves to the left/right screen edge, with snapping and fling-to-dock (ADR 0009)
- [x] Global keyboard shortcuts (new shelf, new shelf from clipboard, reopen last, close all) (ADR 0011)
- [x] Default shelf location; ignored-apps list for the shake gesture (ADR 0013)
- [x] Drop target over the MacBook notch (ADR 0015)
- [x] Clean up materialized item files that no shelf or archive references any more
- [x] Settings window replacing the menu-based settings, with recordable shortcuts and a docking switch (ADR 0012)

## v0.3 — More ways in

- [x] `holdall://` links: open, reopen and show shelves, add text and web links; Copy Link for pinned shelves (ADR 0016)
- [x] "Add to Holdall Shelf" in the Services menu: files, text, links and images (ADR 0017)
- [x] Shortcuts actions: new, add (files, folders, text, pictures), add links, show pinned, reopen, close all (ADR 0018)
- [x] "Holdall" in the Share menu: files, pictures, links and text (ADR 0019). Checked with scripted shares and
  by hand from Finder, Safari and selected text; Photos needs another pass by hand
- [x] Watched folders with rules (name, extension, kind, size, screenshot); each fills a pinned shelf of its own (ADR 0020)
- [x] Screenshot shelf: "Watch Screenshots…" in Settings › Folders (ADR 0020). A real screenshot and a real browser
  download still need a check by hand

## v0.4 — Actions

- [x] Command palette over shelf items (⌘K), and an Actions submenu in the item and shelf menus (ADR 0021)
- [x] Files: compress (zip), copy/move to a saved folder, move to Trash, copy path/text (ADR 0021). Moving real
  files to the Trash, and Put Back, still need a check by hand
- [x] Files: batch rename (Holdall-created items, with live preview)
- [x] Image: convert (PNG, JPEG, HEIC), to PDF, strip metadata, extract text (OCR), resize presets, shrink (JPEG)
- Image: stitch
- [x] PDF: merge, password-protect
- User scripts (sandbox-approved script folder), saved presets and chained actions

## v0.5 — Sharing

- Upload and copy link: S3 / S3-compatible first, then Dropbox, Google Drive, OneDrive, Imgur
- Upload history with revoke; credentials in the Keychain

## v1.0 — Release

- [x] Release pipeline: universal disk image, built, checked and drafted by GitHub from a tag (ADR 0025)
- Signed with Developer ID, notarized DMG, Sparkle auto-updates, Homebrew cask (needs a paid Apple membership)
- Onboarding, localization, accessibility audit
- On-device shelf naming with Apple Intelligence (macOS 26+, metadata only, opt-in)
