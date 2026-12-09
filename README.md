<img src="assets/icon.svg" width="64" height="64" alt="">

# Folio

Folio is a native macOS file manager for macOS 14 and later. It opens with one file pane and a preview on the right. Use **⌘K** for the command palette, including quad-pane layouts, sidebar favorites, and named workspaces. Workspaces restore tabs, pane sizes, selections, and scroll positions. Open **Developer Projects** in the sidebar to find local workspaces automatically.

![Folio file browser with live Markdown preview](assets/screenshots/browser-markdown.png)

## Product tour

### Multi-pane workspaces & saved layouts
Split vertically or horizontally (`⌘\` / `⇧⌘\`), drag files directly between panes, and save named workspaces that restore tabs, pane proportions, selections, and scroll positions.

![Dual-pane workspace with live preview](assets/screenshots/split-workspace.png)

### Structured data & archive previews
Inspect CSV, TSV, JSON, Parquet, and SQLite files directly as interactive tables, and browse or selectively extract ZIP, TAR, and TAR.GZ archives without leaving the preview pane.

| Tabular data preview | Archive browser |
| --- | --- |
| ![CSV tabular preview in Folio](assets/screenshots/tabular-preview.png) | ![ZIP archive contents browser in Folio](assets/screenshots/archive-browser.png) |

### Disk usage & folder comparison
Visualize folder sizes with an interactive treemap and compare two folders side by side by path, size, modification date, or full byte-level verification.

| Disk usage treemap | Compare Folders |
| --- | --- |
| ![Disk usage treemap and folder inspector](assets/screenshots/disk-usage.png) | ![Compare Folders diff view](assets/screenshots/compare-folders.png) |

## Features

Folio looks for T3 Code, Codex, Claude Code, OpenCode, Copilot CLI, Gemini CLI, VS Code (including Insiders), Cursor, Windsurf, and VSCodium projects. It also scans common development folders for Git checkouts. Use the folder menu to scan another location or the source filter to narrow the project list.

Developer Projects groups linked worktrees and shows Git changes, the latest session, and TCP listeners associated with each checkout. Select a session to open its checkout or resume a supported CLI session in the project terminal.

**Saved Searches** combines filename, content, Finder tag, kind, modification date, and size filters. Choose the current folder, its subtree, or the indexed Mac. Folder searches for metadata also work on unindexed volumes. Use **Get Info** to view file metadata and edit Finder tags individually or in bulk.

The preview pane renders Markdown, presents CSV, TSV, JSON, Parquet, and SQLite as tables, and shows Git diffs and image metadata. Open a ZIP, TAR, or TAR.GZ to browse folders, preview a member, or extract a selection or the whole archive through the transfer queue. Batch extraction preserves the archive hierarchy in its own folder.

**File Organizer** prepares on-device plans for loose files, screenshots, and receipts. On a Mac with Apple Intelligence enabled, you can also describe the changes you want. Choose the actions to keep and review their destinations before applying.

**Compare Folders** shows differences by relative path, size, and modification date. Enable **Verify file contents** to compare bytes. In a split layout, Folio uses the active pane and another open pane as the starting folders.

## Build and verify

Use Swift 6 with the macOS SDK. Run the window checks in a logged-in graphical macOS session.

```sh
swift build
bash scripts/test.sh
bash scripts/test-recovery.sh
bash scripts/bundle.sh --launch
```

The bundle script produces a universal app at `dist/Folio.app`. Omit `--launch` to build without opening it. The recovery check creates a temporary APFS disk image, kills a move in progress, ejects and reattaches the volume, then verifies that the job resumes and can be undone.

## Install and update

Run `bash scripts/release.sh --local` to build an ad-hoc-signed disk image and SHA-256 checksum for local use. Open the disk image and drag Folio into Applications. To update manually, quit Folio and replace the existing application with the newer build. Favorites, saved searches, workspaces, and operation history are stored in your user Library.

For a public build, set `FOLIO_SIGNING_IDENTITY` to your Developer ID Application identity, set `FOLIO_NOTARY_PROFILE` to a configured notarytool Keychain profile, and run `bash scripts/release.sh --public`. The script signs, notarizes, staples, and verifies the app and disk image. Override `FOLIO_RELEASE_VERSION` and `FOLIO_BUILD_NUMBER` for subsequent releases.

## File browser shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘\\ or ⇧⌘\\ | Split vertically or horizontally |
| Tab | Switch active pane |
| ⌘N | Open an independent Folio window |
| ⌘T or ⌘W | Open or close a tab |
| ⌘I | Get Info and edit Finder tags |
| ⇧⌘I | Open File Organizer |
| ⇧⌘G | Jump to a path |
| ⌘F | Filter the current folder. Enable Subfolders for recursive filename search |
| Return or Space | Rename or Quick Look for the current selection |
| ⇧⌘T | Reopen a recently closed tab |
| ⇧⌘P | Show or hide the side preview |
| ⌘X, ⌘C, ⌘V | Cut, copy, paste |
| ⌥⌘V | Move clipboard files here |
| ⇧⌘S or ⇧⌘B | Stage selected files or toggle the Drop Stack |
| ⇧⌘H | Open operation history |
| ⌘Z or ⇧⌘Z | Undo or redo |

Open **History** to pause, resume, cancel or reorder transfers and review individual results. Folio records a transfer as one undoable gesture. After an interruption, reconnect the original volume and resume the job from History. Use **Trash** in History to locate or put back a Folio-trashed item.

With two or four panes open, use **Transfer to Pane** in File Actions, the command palette or a pane's context menu. Folio selects Move for a drag between file lists or grids. Hold Option to select Copy. Hover over a folder to open it while dragging. Review the sources, destinations, and collision notices before applying a bulk change. The Drop Stack saves its staged references across launches.

The journal and queue live in `~/Library/Application Support/Folio/`.

[Product specification](docs/PRODUCT_SPEC.md) · [Competitive research](docs/ALTERNATIVES.md) · [MIT License](LICENSE)
