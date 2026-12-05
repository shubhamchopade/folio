<img src="assets/icon.svg" width="64" height="64" alt="">

# Folio

Folio is a native macOS file manager for macOS 14 and later. It opens with one file pane and a preview on the right. Use **⌘K** for the command palette, including quad-pane layouts, bookmarks, and saved workspaces. Open **Developer Projects** in the sidebar to find local workspaces automatically.

Folio looks for T3 Code, Codex, Claude Code, OpenCode, Copilot CLI, Gemini CLI, VS Code (including Insiders), Cursor, Windsurf, and VSCodium projects. It also scans common development folders for Git checkouts. Use the folder menu to scan another location or the source filter to narrow the project list.

Select a project to see its local path, sources, and recent activity. The overview shows available Git status, commits, remotes, linked worktrees, scripts, manifests, and README. **Sessions** shows the titles, dates, models, branches, and archive status available in local session records.

## Build and verify

Use Swift 6 with the macOS SDK. Run the window checks in a logged-in graphical macOS session.

```sh
swift build
bash scripts/test.sh
bash scripts/bundle.sh --launch
```

The bundle script produces an ad-hoc-signed universal app at `dist/Folio.app`. Omit `--launch` to build without opening it.

## File browser shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘\\ or ⇧⌘\\ | Split vertically or horizontally |
| Tab | Switch active pane |
| ⌘T or ⌘W | Open or close a tab |
| ⇧⌘G | Jump to a path |
| ⌘F | Filter the current folder. Enable Subfolders for recursive filename search |
| Return or Space | Rename or Quick Look |
| ⇧⌘P | Show or hide the side preview |
| ⌘X, ⌘C, ⌘V | Cut, copy, paste |
| ⌥⌘V | Move clipboard files here |
| ⇧⌘S or ⇧⌘B | Stage selected files or toggle the Drop Stack |
| ⇧⌘H | Open operation history |
| ⌘Z or ⇧⌘Z | Undo or redo |

Open **History** to pause, resume, cancel or reorder transfers and review individual results. Folio records a transfer as one undoable gesture. After an interruption, reconnect the original volume and resume the job from History. Use **Trash** in History to locate or put back a Folio-trashed item.

With two or four panes open, use **Transfer to Pane** in File Actions, the command palette or a pane's context menu. Folio selects Move for a drag between file lists or grids. Hold Option to select Copy. The Drop Stack saves its staged references across launches.

The journal and queue live in `~/Library/Application Support/Folio/`.

[Product specification](docs/PRODUCT_SPEC.md) · [Competitive research](docs/ALTERNATIVES.md) · [MIT License](LICENSE)
