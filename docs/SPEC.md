# Folio — Product Spec & Architecture

> **Working Title:** Folio  
> **Thesis:** A calm, native, open-source macOS file manager designed as an effortless daily driver—combining Apple-grade visual restraint and 120fps native speed with multi-pane layouts, a Drop Stack, predictable views, and transactional undo history.  
> **License:** MIT (Open Source, zero telemetry, zero subscriptions)  
> **Platform:** macOS (Apple Silicon & Intel, Swift 6 + AppKit / SwiftUI)

---

## 1. Why Folio Exists

macOS Finder is deeply integrated with the OS, yet stagnant on core file-management ergonomics (no multi-pane, inconsistent folder view states, noisy search, no true cut/paste, no Drop Stack, weak operation history). Third-party alternatives either:
- Bury users in dense, dated enterprise chrome (*Path Finder*, *Commander One*),
- Lock behind subscriptions or recurring paid upgrade cycles (*Path Finder*, *ForkLift*, *Bloom*), or
- Sacrifice visual ergonomics and mouse/drag-and-drop polish for terminal minimalism (*Marta*, *Yazi*).

**Folio’s promise:** Feel like the Finder Apple *should* have built—calm by default, native to the bone, open-source, and immediately capable when you need multi-pane power, staging, or safe reversible operations.

### Honest Scope & Non-Goals
- **macOS Sandbox Reality:** Apple does not allow replacing Finder in system Open/Save dialogs, Desktop icons, or Time Machine. Folio will never require disabling SIP or injecting hacks. It wins by being the file manager you *choose* to live in.
- **Not a kitchen-sink FTP/IDE client (in V1):** Remote SFTP/S3 and Git diff viewers are explicitly out of scope for MVP so local speed, polish, and reliability stay uncompromising.

---

## 2. Design Principles

1. **Calm by default, powerful on demand:** Opens as a single clean pane with a native translucent sidebar and path bar. Multi-pane splits, Drop Stack, Command Palette, and Operation History appear smoothly when invoked.
2. **True native performance:** AppKit (`NSTableView` / `NSCollectionView` / `QLPreviewPanel`) handles high-density lists, drag-and-drop, and QuickLook at 120fps; SwiftUI handles layout chrome, popovers, inspector, and settings.
3. **Predictable state:** Global default view settings apply everywhere unless you explicitly pin a per-folder override—eliminating Finder’s unpredictable column/window resets.
4. **Safe & reversible:** Every file mutation passes through a single transactional engine that logs operations and supports clear, inspectable **Undo / Redo**.
5. **Cloud-stub respectful:** Never triggers accidental iCloud Drive, Dropbox, or OneDrive hydration when listing folders, sorting, or rendering thumbnails.

---

## 3. Feature Scope

### Phase 1 — MVP (Runnable Native Daily Driver)
- **Navigation & Layout**
  - Translucent native sidebar: Favorites (Recents, Desktop, Documents, Downloads, Home), Mounted Volumes, iCloud Drive.
  - Single-pane default with instant split to **Dual-Pane** (`⌘D` vertical, `⇧⌘D` horizontal, `Tab` to switch active pane).
  - Breadcrumb path bar (`⌥⌘P` toggle) + direct path jump (`⇧⌘G`) + Back/Forward history (`⌘[` / `⌘]`).
  - High-performance AppKit List View (`NSTableView`) with native icons, sizes, modified dates, type-to-select, marquee & multi-selection, and consistent column widths.
- **Core File Operations & Undo History**
  - True **Cut & Paste** (`⌘X` / `⌘V` with dimmed cut state) alongside standard macOS `⌘C` / `⌥⌘V` (Move).
  - Create New Folder (`⇧⌘N`), Create New File (`⌘N`), Inline Rename (`Return`), Duplicate (`⌘D` or `⇧⌘D` conflict-free shortcut—we will reserve `⌘\` for split pane and keep standard Finder shortcuts intact!), Move to Trash (`⌘⌫`).
  - **Transactional Operation History** drawer: records every move, copy, rename, create, and trash action with timestamp, source/destination, and one-click **Undo / Redo** (`⌘Z` / `⇧⌘Z`).
- **Native macOS Integration**
  - **QuickLook** (`Space`) via native `QLPreviewPanel`.
  - Native drag-and-drop within panes, between panes, and to/from external macOS apps.
  - Show/hide hidden files (`⇧⌘.`), Copy POSIX Path (`⌥⌘C`), Open in Terminal, Reveal in Finder.
  - Cloud-stub detection badges (shows cloud icon for un-downloaded iCloud/FileProvider items without hydrating them).

### Phase 2 — Daily-Driver Differentiators
- **Drop Stack (Holding Shelf):** Drag or press a shortcut (`⇧⌘S` / `S`) to stage files from multiple folders into a calm bottom shelf; navigate elsewhere and Move, Copy, Compress, or Share them together.
- **Tabs per Pane (`⌘T` / `⌘W`):** Browser-grade tab behavior with spring-loaded drag-onto-tab support.
- **Scoped Instant Search (`⌘F`) & Filter:** Filters current folder instantaneously; scoped recursive filename search defaults to the *current folder* (not the whole Mac).
- **Command Palette (`⌘K`):** Fuzzy-searchable actions, recent folders, bookmarks, and layout presets.
- **Grid & Column Views:** AppKit `NSCollectionView` grid with async non-hydrating thumbnails + Miller columns view.
- **Batch Rename with Dry-Run Preview:** Find/replace, regex, numbering, and date tokens with live before/after diff and full undo support.

### Phase 3 — Power & Longevity
- **Quad-Pane & Saved Workspaces:** Save/restore multi-pane folder layouts (e.g., "Design Assets", "Taxes", "Downloads Triage").
- **Folder Size Calculation (On-Demand, Cloud-Safe):** Background async size calculation that skips un-hydrated cloud stubs.
- **Conflict Resolution Sheet:** Visual compare (size, modified date, thumbnail) for Keep Both / Replace / Skip during bulk moves.
- **Custom File Templates & Quick Actions:** User-defined templates in `~/Library/Application Support/Folio/Templates`.

---

## 4. Technical Architecture

### Tech Stack
- **Language:** Swift 6 (strict concurrency, `async/await`, `Sendable` models)
- **UI:** Hybrid **AppKit + SwiftUI**
  - SwiftUI (`@Observable`) for window chrome, split layout, sidebar, path bar, Drop Stack, Command Palette, Operation History drawer.
  - AppKit (`NSViewRepresentable`) for `NSTableView` file list, drag-and-drop pasteboard handling, first-responder keyboard shortcuts, and `QLPreviewPanel`.
- **Build System:** Swift Package Manager (`Package.swift`) + lightweight `scripts/bundle.sh` to assemble a proper `Folio.app` bundle (with `Info.plist`, bundle identifier, and entitlements) so it runs cleanly with or without Xcode IDE.

### Module Structure

```text
folio/
├── Package.swift
├── docs/
│   └── SPEC.md
├── scripts/
│   └── bundle.sh                  # Builds & packages Folio.app
├── Sources/
│   ├── FolioCore/                 # Pure Swift 6 domain & filesystem engine (100% unit-testable)
│   │   ├── Models/
│   │   │   ├── FileItem.swift     # URL, metadata, UTType, cloud-stub status
│   │   │   ├── SortOrder.swift    # Name, Date, Size, Kind + folders-first
│   │   │   └── PaneState.swift    # Path, history stack, selection, filter
│   │   ├── FileSystem/
│   │   │   ├── DirectoryLoader.swift   # Async enumeration, cloud-stub safe
│   │   │   ├── DirectoryWatcher.swift  # DispatchSource / FSEvents live refresh
│   │   │   └── SearchEngine.swift      # Fast concurrent scoped search
│   │   ├── Operations/
│   │   │   ├── FileOperation.swift     # Typed ops + inverse op generation
│   │   │   ├── FileOperationEngine.swift # Executor, progress, conflict handling
│   │   │   └── OperationHistoryStore.swift # Persistent undo/redo log
│   │   └── State/
│   │       ├── WorkspaceStore.swift    # Multi-pane tree, active pane, clipboard
│   │       └── DropStackStore.swift    # Staged files shelf
│   ├── FolioUI/                   # AppKit + SwiftUI views & controllers
│   │   ├── AppKit/
│   │   │   ├── FileTableView.swift     # High-perf NSTableView + drag/drop
│   │   │   └── QuickLookBridge.swift   # QLPreviewPanel coordinator
│   │   └── SwiftUI/
│   │       ├── MainWindowView.swift
│   │       ├── SidebarView.swift
│   │       ├── PaneView.swift
│   │       ├── PathBarView.swift
│   │       ├── DropStackView.swift
│   │       ├── OperationHistoryView.swift
│   │       └── CommandPaletteView.swift
│   └── FolioApp/                  # macOS @main App entry point & menus
│       └── FolioApp.swift
└── Tests/
    └── FolioCoreTests/            # Swift Testing unit tests (temp-dir FS tests)
```

### Key Engineering Decisions

1. **Cloud-Stub Safety (`URLResourceValues`)**
   - Always request a fixed set of `URLResourceKey`s during `FileManager.enumerator` / `contentsOfDirectory`: `.isDirectoryKey`, `.fileSizeKey`, `.contentModificationDateKey`, `.contentTypeKey`, `.isHiddenKey`, `.isSymbolicLinkKey`, `.ubiquitousItemDownloadingStatusKey`.
   - Never open file contents or call `NSImage(contentsOf:)` on items whose `ubiquitousItemDownloadingStatus == .notDownloaded`. Use `NSWorkspace.shared.icon(forFile:)` or `QLThumbnailGenerator` with `.icon` / non-downloading options.

2. **Transactional Undo Model**
   - Every operation produces a `RecordedOperation` with an `inverse: FileOperation?`:
     - `move(src -> dst)` ↔ `move(dst -> src)`
     - `rename(src -> dst)` ↔ `rename(dst -> src)`
     - `copy(src -> dst)` ↔ `trash(dst)`
     - `createFolder(dst)` ↔ `trash(dst)`
     - `trash(src -> trashURL)` ↔ `move(trashURL -> src)` (using `FileManager.trashItem(at:resultingItemURL:)` so we capture the exact resulting Trash URL!)
   - Undo validates preconditions (e.g., target still exists and original slot is free) before mutating, surfacing a clear error if external changes occurred.

3. **Keyboard-First Ergonomics (Zero Shortcut Conflicts)**
   - Keep muscle memory from macOS Finder intact where it's good (`⌘C`, `⌘V`, `⌥⌘V`, `⌘⌫`, `Space`, `Return`, `⇧⌘N`, `⇧⌘G`, `⇧⌘.`, `⌘[`, `⌘]`), and add clean non-conflicting shortcuts for power features:
     - `⌘X` — Cut (marks items for move on `⌘V`)
     - `⌘\` — Toggle Dual Pane (`⇧⌘\` horizontal split)
     - `⌘K` — Command Palette
     - `⇧⌘H` — Toggle Operation History
     - `⇧⌘B` — Toggle Drop Stack

---

## 5. Next Step: MVP Scaffolding

1. Initialize `Package.swift` with `FolioCore`, `FolioUI`, `FolioApp`, and `FolioCoreTests`.
2. Build and test `FolioCore` (directory loading, live watching, file operations, and undo/redo history) with automated tests against temporary directories.
3. Build the native macOS `FolioUI` + `FolioApp` shell (Sidebar, Dual-Pane `NSTableView`, Path Bar, QuickLook, Cut/Copy/Paste/Trash, Undo History drawer, and Drop Stack).
4. Add `scripts/bundle.sh` to build and launch `Folio.app`.
