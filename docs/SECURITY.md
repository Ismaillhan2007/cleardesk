# Cybersecurity & Data Protection Architecture (`SECURITY.md`)

Even though **ClearDesk** is a personal-use macOS app, it manages sensitive personal files on `~/Desktop` and lives in a **public GitHub repository**. Defense-in-depth is mandatory across both the **runtime app** and the **development / repository workflow**.

---

## 1. Environment & Secret Hygiene (`.env` Protection)

1. **Zero Secrets in Git:**
   - `.gitignore` explicitly excludes `.env`, `.env.*` (except `.env.example`), `*.pem`, `*.key`, `*.p12`, `*.mobileprovision`, and macOS `.DS_Store` files.
   - Only `.env.example` (containing non-sensitive placeholder documentation) may ever be committed.
2. **Strict File Permissions for Local `.env`:**
   - If a local `.env` file is used for developer overrides (e.g., custom test vault path), it MUST be created with owner-only permissions:
     ```bash
     chmod 600 .env
     ```
   - Never store credentials, API keys, or tokens in `.env` for ClearDesk—the app is 100% offline and requires zero cloud secrets.
3. **Automated Pre-Commit Secret Scanner (`.githooks/pre-commit`):**
   - Before every commit, the local pre-commit hook blocks:
     - Any staged `.env` or private key file.
     - High-risk secret patterns (GitHub tokens `ghp_`/`github_pat_`, AWS keys `AKIA`, private key headers `BEGIN PRIVATE KEY`, `sk-` API keys, Slack tokens `xox…`).
   - Activate with: `git config core.hooksPath .githooks`.

---

## 2. Runtime Cybersecurity Protection Layers

### Layer 1: Strict Path Boundary & Symlink Escape Defense (`PathGuard`)
- **Threat:** A malicious or accidental symlink (`~/Desktop/link -> /etc` or `~/Desktop/../../Sensitive`) or path-traversal filename could trick a file manager into moving or exposing system files outside `~/Desktop` and `~/DesktopVault`.
- **Control:**
  - Every operation passes through `PathGuard`.
  - Paths are standardized and canonicalized (`standardizedFileURL`) and verified to sit strictly inside the allowed root directory (`desktopRoot` or `vaultRoot`).
  - Symlinks are **never followed recursively**; a symlink on Desktop is treated strictly as the link entry itself (or refused if it attempts boundary escape).
  - Control characters, null bytes (`\0`), and path separators inside item names are rejected.

### Layer 1b: Protected Locations (`MutationGuard`)
- **Threat:** The browser can open any folder, so a slip or a disguised symlink could damage macOS or the user's main folders.
- **Control:**
  - `/System`, `/usr` (except `/usr/local`), `/bin`, `/sbin`, `/dev`, and `/etc` can't be changed at all.
  - Volume roots, `/Applications`, `/Users`, `/Library`, and home folders such as `Documents` can be written into but never moved, renamed, or trashed themselves.
  - Symlinks in the parent path are resolved first, and comparison ignores case.
  - `/System/Volumes/Data/…`, macOS's longer spelling of the same folders, is treated like the short form.
  - `deletePermanently` accepts only direct children of the Trash and rejects the whole request if any item isn't one.
  - System tools (`ditto`, `mdfind`) run with argument arrays, never through a shell, and Spotlight text is escaped.

### Layer 2: Atomic Operations & Zero-Overwrite Invariant
- **Threat:** Partial moves, race conditions, or filename collisions causing silent data loss.
- **Control:**
  - Same-volume moves use atomic filesystem renames.
  - Destinations are verified non-existent before moving; collisions automatically receive a safe numeric suffix (`Report (2).pdf`).
  - Temporary/incomplete files (`.crdownload`, `.download`, `.part`, `.tmp`, `~$*`) and iCloud Drive evicted stubs (`.icloud`) are strictly skipped so in-flight downloads or cloud placeholders are never corrupted.

### Layer 2b: Recovery When Something Fails Part-Way
- **Threat:** A full disk, an unreadable file, or a disconnected drive stops an operation in the middle.
- **Control:**
  - **Replace:** the existing item goes to the Trash first. If the copy or move then fails, it is put back, and an unfinished copy goes to the Trash.
  - A failed move between drives never discards what already arrived, because it may be the only complete copy.
  - Whatever can't be put right is recorded, so Undo can still reach it.
  - **Undo:** if it stops half-way, the rest stays available to try again. Undo and redo don't start while another file operation is running.
  - **Put Back** compares the item's file number, so a different file with the same name isn't sent to the wrong folder.

### Layer 3: Restrictive POSIX File Permissions (`0700` / `0600`)
- **Threat:** Other local user accounts or unprivileged processes reading ClearDesk's vault metadata or transaction history.
- **Control:**
  - `~/DesktopVault` and ClearDesk's internal state directory (`~/Library/Application Support/ClearDesk`) are created with `0700` (owner read/write/execute only).
  - The transaction log (`transactions.jsonl`), pinned-items config (`state.json`), and browser settings (`browser.json`) are written atomically with `0600` (owner read/write only).

### Layer 4: Zero Network & Zero Supply-Chain Surface
- **Threat:** Exfiltration of private filenames/documents or compromised third-party dependencies.
- **Control:**
  - **No outbound network requests** (Connect to Server hands the address to macOS)—ClearDesk never phones home, never collects analytics, and never imports network SDKs.
  - **Zero third-party packages** in `Package.swift`.

### Layer 5: macOS OS-Level Protections (Distribution Readiness)
- When packaged as a `.app` bundle for daily use:
  - Enable **Hardened Runtime** (prevents dylib injection and memory tampering). `scripts/build_dmg.sh` does this when `CODESIGN_IDENTITY` names a Developer ID certificate; default builds are ad-hoc signed without it.
  - Rely on macOS **TCC (Transparency, Consent, and Control)** so the OS explicitly prompts the user to grant `Desktop Folder` access.
  - Full Disk Access is optional. Without it, ClearDesk works except for the Trash and other folders macOS protects.
  - Treat macOS bundles (`.app`, `.pages`, `.key`, `.rtfd`) as atomic packages—never reach inside and split their contents.
