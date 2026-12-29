import AppKit
import CoreGraphics
import os

enum AppInfo {
    static let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "VoiceInput"
    static let bundleID = Bundle.main.bundleIdentifier ?? "local.voiceinput"
    /// 只记录状态和错误码。不要写转写内容、API Key 或接口地址。
    static let log = Logger(subsystem: bundleID, category: "app")

    /// 单次录音上限。
    static let maxRecordingSeconds: TimeInterval = 600

    /// 退出并重新打开本程序，用于让刚授予的权限生效。
    @MainActor static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$1\"",
            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            AppInfo.log.error("relaunch failed")
        }
    }
}

/// 在主线程上运行的定时器，菜单打开时也照常触发。
@MainActor
func startTimer(every interval: TimeInterval, repeats: Bool, _ action: @escaping @MainActor () -> Void) -> Timer {
    let timer = Timer(timeInterval: interval, repeats: repeats) { _ in
        MainActor.assumeIsolated { action() }
    }
    timer.tolerance = min(interval * 0.1, 0.2)
    RunLoop.main.add(timer, forMode: .common)
    return timer
}

/// 系统设置里各个权限页面。
enum SystemSettingsPage: String {
    case microphone = "Privacy_Microphone"
    case accessibility = "Privacy_Accessibility"
    case inputMonitoring = "Privacy_ListenEvent"

    @MainActor func open() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 当前登录会话的状态。
enum LoginSession {
    /// 屏幕已锁定，或者正在使用这台电脑的是别的用户。
    static var isLockedOrInactive: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = info["CGSSessionScreenIsLocked"] as? Bool, locked { return true }
        if let onConsole = info["kCGSSessionOnConsoleKey"] as? Bool, !onConsole { return true }
        return false
    }
}
