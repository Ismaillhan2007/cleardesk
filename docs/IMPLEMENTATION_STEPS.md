# Implementation Steps & Milestones

This document tracks the step-by-step engineering plan for **ClearDesk** so any human or AI agent can see what is built, what is verified, and what comes next.

---

## Phase 1: Foundation, Docs & Security Guardrails
- [x] Create project structure (`ClearDeskCore`, `ClearDeskApp`, `ClearDeskCoreTests`).
- [x] Author `AGENTS.md`, `docs/STACK_AND_PRINCIPLES.md`, `docs/SECURITY.md`, and `docs/IMPLEMENTATION_STEPS.md`.
- [x] Configure strict `.gitignore`, safe `.env.example`, and automated `.githooks/pre-commit` secret scanner.

## Phase 2: Core Engine & Cybersecurity Layer (`ClearDeskCore`)
- [x] `DeskItem` model (Desktop vs Vault location, file kind, pinned state, settling state, macOS package detection).
- [x] `PathGuard` security module (root containment checks, traversal rejection, symlink safety, temporary & `.icloud` stub filtering).
- [x] `TransactionLog` (atomic `0600` append-only audit log for sweep batches & 1-click Undo).
- [x] `FileVaultEngine` (collision-safe atomic sweeps, single-item move/restore, pin persistence, batch undo).
- [x] `DesktopWatcher` (macOS `FSEvents` real-time observer with 2-second stability debounce).

## Phase 3: Native macOS SwiftUI Application (`ClearDeskApp`)
- [x] `ClearDeskViewModel` bridging `DesktopWatcher` and `FileVaultEngine` on `@MainActor`.
- [x] `SidebarView` (Apple HIG translucent `NavigationSplitView` sidebar: Locations, Kinds, Auto-Sweep toggle).
- [x] `FileGridView` (spacious Finder-style icon grid with real `NSWorkspace` icons, double-click open, right-click native context menu, Spacebar Quick Look).
- [x] `QuickLookHelper` (native `Quartz.QuickLookUI` `QLPreviewPanel` integration).
- [x] `ClearDeskApp` entry point with unified toolbar, `.searchable`, **Sweep Desktop** button, Undo toast, and quiet `MenuBarExtra`.

## Phase 4: Automated Verification & Public GitHub Setup
- [x] Unit tests in `ClearDeskCoreTests` covering path traversal attacks, symlink containment, `.icloud`/temp file skipping, collision-safe renames, pinned item protection, and full sweep/undo round-trips.
- [x] `swift build` and `swift test` passing cleanly on macOS.
- [x] Git initialization, pre-commit hook activation, and push to public GitHub repository.

## Phase 5: Next Enhancements (Post-MVP)
- [ ] Bundle as a signed `.app` with Hardened Runtime and custom macOS AppIcon.
- [ ] Optional Launch-at-Login (`SMAppService`) toggle.
- [ ] Optional dated sweep groupings (e.g., *Today*, *This Week*) inside Vault.
- [x] `⌘Z` undoes the last sweep.
- [ ] Global hotkey to sweep the Desktop.

## Phase 6: Whole-Mac File Manager (2.0)

### Where 1.0 stood
A review of the eight earlier commits, `d28a179` to `ff71e1b`:

| Commit | Added | In 2.0 |
| :--- | :--- | :--- |
| `d28a179` | Sweep engine, `PathGuard`, undo log, first UI | Engine kept, UI replaced |
| `5b373e8`, `9e7dba0` | App icon, `.app` and `.dmg` scripts | Kept, plus new permissions |
| `67487ee` | Ranked search in Desktop and Vault | Same ranking, now for the whole Mac |
| `d5b33e7` | License, security policy, contributing guide | Updated |
| `8c41e0d`, `30b6fd1`, `ff71e1b` | Moving, folder navigation, multi-select, rename | Rebuilt for any folder |

What held it back: `PathGuard` limited every action to Desktop and Vault, SwiftUI drags carried text that other apps couldn't accept, and only some actions could be undone.

### Decisions
- **Two guards, not one looser guard.** Sweeps run unattended, so they keep the strict `PathGuard`. The browser gets `MutationGuard`.
- **AppKit file views.** SwiftUI on macOS 14 can't drag several files at once.
- **Finder is untouched.** ClearDesk registers as an *alternate* folder viewer only.
- **In-memory index.** One bucket per folder, so a change re-reads only that folder. Searching 303,000 files took 0.04 to 0.3 seconds for name queries on a 4-core Linux machine.

### Steps
- [x] Core: guard, listing, sorting, history, operations with undo and redo, batch rename, ZIP, search index and filters, preferences.
- [x] Fixed in the sweeper: a failed undo no longer loses its log entry, moves that finish before a failure can be undone, and an edited log file can't move files outside Desktop and Vault.
- [x] App: four views, tabs, sidebar, path and status bars, inspector, menus, shortcuts, Trash, tags, drives, servers.
- [x] Docs: user guide, updated security model and agent rules.
- [x] Core tests pass on macOS (50), and GitHub runs them on every push.
- [x] App builds, installs, and opens on a Mac.
- [x] Code review fixes: failed replaces put the original back, half-finished undos can be resumed, undo waits for running operations, Put Back checks it has the right item, and dotted folder names survive ZIP.
- [x] Installer: the version passed to `build_dmg.sh` also reaches the app inside, and the disk image is verified.
- [ ] **Finish the Mac checklist below by hand.**
- [ ] Publish a 2.0.0 release.

### Mac checklist
1. `swift build && swift test`
2. `./scripts/build_dmg.sh`, open the `.dmg` in `dist/`, and install from it
3. In a scratch folder: create, rename, drag several files into a folder, `⌘Z`, `⇧⌘Z`.
4. Repeat in all four views. Drag files to and from Finder.
5. Change only the letter case of a name (`notes` → `Notes`).
6. Move an item to the Trash, put it back, then delete one from the Trash.
7. Search This Mac and one folder, and try `kind:pdf`.
8. Sweep the Desktop and undo it.
9. Compress two files, then expand the ZIP.
10. Start a large copy and press `⌘Z` before it ends. ClearDesk should ask you to wait.
