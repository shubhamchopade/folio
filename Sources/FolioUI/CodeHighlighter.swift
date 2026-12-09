import AppKit
import SwiftUI

enum CodeLanguage: String, Sendable {
  case swift, go, typescript, javascript, python, rust, cLike, shell, json, yaml, toml, sql,
    markup, css, markdown, plain

  var displayName: String {
    switch self {
    case .swift: "Swift"
    case .go: "Go"
    case .typescript: "TypeScript"
    case .javascript: "JavaScript"
    case .python: "Python"
    case .rust: "Rust"
    case .cLike: "C / C++"
    case .shell: "Shell"
    case .json: "JSON"
    case .yaml: "YAML"
    case .toml: "TOML"
    case .sql: "SQL"
    case .markup: "HTML / XML"
    case .css: "CSS"
    case .markdown: "Markdown"
    case .plain: "Plain Text"
    }
  }

  static func detect(for url: URL?) -> CodeLanguage {
    guard let url else { return .plain }
    let name = url.lastPathComponent.lowercased()
    if name == "dockerfile" || name == "makefile" || name == ".gitignore" { return .shell }
    switch url.pathExtension.lowercased() {
    case "swift": return .swift
    case "go": return .go
    case "ts", "tsx", "mts", "cts": return .typescript
    case "js", "jsx", "mjs", "cjs": return .javascript
    case "py", "pyi": return .python
    case "rs": return .rust
    case "c", "h", "cc", "cpp", "cxx", "hpp", "m", "mm", "java", "kt", "kts", "cs": return .cLike
    case "sh", "bash", "zsh", "fish", "env": return .shell
    case "json", "jsonc", "jsonl": return .json
    case "yml", "yaml": return .yaml
    case "toml": return .toml
    case "sql": return .sql
    case "html", "htm", "xml", "svg", "plist", "entitlements": return .markup
    case "css", "scss", "less": return .css
    case "md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mkdown": return .markdown
    default: return .plain
    }
  }

  var keywords: Set<String> {
    switch self {
    case .swift:
      return [
        "import", "public", "private", "internal", "fileprivate", "open", "final", "static",
        "class", "struct", "enum", "actor", "protocol", "extension", "typealias", "associatedtype",
        "func", "init", "deinit", "subscript", "var", "let", "get", "set", "willSet", "didSet",
        "if", "else", "guard", "switch", "case", "default", "for", "in", "while", "repeat",
        "break", "continue", "fallthrough", "return", "throw", "throws", "rethrows", "try",
        "catch", "do", "defer", "async", "await", "nonisolated", "isolated", "some", "any",
        "inout", "where", "as", "is", "self", "Self", "super", "true", "false", "nil", "mutating",
        "override", "weak", "unowned", "lazy", "indirect", "convenience", "required",
      ]
    case .go:
      return [
        "package", "import", "func", "var", "const", "type", "struct", "interface", "map", "chan",
        "if", "else", "for", "range", "switch", "case", "default", "select", "break", "continue",
        "goto", "fallthrough", "return", "defer", "go", "true", "false", "nil", "iota", "make",
        "new", "len", "cap", "append", "copy", "delete", "close", "panic", "recover", "error",
        "string", "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32",
        "uint64", "uintptr", "byte", "rune", "float32", "float64", "bool", "any",
      ]
    case .typescript, .javascript:
      return [
        "import", "export", "from", "default", "as", "function", "const", "let", "var", "class",
        "extends", "implements", "interface", "type", "enum", "namespace", "readonly", "public",
        "private", "protected", "static", "abstract", "async", "await", "return", "if", "else",
        "switch", "case", "for", "of", "in", "while", "do", "break", "continue", "try", "catch",
        "finally", "throw", "new", "this", "super", "typeof", "instanceof", "keyof", "void",
        "null", "undefined", "true", "false", "string", "number", "boolean", "any", "unknown",
        "never",
      ]
    case .python:
      return [
        "import", "from", "as", "def", "class", "return", "yield", "lambda", "pass", "break",
        "continue", "if", "elif", "else", "for", "in", "while", "try", "except", "finally",
        "raise", "with", "assert", "del", "global", "nonlocal", "async", "await", "and", "or",
        "not", "is", "True", "False", "None", "self", "cls", "match", "case",
      ]
    case .rust:
      return [
        "use", "mod", "pub", "crate", "super", "self", "Self", "fn", "let", "mut", "const",
        "static", "struct", "enum", "trait", "impl", "type", "where", "for", "in", "loop",
        "while", "if", "else", "match", "break", "continue", "return", "async", "await", "move",
        "ref", "as", "unsafe", "extern", "dyn", "true", "false", "Some", "None", "Ok", "Err",
      ]
    case .cLike:
      return [
        "include", "define", "ifdef", "ifndef", "endif", "pragma", "import", "package", "public",
        "private", "protected", "static", "final", "const", "constexpr", "volatile", "extern",
        "inline", "virtual", "override", "class", "struct", "enum", "union", "namespace", "using",
        "typedef", "template", "typename", "void", "auto", "bool", "char", "short", "int", "long",
        "float", "double", "unsigned", "signed", "if", "else", "switch", "case", "default", "for",
        "while", "do", "break", "continue", "return", "try", "catch", "throw", "new", "delete",
        "this", "nullptr", "NULL", "true", "false", "sizeof",
      ]
    case .shell:
      return [
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case",
        "esac", "function", "return", "exit", "local", "export", "readonly", "set", "unset",
        "shift", "trap", "echo", "printf", "cd", "pwd", "true", "false", "FROM", "RUN", "COPY",
        "ADD", "WORKDIR", "ENV", "EXPOSE", "CMD", "ENTRYPOINT", "ARG",
      ]
    case .sql:
      return [
        "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "GROUP", "BY",
        "ORDER", "ASC", "DESC", "LIMIT", "OFFSET", "INSERT", "INTO", "VALUES", "UPDATE", "SET",
        "DELETE", "CREATE", "TABLE", "INDEX", "VIEW", "DROP", "ALTER", "ADD", "PRIMARY", "KEY",
        "FOREIGN", "REFERENCES", "NOT", "NULL", "AND", "OR", "IN", "AS", "DISTINCT", "COUNT",
        "select", "from", "where", "join", "on", "group", "by", "order", "limit", "insert",
        "into", "values", "update", "set", "delete", "create", "table", "drop", "and", "or", "as",
      ]
    case .json, .yaml, .toml:
      return ["true", "false", "null", "yes", "no", "on", "off"]
    case .css, .markup, .markdown, .plain:
      return []
    }
  }

  var usesHashComments: Bool {
    switch self {
    case .python, .shell, .yaml, .toml: true
    default: false
    }
  }

  var usesSlashComments: Bool {
    switch self {
    case .swift, .go, .typescript, .javascript, .rust, .cLike, .css, .json: true
    default: false
    }
  }

  var usesDashComments: Bool { self == .sql }
}

enum CodeHighlighter {
  private static let keywordColor = Color(red: 0.85, green: 0.45, blue: 0.88)
  private static let typeColor = Color(red: 0.42, green: 0.80, blue: 0.86)
  private static let stringColor = Color(red: 0.96, green: 0.56, blue: 0.40)
  private static let numberColor = Color(red: 0.52, green: 0.72, blue: 0.98)
  private static let commentColor = Color(red: 0.50, green: 0.58, blue: 0.52)
  private static let attrColor = Color(red: 0.92, green: 0.76, blue: 0.36)
  private static let funcColor = Color(red: 0.44, green: 0.72, blue: 0.98)

  static func highlight(_ line: String, language: CodeLanguage) -> AttributedString {
    var result = AttributedString()
    for token in tokens(in: line, language: language) {
      var part = AttributedString(token.text)
      if let color = color(for: token.style) { part.foregroundColor = color }
      if token.bold { part.font = .system(.callout, design: .monospaced).weight(.semibold) }
      if token.italic { part.font = .system(.callout, design: .monospaced).italic() }
      result.append(part)
    }
    return result
  }

  static func attributed(
    _ line: String, language: CodeLanguage, font: NSFont
  ) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for token in tokens(in: line, language: language) {
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.labelColor,
      ]
      if let color = nsColor(for: token.style) { attributes[.foregroundColor] = color }
      if token.bold {
        attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .semibold)
      }
      if token.italic { attributes[.obliqueness] = 0.16 }
      result.append(NSAttributedString(string: token.text, attributes: attributes))
    }
    return result
  }

  private enum Style {
    case plain, keyword, type, string, number, comment, attribute, function
  }

  private struct Token {
    let text: String
    var style: Style = .plain
    var bold = false
    var italic = false
  }

  private static func style(for color: Color?) -> Style {
    guard let color else { return .plain }
    if color == keywordColor { return .keyword }
    if color == typeColor { return .type }
    if color == stringColor { return .string }
    if color == numberColor { return .number }
    if color == commentColor { return .comment }
    if color == attrColor { return .attribute }
    if color == funcColor { return .function }
    return .plain
  }

  private static func color(for style: Style) -> Color? {
    switch style {
    case .plain: nil
    case .keyword: keywordColor
    case .type: typeColor
    case .string: stringColor
    case .number: numberColor
    case .comment: commentColor
    case .attribute: attrColor
    case .function: funcColor
    }
  }

  private static func nsColor(for style: Style) -> NSColor? {
    switch style {
    case .plain: nil
    case .keyword: NSColor(srgbRed: 0.85, green: 0.45, blue: 0.88, alpha: 1)
    case .type: NSColor(srgbRed: 0.42, green: 0.80, blue: 0.86, alpha: 1)
    case .string: NSColor(srgbRed: 0.96, green: 0.56, blue: 0.40, alpha: 1)
    case .number: NSColor(srgbRed: 0.52, green: 0.72, blue: 0.98, alpha: 1)
    case .comment: NSColor(srgbRed: 0.50, green: 0.58, blue: 0.52, alpha: 1)
    case .attribute: NSColor(srgbRed: 0.92, green: 0.76, blue: 0.36, alpha: 1)
    case .function: NSColor(srgbRed: 0.44, green: 0.72, blue: 0.98, alpha: 1)
    }
  }

  private static func tokens(in line: String, language: CodeLanguage) -> [Token] {
    guard !line.isEmpty else { return [] }
    if language == .plain { return [Token(text: line)] }
    if language == .markdown { return markdownTokens(line) }

    var tokens: [Token] = []
    let chars = Array(line)
    let count = chars.count
    let keywords = language.keywords
    var i = 0

    func append(_ text: String, color: Color? = nil, bold: Bool = false, italic: Bool = false) {
      tokens.append(Token(text: text, style: style(for: color), bold: bold, italic: italic))
    }

    while i < count {
      let c = chars[i]

      // Line comments: // or # or --
      if language.usesSlashComments, c == "/", i + 1 < count, chars[i + 1] == "/" {
        append(String(chars[i...]), color: commentColor, italic: true)
        break
      }
      if language.usesHashComments, c == "#" {
        append(String(chars[i...]), color: commentColor, italic: true)
        break
      }
      if language.usesDashComments, c == "-", i + 1 < count, chars[i + 1] == "-" {
        append(String(chars[i...]), color: commentColor, italic: true)
        break
      }

      // Block comment on single line: /* ... */
      if language.usesSlashComments, c == "/", i + 1 < count, chars[i + 1] == "*" {
        var j = i + 2
        while j + 1 < count && !(chars[j] == "*" && chars[j + 1] == "/") { j += 1 }
        let end = j + 1 < count ? j + 2 : count
        append(String(chars[i..<end]), color: commentColor, italic: true)
        i = end
        continue
      }

      // Strings: "...", '...', `...`
      if c == "\"" || c == "`" || (c == "'" && language != .rust) {
        let quote = c
        var j = i + 1
        while j < count {
          if chars[j] == "\\" && quote != "`" && j + 1 < count {
            j += 2
            continue
          }
          if chars[j] == quote {
            j += 1
            break
          }
          j += 1
        }
        // In JSON, keys before ':' get typeColor
        if language == .json {
          var k = j
          while k < count && chars[k] == " " { k += 1 }
          let isKey = k < count && chars[k] == ":"
          append(String(chars[i..<j]), color: isKey ? typeColor : stringColor)
        } else {
          append(String(chars[i..<j]), color: stringColor)
        }
        i = j
        continue
      }

      // Markup tags <tag ...>
      if language == .markup, c == "<" {
        var j = i + 1
        while j < count && chars[j] != ">" { j += 1 }
        let end = j < count ? j + 1 : count
        append(String(chars[i..<end]), color: typeColor)
        i = end
        continue
      }

      // Attributes / decorators / preprocessor directives (@attr, #directive)
      if (c == "@" || (c == "#" && (language == .swift || language == .cLike || language == .rust))),
        i + 1 < count, chars[i + 1].isLetter || chars[i + 1] == "_"
      {
        var j = i + 1
        while j < count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
        append(String(chars[i..<j]), color: attrColor)
        i = j
        continue
      }

      // Numbers
      if c.isNumber, i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_") {
        var j = i + 1
        while j < count
          && (chars[j].isNumber || chars[j] == "." || chars[j] == "_" || chars[j] == "x"
            || chars[j] == "X" || ("a"..."f").contains(chars[j]) || ("A"..."F").contains(chars[j]))
        {
          j += 1
        }
        append(String(chars[i..<j]), color: numberColor)
        i = j
        continue
      }

      // Identifiers, keywords, types, function calls, YAML/TOML keys
      if c.isLetter || c == "_" {
        var j = i + 1
        while j < count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
        let word = String(chars[i..<j])
        if (language == .yaml || language == .toml), j < count, chars[j] == ":" || chars[j] == "=" {
          append(word, color: typeColor)
        } else if keywords.contains(word) {
          append(word, color: keywordColor, bold: true)
        } else if j < count && chars[j] == "(" {
          append(word, color: funcColor)
        } else if let first = word.first, first.isUppercase, word.count > 1 {
          append(word, color: typeColor)
        } else {
          append(word)
        }
        i = j
        continue
      }

      // Plain character run
      var j = i + 1
      while j < count {
        let ch = chars[j]
        if ch.isLetter || ch.isNumber || ch == "_" || ch == "\"" || ch == "'" || ch == "`"
          || ch == "/" || ch == "#" || ch == "@" || ch == "-" || ch == "<"
        {
          break
        }
        j += 1
      }
      append(String(chars[i..<j]))
      i = j
    }

    return tokens
  }

  private static func markdownTokens(_ line: String) -> [Token] {
    let trimmed = line.drop(while: { $0 == " " })
    if trimmed.hasPrefix("#") {
      return [Token(text: line, style: .function, bold: true)]
    } else if trimmed.hasPrefix("```") {
      return [Token(text: line, style: .attribute)]
    } else if trimmed.hasPrefix(">") {
      return [Token(text: line, style: .comment, italic: true)]
    } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
      return [Token(text: line, style: .type)]
    }
    return [Token(text: line)]
  }
}

func measuredCodeWidth(for lines: [String], extraPadding: CGFloat) -> CGFloat {
  guard let longest = lines.max(by: { $0.utf16.count < $1.utf16.count }), !longest.isEmpty else {
    return extraPadding
  }
  let expanded = longest.replacingOccurrences(of: "\t", with: "        ")
  let font = NSFont.monospacedSystemFont(
    ofSize: NSFont.systemFontSize(for: .regular), weight: .semibold)
  let width = ceil((expanded as NSString).size(withAttributes: [.font: font]).width)
  return width + extraPadding
}

struct CodePreviewView: View {
  let text: String
  let url: URL
  let truncated: Bool

  private var language: CodeLanguage { CodeLanguage.detect(for: url) }
  private var lines: [String] { text.components(separatedBy: "\n") }

  var body: some View {
    let lang = language
    let allLines = lines

    VStack(alignment: .leading, spacing: 0) {
      if lang != .plain {
        HStack(spacing: 8) {
          Text(lang.displayName)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: Capsule())
          Text("\(allLines.count) lines")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        Divider()
      }

      SelectableCodeView(text: text, language: lang)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      if truncated {
        Divider()
        Text("Showing the first 256 KB")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
      }
    }
  }
}

struct ParsedDiff: Sendable {
  enum LineKind: Sendable {
    case fileHeader, meta, hunk, addition, deletion, context
  }

  struct Line: Identifiable, Sendable {
    let id: Int
    let kind: LineKind
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
    let language: CodeLanguage
  }

  let lines: [Line]
  let additions: Int
  let deletions: Int
  let filesChanged: Int
  let isEmptyMessage: Bool

  static func parse(_ raw: String, fileURL: URL? = nil) -> ParsedDiff {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.hasPrefix("No tracked changes")
      || trimmed.hasPrefix("Download the file")
    {
      return ParsedDiff(lines: [], additions: 0, deletions: 0, filesChanged: 0, isEmptyMessage: true)
    }

    var parsed: [Line] = []
    var additions = 0
    var deletions = 0
    var filesChanged = 0
    var oldLine = 0
    var newLine = 0
    var currentLang = CodeLanguage.detect(for: fileURL)

    for (idx, line) in raw.components(separatedBy: "\n").enumerated() {
      if line.hasPrefix("diff --git ") {
        filesChanged += 1
        if let bRange = line.range(of: " b/") {
          let relPath = String(line[bRange.upperBound...])
          currentLang = CodeLanguage.detect(for: URL(fileURLWithPath: relPath))
        }
        parsed.append(
          Line(id: idx, kind: .fileHeader, oldNumber: nil, newNumber: nil, text: line, language: currentLang))
      } else if line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ")
        || line.hasPrefix("new file") || line.hasPrefix("deleted file")
      {
        parsed.append(
          Line(id: idx, kind: .meta, oldNumber: nil, newNumber: nil, text: line, language: currentLang))
      } else if line.hasPrefix("@@") {
        let (o, n) = parseHunkHeader(line)
        oldLine = o
        newLine = n
        parsed.append(
          Line(id: idx, kind: .hunk, oldNumber: nil, newNumber: nil, text: line, language: currentLang))
      } else if line.hasPrefix("+") {
        additions += 1
        parsed.append(
          Line(
            id: idx, kind: .addition, oldNumber: nil, newNumber: newLine,
            text: String(line.dropFirst()), language: currentLang))
        newLine += 1
      } else if line.hasPrefix("-") {
        deletions += 1
        parsed.append(
          Line(
            id: idx, kind: .deletion, oldNumber: oldLine, newNumber: nil,
            text: String(line.dropFirst()), language: currentLang))
        oldLine += 1
      } else {
        let body = line.hasPrefix(" ") ? String(line.dropFirst()) : line
        let oNum = oldLine > 0 ? oldLine : nil
        let nNum = newLine > 0 ? newLine : nil
        if oldLine > 0 { oldLine += 1 }
        if newLine > 0 { newLine += 1 }
        parsed.append(
          Line(
            id: idx, kind: .context, oldNumber: oNum, newNumber: nNum,
            text: body, language: currentLang))
      }
    }

    return ParsedDiff(
      lines: parsed, additions: additions, deletions: deletions,
      filesChanged: max(filesChanged, additions + deletions > 0 ? 1 : 0),
      isEmptyMessage: false)
  }

  private static func parseHunkHeader(_ line: String) -> (Int, Int) {
    // Format: @@ -oldStart,oldCount +newStart,newCount @@
    var oldStart = 1
    var newStart = 1
    let parts = line.split(separator: " ")
    for part in parts {
      if part.hasPrefix("-"), let num = Int(part.dropFirst().split(separator: ",").first ?? "") {
        oldStart = num
      } else if part.hasPrefix("+"),
        let num = Int(part.dropFirst().split(separator: ",").first ?? "")
      {
        newStart = num
      }
    }
    return (oldStart, newStart)
  }
}

struct GitDiffView: View {
  let rawDiff: String
  let fileURL: URL?

  private var diff: ParsedDiff { ParsedDiff.parse(rawDiff, fileURL: fileURL) }

  var body: some View {
    let parsed = diff
    if parsed.isEmptyMessage {
      ContentUnavailableView(
        "No Git Changes",
        systemImage: "checkmark.circle",
        description: Text(rawDiff.trimmingCharacters(in: .whitespacesAndNewlines)))
    } else {
      let minContentWidth = measuredCodeWidth(for: parsed.lines.map(\.text), extraPadding: 132)
      VStack(alignment: .leading, spacing: 0) {
        diffSummaryBar(parsed)
        Divider()
        GeometryReader { geo in
          let contentWidth = max(geo.size.width, minContentWidth)
          ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(parsed.lines) { line in
                diffRow(line, width: contentWidth)
              }
            }
            .padding(.vertical, 6)
            .frame(width: contentWidth, alignment: .leading)
          }
          .defaultScrollAnchor(.topLeading)
        }
      }
    }
  }

  private func diffSummaryBar(_ parsed: ParsedDiff) -> some View {
    let total = max(parsed.additions + parsed.deletions, 1)
    let addRatio = CGFloat(parsed.additions) / CGFloat(total)

    return HStack(spacing: 10) {
      if let fileURL {
        Text(fileURL.lastPathComponent)
          .font(.callout.weight(.semibold))
          .lineLimit(1)
          .truncationMode(.middle)
      } else if parsed.filesChanged > 0 {
        Text("\(parsed.filesChanged) files changed")
          .font(.callout.weight(.semibold))
      }
      Spacer(minLength: 4)
      HStack(spacing: 6) {
        Text("+\(parsed.additions)")
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(.green)
        Text("-\(parsed.deletions)")
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(.red)
        GeometryReader { geo in
          HStack(spacing: 1) {
            if parsed.additions > 0 {
              RoundedRectangle(cornerRadius: 2)
                .fill(Color.green)
                .frame(width: max(3, geo.size.width * addRatio))
            }
            if parsed.deletions > 0 {
              RoundedRectangle(cornerRadius: 2)
                .fill(Color.red)
                .frame(maxWidth: .infinity)
            }
          }
        }
        .frame(width: 52, height: 6)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  @ViewBuilder
  private func diffRow(_ line: ParsedDiff.Line, width: CGFloat) -> some View {
    switch line.kind {
    case .fileHeader:
      Text(line.text)
        .font(.system(.caption, design: .monospaced).weight(.semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(width: width, alignment: .leading)
        .background(Color.secondary.opacity(0.14))
    case .meta:
      Text(line.text)
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .frame(width: width, alignment: .leading)
    case .hunk:
      Text(line.text)
        .font(.system(.caption, design: .monospaced).weight(.medium))
        .foregroundStyle(Color.accentColor)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(width: width, alignment: .leading)
        .background(Color.accentColor.opacity(0.12))
    case .addition, .deletion, .context:
      let bg: Color = switch line.kind {
      case .addition: Color.green.opacity(0.14)
      case .deletion: Color.red.opacity(0.15)
      default: Color.clear
      }
      let sign: String = switch line.kind {
      case .addition: "+"
      case .deletion: "-"
      default: " "
      }
      let signColor: Color = switch line.kind {
      case .addition: .green
      case .deletion: .red
      default: .secondary
      }

      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(line.oldNumber.map(String.init) ?? "")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.tertiary)
          .frame(width: 34, alignment: .trailing)
          .padding(.trailing, 6)
        Text(line.newNumber.map(String.init) ?? "")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.tertiary)
          .frame(width: 34, alignment: .trailing)
          .padding(.trailing, 8)
        Text(sign)
          .font(.system(.callout, design: .monospaced).weight(.bold))
          .foregroundStyle(signColor)
          .frame(width: 14, alignment: .center)
        Text(CodeHighlighter.highlight(line.text, language: line.language))
          .font(.system(.callout, design: .monospaced))
          .textSelection(.enabled)
          .fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .frame(width: width, alignment: .leading)
      .background(bg)
    }
  }
}
