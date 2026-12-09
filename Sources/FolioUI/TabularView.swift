import FolioCore
import SwiftUI

struct TabularView: View {
  let data: TabularPreview
  var source: String?
  var url: URL
  @State private var showSource = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(data.rows.count == 1 ? "1 preview row" : "\(data.rows.count.formatted()) preview rows").font(.caption.monospacedDigit())
        if data.truncated { Text("· Partial preview").font(.caption) }
        Spacer()
        if source != nil { Toggle("Source", isOn: $showSource).toggleStyle(.button) }
      }.foregroundStyle(.secondary).padding(8)
      Divider()
      if showSource, let source {
        CodePreviewView(text: source, url: url, truncated: data.truncated)
      } else if data.rows.isEmpty && data.columns.isEmpty {
        ContentUnavailableView("No Rows to Display", systemImage: "tablecells")
      } else {
        ScrollView([.horizontal, .vertical]) {
          Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
              cell("#", width: 45)
              ForEach(data.columns.indices, id: \.self) { index in
                cell(data.columns[index])
              }
            }.fontWeight(.semibold).background(.quaternary)
            ForEach(data.rows.indices, id: \.self) { index in
              GridRow {
                cell(String(index + 1), width: 45).foregroundStyle(.secondary)
                ForEach(data.columns.indices, id: \.self) { column in
                  cell(column < data.rows[index].count ? data.rows[index][column] : "")
                }
              }.background(index.isMultiple(of: 2) ? Color.clear : Color(nsColor: .alternatingContentBackgroundColors[1]))
            }
          }.font(.callout.monospacedDigit()).textSelection(.enabled)
        }.defaultScrollAnchor(.topLeading)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
  }

  private func cell(_ text: String, width: CGFloat = 138) -> some View {
    Text(text).lineLimit(1).help(text)
      .padding(.horizontal, 8).frame(width: width, height: 25, alignment: .leading)
  }
}
