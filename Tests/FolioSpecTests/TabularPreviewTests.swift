import FolioCore
import Foundation
import Testing

@Test func tablesPreserveQuotedFieldsAndHeterogeneousJSON() throws {
  let csv = try TabularPreview.delimited("Name,Notes\r\nA,\"quoted, field\"\r\nB,\"two\nlines\"\r\n", separator: ",", truncated: false)
  #expect(csv.columns == ["Name", "Notes"])
  #expect(csv.rows == [["A", "quoted, field"], ["B", "two\nlines"]])
  let tsv = try TabularPreview.delimited("A\tB\n1\t2\n3\tlast incomplete", separator: "\t", truncated: true)
  #expect(tsv.rows == [["1", "2"]])
  #expect(tsv.truncated)
  let data = Data(#"[{"name":"A","count":1},{"name":"B","ok":true},42]"#.utf8)
  let json = try TabularPreview.json(data)
  #expect(json.columns == ["count", "name", "ok", "Value"])
  #expect(json.rows == [["1", "A", "", ""], ["", "B", "true", ""], ["", "", "", "42"]])
}

@Test func parquetReadsSnappyTypesAndNullsWithoutExternalBinary() throws {
  // Real Snappy-compressed Parquet file with INT32 (nullable), UTF8, BOOL, DOUBLE, DATE, TIMESTAMP, DECIMAL(10,2).
  let base64 = """
    UEFSMRUAFVIVIiwVBBUAFQYVBgAAKRghAAAAQQEAdgEADBcAAAAVABUiFSYsFQQVABUGFQYAABFABQAAAEZvbGlvBAAAAEJldGE\
    VABUCFQYsFQQVABUGFQYAAAEAARUAFSAVJCwVBBUAFQYVBgAAEDwfhetRuB4JQAAAAAAAAOC/FQAVEBUULBUEFQAVBhUGAAAIHDh\
    RAAB5TgAAFQAVIBUkLBUEFQAVBhUGAAAQPADK2dPjYQYAAGAMupkqBgAVABUgFSQsFQQVABUGFQYAABA8OTAAAAAAAAD7///////\
    //xUCGYw1ABgNZHVja2RiX3NjaGVtYRUOABUCJQIYAmlkJSIAFQwlABgFdGl0bGUlAAAVACUAGAZhY3RpdmUAFQolABgFc2NvcmU\
    AFQIlABgHY3JlYXRlZCUMABUEJQAYB3VwZGF0ZWQlFEyMEhwsAAAAAAAVBCUAGAVwcmljZSUKFQQVFCxcFQQVFAAAABYEGRwZfCY\
    AHBUCGRUAGRgCaWQVAhYEFnQWRCYIPBgEFwAAABgEFwAAABYCKAQXAAAAGAQXAAAAEREAGRwVABUAFQIAAAAmABwVDBkVABkYBXR\
    pdGxlFQIWBBZEFkgmTDwYBUZvbGlvGARCZXRhFgAoBUZvbGlvGARCZXRhEREAGRwVABUAFQIAAAAmABwVABkVABkYBmFjdGl2ZRU\
    CFgQWJBYoJpQBPBgBARgBABYAKAEBGAEAEREAGRwVABUAFQIAAAAmABwVChkVABkYBXNjb3JlFQIWBBZCFkYmvAE8GAgfhetRuB4\
    JQBgIAAAAAAAA4L8WACgIH4XrUbgeCUAYCAAAAAAAAOC/EREWAAAZHBUAFQAVAgAAACYAHBUCGRUAGRgHY3JlYXRlZBUCFgQWMhY\
    2JoICPBgEOFEAABgEeU4AABYAKAQ4UQAAGAR5TgAAEREAGRwVABUAFQIAAAAmABwVBBkVABkYB3VwZGF0ZWQVAhYEFkIWRia4Ajw\
    YCADK2dPjYQYAGAgAYAy6mSoGABYAKAgAytnT42EGABgIAGAMupkqBgAREQAZHBUAFQAVAgAAACYAHBUEGRUAGRgFcHJpY2UVAhY\
    EFkIWRib+AjwYCDkwAAAAAAAAGAj7/////////xYAKAg5MAAAAAAAABgI+/////////8REQAZHBUAFQAVAgAAABbUAxYEJggWvAM\
    AKChEdWNrREIgdmVyc2lvbiB2Mi4wLjEgKGJ1aWxkIDhkNzgxMTRlOTApGXwcAAAcAAAcAAAcAAAcAAAcAAAcAAAA5AIAAFBBUjE=
    """
  let url = try writeFixture(base64, named: "report's [2026].parquet")
  defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

  let result = try TabularPreview.parquet(url)
  #expect(result.columns == ["id", "title", "active", "score", "created", "updated", "price"])
  #expect(result.rows == [
    ["23", "Folio", "true", "3.14", "2026-12-05", "2026-12-05 14:30:00", "123.45"],
    ["", "Beta", "false", "-0.5", "2025-01-01", "2025-01-01 00:00:00", "-0.05"],
  ])
  #expect(!result.truncated)
}

@Test func parquetReadsGzipAndTruncatesAtRowLimit() throws {
  // Real GZIP-compressed Parquet file with 150 rows and nulls on every 3rd row.
  let base64 = """
    UEFSMRUAFe4SFZgELBWsAhUAFQYVBgAAH4sIAAAAAAAA/y3FQ0ItAAAAwFd927ZtZtu2bdu26xQdskUzmwkJBAJHwUFBgRPBDvEp\
    n/YZn/U5n/cFX/QlX/YVX/U1X/cN3/Qt3/Yd3/U93/cDP/QjP/YTP/UzP/cLv/Qrv/Ybv/U7v/cHf/Qnf/YXf/U3f/cP//Qv//Yf\
    //U//3eowxzuCEc6ytGOcazjHO8EJzrJyU5xqtOc7gxnOsvZznGu85zvAhe6yMUucanLXO4KV7rK1a5xretc7wY3usnNbnGr29zu\
    Dne6y93uca/73O8BD3rIwx7xqMc87glPesrTnvGs5zzvBS96ycte8arXvO4Nb3rL297xrve87wMf+hjCimbptwQAABUAFdIQFfAD\
    LBWsAhUAFQYVBgAAH4sIAAAAAAAA/13SvU0FMRBF4U2AIogoAOl5fjwzIQUhJBI6oxmagcTnordaSzfxpxP45bqut5/v97v/+fr/\
    Pfydz4+v13WGnRFn5Bl1Rj+eWzfWYjkrWJtVrDnLUMxYKJYsFKPAUJwCR3EKHMUpcJSgIFCCgkAJCgIlKEiUpCBRkoJESQoSZVOw\
    UTYFG2VTsFGKgkIpCgqlKCiUoqBRmoJGaQoapSlolKFgUIaCQRkKpp94VzfNpemaobk1S3OYS9gyTWErNYUt5SxhphwTZsoxYaYc\
    E+bKcWGuHBfmynFhrpwQFsoJYaGcEBbKifkFoLbK7CkEAAAVAhk8NQAYDWR1Y2tkYl9zY2hlbWEVBAAVBCUCGAFuJSQAFQwlAhgF\
    bGFiZWwlAAAWrAIZHBksJgAcFQQZFQAZGAFuFQQWrAIWlhMWwAQmCDwYCJYAAAAAAAAAGAgBAAAAAAAAABYAKAiWAAAAAAAAABgI\
    AQAAAAAAAAAREQAZHBUAFQAVAgAAACYAHBUMGRUAGRgFbGFiZWwVBBasAhb6EBaYBCbIBDwYBnJvdy05OBgFcm93LTEWZCgGcm93\
    LTk4GAVyb3ctMRERABkcFQAVABUCAAAAFpAkFqwCJggW2AgAKChEdWNrREIgdmVyc2lvbiB2Mi4wLjEgKGJ1aWxkIDhkNzgxMTRl\
    OTApGSwcAAAcAAAAFQEAAFBBUjE=
    """
  let url = try writeFixture(base64, named: "gzip.parquet")
  defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

  let result = try TabularPreview.parquet(url)
  #expect(result.columns == ["n", "label"])
  #expect(result.rows.count == 100)
  #expect(result.truncated)
  #expect(result.rows[0] == ["1", "row-1"])
  #expect(result.rows[2] == ["3", ""])
  #expect(result.rows[99] == ["100", "row-100"])
}

@Test func parquetReadsV2DictionaryAndLZ4AndReportsUnsupportedCodecs() throws {
  // Real Parquet V2 uncompressed file using DELTA_BINARY_PACKED + RLE_DICTIONARY.
  let v2Base64 = """
    UEFSMRUAFSgVKCwVYhUKFQYVBgAAAgAAAGIBgBAIMQICAAAAAAAAAAAVBBUiFSJMFQQVAAAABAAAAGJldGEFAAAAYWxwaGEVABVE\
    FUQsFWIVEBUGFQYAAAFBqqqqqqqqAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVQBwcAAAcHAAAHBwAAABAAQAAAAAgAQAgAAQI\
    AAAEAAAIAQAAABIAAACQCAAEABUEGTw1ABgNZHVja2RiX3NjaGVtYRUEABUCJQIYA2lkeCUiABUMJQAYA3RhZyUAABZiGRwZLCYA\
    HBUCGRUKGRgDaWR4FQAWYhZKFkomCDwYBDEAAAAYBAEAAAAWACgEMQAAABgEAQAAABERABkcFQAVChUCAAAAJgAcFQwZFRAZGAN0\
    YWcVABZiFqIBFqIBJo4BJlIcGARiZXRhGAVhbHBoYRYAFgQYBGJldGEYBWFscGhhEREAGSwVBBUAFQIAFQAVEBUCABb0ARVeAAAW\
    7AEWYiYIFuwBACgoRHVja0RCIHZlcnNpb24gdjIuMC4xIChidWlsZCA4ZDc4MTE0ZTkwKRksHAAAHAAAAAsBAABQQVIx
    """
  let v2URL = try writeFixture(v2Base64, named: "v2.parquet")
  defer { try? FileManager.default.removeItem(at: v2URL.deletingLastPathComponent()) }
  let v2 = try TabularPreview.parquet(v2URL)
  #expect(v2.columns == ["idx", "tag"])
  #expect(v2.rows.count == 49)
  #expect(v2.rows[0] == ["1", "beta"])
  #expect(v2.rows[1] == ["2", "alpha"])
  #expect(!v2.truncated)

  // Real LZ4_RAW-compressed Parquet file with dictionary encoding.
  let lz4Base64 = """
    UEFSMRUAFfQBFfYBLBU6FQAVBhUGAACgAgAAADoBAQAAAAoA8F0DAAAABAAAAAUAAAAGAAAABwAAAAgAAAAJAAAACgAAAAsAAAAM\
    AAAADQAAAA4AAAAPAAAAEAAAABEAAAASAAAAEwAAABQAAAAVAAAAFgAAABcAAAAYAAAAGQAAABoAAAAbAAAAHAAAAB0AAAAVBBVQ\
    FTpMFQgVAAAApQYAAABpdGVtLTEKABUyCgCwMwYAAABpdGVtLTAVABWQARUuLBU6FQQVBhUGAACSAgAAADoBAkHkAQAfAAEAIFAA\
    AAAAABVAHBwAABwcAAAcHAAAAABFAACAAAAxAABqAAIAgYAAAACNAAGAEBAAAgoCAABMFQIZPDUAGA1kdWNrZGJfc2NoZW1hFQQA\
    FQIlAhgDaWR4JSIAFQwlAhgDY2F0JQAAFjoZHBksJgAcFQIZFQAZGANpZHgVDhY6FpoCFpwCJgg8GAQdAAAAGAQBAAAAFgAoBB0A\
    AAAYBAEAAAAREQAZHBUAFQAVAgAAACYAHBUMGRUEGRgDY2F0FQ4WOhaeAhamASb4AiakAhwYBml0ZW0tMxgGaXRlbS0wFgAWCBgG\
    aXRlbS0zGAZpdGVtLTAREQAZLBUEFQAVAgAVABUEFQIAFsoDFV4AABa4BBY6JggWwgMAKChEdWNrREIgdmVyc2lvbiB2Mi4wLjEg\
    KGJ1aWxkIDhkNzgxMTRlOTApGSwcAAAcAAAAFAEAAFBBUjE=
    """
  let lz4URL = try writeFixture(lz4Base64, named: "lz4.parquet")
  defer { try? FileManager.default.removeItem(at: lz4URL.deletingLastPathComponent()) }
  let lz4 = try TabularPreview.parquet(lz4URL)
  #expect(lz4.columns == ["idx", "cat"])
  #expect(lz4.rows.count == 29)
  #expect(lz4.rows[0] == ["1", "item-1"])
  #expect(lz4.rows[3] == ["4", "item-0"])

  // Real ZSTD-compressed Parquet file should produce a clear unsupported-codec error.
  let zstdBase64 = """
    UEFSMRUAFQgVGiwVAhUAFQYVBgAAKLUv/SAEIQAAAQAAABUCGSw1ABgNZHVja2RiX3NjaGVtYRUCABUCJQAYAWElIgAWAhkcGRwm\
    ABwVAhkVABkYAWEVDBYCFioWPCYIPBgEAQAAABgEAQAAABYAKAQBAAAAGAQBAAAAEREAGRwVABUAFQIAAAAWKhYCJggWPAAoKER1\
    Y2tEQiB2ZXJzaW9uIHYyLjAuMSAoYnVpbGQgOGQ3ODExNGU5MCkZHBwAAACgAAAAUEFSMQ==
    """
  let zstdURL = try writeFixture(zstdBase64, named: "zstd.parquet")
  defer { try? FileManager.default.removeItem(at: zstdURL.deletingLastPathComponent()) }
  #expect(throws: Error.self) {
    _ = try TabularPreview.parquet(zstdURL)
  }
}

private func writeFixture(_ base64: String, named name: String) throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  let data = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
  let url = root.appending(path: name)
  try data.write(to: url)
  return url
}
