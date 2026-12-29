import XCTest
@testable import VoiceInputCore

final class StorageTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vi-\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func pcm(seconds: Double) -> Data { Data(repeating: 7, count: Int(seconds * 16000) * 2) }

    private func record(_ store: HistoryStore, at time: TimeInterval, text: String?) throws -> HistoryRecord {
        let id = UUID()
        let writer = try WAVFileWriter(url: store.storage.inProgressURL(for: id))
        try writer.append(pcm(seconds: 1))
        try writer.finish()
        var record = try store.addRecording(id: id, createdAt: Date(timeIntervalSince1970: time), duration: 1, model: "m")
        record.apply(text.map { .success($0) } ?? .failure(.timedOut))
        try store.save(record)
        return record
    }

    func testWAVHeader() throws {
        let url = root.appendingPathComponent("a.wav")
        let writer = try WAVFileWriter(url: url)
        try writer.append(pcm(seconds: 0.5))
        try writer.append(pcm(seconds: 0.25))
        try writer.finish()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 24000)
        XCTAssertEqual(data.prefix(44), WAVFormat.header(dataSize: 24000))
        XCTAssertEqual([UInt8](data[0..<12]), Array("RIFF".utf8) + [0xE4, 0x5D, 0, 0] + Array("WAVE".utf8))
        XCTAssertEqual([UInt8](data[24..<28]), [0x80, 0x3E, 0, 0])
        XCTAssertEqual(WAVFormat.duration(dataSize: 24000), 0.75)
        // 约 1.9 MB / 分钟
        XCTAssertEqual(Double(WAVFormat.sampleRate * 2 * 60) / 1_000_000, 1.92, accuracy: 0.001)
    }

    func testRepairOnlyTouchesOwnFiles() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let own = root.appendingPathComponent("own.wav")
        try (WAVFormat.header(dataSize: 0) + pcm(seconds: 2) + Data([1])).write(to: own)
        XCTAssertEqual(try WAVFileWriter.repair(at: own), 2)
        XCTAssertEqual(try Data(contentsOf: own), WAVFormat.header(dataSize: 64000) + pcm(seconds: 2))

        var other = WAVFormat.header(dataSize: 100); other[22] = 2   // 双声道
        other.append(Data(count: 100))
        let foreign = root.appendingPathComponent("foreign.wav")
        try other.write(to: foreign)
        XCTAssertNil(try WAVFileWriter.repair(at: foreign))
        XCTAssertEqual(try Data(contentsOf: foreign), other)
    }

    func testLevel() {
        func tone(_ amplitude: Int16) -> Data {
            var data = Data()
            for _ in 0..<800 { withUnsafeBytes(of: amplitude.littleEndian) { data.append(contentsOf: $0) } }
            return data
        }
        XCTAssertEqual(AudioLevel.normalized(pcm16: Data(count: 1600)), 0)
        XCTAssertEqual(AudioLevel.normalized(pcm16: Data()), 0)
        XCTAssertEqual(AudioLevel.normalized(pcm16: tone(32767)), 1)
        let quiet = AudioLevel.normalized(pcm16: tone(300)), loud = AudioLevel.normalized(pcm16: tone(3000))
        XCTAssertTrue(0 < quiet && quiet < loud && loud < 1)
    }

    func testAudioPath() {
        let id = UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000")!
        let path = Storage.audioPath(id: id, date: Date(timeIntervalSince1970: 1798482030), timeZone: TimeZone(identifier: "America/Toronto")!)
        XCTAssertEqual(path, "2026-12/2026-12-28_13-20-30_1a2b3c4d.wav")
    }

    func testHistorySurvivesRestartAndMissingAudio() throws {
        let storage = Storage(root: root)
        var store = try HistoryStore(storage: storage)
        let old = try record(store, at: 1_798_000_000, text: "旧的 one")
        let new = try record(store, at: 1_798_000_100.123, text: "新的\n两行")
        let failed = try record(store, at: 1_798_000_200, text: nil)
        try FileManager.default.removeItem(at: storage.audioURL(for: old))

        store = try HistoryStore(storage: storage)
        XCTAssertEqual(store.records, [failed, new, old])
        XCTAssertEqual(store.latestText, "新的\n两行")
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.audioURL(for: new).path))
        XCTAssertEqual(store.records.filter { $0.matches("ONE") }, [old])
        XCTAssertEqual(store.records.filter { $0.matches("超时") }, [failed])
        XCTAssertEqual(store.records.filter { $0.matches(" ") }.count, 3)
    }

    func testFailedRetryKeepsOldText() {
        var record = HistoryRecord(createdAt: Date(), duration: 1, audioPath: "a", status: .succeeded, text: "原文", model: "m")
        record.markTranscribing(model: "n")
        record.apply(.failure(.cannotConnect(localNetwork: false)))
        XCTAssertEqual(record.status, .succeeded)
        XCTAssertEqual(record.text, "原文")
        XCTAssertTrue(record.errorMessage!.contains("连不上"))
        record.apply(.success("新文"))
        XCTAssertEqual(record.text, "新文")
        XCTAssertNil(record.errorMessage)
    }

    func testTornLastLineDoesNotDamageOthers() throws {
        let storage = Storage(root: root)
        var store = try HistoryStore(storage: storage)
        let first = try record(store, at: 1_798_000_000, text: "a")
        let handle = try FileHandle(forWritingTo: storage.historyFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"123","te"#.utf8))
        try handle.close()

        store = try HistoryStore(storage: storage)
        XCTAssertEqual(store.records, [first])
        let second = try record(store, at: 1_798_000_001, text: "b")
        XCTAssertEqual(try HistoryStore(storage: storage).records, [second, first])
    }

    func testRecoversAfterCrash() throws {
        let storage = Storage(root: root)
        var store = try HistoryStore(storage: storage)

        // 录到一半崩溃：文件头还是旧的。
        let recording = UUID()
        try (WAVFormat.header(dataSize: 0) + pcm(seconds: 3)).write(to: storage.inProgressURL(for: recording))
        // 刚创建就崩溃：没有内容。
        let empty = storage.inProgressURL(for: UUID())
        try WAVFormat.header(dataSize: 0).write(to: empty)
        // 移动后、写历史之前崩溃。
        let orphan = storage.recordings.appendingPathComponent("2026-12/orphan.wav")
        try FileManager.default.createDirectory(at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (WAVFormat.header(dataSize: 0) + pcm(seconds: 1)).write(to: orphan)
        // 等待转写时崩溃。
        let waiting = UUID()
        try (WAVFormat.header(dataSize: 32000) + pcm(seconds: 1)).write(to: storage.inProgressURL(for: waiting))
        _ = try store.addRecording(id: waiting, createdAt: Date(timeIntervalSince1970: 1), duration: 1, model: "m")

        store = try HistoryStore(storage: storage)
        XCTAssertEqual(store.records.count, 3)
        XCTAssertTrue(store.records.allSatisfy { $0.status == .failed && $0.errorMessage == HistoryStore.interruptedMessage })
        XCTAssertEqual(store.record(id: recording)?.duration, 3)
        XCTAssertTrue(store.records.allSatisfy { FileManager.default.fileExists(atPath: storage.audioURL(for: $0).path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.path))

        // 再启动一次不会重复添加。
        XCTAssertEqual(try HistoryStore(storage: storage).records.count, 3)
    }

    func testDurationText() {
        XCTAssertEqual(DurationText.format(7.9), "0:07")
        XCTAssertEqual(DurationText.format(725), "12:05")
    }
}
