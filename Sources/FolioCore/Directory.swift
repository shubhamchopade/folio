import Foundation

public struct Entry: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let folder: Bool
    public let size: Int?
    public let modified: Date?
    public let offline: Bool
}

public func list(_ folder: URL, hidden: Bool) throws -> [Entry] {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
        .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
    let urls = try FileManager.default.contentsOfDirectory(at: folder,
        includingPropertiesForKeys: Array(keys), options: hidden ? [] : [.skipsHiddenFiles])
    return urls.map { url in
        let v = try? url.resourceValues(forKeys: keys)
        return Entry(url: url, folder: v?.isDirectory == true && v?.isPackage != true,
            size: v?.fileSize, modified: v?.contentModificationDate,
            offline: v?.ubiquitousItemDownloadingStatus == .notDownloaded)
    }.sorted { a, b in
        if a.folder != b.folder { return a.folder }
        return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
    }
}

public final class DirectoryWatch {
    private let source: DispatchSourceFileSystemObject
    public init?(_ url: URL, changed: @escaping @Sendable () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib], queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler(handler: changed)
        source.resume()
    }
    deinit { source.cancel() }
}
