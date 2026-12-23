# ClearDesk User Guide

ClearDesk is a file manager for your whole Mac, with faster filename search than Finder and a one-click Desktop sweep.
**Finder stays exactly as it is.** ClearDesk doesn't replace, disable, or reconfigure it, so you can use both side by side.

## First launch

1. Install the app (see the [README](../README.md#install-on-your-mac)).
2. macOS asks for access to Desktop, Documents, Downloads, and external drives as ClearDesk first reads them. Click **Allow**.
3. For the Trash and other protected folders, open **System Settings → Privacy & Security → Full Disk Access** and turn on ClearDesk. **ClearDesk → Settings…** has a button that takes you there.

If you build from source, macOS may ask again after each rebuild, because every local build gets a new signature.

## Finding your way around

- **Sidebar:** Recents, favorites (Applications, Desktop, Documents, Downloads…), the Desktop & Vault tools, iCloud Drive, drives and servers, Trash, and tags. Right-click a folder and choose **Add to Sidebar** to add it. Drag favorites to reorder them.
- **Views:** Icons, List, Columns, Gallery (`⌘1` to `⌘4`). Each folder remembers its own view and sorting. **View → Use as Default View** applies the current one everywhere.
- **Tabs:** `⌘T`, or right-click a folder → **Open in New Tab**.
- **Path bar:** click any folder in it to jump there, or drop files on it.

## Creating, moving, renaming

- **New folder:** `⇧⌘N`. **New text file:** `⌥⌘N`. The **+** button also offers Markdown, CSV, JSON, HTML, and more. The new item appears with its name ready to type.
- **Move:** drag onto a folder, the sidebar, the path bar, or another window. Hold still over a folder and it opens.
  - Same drive: moves. Different drive: copies. Hold `⌥` to always copy, `⌘` to always move.
- **Copy and paste:** `⌘C` then `⌘V` copies. `⌘C` then `⌥⌘V` moves.
- **Rename:** `Return`. With several items selected, you get a batch rename: replace text, add text, or number them.
- **If a name is taken:** choose Keep Both, Replace (the old item goes to the Trash), Skip, or Stop.
- **Undo:** `⌘Z` reverses moves, copies, renames, new items, Trash, compressing, and sweeps. `⇧⌘Z` redoes. The list is cleared when you quit. Tag and lock changes aren't undoable.
  - While files are still being moved or copied, wait for that to finish or stop it before undoing.
  - If an undo can't finish, for example because a file was moved elsewhere, fix that and press `⌘Z` again. If it still can't continue, ClearDesk skips that step.

## Searching

Type in the search field. Results rank by exact name, then start of name, start of a word, anywhere in the name, all words in any order, and near-spellings. Files that contain your text *inside* them follow under **Found Inside Files**.

Switch between **This Mac** and the current folder below the toolbar. Narrow results with filters:

| Filter | Example |
| :--- | :--- |
| `kind:` | `kind:pdf`, `kind:image`, `kind:folder`, `kind:video`, `kind:code`, `kind:app` |
| `ext:` | `ext:docx` |
| `size:` | `size:>10mb`, `size:<500kb` |
| `date:` | `date:today`, `date:week`, `date:month`, `date:year` |

Example: `invoice kind:pdf date:month`

"This Mac" covers your home folder, iCloud Drive, and Applications. It leaves out `~/Library`, hidden files, and dependency folders such as `node_modules`. To search an external drive, open it and choose its name instead of This Mac.

## Sweeping the Desktop

Open **Desktop & Vault** (or Desktop) and click **Sweep Desktop**. Unpinned items move to `~/DesktopVault`. Right-click to **Pin to Desktop**, **Move to Vault**, or **Restore to Desktop**. Automatic sweeping is in Settings. The menu bar icon can sweep without a window open, and can undo the last sweep even after a restart.

## Keyboard shortcuts

| Action | Keys | Action | Keys |
| :--- | :--- | :--- | :--- |
| Quick Look | `Space` | Back / Forward | `⌘[` / `⌘]` |
| Open | `⌘O` or `⌘↓` | Enclosing folder | `⌘↑` |
| Get Info | `⌘I` | Go to Folder | `⇧⌘G` |
| Duplicate | `⌘D` | Connect to Server | `⌘K` |
| Move to Trash | `⌘⌫` | Home / Desktop / Applications | `⇧⌘H` / `⇧⌘D` / `⇧⌘A` |
| Empty Trash | `⇧⌘⌫` | Downloads | `⌥⌘L` |
| New window / tab | `⌘N` / `⌘T` | Show hidden files | `⇧⌘.` |
| Copy pathname | `⌥⌘C` | Path bar / Status bar | `⌥⌘P` / `⌘/` |

Typing letters jumps to the first matching name.

## What Finder still does

macOS reserves some jobs for Finder, or offers other apps no way to do them:

- Drawing the icons on your desktop picture, and the Open/Save dialogs inside other apps.
- Opening folders by default. ClearDesk is offered under **Open With**, but system "Show in Finder" commands go to Finder.
- The AirDrop window. Sending works through **Share → AirDrop**.
- Syncing iPhones and iPads, burning discs, and sync badges from apps such as Dropbox.
- **Put Back** for things Finder deleted. ClearDesk can only put back what it moved to the Trash itself, and only while that same item is still there.

Not built yet: merging two folders with the same name, Smart Folders, editing permissions or comments, custom tag names in the sidebar, byte-level progress for one large file, and emptying the Trash of external drives.

## Problems?

| What you see | What to do |
| :--- | :--- |
| "Can't Open This Folder" | Turn on Full Disk Access, then click **Try Again**. |
| Search misses recent files | Wait for "Still reading your files" to go away. This happens once per launch. |
| "Wait for the current file operation to finish" | Undo and redo pause while files are being moved, copied, or zipped. Wait, or stop the transfer. |
| "…is a protected location" | ClearDesk won't move or rename system folders, or your main folders such as Documents. Their contents are fine to change. |
