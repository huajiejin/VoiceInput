import AppKit
import Combine
import SwiftUI
import VoiceInputCore

/// 悬浮提示的内容。
@MainActor
final class HUDModel: ObservableObject {
    enum Kind { case success, info, failure }

    struct Message {
        var kind: Kind
        var title: String
        var detail: String?
        var actionTitle: String?
        var action: (@MainActor () -> Void)?
    }

    enum Content {
        case hidden
        case recording
        case transcribing
        case message(Message)
    }

    static let barCount = 28

    @Published fileprivate(set) var content: Content = .hidden
    @Published fileprivate(set) var levels = [Float](repeating: 0, count: HUDModel.barCount)
    @Published fileprivate(set) var elapsed: TimeInterval = 0
    @Published fileprivate(set) var hint: String?
}

/// 屏幕底部居中的悬浮窗。永远不会成为焦点窗口，光标留在原来的输入框里。
@MainActor
final class HUDController {
    private let model = HUDModel()
    private var panel: HUDPanel?
    private var hideTimer: Timer?

    /// 消息显示完时，如果还有录音在转写，就继续显示「转写中」。
    var isBusy: () -> Bool = { false }

    private static let size = NSSize(width: 460, height: 120)

    func showRecording(hint: String?) {
        hideTimer?.invalidate()
        model.levels = [Float](repeating: 0, count: HUDModel.barCount)
        model.elapsed = 0
        model.hint = hint
        model.content = .recording
        present(clickable: false)
    }

    func addLevel(_ level: Float) {
        model.levels.removeFirst()
        model.levels.append(level)
    }

    func setElapsed(_ seconds: TimeInterval) {
        // 只在显示的秒数变化时刷新。
        if Int(seconds) != Int(model.elapsed) { model.elapsed = seconds }
    }

    func showTranscribing() {
        hideTimer?.invalidate()
        model.content = .transcribing
        present(clickable: false)
    }

    /// `seconds` 为 0 时不显示，只收起现有的提示。
    func show(_ message: HUDModel.Message, for seconds: TimeInterval) {
        guard seconds > 0 else { return hide() }
        hideTimer?.invalidate()
        var message = message
        if let action = message.action {
            message.action = { [weak self] in
                self?.hide()
                action()
            }
        }
        model.content = .message(message)
        present(clickable: message.action != nil)
        hideTimer = startTimer(every: seconds, repeats: false) { [weak self] in
            guard let self else { return }
            if self.isBusy() { self.showTranscribing() } else { self.hide() }
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        model.content = .hidden
        panel?.orderOut(nil)
    }

    private func present(clickable: Bool) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.ignoresMouseEvents = !clickable
        // NSScreen.main 是当前焦点窗口所在的屏幕。
        if let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrame(NSRect(x: area.midX - Self.size.width / 2, y: area.minY + 24,
                                  width: Self.size.width, height: Self.size.height), display: true)
        }
        panel.orderFrontRegardless()   // 只显示，不激活程序
    }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        let host = ClickThroughHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []   // 窗口大小由这里决定，不随内容变化
        panel.contentView = host
        return panel
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 窗口不是焦点窗口时，第一次点击也能按到按钮。
private final class ClickThroughHostingView: NSHostingView<HUDView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .hidden:
            EmptyView()
        case .recording:
            card {
                VStack(spacing: 4) {
                    HStack(spacing: 12) {
                        Circle().fill(Color.red).frame(width: 9, height: 9)
                        Waveform(levels: model.levels)
                        Text(DurationText.format(model.elapsed)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                    }
                    if let hint = model.hint {
                        Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        case .transcribing:
            card {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("转写中…").font(.system(size: 13, weight: .medium))
                }
            }
        case .message(let message):
            card { MessageView(message: message) }
        }
    }

    private func card<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        inner()
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private struct MessageView: View {
    let message: HUDModel.Message

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(message.title).font(.system(size: 13, weight: .medium))
                if let detail = message.detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            if let title = message.actionTitle, let action = message.action {
                Button(title) { action() }.controlSize(.small)
            }
        }
    }

    private var symbol: String {
        switch message.kind {
        case .success: return "checkmark.circle.fill"
        case .info: return "doc.on.clipboard"
        case .failure: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch message.kind {
        case .success: return .green
        case .info: return .accentColor
        case .failure: return .orange
        }
    }
}

@MainActor
private struct Waveform: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.primary.opacity(0.75))
                    .frame(width: 3, height: 3 + 23 * CGFloat(levels[index]))
            }
        }
        .frame(height: 26)
        .animation(.linear(duration: 0.05), value: levels)
    }
}
