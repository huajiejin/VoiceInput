import SwiftUI
import VoiceInputCore

/// 首次使用引导。每一步都实时显示是否完成，随时可以关掉，之后从菜单栏再打开。
@MainActor
struct OnboardingView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionCenter
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("按住右 Option 说话，松开后文字会出现在光标处。先完成下面几步：")
                        .foregroundStyle(.secondary)
                    connectionStep
                    microphoneStep
                    accessibilityStep
                    listeningStep
                    trialStep
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Text(controller.issues.isEmpty ? "已经可以使用了" : "可以先关掉，之后从菜单栏图标「继续完成设置」回来")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(controller.issues.isEmpty ? "完成" : "稍后再说") { close() }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 步骤

    private var connectionStep: some View {
        StepCard(number: 1, title: "接口配置", purpose: "录音会发送到这个地址转成文字，除此之外不会发到任何地方。",
                 status: settings.isVerified ? .done() : (settings.isConfigured ? .partial("已填写，还没测试成功") : .todo)) {
            ConnectionForm(settings: settings)
        }
    }

    private var microphoneStep: some View {
        StepCard(number: 2, title: "麦克风", purpose: "用于录音。只在按住右 Option 时使用。",
                 status: permissions.microphone == .granted ? .done() : .todo) {
            if permissions.microphone != .granted {
                HStack {
                    Button(permissions.microphone == .denied ? "打开系统设置" : "允许使用麦克风") { permissions.requestMicrophone() }
                    if permissions.microphone == .denied {
                        note("之前拒绝过，请在系统设置里打开 \(AppInfo.name) 的开关。")
                    }
                }
            }
        }
    }

    private var accessibilityStep: some View {
        StepCard(number: 3, title: "控制其他程序", purpose: accessibilityPurpose, status: accessibilityStatus) {
            if permissions.control == .none {
                if ControlPermission.supportsChosenApps {
                    note("在打开的设置页点「+」加入 \(AppInfo.name)，然后二选一：")
                    note("• Choose Apps：只能控制你选的程序，权限小。选好后点 \(AppInfo.name) 旁的「i」，把各个程序的 Ask First 改成 At Any Time，就不会反复询问。")
                    note("• Override System Protections：在所有程序里都能插入，但权限大得多。")
                    Button("去授权") { permissions.requestAccessibility() }
                } else {
                    HStack {
                        Button("去授权") { permissions.requestAccessibility() }
                        note("在系统设置的列表里打开 \(AppInfo.name)，这里会自动变成已完成。")
                    }
                }
                restartHint("已经授权，这里却没有变化？重启程序后再看。")
            } else if permissions.control == .chosenApps {
                HStack {
                    note("没选过的程序不能自动插入，可以在设置里添加。想不再询问，把 Ask First 改成 At Any Time。")
                    Button("打开设置") { SystemSettingsPage.accessibility.open() }.controlSize(.small)
                }
            }
        }
    }

    private var accessibilityPurpose: String {
        let purpose = "用于找到光标所在的输入框并粘贴文字。没有它也能转写，但要自己按 ⌘V。"
        guard ControlPermission.supportsChosenApps else { return purpose + "系统里叫「辅助功能」。" }
        return purpose + "这就是以前的「辅助功能」，macOS 27.3 起改名 System & App Protection Override，警告说的是这类权限最多能做什么。"
    }

    private var accessibilityStatus: StepStatus {
        switch permissions.control {
        case .none: return .todo
        case .chosenApps: return .done("已完成，只限选定的程序")
        case .allApps: return .done()
        }
    }

    private var listeningStep: some View {
        StepCard(number: 4, title: "监听右 Option", purpose: "用于知道你什么时候按下和松开右 Option。只监听，不记录也不改动按键。",
                 status: permissions.keyListening ? .done() : .todo) {
            if !permissions.keyListening {
                if permissions.control != .none {
                    note("还需要打开「输入监控」。")
                } else {
                    note("完成上一步后，这一步通常会自动完成。如果没有，再授权「输入监控」。")
                }
                Button("授权输入监控") { permissions.requestInputMonitoring() }
                if permissions.requestedInputMonitoring {
                    restartHint("打开「输入监控」的开关后，通常要重启程序才能生效。")
                }
            }
        }
    }

    private var trialStep: some View {
        StepCard(number: 5, title: "试一次", purpose: "点一下下面的输入框，按住右 Option 说句话，然后松开。",
                 status: controller.hasSucceededOnce ? .done() : .todo) {
            TextEditor(text: $controller.trialText)
                .font(.body)
                .frame(height: 64)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1) }
            if !controller.issues.isEmpty {
                note("前面还有没完成的步骤，现在试可能不成功。")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func restartHint(_ text: String) -> some View {
        HStack {
            note(text)
            Button("重启程序") { AppInfo.relaunch() }.controlSize(.small)
        }
    }
}

private enum StepStatus: Equatable {
    case done(String = "已完成")
    case todo
    case partial(String)

    var isDone: Bool {
        if case .done = self { return true }
        return false
    }

    var text: String {
        switch self {
        case .done(let text), .partial(let text): return text
        case .todo: return "未完成"
        }
    }
}

@MainActor
private struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let purpose: String
    let status: StepStatus
    let content: Content

    init(number: Int, title: String, purpose: String, status: StepStatus, @ViewBuilder content: () -> Content) {
        self.number = number
        self.title = title
        self.purpose = purpose
        self.status = status
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: status.isDone ? "checkmark.circle.fill" : "\(number).circle")
                    .foregroundStyle(status.isDone ? Color.green : Color.secondary)
                    .font(.title3)
                Text(title).font(.headline)
                Spacer()
                Text(status.text).font(.callout).foregroundStyle(status.isDone ? Color.green : Color.secondary)
            }
            Text(purpose).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)) }
    }
}
