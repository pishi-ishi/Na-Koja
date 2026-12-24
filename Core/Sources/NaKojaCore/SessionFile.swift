import Foundation

public enum SessionError: Error, Equatable { case missingHeader, unsupportedFormat(Int), alreadyExists }

/// Appends records to a file, one JSON object per line. If the app dies, everything
/// already flushed is intact and the reader skips a half-written last line.
/// Not thread-safe: use from one queue.
public final class SessionWriter {
    public let url: URL
    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var buffer = Data()
    private var goodOffset: UInt64 = 0

    public init(url: URL, header: SessionHeader) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw SessionError.alreadyExists }
        try Data().write(to: url)
        self.url = url
        handle = try FileHandle(forWritingTo: url)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try append(.header(header))
        try flush(sync: true)
    }

    /// Buffers the record. Nothing reaches the file until `flush`.
    public func append(_ record: LogRecord) throws {
        buffer.append(try encoder.encode(record))
        buffer.append(0x0A)
    }

    /// On failure (disk full, for example) the file is cut back to its last whole line
    /// and the buffer is kept, so a later flush can still save it.
    public func flush(sync: Bool = false) throws {
        if !buffer.isEmpty {
            do {
                try handle.write(contentsOf: buffer)
            } catch {
                try? handle.truncate(atOffset: goodOffset)
                throw error
            }
            goodOffset += UInt64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
        }
        if sync { try handle.synchronize() }
    }

    public func close() throws {
        try flush(sync: true)
        try handle.close()
    }
}

public struct Session: Equatable, Sendable {
    public var header: SessionHeader
    public var records: [LogRecord]
    /// Damaged lines that were ignored. A crash normally leaves zero or one.
    public var skippedLines: Int

    public init(header: SessionHeader, records: [LogRecord], skippedLines: Int = 0) {
        self.header = header; self.records = records; self.skippedLines = skippedLines
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public init(data: Data) throws {
        let decoder = JSONDecoder()
        var header: SessionHeader?
        var records: [LogRecord] = []
        var skipped = 0
        for line in data.split(separator: 0x0A) {
            guard let record = try? decoder.decode(LogRecord.self, from: Data(line)) else { skipped += 1; continue }
            if case .header(let h) = record { header = header ?? h } else { records.append(record) }
        }
        guard let header else { throw SessionError.missingHeader }
        guard header.format <= SessionHeader.currentFormat else { throw SessionError.unsupportedFormat(header.format) }
        self.init(header: header, records: records, skippedLines: skipped)
    }

    public var fixes: [Fix] { records.compactMap { if case .fix(let f) = $0 { return f } else { return nil } } }
}
