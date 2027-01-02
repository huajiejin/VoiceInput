import AppKit
import AVFoundation
import Combine
import Foundation
import VoiceInputCore

/// 历史记录的界面状态。
@MainActor
final class HistoryModel: ObservableObject {
    @Published private(set) var records: [HistoryRecord]
    @Published var query = ""

    private let store: HistoryStore

    init(store: HistoryStore) {
        self.store = store
        records = store.records
    }

    var storage: Storage { store.storage }
    var latestText: String? { store.latestText }

    var filtered: [HistoryRecord] { records.filter { $0.matches(query) } }

    func record(id: UUID) -> HistoryRecord? { store.record(id: id) }

    /// 保存一条记录。写盘失败时返回 false，但内存里仍然有，本次运行期间还能找回文字。
    @discardableResult
    func save(_ record: HistoryRecord) -> Bool {
        defer { records = store.records }
        do {
            try store.save(record)
            return true
        } catch {
            AppInfo.log.error("history write failed: \((error as NSError).code)")
            return false
        }
    }

    /// 录音文件已经写完：放到最终位置并记入历史。
    func addRecording(id: UUID, createdAt: Date, duration: TimeInterval, model: String) -> HistoryRecord? {
        defer { records = store.records }
        do {
            return try store.addRecording(id: id, createdAt: createdAt, duration: duration, model: model)
        } catch {
            AppInfo.log.error("recording save failed: \((error as NSError).code)")
            // 文件已就位、只是历史没写进磁盘时，内存里的记录仍然可用。
            return store.record(id: id)
        }
    }

    func audioURL(for record: HistoryRecord) -> URL { storage.audioURL(for: record) }

    func hasAudio(_ record: HistoryRecord) -> Bool {
        FileManager.default.fileExists(atPath: audioURL(for: record).path)
    }

    func reveal(_ record: HistoryRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([audioURL(for: record)])
    }

    func openRecordingsFolder() {
        try? storage.prepare()   // 文件夹被删掉时重新建一个
        NSWorkspace.shared.open(storage.recordings)
    }

    func copyText(_ record: HistoryRecord) {
        guard let text = record.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @discardableResult
    func copyLatest() -> Bool {
        guard let text = latestText else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }
}

/// 播放历史录音，同一时间只放一条。
@MainActor
final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: UUID?
    @Published private(set) var failedID: UUID?
    private var player: AVAudioPlayer?

    func toggle(_ record: HistoryRecord, url: URL) {
        let wasPlaying = playingID == record.id
        stop()
        guard !wasPlaying else { return }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            self.player = player
            playingID = record.id
        } catch {
            failedID = record.id
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
        failedID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finished else { return }
            self.stop()
        }
    }
}
