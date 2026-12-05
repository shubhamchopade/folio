# macOS file manager workflows and evidence

**Researched December 4, 2026.** This inventory covers Finder, ForkLift 4, Path Finder, Commander One, Marta, Nimble Commander, Bloom, QSpace and Yazi. Yoink, Hazel, Default Folder X and Tower provide narrower comparisons for staging, automation, file dialogs and Git worktrees. The final column in each table proposes a decision or test for Folio. The [product specification](PRODUCT_SPEC.md) records Folio’s current implementation and release priorities.

The first gap to close in a replacement spec is what happens *during* a file operation. A batch can have three outcomes at once. Some files have arrived, one is waiting for a collision decision and the rest are queued. History alone cannot tell the user what will happen if they unplug the drive now. Marta documents a keyboard-operable live queue, ForkLift documents per-collision decisions and Nimble Commander offers optional copy verification. Test Folio by interrupting a multi-file transfer and accounting for every source and destination. [Marta queue][mq] · [ForkLift conflicts][fc] · [Nimble Commander copy][nc-copy]

## Find the right files and keep the result

| Workflow | Documented behavior | Decision or test for Folio |
| --- | --- | --- |
| Narrow the visible list or search beyond it | Yazi has separate commands for filtering a directory, jumping between matches, searching names with `fd` and searching content with `ripgrep`. An ongoing search can be cancelled. [Yazi Quick Start][yq] | Give the search field a visible scope and match target. Clearing a query should restore the original folder, selection and scroll position. |
| Search where indexing is incomplete | ForkLift’s own search walks the active location and can include subfolders and remote connections. Its local Spotlight search also matches content. Marta’s Look Up can target the current folder or the whole Mac, with type, content and metadata predicates. Its manual warns that some folders lack Spotlight coverage. [ForkLift search][fs] · [Marta Look Up][ml] | Distinguish an empty result from an unavailable index or unreadable subtree. Make a cancellable filename scan available for an unindexed volume. |
| Turn matches into a working set | Nimble Commander can find by mask, regex, size or text, preview a hit without closing the search, or put all hits in a temporary pane for file operations. Marta’s Flatten presents files across a subtree in one list. [Nimble Commander search][nc-find] · [Marta Flatten][mf] | Show original paths for duplicate names, support Reveal in Parent and make the selected source files clear before a bulk action. |
| Return to a collection next week | Finder Smart Folders update as files change, accept criteria such as kind, date opened and content, and can be saved to the sidebar. A file can have several Finder tags, searchable by name or color. [Apple Smart Folders][as] · [Apple tags][at] | Distinguish a saved query from a bookmark to a directory and a manually staged set. Test that tagging a file makes it appear in a relevant collection. |
| Jump from another app or search a project | Bloom’s global panel accepts paths and keywords within predefined locations. In-folder search updates as the filesystem changes. Its guide describes regex and plain-text modes, and its changelog records an option to respect `.gitignore`. [Bloom features][bl] · [Bloom guide][bg] · [Bloom changelog][bc] | Expose search roots, literal versus regex matching and ignored-file behavior. Test a project containing generated files, dotfiles and filenames with brackets. |

## Navigate, inspect and resume work

| Workflow | Documented behavior | Decision or test for Folio |
| --- | --- | --- |
| Resume a familiar Finder workflow | Finder provides icon, list, column and gallery views. Users can customize one folder, set defaults and govern how subfolders open. Apple documents path and preview panes, Quick Look, Duplicate and moving copied files with ⌥⌘V. [Apple views][av] · [Apple shortcuts][ak] | Preserve familiar shortcuts, including ⌘D for Duplicate. Define precedence among defaults, folder overrides and restored workspace settings. Test a nested folder with its own override. |
| Coordinate two locations | ForkLift can follow the same relative path through two matching directory trees. Bloom’s *Sync Browsing* shows the contents of the selected source directory in another panel. These represent different actions under the same name. [ForkLift features][fl] · [Bloom guide][bg] | Label the action by outcome. Test what the other pane does when the selected child has no counterpart. Neither browsing action should change disk contents. |
| Choose a layout for repeated transfers | QSpace documents twelve layouts, an address bar with completion, and a Stash Shelf extension that collects local, server, web and clipboard items. [QSpace features and extensions][qs] | With four panes open, name the target folder before moving anything. Stage two same-name items and verify that their original locations stay visible after rearranging panes. |
| Return to a working layout | ForkLift saves layouts with locations and tabs. Bloom records per-workspace panel layout and inspector visibility, and its changelog documents restoring selections during synchronized browsing. Path Finder also advertises tab presets. [ForkLift features][fl] · [Bloom changelog][bc] · [Path Finder navigation][pf-nav] | Restore active pane, tab, folder, sort and selection in a defined order. Reopen a workspace after ejecting one of its drives and preserve its saved location for reconnection. |
| Preview and act without opening another app | Finder Quick Actions depend on the selection type and enabled extensions. Examples include rotating a photo, creating a PDF and trimming audio. Path Finder’s preview module handles documents, media and syntax-highlighted code. Nimble Commander’s viewer reads portions of large files for text or hex inspection. [Apple Quick Actions][aq] · [Path Finder preview][pf-preview] · [Nimble Commander features][nc] | Specify Space preview, a persistent inspector and selection-appropriate actions separately. Exercise rapid selection changes, an unsupported type and a multi-gigabyte file. |
| Identify what consumes storage | Path Finder’s Size Browser compares folders and identifies large items. Marta scans a hierarchy and opens a virtual tab sorted by size, including for archives. [Path Finder Size Browser][pf-size] · [Marta disk usage][md] | A total alone cannot identify the next folder to inspect. Offer sorted drill-down, progress, cancellation and a visible count of skipped or inaccessible items. |

## Select, stage and transform a batch

| Workflow | Documented behavior | Decision or test for Folio |
| --- | --- | --- |
| Gather items from several folders | Path Finder’s Drop Stack collects files before a single copy or move. Yoink appears at the screen edge during a drag, accepts files and app content, and lets the user cross windows or Spaces before dragging out with normal move/copy modifiers. Bloom’s Portal is a compact working window that can stay on top. [Path Finder Drop Stack][pf-drop] · [Yoink][yo] · [Bloom Portal][bl] | Define whether a shelf item references the original or holds a copy. Stage two files with the same name, move one externally, then test dragging a subset into another app. |
| Build the selection efficiently | ForkLift can include or exclude matches by filename, extension or tag. Yazi supports visual selection and inversion. Nimble Commander supports selection by mask and by extension. [ForkLift features][fl] · [Yazi selection][yq] · [Nimble Commander features][nc] | Show selected count and scope. Specify whether hidden or filtered-out selections participate when the user selects all or applies a batch action. |
| Rename a recurring delivery | ForkLift composes rules for case, regex replacement, dates, insertion positions and numbered sequences. Clicking a saved preset opens it for review. Dropping files onto the preset runs it automatically. Bloom documents reorderable steps and zero-padded counters. [ForkLift multi-rename][fr] · [Bloom changelog][bc] | Preview each old and new path and detect collisions before applying changes. Test leading zeroes, case-only changes, duplicates, extensions and stable numbering after sorting. |
| File today’s intake the same way tomorrow | Hazel watches specified folders and runs rules on attributes including name, type, date and download source. Actions include rename, sort into subfolders, tag, archive and upload. [Hazel][hz] | Treat manually applying a saved action and continuously watching a folder as separate commitments. A rule preview should show matches, destination paths and the outcome of a second run. |

## Transfer, reconcile and recover

| Workflow | Documented behavior | Decision or test for Folio |
| --- | --- | --- |
| Monitor work across windows | Marta runs continuous operations sequentially in a shared queue accessible from every window, with per-operation pause and cancel. ForkLift exposes activity and logs, transfer reordering, error rules and bandwidth limits. Yazi shows running and failed tasks. [Marta queue][mq] · [ForkLift features][fl] · [Yazi tasks][yq] | Separate active jobs from completed history. Specify completed, skipped, failed and untouched items on cancellation. Test closing the originating window. |
| Decide which version survives | ForkLift offers Replace, Replace Older, Keep Both, Skip and Stop. Folder Merge may prompt again for child collisions. Finder’s Option-drag Merge has documented eligibility conditions for same-named folders. [ForkLift conflicts][fc] · [Apple folder merge][af] | Show both paths, sizes, dates and item types. Test file-versus-folder collisions, nested conflicts and whether “apply to remaining” applies to the same kind of conflict. |
| Verify a copy before discarding the source | Nimble Commander’s Copy dialog lets users select attributes to retain and request verification. Its Move dialog exposes similar controls across filesystems. [Nimble Commander copy and move][nc-copy] | Specify how a cross-volume move behaves on a failed write or failed verification. Verify source retention and report which metadata could be preserved. |
| Reconcile two trees | ForkLift can preview one- or two-way sync, exclude paths, compare by size or modification date, optionally delete destination-only items, and show counts of adds, updates and deletions. A saved configuration is called a Synclet. Path Finder also previews differences before merge or sync. [ForkLift sync][fy] · [Path Finder compare][pf-sync] | Start with read-only comparison. Label direction and deletions in a proposed plan. Test an exclusion, a newer destination and a file modified between preview and execution. |
| Recover a removed file | Finder keeps items in Trash until emptied and offers Put Back. ForkLift documents locations where Trash is unavailable and deletion becomes permanent. [Apple Trash][atr] · [ForkLift deletion][fd] | Distinguish restoration from Trash, undoing a copy, and permanent deletion. Test a missing original parent, an occupied original path and a volume that is offline. |

## Work across archives, providers, devices and apps

| Workflow | Documented behavior | Decision or test for Folio |
| --- | --- | --- |
| Inspect one member of an archive | Bloom’s inspector browses an archive tree and opens supported small entries. Marta opens nested archives and can write back changes to supported formats. Commander One publishes separate format lists for creation, modification and read-only access. For example, ZIP permits creation and RAR is read-only. [Bloom archive view][bl] · [Marta archives][ma] · [Commander One formats][ca] | Specify list, preview, extract, create and modify separately. Test a nested archive, an encrypted entry, a duplicate output name and an entry whose path escapes the destination. |
| Manage an online-only file | Finder can show iCloud Drive download, transfer and storage status. Download Now, Keep Downloaded and Remove Download have different effects. iCloud collaboration also has access and edit permissions. [Apple iCloud status][ais] · [Apple iCloud file actions][aif] · [Apple iCloud sharing][ash] | For each supported provider and OS, test listing, sorting and selecting a placeholder offline. Make any download explicit and distinguish removing a local download from deleting the shared file. |
| Transfer to a server or attached device | ForkLift supports SFTP, WebDAV, object storage and cloud accounts, drag between servers and upload on save from an external editor. Commander One supports USB Android and MTP camera transfers. Its edition comparison excludes iOS mounting and the embedded terminal from its Mac App Store version. [ForkLift features][fl] · [Commander One devices][cd] · [Commander One editions][ce] | Treat OS-mounted volumes, protocol connections and USB devices as separate capabilities. Test disconnect, reconnect and destination changes before promising remote editing or retry. |
| Inspect metadata or preserve a link | Nimble Commander can edit ownership, timestamps and flags, expose extended attributes, create hard links and edit symbolic links. Finder offers Reveal Original for aliases. [Nimble Commander features][nc] · [Apple shortcuts][ak] | Define what copying a link, following it, renaming it and calculating its size mean. Exercise dangling links, directory cycles and metadata unsupported by the destination. |
| Work in the current shell or checkout | Marta gives each pane its own terminal session with two-way directory synchronization and documents the exception for nested shells. Yazi’s optional wrapper returns the last directory to the calling shell. ForkLift displays per-file Git status, supports Git actions and can delegate file comparison to an external tool. [Marta terminal][mt] · [Yazi shell wrapper][yq] · [ForkLift features][fl] | Treat opening a terminal, preserving a session and controlling Git as separate requests. For developer projects, test the target folder and selected paths passed to the user’s editor, terminal or diff tool. |
| Find the checkout for a branch | Tower lists linked worktrees in its sidebar, badges branches that have a checkout and can switch to the corresponding worktree. [Tower worktrees][tw] | From a project result, show the branch and full checkout path together. Test two worktrees of the same repository and a stale reference after one is removed. |
| Run actions from the keyboard | Marta routes context-dependent actions through shortcuts, an action bar and a searchable panel. User gadgets invoke external tools. Bloom can filter scripted inspector actions by file type. Yazi offers Lua action and preview plugins, with its plugin API marked beta. [Marta actions][mx] · [Marta gadgets][mg] · [Bloom guide][bg] · [Yazi plugins][yp] | Route menus and keyboard equivalents to the same action with the same availability. For custom actions, define selection order, arguments, error feedback and when running code is user-initiated. |
| Hand work to another app | Default Folder X lets an Open or Save dialog jump to a folder by clicking an open Finder window. ForkLift’s default-viewer integration applies to many external Reveal requests, with the Desktop and system Open/Save dialogs outside that behavior. Yazi supports cross-app drag and drop in terminals implementing the required protocol. [Default Folder X][dfx] · [ForkLift default viewer][fv] · [Yazi drag and drop][yd] | Test incoming Reveal, outgoing Reveal in Finder, Open With, Share and inter-app drags as separate entry points. Document which handoffs work on each supported macOS version. |

## Implications for the replacement spec

1. **Prioritize a trustworthy local transfer.** Use a removable drive and a mixed selection to exercise progress, cancellation, name collisions, metadata preservation and recovery. The acceptance record should account for every item and identify any changes a user can undo.
2. **Give search results a clear identity.** Start in one folder, search a subtree containing duplicate names, preview one match, tag another and return to the original selection. Save the query, add a matching file elsewhere under its root and verify that reopening the query includes it.
3. **Specify the state behind panes and staging.** Restore a workspace with a missing volume and a shelf with a renamed item. The user should be able to identify the unavailable location, repair a reference and transfer the remaining selection without rebuilding it.
4. **Choose capability boundaries explicitly.** A basic ZIP extractor, a virtual archive browser and a writable archive editor are three deliverables. A mounted network share and a built-in SFTP client have different failure modes. Give each its own scope and evidence of completion.

## Research limits

This is a review of first-party manuals, feature pages, release notes and project documentation. It establishes documented workflows. Performance, accessibility, compatibility with individual File Provider implementations, crash recovery and data preservation require hands-on fixtures. An omitted feature is an open question. The cited macOS guides describe the versions Apple currently serves, so a feature’s presence there does not establish support on Folio’s oldest supported macOS.

Apple Support rate-limited direct requests during research. Its article text was inspected through a text reader and the citations point to Apple’s originals. Bloom serves its user guide and release notes through a client-rendered site. Nimble Commander’s project README says it is no longer actively maintained, so its documented workflows are the basis for its inclusion here. Edition and terminal differences are called out where they affect a workflow. [Bloom guide][bg] · [Bloom changelog][bc] · [Nimble Commander project][nr]

[ak]: https://support.apple.com/en-us/102650
[as]: https://support.apple.com/guide/mac-help/create-or-change-a-smart-folder-on-mac-mchlp2804/mac
[at]: https://support.apple.com/guide/mac-help/tag-files-and-folders-mchlp15236/mac
[av]: https://support.apple.com/guide/mac-help/change-view-options-in-the-finder-on-mac-mchldaafb302/mac
[aq]: https://support.apple.com/guide/mac-help/perform-quick-actions-in-the-finder-mchl97ff9142/mac
[af]: https://support.apple.com/guide/mac-help/organize-files-in-folders-mh26885/mac
[atr]: https://support.apple.com/guide/mac-help/delete-files-and-folders-on-mac-mchlp1093/mac
[ais]: https://support.apple.com/guide/mac-help/view-file-download-and-sharing-status-mchlc994344b/mac
[aif]: https://support.apple.com/guide/mac-help/work-with-folders-and-files-in-icloud-drive-mchl1a02d711/mac
[ash]: https://support.apple.com/guide/mac-help/share-and-collaborate-on-files-and-folders-mchl91854a7a/mac
[fl]: https://binarynights.com/
[fs]: https://binarynights.com/manual#search
[fr]: https://binarynights.com/manual#multi_rename
[fc]: https://binarynights.com/manual#conflict_handling
[fy]: https://binarynights.com/manual#sync
[fd]: https://binarynights.com/manual#delete
[fv]: https://binarynights.com/manual#fileviewer
[pf-drop]: https://cocoatech.io/features/#f-drop
[pf-nav]: https://cocoatech.io/features/#f-book
[pf-preview]: https://cocoatech.io/features/#f-prev
[pf-size]: https://cocoatech.io/features/#f-size
[pf-sync]: https://cocoatech.io/features/#f-sync
[ca]: https://commander-one.com/manage-archives/
[cd]: https://commander-one.com/supported-devices/
[ce]: https://commander-one.com/mas-vs-site-version-differences/
[mx]: https://marta.sh/docs/core/actions/
[mq]: https://marta.sh/docs/core/operation-queue/
[ml]: https://marta.sh/docs/actions/lookup/
[mf]: https://marta.sh/docs/actions/flatten/
[md]: https://marta.sh/docs/actions/disk-usage/
[ma]: https://marta.sh/docs/advanced/archive/
[mt]: https://marta.sh/docs/advanced/terminal/
[mg]: https://marta.sh/docs/advanced/gadgets/
[nc]: https://magnumbytes.com/
[nc-find]: https://github.com/mikekazakov/nimble-commander/blob/main/Docs/Help.md#searching-for-files
[nc-copy]: https://github.com/mikekazakov/nimble-commander/blob/main/Docs/Help.md#copy
[nr]: https://github.com/mikekazakov/nimble-commander
[bl]: https://bloomapp.club/
[bg]: https://bloomapp.club/user-guide
[bc]: https://bloomapp.club/changelog
[yq]: https://yazi-rs.github.io/docs/quick-start/
[yp]: https://yazi-rs.github.io/docs/plugins/overview/
[yd]: https://yazi-rs.github.io/docs/dnd/
[yo]: https://eternalstorms.at/yoink/mac/
[hz]: https://www.noodlesoft.com/
[dfx]: https://www.stclairsoft.com/DefaultFolderX/
[qs]: https://qspace.awehunt.com/en-us/index.html
[tw]: https://www.git-tower.com/help/guides/worktrees/overview/mac
