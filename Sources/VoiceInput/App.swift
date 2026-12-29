import AppKit
import SwiftUI
import VoiceInputCore

@main
enum Main {
    @MainActor private static let delegate = AppDelegate()

    @MainActor static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // 不占 Dock，和 Info.plist 里的 LSUIElement 一致
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?
    private var statusMenu: StatusMenu?
    private var windows: WindowManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !activateExistingInstance() else {
            NSApp.terminate(nil)
            return
        }
        NSApp.mainMenu = Self.makeMainMenu()

        let store: HistoryStore
        do {
            store = try HistoryStore(storage: Storage.standard(appName: AppInfo.name))
        } catch {
            // 不能保存录音就不应该继续运行。
            let alert = NSAlert()
            alert.messageText = "无法读取或创建数据文件夹"
            alert.informativeText = "请检查「资源库/Application Support/\(AppInfo.name)」的权限和磁盘空间。\n\n\(error.localizedDescription)"
            NSApp.activate()
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        let controller = AppController(history: HistoryModel(store: store))
        let windows = WindowManager(controller: controller)
        controller.openOnboarding = { windows.showOnboarding() }
        controller.openSettings = { windows.showSettings() }
        controller.openHistory = { windows.showHistory() }
        self.controller = controller
        self.windows = windows
        statusMenu = StatusMenu(controller: controller)
        observeSystemEvents()

        // 授权后重启的，也要回到引导把「试一次」走完。
        if !controller.issues.isEmpty || !controller.hasFinishedOnboarding { windows.showOnboarding() }
    }

    /// 再次双击程序图标时，打开最有用的窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let controller, let windows, !flag else { return true }
        if controller.issues.isEmpty { windows.showSettings() } else { windows.showOnboarding() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { controller?.settings.saveKeyNow() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func activateExistingInstance() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let mine = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != mine && !$0.isTerminated }) else { return false }
        other.activate(options: [])
        return true
    }

    /// 这些时候可能收不到松开按键的事件，必须主动结束录音。
    private func observeSystemEvents() {
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.interruptRecording() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            _ = workspace.addObserver(forName: name, object: nil, queue: .main, using: handler)
        }
        _ = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: handler)
    }

    /// 菜单栏程序平时看不到主菜单，但没有它，窗口里的 ⌘C、⌘V、⌘A 都不起作用。
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 \(AppInfo.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        for menu in [appMenu, editMenu, windowMenu] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}

/// 三个窗口：引导、设置、历史记录。关闭后再次打开会复用。
@MainActor
final class WindowManager {
    private let controller: AppController
    private var onboarding: NSWindow?
    private var settings: NSWindow?
    private var history: NSWindow?

    init(controller: AppController) { self.controller = controller }

    func showOnboarding() {
        let window = onboarding ?? make(title: "设置 \(AppInfo.name)", size: NSSize(width: 620, height: 640), resizable: false,
                                        view: OnboardingView(controller: controller, settings: controller.settings,
                                                             permissions: controller.permissions,
                                                             close: { [weak self] in
                                                                 self?.controller.finishOnboarding()
                                                                 self?.onboarding?.close()
                                                             }))
        onboarding = window
        show(window)
    }

    func showSettings() {
        controller.settings.refreshLoginItem()
        let window = settings ?? make(title: "\(AppInfo.name) 设置", size: NSSize(width: 520, height: 460), resizable: false,
                                      view: SettingsView(controller: controller, settings: controller.settings))
        settings = window
        show(window)
    }

    func showHistory() {
        let window = history ?? make(title: "历史记录", size: NSSize(width: 680, height: 560), resizable: true,
                                     view: HistoryView(controller: controller, history: controller.history))
        history = window
        show(window)
    }

    private func make<Content: View>(title: String, size: NSSize, resizable: Bool, view: Content) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []   // 窗口大小由这里决定，不随内容变化
        window.contentView = host
        window.setContentSize(size)
        if resizable { window.contentMinSize = NSSize(width: 540, height: 340) }
        window.center()
        return window
    }

    private func show(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
