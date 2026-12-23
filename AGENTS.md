# ClearDesk — Agent Instructions (`AGENTS.md`)

This document is the authoritative entry point for any AI coding agent or contributor working on **ClearDesk**, a native macOS file manager for the whole Mac, with fast ranked search and a Desktop sweeper.

Read the companion docs before making changes:
- [docs/STACK_AND_PRINCIPLES.md](docs/STACK_AND_PRINCIPLES.md) — Approved stack, Apple HIG rules, and software engineering principles.
- [docs/SECURITY.md](docs/SECURITY.md) — Mandatory cybersecurity layers, `.env` hardening, and filesystem safety invariants.
- [docs/IMPLEMENTATION_STEPS.md](docs/IMPLEMENTATION_STEPS.md) — Phased implementation roadmap and verification checklist.

---

## 1. What We Are Building

ClearDesk is two things in one app:

- **The browser:** a Finder-style file manager (icons, list, columns, gallery, tabs, tags, Trash, search). It works *beside* Finder and must never disable, modify, or script it.
- **The desk sweeper**, the original feature:

1. **Live Mirror (`~/Desktop`):** Watches `~/Desktop` in real time using macOS `FSEvents` with a 2-second stability debounce so unfinished downloads or newly created `untitled folder` entries are never interrupted.
2. **Atomic Vault (`~/DesktopVault`):** Moves settled, unpinned items off `~/Desktop` into `~/DesktopVault` via same-volume APFS atomic `rename()` (< 1 ms, 0 bytes duplicated).
3. **1-Click Undo & Restore:** Every sweep is recorded in an append-only transaction log (`0600` permissions) so sweeps can be undone and individual items can be restored to `~/Desktop` anytime.
4. **Native Apple macOS UX:** SwiftUI for the window, sidebar, toolbar, and sheets. AppKit (`NSCollectionView`, `NSOutlineView`) for the file area, because multi-file drag, drop highlighting, and inline rename need it on macOS 14.

---

## 2. Repository Layout

```text
cleardesk/
├── AGENTS.md                        # Agent entry point & strict rules
├── README.md                        # User-facing overview & setup
├── Package.swift                    # Swift 6 Package Manager manifest (macOS 14+)
├── .env.example                     # Safe config template (never commit real .env)
├── .gitignore                       # Strict secret, env, and build ignore rules
├── .githooks/
│   └── pre-commit                   # Automated secret & .env leak prevention hook
├── .github/workflows/ci.yml         # Builds, tests, and packages on macOS for every push
├── scripts/
│   ├── build_app.sh                 # dist/ClearDesk.app (optional version argument)
│   ├── build_dmg.sh                 # dist/ClearDesk-<version>.dmg and its checksum
│   └── generate_icon.swift          # App icon
├── docs/
│   ├── STACK_AND_PRINCIPLES.md      # Stack rules & engineering standards
│   ├── SECURITY.md                  # Cybersecurity protection layers
│   ├── USER_GUIDE.md                # How to use the app, shortcuts, limits
│   └── IMPLEMENTATION_STEPS.md      # Documented build steps & milestones
├── Sources/
│   ├── ClearDeskCore/               # Testable core, no UI
│   │   ├── Browse/                  # Listing, sorting, grouping, history, folder watcher
│   │   ├── Engine/                  # FileOperations + undo (browser), FileVaultEngine (sweeper), ZIP, batch rename
│   │   ├── Models/                  # FileItem (browser), DeskItem (sweeper)
│   │   ├── Search/                  # FileIndex, SearchQuery filters
│   │   ├── Security/                # MutationGuard (browser), PathGuard (sweeper)
│   │   └── Storage/                 # Preferences, sweep transaction log
│   └── ClearDeskApp/                # macOS app
│       ├── Models/                  # AppServices (shared), BrowserModel (per window), DeskCenter (sweeper)
│       ├── FileViews/               # AppKit icon grid, list/columns, menus, keyboard, rename field
│       ├── Views/                   # SwiftUI window, sidebar, bars, inspector, sheets
│       └── Support/                 # Quick Look, thumbnails, tags
└── Tests/
    └── ClearDeskCoreTests/          # Unit & security boundary tests
```

---

## 3. Non-Negotiable Agent Rules

1. **Zero Data Loss Above All Else:**
   - Never silently overwrite an existing file or folder. Always resolve collisions with deterministic suffixes (`Name (2).ext`).
   - Never hard-delete user data. The single exception is `FileOperations.deletePermanently`, which accepts only items directly inside the Trash and runs only after the user confirms.
   - Every browser change goes through `FileOperations` and is recorded for undo.
   - When an operation fails part-way, put the original back. Record whatever can't be put right so it stays undoable. Test the failure, not just the success.
   - Background file work goes through `AppServices.perform` or `transfer`, which make undo and redo wait.
   - Sweeps always ignore temporary/incomplete files (`.DS_Store`, `.crdownload`, `.download`, `.part`, `.tmp`, `~$*`, `.icloud` stubs).
2. **Strict Boundary Enforcement:**
   - Sweeper operations MUST pass through `PathGuard`: canonicalized, no `..` traversal, no symlink escapes outside Desktop and Vault.
   - Browser changes MUST pass through `MutationGuard`: system locations, volume roots, and the home folder's main folders can't be moved, renamed, or trashed. Reading is limited only by macOS permissions.
3. **No Secret / `.env` Leaks:**
   - Never commit `.env`, `.env.local`, keys, tokens, or personal paths.
   - Keep `.githooks/pre-commit` enabled (`git config core.hooksPath .githooks`).
4. **Native macOS Design Discipline:**
   - Follow Finder's conventions for layout, shortcuts, and drag behavior, so nothing has to be relearned. Beyond those, keep the UI minimal: no debug or telemetry banners.
5. **Architecture Separation:**
   - `ClearDeskCore` must remain UI-agnostic (`Foundation`, `CoreServices`) and 100% unit-testable in isolated temporary directories.
   - `ClearDeskApp` handles SwiftUI presentation, `NSWorkspace`, and `QuickLookUI`.

---

## 4. Build, Test, and Run Commands

```bash
# Enable local security pre-commit hook
git config core.hooksPath .githooks

# Build everything
swift build

# Run all unit & security tests
swift test

# Run the native macOS app
swift run ClearDeskApp

# Package the app, or an installer, into dist/
./scripts/build_app.sh
./scripts/build_dmg.sh 2.0.0
```
