import Foundation

/// 录音和历史记录在磁盘上的位置。
public struct Storage: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/<App 名>/`
    public static func standard(appName: String) throws -> Storage {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return Storage(root: support.appendingPathComponent(appName, isDirectory: true))
    }

    public var recordings: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    /// 正在录的文件放这里，录完再移进 Recordings。
    public var inProgress: URL { root.appendingPathComponent("InProgress", isDirectory: true) }
    public var historyFile: URL { root.appendingPathComponent("history.jsonl") }

    public func prepare() throws {
        for directory in [recordings, inProgress] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    public func audioURL(for record: HistoryRecord) -> URL {
        recordings.appendingPathComponent(record.audioPath)
    }

    public func inProgressURL(for id: UUID) -> URL {
        inProgress.appendingPathComponent("\(id.uuidString).wav")
    }

    /// `2026-12/2026-12-28_10-20-30_1a2b3c4d.wav`
    public static func audioPath(id: UUID, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int?, _ width: Int = 2) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let month = "\(pad(c.year, 4))-\(pad(c.month))"
        let time = "\(pad(c.hour))-\(pad(c.minute))-\(pad(c.second))"
        return "\(month)/\(month)-\(pad(c.day))_\(time)_\(id.uuidString.prefix(8).lowercased()).wav"
    }

    /// 把录完的文件移到最终位置。
    public func moveIntoRecordings(from source: URL, audioPath: String) throws {
        let target = recordings.appendingPathComponent(audioPath)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: target)
    }
}

/// 历史记录：内存里一份，磁盘上一份。不是线程安全的，只在主线程上使用。
public final class HistoryStore {
    public let storage: Storage
    public private(set) var records: [HistoryRecord]
    private let log: HistoryLog

    public static let interruptedMessage = "上次程序意外退出，没有转写完。可以重新转写。"

    /// 读取历史，并找回上次崩溃时没处理完的录音。
    public init(storage: Storage) throws {
        self.storage = storage
        try storage.prepare()
        log = HistoryLog(url: storage.historyFile)
        records = try log.load()
        recover()
    }

    /// 最近一条有文字的记录，供「粘贴上一条」使用。
    public var latestText: String? { records.first(where: { $0.hasText })?.text }

    public func record(id: UUID) -> HistoryRecord? { records.first { $0.id == id } }

    /// 新增或更新一条记录。写盘失败时内存里仍然保留，并抛出错误。
    public func save(_ record: HistoryRecord) throws {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            let index = records.firstIndex { HistoryLog.newestFirst(record, $0) } ?? records.endIndex
            records.insert(record, at: index)
        }
        try log.append(record)
    }

    /// 录音结束：先记下来，再把文件移到最终位置。任何一步崩溃，下次启动都能找回。
    public func addRecording(id: UUID, createdAt: Date, duration: TimeInterval, model: String) throws -> HistoryRecord {
        let record = HistoryRecord(id: id, createdAt: createdAt, duration: duration,
                                   audioPath: Storage.audioPath(id: id, date: createdAt),
                                   status: .transcribing, model: model)
        try storage.moveIntoRecordings(from: storage.inProgressURL(for: id), audioPath: record.audioPath)
        try save(record)
        return record
    }

    private func recover() {
        // 1. 上次停在「转写中」的记录。
        for var record in records where record.status == .transcribing {
            record.status = record.hasText ? .succeeded : .failed
            record.errorMessage = Self.interruptedMessage
            try? save(record)
        }

        // 2. 录到一半就崩溃的文件。
        let manager = FileManager.default
        let leftovers = (try? manager.contentsOfDirectory(at: storage.inProgress,
                                                          includingPropertiesForKeys: [.creationDateKey])) ?? []
        for file in leftovers where file.pathExtension == "wav" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            guard let duration = try? WAVFileWriter.repair(at: file) else {
                // 只有文件头、没有声音的空文件，留着没有意义。
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
                if size <= WAVFormat.headerSize { try? manager.removeItem(at: file) }
                continue
            }
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            adopt(id: id, file: file, createdAt: created, duration: duration)
        }

        // 3. 已经移进 Recordings，但还没来得及写历史的文件。
        let known = Set(records.map(\.audioPath))
        let months = (try? manager.contentsOfDirectory(at: storage.recordings, includingPropertiesForKeys: nil)) ?? []
        for month in months {
            let files = (try? manager.contentsOfDirectory(at: month, includingPropertiesForKeys: [.creationDateKey])) ?? []
            for file in files where file.pathExtension == "wav" {
                let path = "\(month.lastPathComponent)/\(file.lastPathComponent)"
                guard !known.contains(path), let duration = try? WAVFileWriter.repair(at: file) else { continue }
                let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
                try? save(HistoryRecord(createdAt: created, duration: duration, audioPath: path,
                                        status: .failed, model: "", errorMessage: Self.interruptedMessage))
            }
        }
    }

    private func adopt(id: UUID, file: URL, createdAt: Date, duration: TimeInterval) {
        let path = Storage.audioPath(id: id, date: createdAt)
        guard (try? storage.moveIntoRecordings(from: file, audioPath: path)) != nil else { return }
        guard record(id: id) == nil else { return }
        try? save(HistoryRecord(id: id, createdAt: createdAt, duration: duration, audioPath: path,
                                status: .failed, model: "", errorMessage: Self.interruptedMessage))
    }
}
