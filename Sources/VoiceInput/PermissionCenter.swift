import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import VoiceInputCore

/// 三项权限的状态，定时刷新。
@MainActor
final class PermissionCenter: ObservableObject {
    enum Microphone { case notDetermined, denied, granted }

    @Published private(set) var microphone: Microphone = .notDetermined
    /// 能控制哪些程序，用于插入文字。
    @Published private(set) var control: ControlAccess = .none
    /// 能不能监听到右 Option。授予输入监控，或者允许控制所有程序即可。
    @Published private(set) var keyListening = false
    /// 用户点过「请求授权」但还没生效，可能需要重启程序。
    @Published private(set) var requestedInputMonitoring = false

    private let monitor: KeyMonitor
    /// 系统说有权限，但实际收不到事件。
    private var listenerIsDead = false

    init(monitor: KeyMonitor) {
        self.monitor = monitor
        refresh()
    }

    func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: update(\.microphone, .granted)
        case .notDetermined: update(\.microphone, .notDetermined)
        default: update(\.microphone, .denied)
        }

        let access = ControlPermission.current
        let trusted = access == .allApps   // 只允许控制选定的程序时，不包括监听按键
        let listed = CGPreflightListenEventAccess()
        if control == .allApps && !trusted && !listed {
            monitor.stop()   // 权限刚被撤销，之前收到过事件不再说明问题
        }
        update(\.control, access)

        // 这两个接口在程序运行期间可能返回旧值，所以用户请求过授权之后，也直接试一下能不能监听。
        if trusted || listed || requestedInputMonitoring { monitor.start() }
        if monitor.hasReceivedEvents { listenerIsDead = false }
        let allowed = (trusted || listed) && !listenerIsDead
        update(\.keyListening, monitor.isRunning && (allowed || monitor.hasReceivedEvents))
    }

    /// 实际发现收不到按键事件。之后会继续尝试重新监听，收到事件后自动恢复。
    func reportDeadListener() {
        monitor.stop()
        listenerIsDead = true
        update(\.keyListening, false)
    }

    func requestMicrophone() {
        if microphone == .denied {
            SystemSettingsPage.microphone.open()
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func requestAccessibility() {
        // 第一次由系统弹窗引导，并把本程序加入列表；之后系统不再弹窗，直接打开设置页。
        if !ControlPermission.askForAny(), !isFirstRequest("askedAccessibility") { SystemSettingsPage.accessibility.open() }
        refresh()
    }

    func requestInputMonitoring() {
        let allowed = CGRequestListenEventAccess()
        if !allowed, !isFirstRequest("askedInputMonitoring") { SystemSettingsPage.inputMonitoring.open() }
        update(\.requestedInputMonitoring, true)
        refresh()
    }

    private func isFirstRequest(_ key: String) -> Bool {
        guard !UserDefaults.standard.bool(forKey: key) else { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    /// 值没变时不赋值，避免界面每秒刷新。
    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<PermissionCenter, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}
