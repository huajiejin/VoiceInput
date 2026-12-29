import AppKit
import Combine

/// 菜单栏图标和菜单。
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let controller: AppController
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var images: [String: NSImage] = [:]
    private var cancellable: AnyCancellable?

    private let pasteItem: NSMenuItem
    private let setupItem: NSMenuItem

    init(controller: AppController) {
        self.controller = controller
        pasteItem = ActionMenuItem("粘贴上一条") { controller.pasteLast() }
        setupItem = ActionMenuItem("继续完成设置…") { controller.openOnboarding() }
        super.init()

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(setupItem)
        menu.addItem(pasteItem)
        menu.addItem(ActionMenuItem("历史记录") { controller.openHistory() })
        menu.addItem(ActionMenuItem("打开录音文件夹") { controller.history.openRecordingsFolder() })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("设置…") { controller.openSettings() })
        menu.addItem(ActionMenuItem("退出 \(AppInfo.name)") { NSApp.terminate(nil) })
        item.menu = menu

        // objectWillChange 在变化之前发出，等下一轮再读新值。
        cancellable = controller.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateIcon() } }
        updateIcon()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        pasteItem.isEnabled = controller.history.latestText != nil
        setupItem.isHidden = controller.issues.isEmpty
    }

    private func updateIcon() {
        let (name, label): (String, String)
        switch controller.activity {
        case .recording: (name, label) = ("recording", "录音中")
        case .transcribing: (name, label) = ("transcribing", "转写中")
        case .idle: (name, label) = controller.issues.isEmpty ? ("idle", "空闲") : ("setup", "需要设置")
        }
        guard let button = item.button else { return }
        let picture = image(name)
        if button.image !== picture { button.image = picture }
        button.toolTip = "\(AppInfo.name)：\(label)"
        button.setAccessibilityLabel("\(AppInfo.name)，\(label)")
    }

    private func image(_ name: String) -> NSImage? {
        if let cached = images[name] { return cached }
        let symbols = ["idle": "mic", "recording": "mic.fill", "transcribing": "ellipsis", "setup": "mic.badge.xmark"]
        let image = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icons").flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: symbols[name] ?? "mic", accessibilityDescription: nil)
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true   // 由系统按深色、浅色模式着色
        images[name] = image
        return image
    }
}

/// 点击时执行闭包的菜单项。
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { handler() }
}
