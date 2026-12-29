import Foundation

/// 一条语音输入记录。
public struct HistoryRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case transcribing
        case succeeded
        case failed
    }

    public var id: UUID
    public var createdAt: Date
    public var duration: TimeInterval
    /// 相对于 Recordings 目录的路径，例如 `2026-12/2026-12-28_10-20-30_1a2b3c4d.wav`。
    public var audioPath: String
    public var status: Status
    /// 转写出的文字。重新转写失败时保留上一次的结果。
    public var text: String?
    public var model: String
    /// 最近一次失败的原因。
    public var errorMessage: String?

    public init(id: UUID = UUID(), createdAt: Date, duration: TimeInterval, audioPath: String,
                status: Status, text: String? = nil, model: String, errorMessage: String? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.duration = duration
        self.audioPath = audioPath
        self.status = status
        self.text = text
        self.model = model
        self.errorMessage = errorMessage
    }

    public var hasText: Bool { !(text ?? "").isEmpty }

    /// 开始（重新）转写。
    public mutating func markTranscribing(model: String) {
        status = .transcribing
        self.model = model
        errorMessage = nil
    }

    /// 写入转写结果。失败时不清掉已有的文字。
    public mutating func apply(_ result: Result<String, TranscriptionError>) {
        switch result {
        case .success(let value):
            status = .succeeded
            text = value
            errorMessage = nil
        case .failure(let error):
            status = hasText ? .succeeded : .failed
            errorMessage = hasText ? "重新转写失败：\(error.fullMessage)" : error.fullMessage
        }
    }

    public func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return [text, model, errorMessage].contains { field in
            field?.range(of: query, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// 只追加的历史日志，每行一条 JSON。同一条记录更新时追加新的一行，读取时以最后一行为准。
///
/// 从不改写已有内容，所以崩溃最多损坏最后一行，不会影响之前的记录。
/// 不是线程安全的，只在主线程上使用。
public final class HistoryLog {
    public let url: URL

    public init(url: URL) { self.url = url }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode((date.timeIntervalSince1970 * 1000).rounded() / 1000)
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    /// 读取全部记录，最新的在前。读不懂的行会跳过，但保留在文件里。
    public func load() throws -> [HistoryRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        var latest: [UUID: HistoryRecord] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if let record = try? Self.decoder.decode(HistoryRecord.self, from: Data(line)) {
                latest[record.id] = record
            }
        }
        return latest.values.sorted(by: Self.newestFirst)
    }

    public func append(_ record: HistoryRecord) throws {
        var line = try Self.encoder.encode(record)
        line.append(UInt8(ascii: "\n"))

        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            // 上次写到一半就崩溃时，最后一行没有换行，先补上，免得两条粘在一起。
            try handle.seek(toOffset: end - 1)
            let last = try handle.read(upToCount: 1)
            try handle.seekToEnd()
            if last != Data([UInt8(ascii: "\n")]) { line.insert(UInt8(ascii: "\n"), at: 0) }
        }
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    public static func newestFirst(_ a: HistoryRecord, _ b: HistoryRecord) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id.uuidString > b.id.uuidString
    }
}
