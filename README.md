# ClearDesk

**A native macOS file manager with fast search, smooth drag and drop, and a one-click clean Desktop.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/Platform-macOS%2014%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![100% Offline](https://img.shields.io/badge/Network-100%25%20Offline-brightgreen)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-Zero-brightgreen)

---

## What It Does

- **Browse your whole Mac:** Applications, Documents, Downloads, iCloud Drive, external drives, servers, tags, and Trash, in Icon, List, Column, or Gallery view, with tabs, a path bar, and Quick Look.
- **Better search (`⌘F`):** ranked results as you type across your files, including near-spellings, plus filters such as `kind:pdf size:>10mb date:week` and matches inside documents.
- **Smooth organizing:** drag several files at once, folders that open when you hover, animated changes, inline naming for new files and folders, batch rename, ZIP, tags, and full undo and redo.
- **Clean Desktop:** **Sweep Desktop** moves unpinned items into `~/DesktopVault` instantly, and you can undo it.
- **Works alongside Finder:** nothing about Finder is changed. The [User Guide](docs/USER_GUIDE.md#what-finder-still-does) lists the few things only Finder can do.

> **Status of 2.0:** the whole-Mac file manager is new. It builds and runs on macOS, and automated tests cover its core logic on every push. The interface is still being checked by hand; see the [Mac checklist](docs/IMPLEMENTATION_STEPS.md#mac-checklist).

---

## Security & Trust

ClearDesk is **open-source under the MIT License** so anyone can inspect every line of code before building it:
- **Offline:** ClearDesk makes no network requests and collects no analytics. **Connect to Server** hands the address you type to macOS.
- **Zero Third-Party Packages:** Uses only native Apple macOS frameworks (`Foundation`, `SwiftUI`, `AppKit`, `CoreServices`, `Quartz`).
- **Guarded Changes:** system locations and your main folders can't be moved, renamed, or trashed (`MutationGuard`), and sweeps can't leave Desktop and Vault (`PathGuard`).
- **Nothing Overwritten:** name clashes ask first, and a replaced item goes to the Trash. If a copy or move fails part-way, the original goes back where it was. The only permanent delete is from the Trash, after you confirm.
- **Owner-Only Permissions:** Vault and local metadata use `0700` / `0600` POSIX permissions.

Read [SECURITY.md](SECURITY.md) and [docs/SECURITY.md](docs/SECURITY.md) for the full security model.

---

## Install on Your Mac

### Option 1: Direct Download (Apple Silicon)
1. Download the **`ClearDesk-….dmg`** file from the **[Latest Release](https://github.com/Ismaillhan2007/cleardesk/releases/latest)**.
2. Open the `.dmg` and drag **ClearDesk** into **Applications**. If you're updating, quit ClearDesk first and choose **Replace**.
3. Launch **ClearDesk** from **Spotlight (`⌘Space` → ClearDesk)** or **Applications**.

> **Check the version:** the full file manager starts at 2.0.0. A 1.0.0 download contains only the Desktop sweeper; use Option 2 if that is the newest one listed.

> **First-Launch Note (Ad-Hoc Signed Open-Source Build):** Because this indie open-source release is ad-hoc signed rather than Apple-notarized, macOS Gatekeeper may ask you to confirm on first launch. Open **Applications**, **right-click ClearDesk → Open**, or run `xattr -cr /Applications/ClearDesk.app`. You can also verify the download by saving its `.sha256` file next to it and running `shasum -a 256 -c ClearDesk-*.dmg.sha256`, or build directly from source below.

### Option 2: Build From Source
**Requirements:** macOS 14.0+ and Xcode 16 or its Command Line Tools (`xcode-select --install`).

```bash
# 1. Clone the repository
git clone https://github.com/Ismaillhan2007/cleardesk.git
cd cleardesk

# 2. Build ClearDesk.app (or ./scripts/build_dmg.sh 2.0.0 for a .dmg)
./scripts/build_app.sh

# 3. Quit ClearDesk if it's open, then install and launch
rm -rf /Applications/ClearDesk.app
cp -R dist/ClearDesk.app /Applications/
open /Applications/ClearDesk.app
```

> **Permissions:** macOS asks for access to Desktop, Documents, Downloads, and drives. Click **Allow**. The Trash also needs Full Disk Access; see [First launch](docs/USER_GUIDE.md#first-launch).

---

## Development & Testing

```bash
# Enable the local pre-commit secret & .env guard
git config core.hooksPath .githooks

# Run all core engine, search, and security unit tests
swift test
```

Both scripts take an optional version number, for example `./scripts/build_dmg.sh 2.0.1`. The results land in `dist/`, which Git ignores. GitHub builds and tests every push and pull request.

## Documentation
- **[docs/USER_GUIDE.md](docs/USER_GUIDE.md)** — How to use ClearDesk, shortcuts, search filters, and limits.
- **[AGENTS.md](AGENTS.md)** — Architecture map and engineering rules.
- **[docs/STACK_AND_PRINCIPLES.md](docs/STACK_AND_PRINCIPLES.md)** — Tech stack, Apple HIG rules, and coding principles.
- **[docs/SECURITY.md](docs/SECURITY.md)** — Cybersecurity protection layers and `.env` hardening.
- **[docs/IMPLEMENTATION_STEPS.md](docs/IMPLEMENTATION_STEPS.md)** — Implementation milestones and roadmap.
- **[CONTRIBUTING.md](CONTRIBUTING.md)** — How to contribute.

## License
Released under the [MIT License](LICENSE).
