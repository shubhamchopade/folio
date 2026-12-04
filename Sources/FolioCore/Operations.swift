import Foundation

public enum Action: Sendable {
    case move(URL, URL), copy(URL, URL), folder(URL), file(URL), trash(URL)
}

public struct Journal {
    private struct Step {
        let inverse: Action
        let inode: UInt64
        let device: UInt64
    }
    private var past: [Step] = []
    private var future: [Step] = []
    public private(set) var history: [String] = []
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public init() {}

    public mutating func perform(_ action: Action) throws {
        past.append(try execute(action))
        future.removeAll()
        history.append(String(describing: action))
    }
    public mutating func undo() throws {
        guard let step = past.last else { return }
        future.append(try reverse(step))
        past.removeLast()
        history.append("Undo " + String(describing: step.inverse))
    }
    public mutating func redo() throws {
        guard let step = future.last else { return }
        past.append(try reverse(step))
        future.removeLast()
        history.append("Redo " + String(describing: step.inverse))
    }
    private func identity(_ url: URL) throws -> (UInt64, UInt64) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        return (inode.uint64Value, device.uint64Value)
    }
    private func reverse(_ step: Step) throws -> Step {
        let source: URL
        switch step.inverse {
        case .move(let url, _), .trash(let url): source = url
        default: throw CocoaError(.fileWriteUnknown)
        }
        guard try identity(source) == (step.inode, step.device) else {
            throw NSError(domain: "Folio", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "The item at this path has been replaced."])
        }
        return try execute(step.inverse)
    }
    private func execute(_ action: Action) throws -> Step {
        let fm = FileManager.default
        let inverse: Action
        let result: URL
        switch action {
        case let .move(src, dst), let .copy(src, dst):
            let parent = dst.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let source = src.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if parent.starts(with: source) {
                throw NSError(domain: "Folio", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "Choose a destination outside the source folder."])
            }
        default: break
        }
        switch action {
        case let .move(src, dst):
            try fm.moveItem(at: src, to: dst)
            result = dst
            inverse = .move(dst, src)
        case let .copy(src, dst):
            try fm.copyItem(at: src, to: dst)
            result = dst
            inverse = .trash(dst)
        case let .folder(dst):
            try fm.createDirectory(at: dst, withIntermediateDirectories: false)
            result = dst
            inverse = .trash(dst)
        case let .file(dst):
            try Data().write(to: dst, options: .withoutOverwriting)
            result = dst
            inverse = .trash(dst)
        case let .trash(src):
            var location: NSURL?
            try fm.trashItem(at: src, resultingItemURL: &location)
            guard let location else { throw CocoaError(.fileWriteUnknown) }
            result = location as URL
            inverse = .move(result, src)
        }
        let (inode, device) = try identity(result)
        return Step(inverse: inverse, inode: inode, device: device)
    }
}
