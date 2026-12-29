import Combine
import Foundation
import ServiceManagement
import VoiceInputCore

/// 用户设置。接口地址和模型名存 UserDefaults，API Key 存钥匙串。
@MainActor
final class SettingsStore: ObservableObject {
    enum TestState: Equatable {
        case idle
        case running
        case succeeded(String)
        case failed(String)
    }

    @Published var baseURL: String {
        didSet {
            guard baseURL != oldValue else { return }
            defaults.set(baseURL, forKey: Key.baseURL)
            testState = .idle
        }
    }
    @Published var model: String {
        didSet {
            guard model != oldValue else { return }
            defaults.set(model, forKey: Key.model)
            testState = .idle
        }
    }
    @Published var apiKey: String {
        didSet {
            guard apiKey != oldValue else { return }
            testState = .idle
            scheduleKeySave()
        }
    }
    @Published private(set) var keychainFailed = false
    @Published private(set) var testState: TestState = .idle
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginItemMessage: String?
    /// 上一次测试成功时的配置，用来判断引导第一步是否完成。
    @Published private var verified: String

    private enum Key {
        static let baseURL = "baseURL"
        static let model = "model"
        static let hasAPIKey = "hasAPIKey"
        static let verified = "verifiedConfig"
    }

    private let defaults = UserDefaults.standard
    private let client = TranscriptionClient()
    private var keySaveTask: Task<Void, Never>?
    private var hasUnsavedKey = false

    init() {
        let defaults = UserDefaults.standard
        baseURL = defaults.string(forKey: Key.baseURL) ?? ""
        model = defaults.string(forKey: Key.model) ?? ""
        verified = defaults.string(forKey: Key.verified) ?? ""
        // 没存过 Key 就不碰钥匙串，免得弹出无谓的授权框。
        apiKey = defaults.bool(forKey: Key.hasAPIKey) ? (KeychainStore.read() ?? "") : ""
        refreshLoginItem()
    }

    // MARK: 接口

    var config: Result<TranscriptionConfig, TranscriptionError> {
        TranscriptionConfig.make(baseURL: baseURL, model: model, apiKey: apiKey)
    }

    var isConfigured: Bool {
        if case .success = config { return true }
        return false
    }

    var isVerified: Bool { isConfigured && !verified.isEmpty && verified == fingerprint }

    private var fingerprint: String {
        guard case .success(let config) = config else { return "" }
        return "\(config.endpoint.baseURL)\n\(config.model)"
    }

    /// 地址栏下面的提示。第二个值表示是不是错误。
    var urlNote: (text: String, isError: Bool)? {
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch Endpoint.parse(baseURL) {
        case .failure(let error):
            return (error.message, true)
        case .success(let endpoint):
            if endpoint.strippedFullPath {
                return ("这是完整的转写地址，会自动按 \(endpoint.baseURL) 使用。", false)
            }
            return nil
        }
    }

    func runTest() async {
        guard testState != .running else { return }
        saveKeyNow()
        let config: TranscriptionConfig
        switch self.config {
        case .failure(let error):
            testState = .failed(error.fullMessage)
            return
        case .success(let value):
            config = value
        }
        guard let url = Bundle.main.url(forResource: "test", withExtension: "wav"),
              let wav = try? Data(contentsOf: url) else {
            testState = .failed("程序包里缺少测试音频，请重新编译安装。")
            return
        }

        testState = .running
        let result = await client.transcribe(wav: wav, fileName: "test.wav", config: config)
        guard testState == .running, self.config == .success(config) else { return }   // 测试期间改了设置，结果作废
        switch result {
        case .success(let text):
            verified = fingerprint
            defaults.set(verified, forKey: Key.verified)
            testState = .succeeded(text.isEmpty ? "连接成功，但测试音频没有识别出文字。" : "连接成功，识别结果：\(text)")
        case .failure(let error):
            testState = .failed(error.fullMessage)
        }
    }

    // MARK: API Key

    private func scheduleKeySave() {
        hasUnsavedKey = true
        keySaveTask?.cancel()
        keySaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveKeyNow()
        }
    }

    func saveKeyNow() {
        guard hasUnsavedKey else { return }
        keySaveTask?.cancel()
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = KeychainStore.write(key)
        keychainFailed = !saved
        if saved {
            hasUnsavedKey = false
            defaults.set(!key.isEmpty, forKey: Key.hasAPIKey)
        }
    }

    // MARK: 登录时启动

    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        loginItemMessage = status == .requiresApproval ? "还需要在「系统设置 → 通用 → 登录项」里允许。" : nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        var failure: String?
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            failure = "设置失败：\(error.localizedDescription)"
        }
        refreshLoginItem()
        if let failure, loginItemMessage == nil { loginItemMessage = failure }
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
