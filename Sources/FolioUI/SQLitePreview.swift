import AppKit
import FolioCore
import SwiftUI

struct SQLitePreviewView: View {
  let url: URL
  let summary: SQLiteSummary

  private enum Tab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case data = "Data"
    case schema = "Schema"
    var id: String { rawValue }
  }

  private struct PageRequest: Hashable {
    let objectName: String
    let offset: Int
    let filter: String
  }

  @State private var tab: Tab = .overview
  @State private var selectedObject: String?
  @State private var filterInput = ""
  @State private var appliedFilter = ""
  @State private var offset = 0
  @State private var pageResult: Result<SQLiteTablePage, Error>?
  @State private var loadingPage = false

  private let pageSize = 100

  private var activeObject: SQLiteObject? {
    let objects = summary.allObjects
    if let selectedObject, let match = objects.first(where: { $0.name == selectedObject }) {
      return match
    }
    return objects.first(where: { ($0.rowCount ?? 0) > 0 }) ?? objects.first
  }

  var body: some View {
    VStack(spacing: 0) {
      metadataStrip
      Divider()
      HStack(spacing: 8) {
        Picker("View", selection: $tab) {
          ForEach(Tab.allCases) { item in
            Text(item.rawValue).tag(item)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(maxWidth: 240)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      Divider()

      switch tab {
      case .overview:
        overviewTab
      case .data:
        dataTab
      case .schema:
        schemaTab
      }
    }
    .onAppear {
      if selectedObject == nil {
        selectedObject = activeObject?.name
      }
    }
  }

  // MARK: - Metadata Strip

  private var metadataStrip: some View {
    let items = metadataItems
    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          if index > 0 {
            Text("·").foregroundStyle(.quaternary)
          }
          Text(item)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
    }
    .background(Color.secondary.opacity(0.06))
  }

  private var metadataItems: [String] {
    var parts: [String] = []
    parts.append(countLabel(summary.tables.count, singular: "table", plural: "tables"))
    if !summary.views.isEmpty {
      parts.append(countLabel(summary.views.count, singular: "view", plural: "views"))
    }
    if !summary.indexes.isEmpty {
      parts.append(countLabel(summary.indexes.count, singular: "index", plural: "indexes"))
    }
    if !summary.triggers.isEmpty {
      parts.append(countLabel(summary.triggers.count, singular: "trigger", plural: "triggers"))
    }
    if let totalRows = summary.totalTableRows {
      parts.append("\(totalRows.formatted()) \(totalRows == 1 ? "row" : "rows")")
    }
    if summary.pageSize > 0 {
      let pageSizeText = ByteCountFormatter.string(
        fromByteCount: Int64(summary.pageSize), countStyle: .binary)
      parts.append("\(pageSizeText) × \(summary.pageCount.formatted()) pages")
    }
    parts.append(summary.journalMode)
    parts.append(summary.encoding)
    if summary.userVersion != 0 {
      parts.append("v\(summary.userVersion)")
    }
    return parts
  }

  // MARK: - Overview Tab

  private var overviewTab: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if summary.tables.isEmpty && summary.views.isEmpty {
          ContentUnavailableView(
            "Empty Database", systemImage: "cylinder",
            description: Text("This SQLite database has no tables or views."))
            .padding(.top, 24)
        } else {
          if !summary.tables.isEmpty {
            objectSection(title: "Tables", objects: summary.tables)
          }
          if !summary.views.isEmpty {
            objectSection(title: "Views", objects: summary.views)
          }
        }

        if !summary.indexes.isEmpty {
          schemaItemSection(title: "Indexes", icon: "list.bullet.indent", items: summary.indexes)
        }
        if !summary.triggers.isEmpty {
          schemaItemSection(title: "Triggers", icon: "bolt", items: summary.triggers)
        }

        databaseInfoSection
      }
      .padding(12)
    }
  }

  private func objectSection(title: String, objects: [SQLiteObject]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Text("\(objects.count)").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
      }
      VStack(spacing: 0) {
        ForEach(Array(objects.enumerated()), id: \.element.id) { index, object in
          if index > 0 { Divider() }
          Button {
            openObject(object.name)
          } label: {
            objectRow(object)
          }
          .buttonStyle(.plain)
        }
      }
      .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
    }
  }

  private func objectRow(_ object: SQLiteObject) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Image(systemName: object.kind == .table ? "tablecells" : "eye")
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(width: 16)
      VStack(alignment: .leading, spacing: 2) {
        Text(object.name)
          .font(.system(.callout, design: .monospaced).weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
        if !object.columns.isEmpty {
          Text(columnSummary(object.columns))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      Spacer(minLength: 8)
      if let count = object.rowCount {
        Text("\(count.formatted()) \(count == 1 ? "row" : "rows")")
          .font(.caption)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      } else {
        Text("—")
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      Image(systemName: "chevron.right")
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.tertiary)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .contentShape(Rectangle())
  }

  private func schemaItemSection(title: String, icon: String, items: [SQLiteSchemaItem]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        Text("\(items.count)").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
      }
      VStack(spacing: 0) {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          if index > 0 { Divider() }
          HStack(spacing: 8) {
            Image(systemName: icon)
              .font(.caption)
              .foregroundStyle(.secondary)
              .frame(width: 16)
            Text(item.name)
              .font(.system(.caption, design: .monospaced))
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 8)
            Text("on \(item.tableName)")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
        }
      }
      .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
    }
  }

  private var databaseInfoSection: some View {
    let rows: [(String, String)] = [
      ("Page Size", ByteCountFormatter.string(fromByteCount: Int64(summary.pageSize), countStyle: .binary)),
      ("Page Count", summary.pageCount.formatted()),
      ("Freelist Pages", summary.freelistCount.formatted()),
      ("Journal Mode", summary.journalMode),
      ("Encoding", summary.encoding),
      ("Schema Version", "\(summary.schemaVersion)"),
      ("User Version", "\(summary.userVersion)"),
    ]
    return VStack(alignment: .leading, spacing: 6) {
      Text("Database Details").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      VStack(spacing: 0) {
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
          if index > 0 { Divider() }
          HStack {
            Text(row.0).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(row.1)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.primary)
              .textSelection(.enabled)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
        }
      }
      .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
    }
  }

  // MARK: - Data Tab

  private var dataTab: some View {
    Group {
      if let object = activeObject {
        VStack(spacing: 0) {
          dataToolbar(for: object)
          Divider()
          dataContent(for: object)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider()
          dataFooter(for: object)
        }
        .task(id: PageRequest(objectName: object.name, offset: offset, filter: appliedFilter)) {
          await loadPage(objectName: object.name, offset: offset, filter: appliedFilter)
        }
        .task(id: filterInput) {
          let pending = filterInput
          guard pending != appliedFilter else { return }
          try? await Task.sleep(for: .milliseconds(250))
          guard !Task.isCancelled else { return }
          offset = 0
          appliedFilter = pending
        }
      } else {
        ContentUnavailableView(
          "No Tables", systemImage: "tablecells",
          description: Text("This database has no tables or views to browse."))
      }
    }
  }

  private func dataToolbar(for object: SQLiteObject) -> some View {
    HStack(spacing: 8) {
      Picker(
        "Table",
        selection: Binding(
          get: { object.name },
          set: { newValue in
            selectedObject = newValue
            offset = 0
            filterInput = ""
            appliedFilter = ""
          })
      ) {
        ForEach(summary.allObjects) { item in
          let suffix = item.rowCount.map { " (\($0.formatted()))" } ?? ""
          Text("\(item.name)\(suffix)").tag(item.name)
        }
      }
      .labelsHidden()
      .controlSize(.small)
      .frame(maxWidth: 220)

      HStack(spacing: 4) {
        Image(systemName: "magnifyingglass")
          .font(.caption)
          .foregroundStyle(.secondary)
        TextField("Filter rows…", text: $filterInput)
          .textFieldStyle(.plain)
          .font(.caption)
          .onSubmit {
            offset = 0
            appliedFilter = filterInput
          }
        if !filterInput.isEmpty {
          Button {
            filterInput = ""
            offset = 0
            appliedFilter = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private func dataContent(for object: SQLiteObject) -> some View {
    switch pageResult {
    case nil:
      ProgressView().controlSize(.small)
    case .failure(let error):
      ContentUnavailableView(
        "Couldn’t Load Rows", systemImage: "exclamationmark.circle",
        description: Text(error.localizedDescription))
    case .success(let page):
      if page.rows.isEmpty {
        ContentUnavailableView(
          appliedFilter.isEmpty ? "No Rows" : "No Matching Rows",
          systemImage: appliedFilter.isEmpty ? "tablecells" : "magnifyingglass",
          description: Text(
            appliedFilter.isEmpty
              ? "\(object.name) is empty."
              : "No rows in \(object.name) match “\(appliedFilter)”."
          ))
      } else {
        SQLiteDataGrid(page: page)
          .overlay(alignment: .topTrailing) {
            if loadingPage {
              ProgressView().controlSize(.small).padding(8)
            }
          }
      }
    }
  }

  private func dataFooter(for object: SQLiteObject) -> some View {
    HStack(spacing: 8) {
      Text(footerStatus(for: object))
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
      Spacer(minLength: 0)
      let hasMore = (try? pageResult?.get().hasMore) ?? false
      Button {
        offset = max(0, offset - pageSize)
      } label: {
        Image(systemName: "chevron.left")
      }
      .buttonStyle(.borderless)
      .disabled(offset == 0 || loadingPage)
      .help("Previous \(pageSize) rows")

      Button {
        offset += pageSize
      } label: {
        Image(systemName: "chevron.right")
      }
      .buttonStyle(.borderless)
      .disabled(!hasMore || loadingPage)
      .help("Next \(pageSize) rows")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(Color.secondary.opacity(0.04))
  }

  private func footerStatus(for object: SQLiteObject) -> String {
    guard case .success(let page) = pageResult else {
      return loadingPage ? "Loading…" : ""
    }
    if page.rows.isEmpty { return "0 rows" }
    let start = page.offset + 1
    let end = page.offset + page.rows.count
    if appliedFilter.isEmpty, let total = object.rowCount {
      return "Showing \(start.formatted())–\(end.formatted()) of \(total.formatted())"
    }
    return "Showing \(start.formatted())–\(end.formatted())\(page.hasMore ? "+" : "")"
  }

  // MARK: - Schema Tab

  private var schemaTab: some View {
    Group {
      if summary.fullSchemaSQL.isEmpty {
        ContentUnavailableView("No Schema", systemImage: "doc.text")
      } else {
        SelectableCodeView(text: summary.fullSchemaSQL, language: .sql)
      }
    }
  }

  // MARK: - Helpers

  private func openObject(_ name: String) {
    selectedObject = name
    offset = 0
    filterInput = ""
    appliedFilter = ""
    tab = .data
  }

  private func loadPage(objectName: String, offset: Int, filter: String) async {
    loadingPage = true
    let url = url
    let limit = pageSize
    let loaded = await Task.detached {
      Result {
        try SQLiteInspector.readPage(
          url, objectName: objectName, offset: offset, limit: limit,
          filter: filter.isEmpty ? nil : filter)
      }
    }.value
    if !Task.isCancelled {
      pageResult = loaded
      loadingPage = false
    }
  }

  private func columnSummary(_ columns: [SQLiteColumn]) -> String {
    let preview = columns.prefix(6).map { column in
      column.primaryKey > 0 ? "\(column.name) (PK)" : column.name
    }.joined(separator: ", ")
    let suffix = columns.count > 6 ? ", …" : ""
    return "\(columns.count) \(columns.count == 1 ? "col" : "cols") · \(preview)\(suffix)"
  }

  private func countLabel(_ count: Int, singular: String, plural: String) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural)"
  }
}

// MARK: - Native AppKit Data Grid

private final class CopyableTableView: NSTableView {
  var copyRowAction: ((Int) -> Void)?
  var copyCellAction: ((Int, Int) -> Void)?

  override func keyDown(with event: NSEvent) {
    if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c",
      selectedRow >= 0
    {
      copyRowAction?(selectedRow)
      return
    }
    super.keyDown(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)
    let clickedRow = row(at: point)
    let clickedCol = column(at: point)
    guard clickedRow >= 0 else { return nil }
    selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
    let menu = NSMenu()
    if clickedCol >= 0 {
      let cellItem = NSMenuItem(title: "Copy Cell", action: #selector(handleCopyCell(_:)), keyEquivalent: "")
      cellItem.target = self
      cellItem.representedObject = (clickedRow, clickedCol)
      menu.addItem(cellItem)
    }
    let rowItem = NSMenuItem(title: "Copy Row", action: #selector(handleCopyRow(_:)), keyEquivalent: "")
    rowItem.target = self
    rowItem.representedObject = clickedRow
    menu.addItem(rowItem)
    return menu
  }

  @objc private func handleCopyCell(_ sender: NSMenuItem) {
    guard let (row, col) = sender.representedObject as? (Int, Int) else { return }
    copyCellAction?(row, col)
  }

  @objc private func handleCopyRow(_ sender: NSMenuItem) {
    guard let row = sender.representedObject as? Int else { return }
    copyRowAction?(row)
  }
}

private struct SQLiteDataGrid: NSViewRepresentable {
  let page: SQLiteTablePage

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let table = CopyableTableView()
    table.usesAlternatingRowBackgroundColors = true
    table.gridStyleMask = [.solidVerticalGridLineMask]
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.rowHeight = 22
    table.intercellSpacing = NSSize(width: 8, height: 2)
    table.allowsColumnReordering = false
    table.allowsColumnResizing = true
    table.allowsMultipleSelection = false
    table.style = .plain
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.copyCellAction = { [weak coordinator = context.coordinator] row, col in
      coordinator?.copyCell(row: row, col: col)
    }
    table.copyRowAction = { [weak coordinator = context.coordinator] row in
      coordinator?.copyRow(row: row)
    }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.drawsBackground = false

    context.coordinator.table = table
    context.coordinator.apply(page)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.apply(page)
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    weak var table: NSTableView?
    private var page: SQLiteTablePage?
    private let cellFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    private let nullFont = NSFontManager.shared.convert(
      NSFont.systemFont(ofSize: 11.5, weight: .regular), toHaveTrait: .italicFontMask)

    func apply(_ newPage: SQLiteTablePage) {
      guard let table else { return }
      let columnsChanged = page?.columns != newPage.columns || page?.objectName != newPage.objectName
      page = newPage

      if columnsChanged {
        for column in table.tableColumns.reversed() {
          table.removeTableColumn(column)
        }
        let headerFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let sampleRows = newPage.rows.prefix(30)
        for (index, name) in newPage.columns.enumerated() {
          let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col-\(index)"))
          column.title = name
          column.minWidth = 56
          column.maxWidth = 600
          var width = (name as NSString).size(withAttributes: [.font: headerFont]).width + 22
          for row in sampleRows where index < row.count {
            let text = String(row[index].displayText.prefix(48)) as NSString
            let textWidth = text.size(withAttributes: [.font: cellFont]).width + 18
            if textWidth > width { width = textWidth }
          }
          column.width = min(max(ceil(width), 64), 260)
          table.addTableColumn(column)
        }
      }

      table.reloadData()
      if !newPage.rows.isEmpty {
        table.scrollRowToVisible(0)
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
      page?.rows.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      guard let page, let tableColumn,
        let colIndex = tableView.tableColumns.firstIndex(of: tableColumn),
        row < page.rows.count, colIndex < page.rows[row].count
      else { return nil }

      let cell = page.rows[row][colIndex]
      let id = NSUserInterfaceItemIdentifier("sqlite-cell")
      let field: NSTextField
      if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField {
        field = reused
      } else {
        field = NSTextField(labelWithString: "")
        field.identifier = id
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.cell?.truncatesLastVisibleLine = true
        field.clipsToBounds = true
      }

      field.stringValue = cell.displayText
      switch cell {
      case .null:
        field.font = nullFont
        field.textColor = .tertiaryLabelColor
        field.alignment = .left
      case .integer, .real:
        field.font = cellFont
        field.textColor = .labelColor
        field.alignment = .right
      case .blob:
        field.font = cellFont
        field.textColor = .secondaryLabelColor
        field.alignment = .left
      case .text:
        field.font = cellFont
        field.textColor = .labelColor
        field.alignment = .left
      }
      return field
    }

    func copyCell(row: Int, col: Int) {
      guard let page, row < page.rows.count, col < page.rows[row].count else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(page.rows[row][col].copyText, forType: .string)
    }

    func copyRow(row: Int) {
      guard let page, row < page.rows.count else { return }
      let line = page.rows[row].map(\.copyText).joined(separator: "\t")
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(line, forType: .string)
    }
  }
}
