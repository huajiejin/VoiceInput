import SwiftUI
import VoiceInputCore

@MainActor
struct HistoryView: View {
    let controller: AppController
    @ObservedObject var history: HistoryModel
    @StateObject private var playback = AudioPlayback()

    init(controller: AppController, history: HistoryModel) {
        self.controller = controller
        self.history = history
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("搜索文字、模型或错误信息", text: $history.query).textFieldStyle(.roundedBorder)
                Button("打开录音文件夹") { history.openRecordingsFolder() }
            }
            .padding(12)
            Divider()
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { playback.stop() }
    }

    @ViewBuilder private var list: some View {
        let records = history.filtered
        if records.isEmpty {
            Text(history.records.isEmpty ? "还没有记录。按住右 Option 说句话试试。" : "没有找到匹配的记录")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(records) { record in
                HistoryRow(record: record, history: history, playback: playback, retry: { controller.retry(record) })
            }
            .listStyle(.inset)
        }
    }
}

@MainActor
private struct HistoryRow: View {
    let record: HistoryRecord
    let history: HistoryModel
    @ObservedObject var playback: AudioPlayback
    let retry: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm:ss"
        return formatter
    }()

    var body: some View {
        let hasAudio = history.hasAudio(record)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(Self.dateFormatter.string(from: record.createdAt)).monospacedDigit()
                Text(DurationText.format(record.duration)).monospacedDigit()
                Text(statusText).foregroundStyle(statusColor)
                Spacer(minLength: 8)
                Text(record.model.isEmpty ? "未转写" : record.model).lineLimit(1).truncationMode(.middle)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let text = record.text {
                if text.isEmpty {
                    Text("没有识别到文字").foregroundStyle(.secondary)
                } else {
                    Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = record.errorMessage {
                Text(error).font(.callout).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
            if playback.failedID == record.id {
                Text("这个录音文件播放不了").font(.callout).foregroundStyle(Color.orange)
            }

            HStack(spacing: 8) {
                Button(playback.playingID == record.id ? "停止" : "播放") {
                    playback.toggle(record, url: history.audioURL(for: record))
                }
                .disabled(!hasAudio)
                Button("复制文字") { history.copyText(record) }.disabled(!record.hasText)
                Button("重新转写") { retry() }.disabled(!hasAudio || record.status == .transcribing)
                Button("在 Finder 中显示") { history.reveal(record) }.disabled(!hasAudio)
                if !hasAudio {
                    Text("录音文件已不在原位置").font(.caption).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 6)
    }

    private var statusText: String {
        switch record.status {
        case .transcribing: return "转写中"
        case .succeeded: return "已完成"
        case .failed: return "失败"
        }
    }

    private var statusColor: Color {
        switch record.status {
        case .transcribing: return .accentColor
        case .succeeded: return .green
        case .failed: return .orange
        }
    }
}
