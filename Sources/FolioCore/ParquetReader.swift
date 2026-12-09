import Foundation
import zlib

enum ParquetReader {
  static func read(_ url: URL, rowLimit: Int, columnLimit: Int) throws -> TabularPreview {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    let fileSize = try handle.seekToEnd()
    guard fileSize >= 12 else { throw problem("This doesn’t look like a valid Parquet file.") }

    try handle.seek(toOffset: 0)
    let headMagic = try readExact(handle, count: 4)
    guard headMagic == Data("PAR1".utf8) else {
      throw problem("This doesn’t look like a valid Parquet file.")
    }

    try handle.seek(toOffset: fileSize - 8)
    let tail = try readExact(handle, count: 8)
    guard tail.suffix(4) == Data("PAR1".utf8) else {
      throw problem("This Parquet file is incomplete or corrupted.")
    }
    let footerLength = UInt64(readUInt32LE(tail, at: 0))
    guard footerLength > 0, footerLength <= 32 * 1024 * 1024, footerLength + 12 <= fileSize else {
      throw problem("The Parquet file metadata is invalid or too large.")
    }

    try handle.seek(toOffset: fileSize - 8 - footerLength)
    let footerBytes = try readExact(handle, count: Int(footerLength))
    let metadata = try parseFileMetaData(footerBytes)

    let leafColumns = try flattenSchema(metadata.schema)
    guard !leafColumns.isEmpty else {
      return TabularPreview(columns: [], rows: [], truncated: false)
    }

    let selectedColumns = Array(leafColumns.prefix(columnLimit))
    let columnsTruncated = leafColumns.count > columnLimit
    let targetRows = rowLimit + 1

    var rows: [[String]] = []
    var totalRowsSeen: Int64 = 0

    for rowGroup in metadata.rowGroups {
      try Task.checkCancellation()
      guard rowGroup.numRows > 0 else { continue }

      let remaining = targetRows - rows.count
      if remaining <= 0 {
        totalRowsSeen += rowGroup.numRows
        continue
      }

      let rowsToRead = Int(min(rowGroup.numRows, Int64(remaining)))
      var chunkByPath: [[String]: ColumnChunk] = [:]
      for chunk in rowGroup.columns {
        if let path = chunk.metaData?.pathInSchema {
          chunkByPath[path] = chunk
        }
      }

      var decodedColumns: [[String]] = []
      decodedColumns.reserveCapacity(selectedColumns.count)
      for (index, column) in selectedColumns.enumerated() {
        try Task.checkCancellation()
        let chunk = chunkByPath[column.path]
          ?? (index < rowGroup.columns.count ? rowGroup.columns[index] : nil)
        guard let chunk, let colMeta = chunk.metaData else {
          throw problem("Parquet column metadata is missing for “\(column.displayName)”.")
        }
        if let externalPath = chunk.filePath, !externalPath.isEmpty {
          throw problem("Parquet files referencing external column chunks aren’t supported.")
        }
        let values = try readColumnChunk(
          handle: handle,
          fileSize: fileSize,
          column: column,
          meta: colMeta,
          rowLimit: rowsToRead
        )
        decodedColumns.append(values)
      }

      for r in 0..<rowsToRead {
        var row: [String] = []
        row.reserveCapacity(selectedColumns.count)
        for c in 0..<selectedColumns.count {
          row.append(r < decodedColumns[c].count ? decodedColumns[c][r] : "")
        }
        rows.append(row)
      }
      totalRowsSeen += rowGroup.numRows
      if rows.count >= targetRows { break }
    }

    let rowsTruncated = rows.count > rowLimit || metadata.numRows > Int64(rowLimit) || totalRowsSeen > Int64(rowLimit)
    return TabularPreview(
      columns: selectedColumns.map(\.displayName),
      rows: Array(rows.prefix(rowLimit)),
      truncated: rowsTruncated || columnsTruncated
    )
  }

  // MARK: - Schema & Metadata Models

  private enum PhysicalType: Int32 {
    case boolean = 0
    case int32 = 1
    case int64 = 2
    case int96 = 3
    case float = 4
    case double = 5
    case byteArray = 6
    case fixedLenByteArray = 7
  }

  private enum RepetitionType: Int32 {
    case required = 0
    case optional = 1
    case repeated = 2
  }

  private enum CompressionCodec: Int32 {
    case uncompressed = 0
    case snappy = 1
    case gzip = 2
    case lzo = 3
    case brotli = 4
    case lz4 = 5
    case zstd = 6
    case lz4Raw = 7

    var displayName: String {
      switch self {
      case .uncompressed: "UNCOMPRESSED"
      case .snappy: "SNAPPY"
      case .gzip: "GZIP"
      case .lzo: "LZO"
      case .brotli: "BROTLI"
      case .lz4: "LZ4"
      case .zstd: "ZSTD"
      case .lz4Raw: "LZ4_RAW"
      }
    }
  }

  private enum Encoding: Int32 {
    case plain = 0
    case plainDictionary = 2
    case rle = 3
    case bitPacked = 4
    case deltaBinaryPacked = 5
    case deltaLengthByteArray = 6
    case deltaByteArray = 7
    case rleDictionary = 8
    case byteStreamSplit = 9
  }

  private enum PageType: Int32 {
    case dataPage = 0
    case indexPage = 1
    case dictionaryPage = 2
    case dataPageV2 = 3
  }

  private enum TimeUnit {
    case millis, micros, nanos
  }

  private enum LogicalType {
    case string
    case decimal(scale: Int32, precision: Int32)
    case date
    case time(unit: TimeUnit)
    case timestamp(unit: TimeUnit)
    case integer(bitWidth: Int8, isSigned: Bool)
    case json
    case uuid
    case float16
    case unknown
  }

  private struct SchemaElement {
    var type: PhysicalType?
    var typeLength: Int32?
    var repetitionType: RepetitionType?
    var name: String = ""
    var numChildren: Int32?
    var convertedType: Int32?
    var scale: Int32?
    var precision: Int32?
    var logicalType: LogicalType?
  }

  private struct LeafColumn {
    let path: [String]
    let displayName: String
    let physicalType: PhysicalType
    let typeLength: Int
    let maxDefinitionLevel: Int
    let logicalType: LogicalType?
    let convertedType: Int32?
    let scale: Int32
  }

  private struct ColumnMetaData {
    var type: PhysicalType = .byteArray
    var pathInSchema: [String] = []
    var codec: CompressionCodec = .uncompressed
    var numValues: Int64 = 0
    var totalCompressedSize: Int64 = 0
    var dataPageOffset: Int64 = 0
    var dictionaryPageOffset: Int64?
  }

  private struct ColumnChunk {
    var filePath: String?
    var metaData: ColumnMetaData?
  }

  private struct RowGroup {
    var columns: [ColumnChunk] = []
    var numRows: Int64 = 0
  }

  private struct FileMetaData {
    var schema: [SchemaElement] = []
    var numRows: Int64 = 0
    var rowGroups: [RowGroup] = []
  }

  private struct DataPageHeader {
    var numValues: Int32 = 0
    var encoding: Encoding = .plain
    var definitionLevelEncoding: Encoding = .rle
    var repetitionLevelEncoding: Encoding = .rle
  }

  private struct DictionaryPageHeader {
    var numValues: Int32 = 0
    var encoding: Encoding = .plain
  }

  private struct DataPageHeaderV2 {
    var numValues: Int32 = 0
    var numNulls: Int32 = 0
    var numRows: Int32 = 0
    var encoding: Encoding = .plain
    var definitionLevelsByteLength: Int32 = 0
    var repetitionLevelsByteLength: Int32 = 0
    var isCompressed: Bool = true
  }

  private struct PageHeader {
    var type: PageType = .dataPage
    var uncompressedPageSize: Int32 = 0
    var compressedPageSize: Int32 = 0
    var dataPageHeader: DataPageHeader?
    var dictionaryPageHeader: DictionaryPageHeader?
    var dataPageHeaderV2: DataPageHeaderV2?
  }

  private enum RawValue {
    case bool(Bool)
    case int32(Int32)
    case int64(Int64)
    case int96(Data)
    case float(Float)
    case double(Double)
    case bytes(Data)
  }

  // MARK: - Schema Flattening

  private static func flattenSchema(_ schema: [SchemaElement]) throws -> [LeafColumn] {
    guard !schema.isEmpty else { return [] }
    var index = 0
    var leaves: [LeafColumn] = []

    func visit(prefix: [String], defLevel: Int, repLevel: Int, isRoot: Bool) throws {
      guard index < schema.count else { throw problem("Parquet schema is truncated.") }
      let element = schema[index]
      index += 1

      var nextDef = defLevel
      var nextRep = repLevel
      if !isRoot {
        switch element.repetitionType {
        case .optional:
          nextDef += 1
        case .repeated:
          nextDef += 1
          nextRep += 1
        case .required, nil:
          break
        }
      }

      if let numChildren = element.numChildren, numChildren > 0 || isRoot {
        let nextPrefix = isRoot ? prefix : prefix + [element.name]
        for _ in 0..<Int(numChildren) {
          try visit(prefix: nextPrefix, defLevel: nextDef, repLevel: nextRep, isRoot: false)
        }
      } else {
        if nextRep > 0 {
          throw problem("Parquet files with nested list or map columns aren’t supported in preview.")
        }
        guard let physicalType = element.type else {
          throw problem("Parquet schema is missing a column type for “\(element.name)”.")
        }
        let path = prefix + [element.name]
        leaves.append(LeafColumn(
          path: path,
          displayName: path.joined(separator: "."),
          physicalType: physicalType,
          typeLength: Int(element.typeLength ?? 0),
          maxDefinitionLevel: nextDef,
          logicalType: element.logicalType,
          convertedType: element.convertedType,
          scale: element.scale ?? 0
        ))
      }
    }

    try visit(prefix: [], defLevel: 0, repLevel: 0, isRoot: true)
    return leaves
  }

  // MARK: - Column Chunk & Page Decoding

  private static func readColumnChunk(
    handle: FileHandle,
    fileSize: UInt64,
    column: LeafColumn,
    meta: ColumnMetaData,
    rowLimit: Int
  ) throws -> [String] {
    let startOffset: Int64
    if let dictOffset = meta.dictionaryPageOffset, dictOffset > 0, dictOffset < meta.dataPageOffset {
      startOffset = dictOffset
    } else {
      startOffset = meta.dataPageOffset
    }
    guard startOffset >= 0, UInt64(startOffset) < fileSize else {
      throw problem("Parquet column offset is out of range.")
    }
    let chunkEnd: UInt64
    if meta.totalCompressedSize > 0 {
      let computed = UInt64(startOffset).addingReportingOverflow(UInt64(meta.totalCompressedSize))
      chunkEnd = computed.overflow ? fileSize : min(fileSize, computed.partialValue)
    } else {
      chunkEnd = fileSize
    }

    var offset = UInt64(startOffset)
    var dictionary: [RawValue]?
    var result: [String] = []
    result.reserveCapacity(rowLimit)

    while result.count < rowLimit && offset < chunkEnd {
      try Task.checkCancellation()
      let headerWindowSize = Int(min(64 * 1024, chunkEnd - offset))
      guard headerWindowSize > 0 else { break }
      try handle.seek(toOffset: offset)
      let headerProbe = try readExact(handle, count: headerWindowSize)
      var thrift = CompactThriftReader(data: headerProbe)
      let header = try parsePageHeader(&thrift)
      let headerBytes = thrift.position

      guard header.compressedPageSize >= 0, header.uncompressedPageSize >= 0 else {
        throw problem("Parquet page size is invalid.")
      }
      guard header.uncompressedPageSize <= 64 * 1024 * 1024 else {
        throw problem("A Parquet page is too large to preview.")
      }

      let payloadOffset = offset + UInt64(headerBytes)
      let compressedSize = Int(header.compressedPageSize)
      guard payloadOffset + UInt64(compressedSize) <= fileSize else {
        throw problem("Parquet page extends past the end of the file.")
      }

      let nextOffset = payloadOffset + UInt64(compressedSize)
      defer { offset = nextOffset }

      if header.type == .indexPage { continue }

      let compressedPayload: Data
      if headerBytes + compressedSize <= headerProbe.count {
        compressedPayload = Data(headerProbe[headerBytes..<(headerBytes + compressedSize)])
      } else {
        try handle.seek(toOffset: payloadOffset)
        compressedPayload = try readExact(handle, count: compressedSize)
      }

      switch header.type {
      case .dictionaryPage:
        guard let dictHeader = header.dictionaryPageHeader else {
          throw problem("Parquet dictionary page header is missing.")
        }
        let uncompressed = try decompress(
          compressedPayload,
          codec: meta.codec,
          uncompressedSize: Int(header.uncompressedPageSize)
        )
        var reader = ByteReader(data: uncompressed)
        dictionary = try decodePlainValues(
          &reader,
          type: column.physicalType,
          typeLength: column.typeLength,
          count: Int(dictHeader.numValues)
        )

      case .dataPage:
        guard let pageHeader = header.dataPageHeader else {
          throw problem("Parquet data page header is missing.")
        }
        let uncompressed = try decompress(
          compressedPayload,
          codec: meta.codec,
          uncompressedSize: Int(header.uncompressedPageSize)
        )
        var reader = ByteReader(data: uncompressed)
        let numValues = Int(pageHeader.numValues)

        let defLevels: [Int]?
        if column.maxDefinitionLevel > 0 {
          let bitWidth = bitWidthForMaxValue(column.maxDefinitionLevel)
          switch pageHeader.definitionLevelEncoding {
          case .rle:
            let byteLen = Int(try reader.readUInt32LE())
            let slice = try reader.readSlice(byteLen)
            defLevels = try decodeRLEBitPackedHybrid(data: slice, bitWidth: bitWidth, count: numValues)
          case .bitPacked:
            let byteLen = (numValues * bitWidth + 7) / 8
            let slice = try reader.readSlice(byteLen)
            defLevels = decodeBitPackedMSB(data: slice, bitWidth: bitWidth, count: numValues)
          default:
            throw problem("Unsupported Parquet definition-level encoding.")
          }
        } else {
          defLevels = nil
        }

        let neededValues = min(numValues, rowLimit - result.count)
        let nonNullCount: Int
        if let defLevels {
          nonNullCount = defLevels.prefix(neededValues).reduce(0) { $0 + ($1 == column.maxDefinitionLevel ? 1 : 0) }
        } else {
          nonNullCount = neededValues
        }

        let totalNonNull: Int
        if let defLevels {
          totalNonNull = defLevels.reduce(0) { $0 + ($1 == column.maxDefinitionLevel ? 1 : 0) }
        } else {
          totalNonNull = numValues
        }

        let decodedValues = try decodePageValues(
          &reader,
          encoding: pageHeader.encoding,
          column: column,
          countToRead: nonNullCount,
          totalNonNullInPage: totalNonNull,
          dictionary: dictionary,
          isV2: false
        )
        appendFormatted(
          values: decodedValues,
          defLevels: defLevels,
          needed: neededValues,
          column: column,
          into: &result
        )

      case .dataPageV2:
        guard let pageHeader = header.dataPageHeaderV2 else {
          throw problem("Parquet v2 data page header is missing.")
        }
        let repLen = Int(pageHeader.repetitionLevelsByteLength)
        let defLen = Int(pageHeader.definitionLevelsByteLength)
        let levelsLen = repLen + defLen
        guard repLen >= 0, defLen >= 0, levelsLen <= compressedPayload.count else {
          throw problem("Parquet v2 page level lengths are invalid.")
        }

        let numValues = Int(pageHeader.numValues)
        let defLevels: [Int]?
        if column.maxDefinitionLevel > 0 {
          let defSlice = Data(compressedPayload[repLen..<(repLen + defLen)])
          let bitWidth = bitWidthForMaxValue(column.maxDefinitionLevel)
          defLevels = try decodeRLEBitPackedHybrid(data: defSlice, bitWidth: bitWidth, count: numValues)
        } else {
          defLevels = nil
        }

        let encodedValues = Data(compressedPayload[levelsLen...])
        let uncompressedValues: Data
        if pageHeader.isCompressed && meta.codec != .uncompressed {
          let expectedSize = Int(header.uncompressedPageSize) - levelsLen
          guard expectedSize >= 0 else { throw problem("Parquet v2 uncompressed page size is invalid.") }
          uncompressedValues = try decompress(encodedValues, codec: meta.codec, uncompressedSize: expectedSize)
        } else {
          uncompressedValues = encodedValues
        }

        var reader = ByteReader(data: uncompressedValues)
        let neededValues = min(numValues, rowLimit - result.count)
        let nonNullCount: Int
        if let defLevels {
          nonNullCount = defLevels.prefix(neededValues).reduce(0) { $0 + ($1 == column.maxDefinitionLevel ? 1 : 0) }
        } else {
          nonNullCount = neededValues
        }
        let totalNonNull = max(0, numValues - Int(pageHeader.numNulls))

        let decodedValues = try decodePageValues(
          &reader,
          encoding: pageHeader.encoding,
          column: column,
          countToRead: nonNullCount,
          totalNonNullInPage: totalNonNull,
          dictionary: dictionary,
          isV2: true
        )
        appendFormatted(
          values: decodedValues,
          defLevels: defLevels,
          needed: neededValues,
          column: column,
          into: &result
        )

      case .indexPage:
        break
      }
    }

    return result
  }

  private static func appendFormatted(
    values: [RawValue],
    defLevels: [Int]?,
    needed: Int,
    column: LeafColumn,
    into result: inout [String]
  ) {
    if let defLevels {
      var valueIndex = 0
      for i in 0..<needed {
        if defLevels[i] == column.maxDefinitionLevel {
          if valueIndex < values.count {
            result.append(formatValue(values[valueIndex], column: column))
            valueIndex += 1
          } else {
            result.append("")
          }
        } else {
          result.append("")
        }
      }
    } else {
      for i in 0..<min(needed, values.count) {
        result.append(formatValue(values[i], column: column))
      }
    }
  }

  // MARK: - Value Decoders

  private static func decodePageValues(
    _ reader: inout ByteReader,
    encoding: Encoding,
    column: LeafColumn,
    countToRead: Int,
    totalNonNullInPage: Int,
    dictionary: [RawValue]?,
    isV2: Bool
  ) throws -> [RawValue] {
    guard countToRead > 0 else { return [] }
    switch encoding {
    case .plain:
      return try decodePlainValues(
        &reader,
        type: column.physicalType,
        typeLength: column.typeLength,
        count: countToRead
      )

    case .plainDictionary, .rleDictionary:
      guard let dictionary else {
        throw problem("Parquet data page references a missing dictionary.")
      }
      let bitWidth = Int(try reader.readByte())
      let remaining = reader.remainingData()
      let indices = try decodeRLEBitPackedHybrid(data: remaining, bitWidth: bitWidth, count: countToRead)
      var values: [RawValue] = []
      values.reserveCapacity(countToRead)
      for idx in indices {
        guard idx >= 0, idx < dictionary.count else {
          throw problem("Parquet dictionary index is out of bounds.")
        }
        values.append(dictionary[idx])
      }
      return values

    case .rle:
      guard column.physicalType == .boolean else {
        throw problem("RLE value encoding is only supported for boolean columns.")
      }
      let slice: Data
      if isV2 {
        slice = reader.remainingData()
      } else {
        let byteLen = Int(try reader.readUInt32LE())
        slice = try reader.readSlice(byteLen)
      }
      let bits = try decodeRLEBitPackedHybrid(data: slice, bitWidth: 1, count: countToRead)
      return bits.map { .bool($0 != 0) }

    case .deltaBinaryPacked:
      let ints = try decodeDeltaBinaryPacked(&reader, count: countToRead)
      switch column.physicalType {
      case .int32: return ints.map { .int32(Int32(truncatingIfNeeded: $0)) }
      case .int64: return ints.map { .int64($0) }
      default: throw problem("DELTA_BINARY_PACKED is only valid for integer Parquet columns.")
      }

    case .deltaLengthByteArray:
      guard column.physicalType == .byteArray else {
        throw problem("DELTA_LENGTH_BYTE_ARRAY is only valid for byte-array Parquet columns.")
      }
      let lengths = try decodeDeltaBinaryPacked(&reader, count: totalNonNullInPage)
      var values: [RawValue] = []
      values.reserveCapacity(countToRead)
      for i in 0..<min(countToRead, lengths.count) {
        let len = Int(lengths[i])
        guard len >= 0 else { throw problem("Negative byte-array length in Parquet page.") }
        values.append(.bytes(try reader.readSlice(len)))
      }
      return values

    case .deltaByteArray:
      let prefixLengths = try decodeDeltaBinaryPacked(&reader, count: totalNonNullInPage)
      let suffixLengths = try decodeDeltaBinaryPacked(&reader, count: totalNonNullInPage)
      var previous = Data()
      var values: [RawValue] = []
      values.reserveCapacity(countToRead)
      for i in 0..<min(countToRead, min(prefixLengths.count, suffixLengths.count)) {
        let pLen = Int(prefixLengths[i])
        let sLen = Int(suffixLengths[i])
        guard pLen >= 0, sLen >= 0, pLen <= previous.count else {
          throw problem("Invalid DELTA_BYTE_ARRAY prefix length.")
        }
        var current = Data(previous.prefix(pLen))
        current.append(try reader.readSlice(sLen))
        previous = current
        values.append(.bytes(current))
      }
      return values

    case .byteStreamSplit:
      return try decodeByteStreamSplit(
        &reader,
        type: column.physicalType,
        typeLength: column.typeLength,
        countToRead: countToRead,
        totalValues: totalNonNullInPage
      )

    case .bitPacked:
      throw problem("Unsupported legacy BIT_PACKED value encoding in Parquet.")
    }
  }

  private static func decodePlainValues(
    _ reader: inout ByteReader,
    type: PhysicalType,
    typeLength: Int,
    count: Int
  ) throws -> [RawValue] {
    var values: [RawValue] = []
    values.reserveCapacity(count)
    switch type {
    case .boolean:
      var byte: UInt8 = 0
      for i in 0..<count {
        if i % 8 == 0 { byte = try reader.readByte() }
        values.append(.bool(((byte >> (i % 8)) & 1) != 0))
      }
    case .int32:
      for _ in 0..<count {
        values.append(.int32(Int32(bitPattern: try reader.readUInt32LE())))
      }
    case .int64:
      for _ in 0..<count {
        values.append(.int64(Int64(bitPattern: try reader.readUInt64LE())))
      }
    case .int96:
      for _ in 0..<count {
        values.append(.int96(try reader.readSlice(12)))
      }
    case .float:
      for _ in 0..<count {
        values.append(.float(Float(bitPattern: try reader.readUInt32LE())))
      }
    case .double:
      for _ in 0..<count {
        values.append(.double(Double(bitPattern: try reader.readUInt64LE())))
      }
    case .byteArray:
      for _ in 0..<count {
        let len = Int(try reader.readUInt32LE())
        guard len >= 0 else { throw problem("Invalid byte-array length in Parquet page.") }
        values.append(.bytes(try reader.readSlice(len)))
      }
    case .fixedLenByteArray:
      guard typeLength >= 0 else { throw problem("Invalid fixed-length byte array size.") }
      for _ in 0..<count {
        values.append(.bytes(try reader.readSlice(typeLength)))
      }
    }
    return values
  }

  private static func decodeByteStreamSplit(
    _ reader: inout ByteReader,
    type: PhysicalType,
    typeLength: Int,
    countToRead: Int,
    totalValues: Int
  ) throws -> [RawValue] {
    let width: Int
    switch type {
    case .float, .int32: width = 4
    case .double, .int64: width = 8
    case .fixedLenByteArray: width = typeLength
    default: throw problem("Unsupported Parquet BYTE_STREAM_SPLIT physical type.")
    }
    guard width > 0 else { return [] }
    let bytes = try reader.readSlice(totalValues * width)
    var values: [RawValue] = []
    values.reserveCapacity(countToRead)
    var buffer = [UInt8](repeating: 0, count: width)
    for i in 0..<min(countToRead, totalValues) {
      for b in 0..<width {
        buffer[b] = bytes[b * totalValues + i]
      }
      switch type {
      case .float:
        values.append(.float(Float(bitPattern: readUInt32LE(buffer, at: 0))))
      case .double:
        values.append(.double(Double(bitPattern: readUInt64LE(buffer, at: 0))))
      case .int32:
        values.append(.int32(Int32(bitPattern: readUInt32LE(buffer, at: 0))))
      case .int64:
        values.append(.int64(Int64(bitPattern: readUInt64LE(buffer, at: 0))))
      case .fixedLenByteArray:
        values.append(.bytes(Data(buffer)))
      default:
        break
      }
    }
    return values
  }

  private static func decodeDeltaBinaryPacked(_ reader: inout ByteReader, count: Int) throws -> [Int64] {
    let blockSize = Int(try reader.readULEB128())
    let miniblocksPerBlock = Int(try reader.readULEB128())
    let totalValueCount = Int(try reader.readULEB128())
    let firstValue = try reader.readZigZagVarInt64()

    guard blockSize > 0, miniblocksPerBlock > 0, blockSize % miniblocksPerBlock == 0 else {
      throw problem("Invalid DELTA_BINARY_PACKED header.")
    }
    let valuesPerMiniblock = blockSize / miniblocksPerBlock
    let target = min(count, totalValueCount)
    guard target > 0 else { return [] }

    var result: [Int64] = []
    result.reserveCapacity(target)
    var current = firstValue
    result.append(current)

    while result.count < target {
      let minDelta = try reader.readZigZagVarInt64()
      let bitWidths = try reader.readSlice(miniblocksPerBlock)
      for mb in 0..<miniblocksPerBlock {
        if result.count >= target { break }
        let bitWidth = Int(bitWidths[mb])
        let byteCount = (valuesPerMiniblock * bitWidth + 7) / 8
        let packed = try reader.readSlice(byteCount)
        let deltas = unpackLSB(data: packed, bitWidth: bitWidth, count: valuesPerMiniblock)
        for delta in deltas {
          if result.count >= target { break }
          current = current &+ minDelta &+ Int64(bitPattern: delta)
          result.append(current)
        }
      }
    }
    return result
  }

  // MARK: - RLE / Bit-Packed Hybrid

  private static func decodeRLEBitPackedHybrid(data: Data, bitWidth: Int, count: Int) throws -> [Int] {
    guard count > 0 else { return [] }
    if bitWidth == 0 { return [Int](repeating: 0, count: count) }
    var reader = ByteReader(data: data)
    var output: [Int] = []
    output.reserveCapacity(count)
    let valueByteWidth = (bitWidth + 7) / 8

    while output.count < count && !reader.isAtEnd {
      let header = try reader.readULEB128()
      if (header & 1) == 0 {
        let runLength = Int(header >> 1)
        var value = 0
        for b in 0..<valueByteWidth {
          value |= Int(try reader.readByte()) << (b * 8)
        }
        let take = min(runLength, count - output.count)
        for _ in 0..<take { output.append(value) }
      } else {
        let groupCount = Int(header >> 1)
        let totalValues = groupCount * 8
        let byteCount = (totalValues * bitWidth + 7) / 8
        let packed = try reader.readSlice(byteCount)
        let unpacked = unpackLSB(data: packed, bitWidth: bitWidth, count: min(totalValues, count - output.count))
        for v in unpacked { output.append(Int(v)) }
      }
    }
    guard output.count == count else {
      throw problem("Parquet RLE stream ended before decoding all values.")
    }
    return output
  }

  private static func decodeBitPackedMSB(data: Data, bitWidth: Int, count: Int) -> [Int] {
    guard bitWidth > 0 else { return [Int](repeating: 0, count: count) }
    var output: [Int] = []
    output.reserveCapacity(count)
    var bitOffset = 0
    for _ in 0..<count {
      var value = 0
      for _ in 0..<bitWidth {
        let byteIndex = bitOffset >> 3
        let bitInByte = 7 - (bitOffset & 7)
        let bit = byteIndex < data.count ? Int((data[byteIndex] >> bitInByte) & 1) : 0
        value = (value << 1) | bit
        bitOffset += 1
      }
      output.append(value)
    }
    return output
  }

  private static func unpackLSB(data: Data, bitWidth: Int, count: Int) -> [UInt64] {
    guard bitWidth > 0 else { return [UInt64](repeating: 0, count: count) }
    var output: [UInt64] = []
    output.reserveCapacity(count)
    var bitOffset = 0
    for _ in 0..<count {
      var value: UInt64 = 0
      for b in 0..<bitWidth {
        let byteIndex = bitOffset >> 3
        let bitInByte = bitOffset & 7
        if byteIndex < data.count {
          let bit = UInt64((data[byteIndex] >> bitInByte) & 1)
          value |= bit << b
        }
        bitOffset += 1
      }
      output.append(value)
    }
    return output
  }

  private static func bitWidthForMaxValue(_ maxValue: Int) -> Int {
    guard maxValue > 0 else { return 0 }
    return Int.bitWidth - maxValue.leadingZeroBitCount
  }

  // MARK: - Compression Codecs

  private static func decompress(_ input: Data, codec: CompressionCodec, uncompressedSize: Int) throws -> Data {
    switch codec {
    case .uncompressed:
      return input
    case .snappy:
      return try decompressSnappy(input, expectedSize: uncompressedSize)
    case .gzip:
      return try decompressGzip(input, expectedSize: uncompressedSize)
    case .lz4Raw:
      return try decompressLZ4Block(input, expectedSize: uncompressedSize)
    case .lz4:
      return try decompressLZ4HadoopOrRaw(input, expectedSize: uncompressedSize)
    case .zstd, .brotli, .lzo:
      throw problem("Parquet files compressed with \(codec.displayName) aren’t supported in preview.")
    }
  }

  private static func decompressSnappy(_ input: Data, expectedSize: Int) throws -> Data {
    var pos = 0
    let count = input.count
    var declaredLength = 0
    var shift = 0
    while true {
      guard pos < count, shift < 35 else { throw problem("Invalid Snappy header in Parquet page.") }
      let byte = Int(input[pos])
      pos += 1
      declaredLength |= (byte & 0x7F) << shift
      if (byte & 0x80) == 0 { break }
      shift += 7
    }
    guard declaredLength <= 64 * 1024 * 1024 else {
      throw problem("Snappy-compressed Parquet page is too large.")
    }

    var out: [UInt8] = []
    out.reserveCapacity(max(declaredLength, expectedSize))

    while pos < count {
      let tag = input[pos]
      pos += 1
      let tagType = tag & 0x03
      if tagType == 0 {
        let lenCode = Int(tag >> 2)
        let literalLen: Int
        if lenCode < 60 {
          literalLen = lenCode + 1
        } else {
          let extraBytes = lenCode - 59
          guard pos + extraBytes <= count else { throw problem("Truncated Snappy literal in Parquet page.") }
          var len = 0
          for i in 0..<extraBytes {
            len |= Int(input[pos + i]) << (i * 8)
          }
          pos += extraBytes
          literalLen = len + 1
        }
        guard pos + literalLen <= count else { throw problem("Truncated Snappy literal bytes in Parquet page.") }
        out.append(contentsOf: input[pos..<(pos + literalLen)])
        pos += literalLen
      } else {
        let copyLen: Int
        let offset: Int
        if tagType == 1 {
          guard pos < count else { throw problem("Truncated Snappy copy offset.") }
          copyLen = Int((tag >> 2) & 0x07) + 4
          offset = (Int(tag & 0xE0) << 3) | Int(input[pos])
          pos += 1
        } else if tagType == 2 {
          guard pos + 2 <= count else { throw problem("Truncated Snappy copy offset.") }
          copyLen = Int(tag >> 2) + 1
          offset = Int(input[pos]) | (Int(input[pos + 1]) << 8)
          pos += 2
        } else {
          guard pos + 4 <= count else { throw problem("Truncated Snappy copy offset.") }
          copyLen = Int(tag >> 2) + 1
          offset = Int(input[pos])
            | (Int(input[pos + 1]) << 8)
            | (Int(input[pos + 2]) << 16)
            | (Int(input[pos + 3]) << 24)
          pos += 4
        }
        guard offset > 0, offset <= out.count else {
          throw problem("Invalid Snappy back-reference in Parquet page.")
        }
        let start = out.count - offset
        for i in 0..<copyLen {
          out.append(out[start + (i % offset)])
        }
      }
    }

    guard out.count == declaredLength else {
      throw problem("Snappy decompression size mismatch in Parquet page.")
    }
    return Data(out)
  }

  private static func decompressGzip(_ input: Data, expectedSize: Int) throws -> Data {
    guard !input.isEmpty else { return Data() }
    var stream = z_stream()
    let initStatus = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else { throw problem("Failed to initialize GZIP decoder.") }
    defer { inflateEnd(&stream) }

    var output = Data(count: max(expectedSize, 1024))
    var totalOut = 0

    let status: Int32 = input.withUnsafeBytes { rawIn in
      guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
      stream.next_in = UnsafeMutablePointer(mutating: inBase)
      stream.avail_in = uInt(input.count)

      while true {
        if totalOut >= output.count {
          output.count = min(max(output.count * 2, totalOut + 4096), 64 * 1024 * 1024)
          if totalOut >= output.count { return Z_BUF_ERROR }
        }
        let stepStatus: Int32 = output.withUnsafeMutableBytes { rawOut in
          guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return Z_BUF_ERROR }
          stream.next_out = outBase.advanced(by: totalOut)
          stream.avail_out = uInt(rawOut.count - totalOut)
          return inflate(&stream, Z_NO_FLUSH)
        }
        totalOut = Int(stream.total_out)
        if stepStatus == Z_STREAM_END { return Z_OK }
        if stepStatus != Z_OK { return stepStatus }
      }
    }

    guard status == Z_OK else { throw problem("Couldn’t decompress GZIP Parquet page.") }
    output.count = totalOut
    return output
  }

  private static func decompressLZ4HadoopOrRaw(_ input: Data, expectedSize: Int) throws -> Data {
    // Legacy Parquet LZ4 may use Hadoop framing (4-byte BE uncompressed len + 4-byte BE compressed len + block).
    if input.count >= 8 {
      var pos = 0
      var out = Data()
      out.reserveCapacity(expectedSize)
      var validHadoop = true
      while pos < input.count {
        guard pos + 4 <= input.count else { validHadoop = false; break }
        let blockUncompressed = Int(readUInt32BE(input, at: pos))
        pos += 4
        var blockRemaining = blockUncompressed
        while blockRemaining > 0 {
          guard pos + 4 <= input.count else { validHadoop = false; break }
          let chunkCompressed = Int(readUInt32BE(input, at: pos))
          pos += 4
          guard pos + chunkCompressed <= input.count else { validHadoop = false; break }
          let chunk = Data(input[pos..<(pos + chunkCompressed)])
          pos += chunkCompressed
          let decoded = try decompressLZ4Block(chunk, expectedSize: blockRemaining)
          out.append(decoded)
          blockRemaining -= decoded.count
        }
        if !validHadoop { break }
      }
      if validHadoop && out.count == expectedSize { return out }
    }
    return try decompressLZ4Block(input, expectedSize: expectedSize)
  }

  private static func decompressLZ4Block(_ input: Data, expectedSize: Int) throws -> Data {
    var out: [UInt8] = []
    out.reserveCapacity(expectedSize)
    var pos = 0
    let count = input.count

    while pos < count {
      let token = input[pos]
      pos += 1
      var literalLen = Int(token >> 4)
      if literalLen == 15 {
        while pos < count {
          let extra = Int(input[pos])
          pos += 1
          literalLen += extra
          if extra != 255 { break }
        }
      }
      guard pos + literalLen <= count else { throw problem("Truncated LZ4 literal in Parquet page.") }
      out.append(contentsOf: input[pos..<(pos + literalLen)])
      pos += literalLen
      if pos >= count { break }

      guard pos + 2 <= count else { throw problem("Truncated LZ4 offset in Parquet page.") }
      let offset = Int(input[pos]) | (Int(input[pos + 1]) << 8)
      pos += 2
      guard offset > 0, offset <= out.count else { throw problem("Invalid LZ4 back-reference in Parquet page.") }

      var matchLen = Int(token & 0x0F) + 4
      if (token & 0x0F) == 15 {
        while pos < count {
          let extra = Int(input[pos])
          pos += 1
          matchLen += extra
          if extra != 255 { break }
        }
      }
      let start = out.count - offset
      for i in 0..<matchLen {
        out.append(out[start + (i % offset)])
      }
    }
    return Data(out)
  }

  // MARK: - Value Formatting

  private static func formatValue(_ value: RawValue, column: LeafColumn) -> String {
    switch value {
    case .bool(let b):
      return b ? "true" : "false"

    case .int32(let v):
      if case .date = column.logicalType { return formatDate(daysSinceEpoch: Int64(v)) }
      if column.convertedType == 6 { return formatDate(daysSinceEpoch: Int64(v)) }
      if case .decimal(let scale, _) = column.logicalType { return formatDecimal(Int64(v), scale: Int(scale)) }
      if column.convertedType == 5 { return formatDecimal(Int64(v), scale: Int(column.scale)) }
      if case .time(let unit) = column.logicalType { return formatTime(Int64(v), unit: unit) }
      if column.convertedType == 7 { return formatTime(Int64(v), unit: .millis) }
      if case .integer(_, let isSigned) = column.logicalType, !isSigned {
        return String(UInt32(bitPattern: v))
      }
      if let ct = column.convertedType, (11...13).contains(ct) {
        return String(UInt32(bitPattern: v))
      }
      return String(v)

    case .int64(let v):
      if case .decimal(let scale, _) = column.logicalType { return formatDecimal(v, scale: Int(scale)) }
      if column.convertedType == 5 { return formatDecimal(v, scale: Int(column.scale)) }
      if case .timestamp(let unit) = column.logicalType { return formatTimestamp(v, unit: unit) }
      if column.convertedType == 9 { return formatTimestamp(v, unit: .millis) }
      if column.convertedType == 10 { return formatTimestamp(v, unit: .micros) }
      if case .time(let unit) = column.logicalType { return formatTime(v, unit: unit) }
      if column.convertedType == 8 { return formatTime(v, unit: .micros) }
      if case .integer(_, let isSigned) = column.logicalType, !isSigned {
        return String(UInt64(bitPattern: v))
      }
      if column.convertedType == 14 { return String(UInt64(bitPattern: v)) }
      return String(v)

    case .int96(let data):
      guard data.count == 12 else { return formatHex(data) }
      let nanosInDay = Int64(bitPattern: readUInt64LE(data, at: 0))
      let julianDay = Int64(Int32(bitPattern: readUInt32LE(data, at: 8)))
      let unixDays = julianDay - 2_440_588
      let totalNanos = unixDays * 86_400_000_000_000 + nanosInDay
      return formatTimestamp(totalNanos, unit: .nanos)

    case .float(let v):
      return formatFloat(Double(v))

    case .double(let v):
      return formatFloat(v)

    case .bytes(let data):
      if case .decimal(let scale, _) = column.logicalType {
        return formatBigEndianDecimal(data, scale: Int(scale))
      }
      if column.convertedType == 5 {
        return formatBigEndianDecimal(data, scale: Int(column.scale))
      }
      if case .uuid = column.logicalType, data.count == 16 {
        return formatUUID(data)
      }
      if case .float16 = column.logicalType, data.count == 2 {
        let bits = UInt16(data[0]) | (UInt16(data[1]) << 8)
        return formatFloat(decodeFloat16(bits))
      }
      if case .string = column.logicalType { return String(decoding: data, as: UTF8.self) }
      if case .json = column.logicalType { return String(decoding: data, as: UTF8.self) }
      if let ct = column.convertedType, [0, 4, 19].contains(ct) {
        return String(decoding: data, as: UTF8.self)
      }
      if let text = String(data: data, encoding: .utf8),
         !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) {
        return text
      }
      return formatHex(data)
    }
  }

  private static func formatFloat(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value > 0 ? "Inf" : "-Inf" }
    return String(value)
  }

  private static func decodeFloat16(_ bits: UInt16) -> Double {
    let sign: Double = (bits & 0x8000) != 0 ? -1.0 : 1.0
    let exp = Int((bits >> 10) & 0x1F)
    let frac = Int(bits & 0x03FF)
    if exp == 0 { return sign * scalbn(Double(frac), -24) }
    if exp == 31 { return frac == 0 ? sign * .infinity : .nan }
    return sign * scalbn(Double(frac | 0x0400), exp - 25)
  }

  private static func formatDecimal(_ unscaled: Int64, scale: Int) -> String {
    guard scale > 0 else { return String(unscaled) }
    let negative = unscaled < 0
    let digits = String(unscaled == Int64.min ? UInt64(1) << 63 : UInt64(abs(unscaled)))
    return applyScale(digits: digits, scale: scale, negative: negative)
  }

  private static func formatBigEndianDecimal(_ data: Data, scale: Int) -> String {
    guard !data.isEmpty else { return "0" }
    let negative = (data[0] & 0x80) != 0
    var bytes = Array(data)
    if negative {
      // Two's complement negate
      var carry: UInt16 = 1
      for i in stride(from: bytes.count - 1, through: 0, by: -1) {
        let sum = UInt16(~bytes[i]) + carry
        bytes[i] = UInt8(sum & 0xFF)
        carry = sum >> 8
      }
    }
    // Convert big-endian unsigned bytes to base-10 string
    var decimal: [UInt8] = [0]
    for byte in bytes {
      var carry = Int(byte)
      for i in 0..<decimal.count {
        let val = Int(decimal[i]) * 256 + carry
        decimal[i] = UInt8(val % 10)
        carry = val / 10
      }
      while carry > 0 {
        decimal.append(UInt8(carry % 10))
        carry /= 10
      }
    }
    let digits = String(decimal.reversed().map { Character(UnicodeScalar(48 + $0)) })
    return applyScale(digits: digits, scale: scale, negative: negative && digits != "0")
  }

  private static func applyScale(digits: String, scale: Int, negative: Bool) -> String {
    let sign = negative ? "-" : ""
    guard scale > 0 else { return sign + digits }
    if digits.count <= scale {
      return sign + "0." + String(repeating: "0", count: scale - digits.count) + digits
    }
    let split = digits.index(digits.endIndex, offsetBy: -scale)
    return sign + digits[..<split] + "." + digits[split...]
  }

  private static func formatDate(daysSinceEpoch: Int64) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(daysSinceEpoch * 86_400))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  private static func formatTimestamp(_ value: Int64, unit: TimeUnit) -> String {
    let scale: Int64
    let fracDigits: Int
    switch unit {
    case .millis: scale = 1_000; fracDigits = 3
    case .micros: scale = 1_000_000; fracDigits = 6
    case .nanos: scale = 1_000_000_000; fracDigits = 9
    }
    var seconds = value / scale
    var fraction = value % scale
    if fraction < 0 {
      seconds -= 1
      fraction += scale
    }
    let date = Date(timeIntervalSince1970: TimeInterval(seconds))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let base = String(
      format: "%04d-%02d-%02d %02d:%02d:%02d",
      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
    )
    if fraction == 0 { return base }
    let padded = String(format: "%0\(fracDigits)lld", fraction).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    return "\(base).\(padded)"
  }

  private static func formatTime(_ value: Int64, unit: TimeUnit) -> String {
    let scale: Int64
    let fracDigits: Int
    switch unit {
    case .millis: scale = 1_000; fracDigits = 3
    case .micros: scale = 1_000_000; fracDigits = 6
    case .nanos: scale = 1_000_000_000; fracDigits = 9
    }
    let totalSeconds = max(0, value) / scale
    let fraction = max(0, value) % scale
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    let base = String(format: "%02lld:%02lld:%02lld", hours, minutes, seconds)
    if fraction == 0 { return base }
    let padded = String(format: "%0\(fracDigits)lld", fraction).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    return "\(base).\(padded)"
  }

  private static func formatUUID(_ data: Data) -> String {
    let hex = data.map { String(format: "%02x", $0) }.joined()
    let i1 = hex.index(hex.startIndex, offsetBy: 8)
    let i2 = hex.index(i1, offsetBy: 4)
    let i3 = hex.index(i2, offsetBy: 4)
    let i4 = hex.index(i3, offsetBy: 4)
    return "\(hex[..<i1])-\(hex[i1..<i2])-\(hex[i2..<i3])-\(hex[i3..<i4])-\(hex[i4...])"
  }

  private static func formatHex(_ data: Data) -> String {
    let limit = 32
    let body = data.prefix(limit).map { String(format: "%02x", $0) }.joined()
    return data.count > limit ? "0x\(body)…" : "0x\(body)"
  }

  // MARK: - Thrift Struct Parsers

  private static func parseFileMetaData(_ data: Data) throws -> FileMetaData {
    var reader = CompactThriftReader(data: data)
    var meta = FileMetaData()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 2 where type == 9:
        let (count, _) = try reader.readListHeader()
        meta.schema.reserveCapacity(count)
        for _ in 0..<count { meta.schema.append(try parseSchemaElement(&reader)) }
      case 3 where type == 6:
        meta.numRows = try reader.readI64()
      case 4 where type == 9:
        let (count, _) = try reader.readListHeader()
        meta.rowGroups.reserveCapacity(count)
        for _ in 0..<count { meta.rowGroups.append(try parseRowGroup(&reader)) }
      default:
        try reader.skip(type: type)
      }
    }
    return meta
  }

  private static func parseSchemaElement(_ reader: inout CompactThriftReader) throws -> SchemaElement {
    var element = SchemaElement()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5: element.type = PhysicalType(rawValue: try reader.readI32())
      case 2 where type == 5: element.typeLength = try reader.readI32()
      case 3 where type == 5: element.repetitionType = RepetitionType(rawValue: try reader.readI32())
      case 4 where type == 8: element.name = try reader.readString()
      case 5 where type == 5: element.numChildren = try reader.readI32()
      case 6 where type == 5: element.convertedType = try reader.readI32()
      case 7 where type == 5: element.scale = try reader.readI32()
      case 8 where type == 5: element.precision = try reader.readI32()
      case 10 where type == 12: element.logicalType = try parseLogicalType(&reader)
      default: try reader.skip(type: type)
      }
    }
    return element
  }

  private static func parseLogicalType(_ reader: inout CompactThriftReader) throws -> LogicalType {
    var result: LogicalType = .unknown
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 12:
        try reader.skip(type: 12); result = .string
      case 5 where type == 12:
        result = try parseDecimalType(&reader)
      case 6 where type == 12:
        try reader.skip(type: 12); result = .date
      case 7 where type == 12:
        result = .time(unit: try parseTimeOrTimestampUnit(&reader))
      case 8 where type == 12:
        result = .timestamp(unit: try parseTimeOrTimestampUnit(&reader))
      case 10 where type == 12:
        result = try parseIntegerType(&reader)
      case 12 where type == 12:
        try reader.skip(type: 12); result = .json
      case 14 where type == 12:
        try reader.skip(type: 12); result = .uuid
      case 15 where type == 12:
        try reader.skip(type: 12); result = .float16
      default:
        try reader.skip(type: type)
      }
    }
    return result
  }

  private static func parseDecimalType(_ reader: inout CompactThriftReader) throws -> LogicalType {
    var scale: Int32 = 0
    var precision: Int32 = 0
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5: scale = try reader.readI32()
      case 2 where type == 5: precision = try reader.readI32()
      default: try reader.skip(type: type)
      }
    }
    return .decimal(scale: scale, precision: precision)
  }

  private static func parseTimeOrTimestampUnit(_ reader: inout CompactThriftReader) throws -> TimeUnit {
    var unit: TimeUnit = .millis
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      if fieldId == 2 && type == 12 {
        var unitFieldId: Int16 = 0
        while let (uId, uType) = try reader.readFieldHeader(lastFieldId: &unitFieldId) {
          switch uId {
          case 1: unit = .millis
          case 2: unit = .micros
          case 3: unit = .nanos
          default: break
          }
          try reader.skip(type: uType)
        }
      } else {
        try reader.skip(type: type)
      }
    }
    return unit
  }

  private static func parseIntegerType(_ reader: inout CompactThriftReader) throws -> LogicalType {
    var bitWidth: Int8 = 32
    var isSigned = true
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 3: bitWidth = Int8(bitPattern: try reader.readByte())
      case 2 where type == 1: isSigned = true
      case 2 where type == 2: isSigned = false
      default: try reader.skip(type: type)
      }
    }
    return .integer(bitWidth: bitWidth, isSigned: isSigned)
  }

  private static func parseRowGroup(_ reader: inout CompactThriftReader) throws -> RowGroup {
    var group = RowGroup()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 9:
        let (count, _) = try reader.readListHeader()
        group.columns.reserveCapacity(count)
        for _ in 0..<count { group.columns.append(try parseColumnChunk(&reader)) }
      case 3 where type == 6:
        group.numRows = try reader.readI64()
      default:
        try reader.skip(type: type)
      }
    }
    return group
  }

  private static func parseColumnChunk(_ reader: inout CompactThriftReader) throws -> ColumnChunk {
    var chunk = ColumnChunk()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 8: chunk.filePath = try reader.readString()
      case 3 where type == 12: chunk.metaData = try parseColumnMetaData(&reader)
      default: try reader.skip(type: type)
      }
    }
    return chunk
  }

  private static func parseColumnMetaData(_ reader: inout CompactThriftReader) throws -> ColumnMetaData {
    var meta = ColumnMetaData()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5:
        meta.type = PhysicalType(rawValue: try reader.readI32()) ?? .byteArray
      case 3 where type == 9:
        let (count, _) = try reader.readListHeader()
        meta.pathInSchema.reserveCapacity(count)
        for _ in 0..<count { meta.pathInSchema.append(try reader.readString()) }
      case 4 where type == 5:
        let raw = try reader.readI32()
        guard let codec = CompressionCodec(rawValue: raw) else {
          throw problem("Unsupported Parquet compression codec (\(raw)).")
        }
        meta.codec = codec
      case 5 where type == 6: meta.numValues = try reader.readI64()
      case 7 where type == 6: meta.totalCompressedSize = try reader.readI64()
      case 9 where type == 6: meta.dataPageOffset = try reader.readI64()
      case 11 where type == 6: meta.dictionaryPageOffset = try reader.readI64()
      default: try reader.skip(type: type)
      }
    }
    return meta
  }

  private static func parsePageHeader(_ reader: inout CompactThriftReader) throws -> PageHeader {
    var header = PageHeader()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5:
        guard let pt = PageType(rawValue: try reader.readI32()) else {
          throw problem("Unknown Parquet page type.")
        }
        header.type = pt
      case 2 where type == 5: header.uncompressedPageSize = try reader.readI32()
      case 3 where type == 5: header.compressedPageSize = try reader.readI32()
      case 5 where type == 12: header.dataPageHeader = try parseDataPageHeader(&reader)
      case 7 where type == 12: header.dictionaryPageHeader = try parseDictionaryPageHeader(&reader)
      case 8 where type == 12: header.dataPageHeaderV2 = try parseDataPageHeaderV2(&reader)
      default: try reader.skip(type: type)
      }
    }
    return header
  }

  private static func parseDataPageHeader(_ reader: inout CompactThriftReader) throws -> DataPageHeader {
    var header = DataPageHeader()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5: header.numValues = try reader.readI32()
      case 2 where type == 5:
        let raw = try reader.readI32()
        guard let enc = Encoding(rawValue: raw) else { throw problem("Unsupported Parquet encoding (\(raw)).") }
        header.encoding = enc
      case 3 where type == 5:
        let raw = try reader.readI32()
        header.definitionLevelEncoding = Encoding(rawValue: raw) ?? .rle
      case 4 where type == 5:
        let raw = try reader.readI32()
        header.repetitionLevelEncoding = Encoding(rawValue: raw) ?? .rle
      default: try reader.skip(type: type)
      }
    }
    return header
  }

  private static func parseDictionaryPageHeader(_ reader: inout CompactThriftReader) throws -> DictionaryPageHeader {
    var header = DictionaryPageHeader()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5: header.numValues = try reader.readI32()
      case 2 where type == 5:
        let raw = try reader.readI32()
        header.encoding = Encoding(rawValue: raw) ?? .plain
      default: try reader.skip(type: type)
      }
    }
    return header
  }

  private static func parseDataPageHeaderV2(_ reader: inout CompactThriftReader) throws -> DataPageHeaderV2 {
    var header = DataPageHeaderV2()
    var lastFieldId: Int16 = 0
    while let (fieldId, type) = try reader.readFieldHeader(lastFieldId: &lastFieldId) {
      switch fieldId {
      case 1 where type == 5: header.numValues = try reader.readI32()
      case 2 where type == 5: header.numNulls = try reader.readI32()
      case 3 where type == 5: header.numRows = try reader.readI32()
      case 4 where type == 5:
        let raw = try reader.readI32()
        guard let enc = Encoding(rawValue: raw) else { throw problem("Unsupported Parquet encoding (\(raw)).") }
        header.encoding = enc
      case 5 where type == 5: header.definitionLevelsByteLength = try reader.readI32()
      case 6 where type == 5: header.repetitionLevelsByteLength = try reader.readI32()
      case 7 where type == 1: header.isCompressed = true
      case 7 where type == 2: header.isCompressed = false
      default: try reader.skip(type: type)
      }
    }
    return header
  }

  // MARK: - Low-Level Readers

  private struct CompactThriftReader {
    let data: Data
    var position: Int = 0

    mutating func readByte() throws -> UInt8 {
      guard position < data.count else { throw problem("Unexpected end of Parquet metadata.") }
      defer { position += 1 }
      return data[position]
    }

    mutating func readVarInt() throws -> UInt64 {
      var result: UInt64 = 0
      var shift: UInt64 = 0
      while true {
        guard shift < 70 else { throw problem("Invalid Thrift varint in Parquet metadata.") }
        let byte = try readByte()
        result |= UInt64(byte & 0x7F) << shift
        if (byte & 0x80) == 0 { return result }
        shift += 7
      }
    }

    mutating func readZigZagI64() throws -> Int64 {
      let n = try readVarInt()
      return Int64(bitPattern: (n >> 1) ^ UInt64(bitPattern: -Int64(n & 1)))
    }

    mutating func readI16() throws -> Int16 { Int16(truncatingIfNeeded: try readZigZagI64()) }
    mutating func readI32() throws -> Int32 { Int32(truncatingIfNeeded: try readZigZagI64()) }
    mutating func readI64() throws -> Int64 { try readZigZagI64() }

    mutating func readString() throws -> String {
      let length = Int(try readVarInt())
      guard length >= 0, position + length <= data.count else {
        throw problem("Truncated string in Parquet metadata.")
      }
      let slice = data[position..<(position + length)]
      position += length
      return String(decoding: slice, as: UTF8.self)
    }

    mutating func readFieldHeader(lastFieldId: inout Int16) throws -> (Int16, UInt8)? {
      let byte = try readByte()
      if byte == 0 { return nil }
      let delta = Int16((byte >> 4) & 0x0F)
      let type = byte & 0x0F
      let fieldId: Int16
      if delta == 0 {
        fieldId = try readI16()
      } else {
        fieldId = lastFieldId + delta
      }
      lastFieldId = fieldId
      return (fieldId, type)
    }

    mutating func readListHeader() throws -> (Int, UInt8) {
      let header = try readByte()
      let elemType = header & 0x0F
      let sizeNibble = Int((header >> 4) & 0x0F)
      let count = sizeNibble == 15 ? Int(try readVarInt()) : sizeNibble
      return (count, elemType)
    }

    mutating func skip(type: UInt8, inCollection: Bool = false) throws {
      switch type {
      case 1, 2:
        if inCollection { _ = try readByte() }
      case 3:
        _ = try readByte()
      case 4, 5, 6:
        _ = try readVarInt()
      case 7:
        guard position + 8 <= data.count else { throw problem("Truncated double in Parquet metadata.") }
        position += 8
      case 8:
        let length = Int(try readVarInt())
        guard length >= 0, position + length <= data.count else {
          throw problem("Truncated binary in Parquet metadata.")
        }
        position += length
      case 9, 10:
        let (count, elemType) = try readListHeader()
        for _ in 0..<count { try skip(type: elemType, inCollection: true) }
      case 11:
        let count = Int(try readVarInt())
        if count > 0 {
          let kvTypes = try readByte()
          let keyType = (kvTypes >> 4) & 0x0F
          let valType = kvTypes & 0x0F
          for _ in 0..<count {
            try skip(type: keyType, inCollection: true)
            try skip(type: valType, inCollection: true)
          }
        }
      case 12:
        var lastId: Int16 = 0
        while let (_, fieldType) = try readFieldHeader(lastFieldId: &lastId) {
          try skip(type: fieldType)
        }
      default:
        throw problem("Unknown Thrift field type (\(type)) in Parquet metadata.")
      }
    }
  }

  private struct ByteReader {
    let data: Data
    var position: Int = 0

    var isAtEnd: Bool { position >= data.count }

    mutating func readByte() throws -> UInt8 {
      guard position < data.count else { throw problem("Unexpected end of Parquet page.") }
      defer { position += 1 }
      return data[position]
    }

    mutating func readSlice(_ count: Int) throws -> Data {
      guard count >= 0, position + count <= data.count else {
        throw problem("Unexpected end of Parquet page.")
      }
      let slice = Data(data[position..<(position + count)])
      position += count
      return slice
    }

    mutating func remainingData() -> Data {
      let slice = Data(data[position...])
      position = data.count
      return slice
    }

    mutating func readUInt32LE() throws -> UInt32 {
      guard position + 4 <= data.count else { throw problem("Unexpected end of Parquet page.") }
      defer { position += 4 }
      return ParquetReader.readUInt32LE(data, at: position)
    }

    mutating func readUInt64LE() throws -> UInt64 {
      guard position + 8 <= data.count else { throw problem("Unexpected end of Parquet page.") }
      defer { position += 8 }
      return ParquetReader.readUInt64LE(data, at: position)
    }

    mutating func readULEB128() throws -> UInt64 {
      var result: UInt64 = 0
      var shift: UInt64 = 0
      while true {
        guard shift < 70 else { throw problem("Invalid varint in Parquet page.") }
        let byte = try readByte()
        result |= UInt64(byte & 0x7F) << shift
        if (byte & 0x80) == 0 { return result }
        shift += 7
      }
    }

    mutating func readZigZagVarInt64() throws -> Int64 {
      let n = try readULEB128()
      return Int64(bitPattern: (n >> 1) ^ UInt64(bitPattern: -Int64(n & 1)))
    }
  }

  private static func readExact(_ handle: FileHandle, count: Int) throws -> Data {
    guard count > 0 else { return Data() }
    var data = Data()
    data.reserveCapacity(count)
    while data.count < count {
      guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
        throw problem("Unexpected end of Parquet file.")
      }
      data.append(chunk)
    }
    return data
  }

  private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
      | (UInt32(data[offset + 1]) << 8)
      | (UInt32(data[offset + 2]) << 16)
      | (UInt32(data[offset + 3]) << 24)
  }

  private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }

  private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
    (UInt32(data[offset]) << 24)
      | (UInt32(data[offset + 1]) << 16)
      | (UInt32(data[offset + 2]) << 8)
      | UInt32(data[offset + 3])
  }

  private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
    UInt64(readUInt32LE(data, at: offset)) | (UInt64(readUInt32LE(data, at: offset + 4)) << 32)
  }

  private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
    UInt64(readUInt32LE(bytes, at: offset)) | (UInt64(readUInt32LE(bytes, at: offset + 4)) << 32)
  }
}
