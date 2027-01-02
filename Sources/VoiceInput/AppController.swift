import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import VoiceInputCore

/// 还没准备好的地方，按引导的顺序排列。
enum SetupIssue: CaseIterable {
    case connection, microphone, accessibility, keyListening
}

/// 把按键、录音、转写和插入文字串起来。
@MainActor
final class AppController: ObservableObject {
    enum Activity { case idle, recording, transcribing }

    let settings: SettingsStore
    let permissions: PermissionCenter
    let history: HistoryModel
    let monitor: KeyMonitor

    /// 菜单栏图标用。
    @Published private(set) var activity: Activity = .idle
    /// 引导里「试一次」的输入框内容。
    @Published var trialText = ""
    /// 完整走通过一次语音输入。
    @Published private(set) var hasSucceededOnce: Bool
    /// 引导已经做完，启动时不用再打开。
    var hasFinishedOnboarding: Bool { UserDefaults.standard.bool(forKey: Self.finishedKey) }

    /// 由 AppDelegate 设置。
    var openOnboarding: () -> Void = {}
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}

    private let hud = HUDController()
    private let inserter = TextInserter()
    private let client = TranscriptionClient()

    private var machine = HotkeyMachine()
    private var watchdog = ReleaseWatchdog()
    private var recorder: Recorder?
    private var recordingStart = Date()
    private var lastSampleAt = Date()
    private var isConfirmed = false
    private var thresholdTimer: Timer?
    private var tickTimer: Timer?
    private var refreshTimer: Timer?

    private var jobs = 0
    private var jobChain: Task<Void, Never>?
    private var physicalDownSince: Date?
    /// 提示「请允许控制某个程序」时，用户点了「打开设置」。
    private var openedSettingsWhileAsking = false
    private var askedDuringInsert = false
    private var cancellables: Set<AnyCancellable> = []

    private static let succeededKey = "hasSucceededOnce"
    private static let finishedKey = "hasFinishedOnboarding"

    init(history: HistoryModel) {
        self.history = history
        settings = SettingsStore()
        monitor = KeyMonitor()
        permissions = PermissionCenter(monitor: monitor)
        hasSucceededOnce = UserDefaults.standard.bool(forKey: Self.succeededKey)

        // 设置或权限变化时，菜单栏图标也要跟着变。
        settings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        permissions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)

        hud.isBusy = { [weak self] in (self?.jobs ?? 0) > 0 }
        inserter.onAskingPermission = { [weak self] name in
            guard let self else { return }
            self.askedDuringInsert = true
            self.hud.show(self.notAllowedMessage(name), for: TextInserter.askTimeout + 1)
        }
        monitor.onInput = { [weak self] input in self?.handle(input) }
        tickTimer = startTimer(every: 0.1, repeats: true) { [weak self] in self?.tick() }
        refreshTimer = startTimer(every: 1.5, repeats: true) { [weak self] in self?.permissions.refresh() }
    }

    // MARK: 状态

    var issues: [SetupIssue] {
        SetupIssue.allCases.filter { issue in
            switch issue {
            case .connection: return !settings.isConfigured
            case .microphone: return permissions.microphone != .granted
            case .accessibility: return permissions.control == .none
            case .keyListening: return !permissions.keyListening
            }
        }
    }

    /// 点了「完成」，或者已经用起来了。还有没完成的步骤时不算。
    func finishOnboarding() {
        if issues.isEmpty { UserDefaults.standard.set(true, forKey: Self.finishedKey) }
    }

    // MARK: 按键

    private func handle(_ input: KeyMonitor.Input) {
        if input == .otherKey || input == .escape { inserter.stopWaiting() }
        switch input {
        case .rightOptionDown(let clean): send(.rightOptionDown(clean: clean))
        case .rightOptionUp: send(.rightOptionUp)
        case .escape: send(.escape)
        case .otherKey: send(.otherKey)
        }
    }

    private func send(_ event: HotkeyMachine.Event) {
        for action in machine.handle(event, at: ProcessInfo.processInfo.systemUptime) { perform(action) }
    }

    private func perform(_ action: HotkeyMachine.Action) {
        switch action {
        case .beginCapture: beginCapture()
        case .confirm: confirmRecording()
        case .cancel(_, let wasConfirmed): cancelRecording(showHUD: wasConfirmed)
        case .finish(let reason): finishRecording(reason)
        }
    }

    /// 0.1 秒一次：更新时长，并处理漏掉的松开事件、麦克风没声音等情况。
    private func tick() {
        let physicallyDown = KeyMonitor.isRightOptionPhysicallyDown

        if machine.state == .idle {
            watchdog.reset()
            checkDeadListener(physicallyDown: physicallyDown)
            return
        }
        physicalDownSince = nil
        if watchdog.poll(isDown: physicallyDown) {
            watchdog.reset()
            monitor.markReleased()
            send(.rightOptionUp)
            return
        }

        guard machine.state == .recording, recorder != nil else { return }
        let elapsed = Date().timeIntervalSince(recordingStart)
        hud.setElapsed(elapsed)
        if elapsed >= AppInfo.maxRecordingSeconds {
            send(.limitReached)
        } else if Date().timeIntervalSince(lastSampleAt) > 3 {
            send(.interrupted)   // 麦克风不再送来声音，例如蓝牙耳机断开
        }
    }

    /// 右 Option 明明按着，却没有收到事件，说明监听权限失效了。这时也要给出提示，不能毫无反应。
    private func checkDeadListener(physicallyDown: Bool) {
        guard physicallyDown, !monitor.isRightOptionDown else {
            physicalDownSince = nil
            return
        }
        let since = physicalDownSince ?? Date()
        physicalDownSince = since
        guard since != .distantFuture, Date().timeIntervalSince(since) >= 0.5 else { return }
        physicalDownSince = .distantFuture   // 每次按住只提示一次
        if IsSecureEventInputEnabled() {
            // 密码输入期间系统不把按键发给其他程序，不是权限问题。
            hud.show(.init(kind: .info, title: "现在不能语音输入", detail: "有程序正处于密码输入状态。"), for: 3)
            return
        }
        permissions.reportDeadListener()
        notify(.keyListening)
    }

    // MARK: 录音

    /// 锁屏、睡眠、切换用户时调用。
    func interruptRecording() { send(.interrupted) }

    private var blockingIssue: SetupIssue? {
        issues.first { $0 == .connection || $0 == .microphone }
    }

    private func beginCapture() {
        inserter.stopWaiting()   // 开始说下一段了，上一段不再等授权
        isConfirmed = false
        thresholdTimer?.invalidate()
        thresholdTimer = startTimer(every: machine.threshold, repeats: false) { [weak self] in
            self?.send(.thresholdReached)
        }
        guard blockingIssue == nil else { return }

        let storage = history.storage
        let recorder = Recorder(
            fileURL: { storage.inProgressURL(for: $0) },
            onLevel: { [weak self] level in
                self?.lastSampleAt = Date()
                self?.hud.addLevel(level)
            },
            onProblem: { [weak self] in
                // 还没按够时间就出错的，等 confirm 时会再报一次。
                if self?.isConfirmed == true { self?.send(.interrupted) }
            })
        self.recorder = recorder
        recordingStart = Date()
        lastSampleAt = Date()
        recorder.start()
    }

    private func confirmRecording() {
        thresholdTimer?.invalidate()
        isConfirmed = true
        if let issue = blockingIssue {
            notify(issue)
            return
        }
        guard let recorder else { return }
        recorder.confirm()
        let hint = permissions.control != .none ? nil : "缺少辅助功能权限，转写后需要手动粘贴"
        hud.showRecording(hint: hint)
        updateActivity()
    }

    private func cancelRecording(showHUD: Bool) {
        thresholdTimer?.invalidate()
        isConfirmed = false
        guard let recorder else { return }
        self.recorder = nil
        recorder.cancel()
        if showHUD {
            if jobs > 0 { hud.showTranscribing() } else { hud.hide() }
        }
        updateActivity()
    }

    private func finishRecording(_ reason: HotkeyMachine.FinishReason) {
        thresholdTimer?.invalidate()
        isConfirmed = false
        guard let recorder else { return }
        self.recorder = nil
        jobs += 1
        hud.showTranscribing()
        updateActivity()

        // 锁屏或切换用户时录的，不要粘贴到之后碰巧打开的窗口里。
        let mayPaste = !(reason == .interrupted && LoginSession.isLockedOrInactive)
        recorder.finish { [self] result in
            switch result {
            case .failure(let failure):
                jobFinished(.init(kind: .failure, title: failure.message), for: 4)
            case .success(let duration):
                // 先存好录音，再发请求。
                let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let record = history.addRecording(id: recorder.id, createdAt: recorder.createdAt,
                                                        duration: duration, model: model) else {
                    jobFinished(.init(kind: .failure, title: Recorder.Failure.cannotSave.message), for: 5)
                    return
                }
                let previous = jobChain
                jobChain = Task { [self] in
                    await previous?.value   // 连续说几段时，按说话的顺序插入
                    await self.transcribeAndInsert(record, mayPaste: mayPaste)
                }
            }
        }
    }

    // MARK: 转写和插入

    /// 转写一条记录并写入历史。
    private func transcribe(_ original: HistoryRecord) async -> Result<String, TranscriptionError> {
        var record = original
        let result: Result<String, TranscriptionError>
        switch settings.config {
        case .failure(let error):
            result = .failure(error)
        case .success(let config):
            record.markTranscribing(model: config.model)
            if record != original { history.save(record) }
            let url = history.audioURL(for: record)
            if !history.hasAudio(record) {
                result = .failure(.audioFileMissing)
            } else if let wav = await Self.readFile(url) {
                result = await client.transcribe(wav: wav, fileName: url.lastPathComponent, config: config)
            } else {
                result = .failure(.audioUnreadable)
            }
        }
        record.apply(result)
        history.save(record)
        return result
    }

    private nonisolated static func readFile(_ url: URL) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    private func transcribeAndInsert(_ record: HistoryRecord, mayPaste: Bool) async {
        switch await transcribe(record) {
        case .failure(let error):
            var message = HUDModel.Message(kind: .failure, title: error.title, detail: "录音已保存。\(error.advice)")
            message.actionTitle = "历史记录"
            message.action = { [weak self] in self?.openHistory() }
            if case .notConfigured = error {
                message.actionTitle = "打开设置"
                message.action = { [weak self] in self?.openSettings() }
            }
            jobFinished(message, for: 7)
        case .success(let text) where text.isEmpty:
            jobFinished(.init(kind: .info, title: "没有识别到文字", detail: "录音已保存在历史记录里。"), for: 3)
        case .success(let text):
            await waitUntilNotRecording()
            let outcome = await insert(text, mayPaste: mayPaste)
            report(outcome)
        }
    }

    /// 上一段转写完时用户正在说下一段，等说完再插入，免得打断。
    private func waitUntilNotRecording() async {
        while recorder != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    private func insert(_ text: String, mayPaste: Bool) async -> TextInserter.Outcome {
        askedDuringInsert = false
        openedSettingsWhileAsking = false
        return await inserter.insert(text, mayPaste: mayPaste)
    }

    private func report(_ outcome: TextInserter.Outcome) {
        if outcome == .inserted, !hasSucceededOnce {
            hasSucceededOnce = true
            UserDefaults.standard.set(true, forKey: Self.succeededKey)
        }
        switch outcome {
        case .inserted, .attempted, .copiedRemote: finishOnboarding()
        case .copied: break
        }
        let (message, seconds) = describe(outcome)
        jobFinished(message, for: seconds)
    }

    private func describe(_ outcome: TextInserter.Outcome) -> (HUDModel.Message, TimeInterval) {
        let copied = "已复制，按 ⌘V 粘贴"
        switch outcome {
        case .inserted:
            return (.init(kind: .success, title: "已插入"), 1.2)
        case .attempted:
            return (.init(kind: .success, title: "已尝试插入", detail: "如果没看到文字，按 ⌘V 粘贴"), 3)
        case .copiedRemote(let sent):
            let title = sent ? "已复制到远程，按 ⌘V 粘贴" : "已复制，请在远程按 ⌘V 粘贴"
            return (.init(kind: .info, title: title, detail: "Screen Sharing 中不会自动插入文字"), 8)
        case .copied(.noTextField):
            return (.init(kind: .info, title: copied, detail: "当前没有可以输入的位置"), 4)
        case .copied(.secureField):
            return (.init(kind: .info, title: copied, detail: "当前是密码输入状态，没有自动粘贴"), 4)
        case .copied(.locked):
            return (.init(kind: .info, title: copied, detail: "刚才锁屏或切换了用户，没有自动粘贴"), 8)
        case .copied(.appNotAllowed(let name)):
            // 等待期间已经显示着同样的提示，再留几秒就收起；已经去了设置就不用再提示。
            return (notAllowedMessage(name), openedSettingsWhileAsking ? 0 : (askedDuringInsert ? 3 : 8))
        case .copied(.noPermission):
            return (.init(kind: .info, title: copied, detail: "缺少辅助功能权限，不能自动插入", actionTitle: "去授权",
                          action: { [weak self] in self?.permissions.requestAccessibility() }), 8)
        }
    }

    private func notAllowedMessage(_ name: String) -> HUDModel.Message {
        .init(kind: .info, title: "已复制，按 ⌘V 粘贴", detail: "想自动插入，请允许控制「\(name)」", actionTitle: "打开设置",
              action: { [weak self] in
                  self?.openedSettingsWhileAsking = true
                  self?.inserter.stopWaiting()
                  SystemSettingsPage.accessibility.open()
              })
    }

    private func jobFinished(_ message: HUDModel.Message, for seconds: TimeInterval) {
        jobs = max(0, jobs - 1)
        // 正在录下一段时不打断它；结果在历史记录里都能看到。
        if recorder == nil || !isConfirmed { hud.show(message, for: seconds) }
        updateActivity()
    }

    private func updateActivity() {
        let now: Activity = recorder != nil && isConfirmed ? .recording : (jobs > 0 ? .transcribing : .idle)
        if activity != now { activity = now }
    }

    // MARK: 菜单和历史记录里的操作

    func copyLast() {
        guard history.copyLatest() else {
            hud.show(.init(kind: .info, title: "还没有可以复制的文字"), for: 2)
            return
        }
        hud.show(.init(kind: .success, title: "已复制，按 ⌘V 粘贴"), for: 2)
    }

    /// 重新转写，只更新历史记录，不插入文字。
    func retry(_ record: HistoryRecord) {
        guard record.status != .transcribing else { return }
        Task { _ = await transcribe(record) }
    }

    // MARK: 提示

    /// 按下右 Option 却不能用时，说明原因并给出去处。
    private func notify(_ issue: SetupIssue) {
        var message: HUDModel.Message
        switch issue {
        case .connection:
            message = .init(kind: .failure, title: "还没有设置转写接口", detail: "填写接口地址和模型名后才能使用。", actionTitle: "去设置")
            message.action = { [weak self] in self?.openOnboarding() }
        case .microphone:
            message = .init(kind: .failure, title: "没有麦克风权限", detail: "允许使用麦克风后才能录音。", actionTitle: "去授权")
            message.action = { [weak self] in self?.permissions.requestMicrophone() }
        case .accessibility:
            message = .init(kind: .failure, title: "没有辅助功能权限", detail: "允许后才能把文字插入输入框。", actionTitle: "去授权")
            message.action = { [weak self] in self?.permissions.requestAccessibility() }
        case .keyListening:
            message = .init(kind: .failure, title: "监听不到右 Option", detail: "可能是输入监控或辅助功能权限被关掉了。", actionTitle: "查看原因")
            message.action = { [weak self] in self?.openOnboarding() }
        }
        hud.show(message, for: 8)
    }
}
