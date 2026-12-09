import Foundation

public struct TabularPreview: Sendable {
  public let columns: [String]
  public let rows: [[String]]
  public let truncated: Bool

  public static func delimited(_ text: String, separator: Character, truncated: Bool) throws -> Self {
    var records: [[String]] = []
    var record: [String] = []
    var field = ""
    var quoted = false
    var closedQuote = false
    var characters = text.makeIterator()
    var next = characters.next()
    while let character = next {
      next = characters.next()
      if quoted {
        if character == "\"" {
          if next == "\"" {
            field.append(character)
            next = characters.next()
          } else {
            quoted = false
            closedQuote = true
          }
        } else { field.append(character) }
      } else if character == separator || character.isNewline {
        record.append(field)
        field = ""
        closedQuote = false
        if character.isNewline {
          records.append(record)
          record = []
          if records.count > rowLimit + 1 { break }
        }
      } else if character == "\"" && field.isEmpty && !closedQuote {
        quoted = true
      } else if closedQuote {
        throw problem("Unexpected text after a quoted field.")
      } else {
        field.append(character)
      }
    }
    if !truncated {
      guard !quoted else { throw problem("An unterminated quoted field was found.") }
      if !record.isEmpty || !field.isEmpty || closedQuote { records.append(record + [field]) }
    }
    let width = records.map(\.count).max() ?? 0
    let header = records.first ?? []
    let columns = (0..<min(width, columnLimit)).map { index in
      if index < header.count && !header[index].isEmpty { return header[index] }
      return "Column \(index + 1)"
    }
    return Self(columns: columns, rows: records.dropFirst().prefix(rowLimit).map { Array($0.prefix(columnLimit)) },
      truncated: truncated || records.count > rowLimit + 1 || width > columnLimit)
  }

  public static func json(_ data: Data, more: Bool = false) throws -> Self {
    let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    let objects = (value as? [Any] ?? [value])
    let sample = objects.prefix(rowLimit)
    let fields = Set(sample.flatMap { ($0 as? [String: Any]).map { Array($0.keys) } ?? [] }).sorted()
    let hasValues = sample.contains { !($0 is [String: Any]) }
    let keys = Array(fields.prefix(columnLimit - (hasValues ? 1 : 0)))
    let columns = keys + (hasValues ? ["Value"] : [])
    let rows = try sample.map { value -> [String] in
      let object = value as? [String: Any]
      let values = try keys.map { try object?[$0].map(label) ?? "" }
      return try values + (hasValues ? [object == nil ? label(value) : ""] : [])
    }
    return Self(columns: columns, rows: rows, truncated: more || objects.count > rowLimit || fields.count > keys.count)
  }

  private static func label(_ value: Any) throws -> String {
    if let string = value as? String { return string }
    return try String(decoding: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self)
  }

  private static let rowLimit = 100
  private static let columnLimit = 64

  public static func parquet(_ url: URL) throws -> Self {
    try ParquetReader.read(url, rowLimit: rowLimit, columnLimit: columnLimit)
  }
}
