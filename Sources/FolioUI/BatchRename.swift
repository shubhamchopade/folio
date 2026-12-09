import FolioCore
import SwiftUI

struct BatchRename: View {
  let sources: [URL]
  let apply: ([Action]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var find = ""
  @State private var replacement = ""
  @State private var pattern = "{name}{ext}"
  @State private var regex = false
  private var plan: Result<[URL], Error> {
    Result {
      let expression = regex && !find.isEmpty ? try NSRegularExpression(pattern: find) : nil
      var used = Set<String>()
      return try sources.enumerated().map { index, source in
        let ext = source.hasDirectoryPath ? "" : source.pathExtension
        var stem =
          ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
        if let expression {
          stem = expression.stringByReplacingMatches(
            in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: replacement)
        } else if !find.isEmpty {
          stem = stem.replacingOccurrences(of: find, with: replacement)
        }
        let date = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let name = pattern.replacingOccurrences(of: "{n}", with: String(index + 1))
          .replacingOccurrences(of: "{date}", with: date)
          .replacingOccurrences(of: "{ext}", with: ext.isEmpty ? "" : "." + ext)
          .replacingOccurrences(of: "{name}", with: stem)
        let dst = try renamedURL(for: source, name: name)
        guard used.insert(dst.path.lowercased()).inserted,
          dst.path == source.path || !FileManager.default.fileExists(atPath: dst.path)
        else {
          throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: dst.path])
        }
        return dst
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading) {
      Text("Batch Rename").font(.headline)
      HStack {
        TextField("Find", text: $find)
        TextField("Replace", text: $replacement)
        Toggle("Regex", isOn: $regex)
      }
      TextField("Name pattern", text: $pattern)
      Text("Tokens: {name}, {ext}, {n}, {date}").font(.caption)
      switch plan {
      case .failure(let error): Text(error.localizedDescription).foregroundStyle(.red)
      case .success(let destinations):
        List(sources.indices, id: \.self) { i in
          HStack {
            Text(sources[i].lastPathComponent).lineLimit(1).truncationMode(.middle)
              .help(sources[i].path)
            Spacer()
            Image(systemName: "arrow.right")
            Text(destinations[i].lastPathComponent).lineLimit(1).truncationMode(.middle)
              .help(destinations[i].path)
          }
        }
        Button("Rename") {
          apply(
            zip(sources, destinations).compactMap { $0.path == $1.path ? nil : Action.move($0, $1) }
          )
          dismiss()
        }.disabled(zip(sources, destinations).allSatisfy { $0.path == $1.path })
      }
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding().frame(width: 540, height: 360)
  }
}
