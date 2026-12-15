# Changelog

All notable changes to Holdall are documented here. Versions before 0.4.0 were milestones, built from source only.

## [Unreleased]

### Added
- **Batch Rename with live preview** for Holdall-created shelf items: Replace Text (case-insensitive or case-sensitive), Add Text (prefix or suffix before extension), and sequential Format numbering with automatic zero-padding and atomic same-folder swap/chain handling.
- **Image actions**: Resize presets (`50%`, `1920 px`, `1280 px`), Shrink Image (JPEG), Convert to PNG/JPEG/HEIC, Strip Metadata (EXIF/GPS), Extract Text (OCR), and Images to PDF.
- **PDF actions**: Merge PDFs and Password-Protect PDF (non-destructive encrypted copies).
- **In-shelf instant filter (`⌘F`)** from collapsed or expanded shelves with layered `Esc` navigation.
- **Move to New Shelf** action transferring selected items, security-scoped access tokens, warm bookmarks, and known link keys onto a new shelf.
- **Shelf ergonomics**: Undo last item removal (`⌘Z`) with quiet status hints, paste onto shelf (`⌘V`), copy all (`⌘C`), edge docking shortcuts (`⌘←` / `⌘→`), label-tinted drop rings and hover highlights, sort options, and menu-bar icon drop target.
- **Accessibility & onboarding**: Live Increase Contrast and Reduce Transparency backdrop support, VoiceOver parity in grid/list views and collapsed shelf custom actions, Welcome window, and About window.
- **CI Release check**: GitHub Actions now verifies both Debug and Release builds alongside strict formatting lint and unit tests.
- **Downloads**: Releases come as a disk image for Apple silicon and Intel, and "Check for Updates…" in the menu opens the newest one.

### Performance & Reliability
- **Sub-20ms large-shelf responsiveness**: Kept warm security-scoped bookmarks across restored shelves, switched shelf archives to compact JSON, animated incremental grid/list diffs (`ListDiff`) respecting Reduce Motion, and eliminated main-thread disk/UTF-16 scans on 1,000-item drops and table refreshes.
- **Hung-volume resilience**: Hardened volume backoff, off-screen/on-screen read promotion, dead-drive open guards, and non-blocking scroll retries (ADR 0022).
- **Recent Shelves safety**: Added confirmation prompt before clearing Recent Shelves.
- **Saving never freezes the app**: Closing, pinning and quitting wait for files in the background (ADR 0024). Closing right after dropping 1,000 files no longer stalls Holdall for most of a second.
- **Quitting asks before it loses anything**: When some files are unavailable or shelves can't be written, Holdall offers Retry, Cancel and Quit Anyway, and Cancel leaves every shelf open.
- **One bad file no longer affects the rest**: A file that is missing or on a drive that stopped answering is the only one left out of a save, on pinned shelves too.

### Fixed
- Moved files stay on their shelf when their new location can't be reached, after undo and repeated moves too, and a different file in the old place is never taken for them.
- Files that arrive after their shelf closed are kept even while a network drive is stuck.
- Reopen Last Shelf passes over a shelf whose files are out of reach instead of stopping at it.
- Quitting right after dropping files together with a link file keeps them all.
- Quit waits for files sent to a hidden pinned shelf. If the shelf can't open, the files go to a new shelf.
- Quitting during a link preview keeps the link. Quitting during Move, Rename or Trash waits for the result.
- Reopening a shelf keeps distinct link files accepted from a slow drive even if they point to the same page.
- Showing a pinned shelf while it is still saving cancels the pending hide.
- Watched folders retry unreadable files and keep making progress through large batches on slow drives.
- A shelf returns to its own width when its list closes, and docks flush with the screen edge again.
- Copy Text no longer crashes on a very large text file that starts with a byte-order mark.

## [v0.3] — More Ways In

- `holdall://` URL scheme for opening, showing, reopening shelves, and adding text/links; Copy Link for pinned shelves (ADR 0016).
- macOS Services menu integration ("Add to Holdall Shelf") (ADR 0017).
- Apple Shortcuts actions for creating shelves, adding files/links/text/images, showing pinned shelves, reopening, and closing all (ADR 0018).
- macOS Share Extension ("Holdall") (ADR 0019).
- Watched folders with filtering rules and built-in "Watch Screenshots…" preset (ADR 0020).
- Command palette (`⌘K`) and Actions menus for file copy/move to saved folders, Zip compression, Move to Trash, Copy Path, and Copy Text (ADR 0021).

## [v0.2] — Shelf Ergonomics

- Expandable in-place Item List (grid and list modes) with Quick Look, inline rename for Holdall-created items, folder browsing, and single-item drag-out (ADR 0006).
- Pin, rename, and color-code shelves; Recent and Pinned shelves in the menu bar (ADR 0010).
- Screen-edge docking with snapping, fling-to-dock, and multi-shelf stacking (ADR 0009).
- Global keyboard shortcuts, default shelf placement, ignored-apps list, notch drop target, automatic materialized-item cleanup, and native Settings window (ADR 0011–0015).

## [v0.1] — Core Loop

- Sandboxed, zero-permission macOS menu-bar app with shake-to-open and modifier-key drag triggers (ADR 0001–0003).
- Floating non-activating Liquid Glass shelves (macOS 26+) with blurred fallback on macOS 14–15.
- Support for files, file promises, inline images, text, and web links with rich previews, duplicate detection, and bookmark-based Recent Shelf restore (ADR 0004–0005, ADR 0007–0008, ADR 0014).
