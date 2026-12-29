import SwiftUI
import VoiceInputCore

/// 接口配置表单，设置窗口和引导共用。
@MainActor
struct ConnectionForm: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("接口地址（Base URL）") {
                TextField("例如 http://127.0.0.1:9931/v1", text: $settings.baseURL)
            }
            if let note = settings.urlNote {
                Text(note.text).font(.callout).foregroundStyle(note.isError ? Color.red : Color.secondary)
            }
            field("模型名") {
                TextField("例如 ggml-org/Qwen3-ASR-1.7B-GGUF:Q8_0", text: $settings.model)
            }
            field("API Key（可选，存在钥匙串里）") {
                SecureField("本地服务通常不需要", text: $settings.apiKey)
            }
            if settings.keychainFailed {
                Text("API Key 没能存进钥匙串，退出程序后需要重新填写。").font(.callout).foregroundStyle(Color.red)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button("测试连接") { Task { await settings.runTest() } }
                    .disabled(settings.testState == .running)
                testResult
            }
            .padding(.top, 2)
        }
        .textFieldStyle(.roundedBorder)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private var testResult: some View {
        switch settings.testState {
        case .idle:
            Text("会发送一段内置的英文短音频").font(.callout).foregroundStyle(.secondary)
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("测试中，首次加载模型可能较慢…").font(.callout).foregroundStyle(.secondary)
            }
        case .succeeded(let text):
            Text(text).font(.callout).foregroundStyle(Color.green).fixedSize(horizontal: false, vertical: true)
        case .failed(let text):
            Text(text).font(.callout).foregroundStyle(Color.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("转写接口").font(.headline)
            ConnectionForm(settings: settings)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Toggle("登录时启动", isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                if let message = settings.loginItemMessage {
                    HStack {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("打开登录项设置") { settings.openLoginItemsSettings() }.controlSize(.small)
                    }
                }
            }
            Divider()
            HStack {
                Text(controller.issues.isEmpty ? "权限都已就绪" : "还有权限或设置没完成")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("检查权限") { controller.openOnboarding() }
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
