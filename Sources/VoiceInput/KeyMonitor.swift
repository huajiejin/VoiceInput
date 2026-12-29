import CoreGraphics
import Foundation
import VoiceInputCore

/// 监听键盘。使用只读的 CGEventTap（listenOnly），不会拦截或改动任何按键。
@MainActor
final class KeyMonitor {
    enum Input: Equatable {
        case rightOptionDown(clean: Bool)
        case rightOptionUp
        case escape
        case otherKey
    }

    /// 本程序模拟的按键带有这个标记，监听时跳过。
    static let syntheticEventTag: Int64 = 0x566F_6963   // "Voic"

    var onInput: ((Input) -> Void)?

    /// 监听到的右 Option 状态。
    private(set) var isRightOptionDown = false
    /// 启动监听后是否真的收到过事件。新系统上没有权限时，tap 也可能创建成功但收不到任何事件。
    private(set) var hasReceivedEvents = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    /// 开始监听；已经在监听时，确保它没有被系统停用。返回是否成功。
    @discardableResult
    func start() -> Bool {
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: keyMonitorCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let loopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = loopSource
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        isRightOptionDown = false
        hasReceivedEvents = false
    }

    /// 查到右 Option 其实已经松开时调用。
    func markReleased() { isRightOptionDown = false }

    /// 不依赖监听权限，直接查询右 Option 现在是否按着。
    static var isRightOptionPhysicallyDown: Bool {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(ModifierFlags.rightOptionKeyCode))
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        AppInfo.log.notice("event tap re-enabled")
    }

    fileprivate func handle(type: CGEventType, keyCode: Int64, flags: UInt64, tag: Int64) {
        guard tag != Self.syntheticEventTag else { return }
        hasReceivedEvents = true

        if type == .keyDown {
            onInput?(keyCode == ModifierFlags.escapeKeyCode ? .escape : .otherKey)
            return
        }
        // flagsChanged
        if keyCode == ModifierFlags.rightOptionKeyCode {
            isRightOptionDown = ModifierFlags.isRightOptionDown(flags: flags)
            onInput?(isRightOptionDown ? .rightOptionDown(clean: ModifierFlags.isOnlyRightOption(flags: flags)) : .rightOptionUp)
        } else if isRightOptionDown, !ModifierFlags.isOnlyRightOption(flags: flags) {
            onInput?(.otherKey)   // 又按了 ⌘、⇧、⌃ 或左 Option
        }
    }
}

private func keyMonitorCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let result = Unmanaged.passUnretained(event)
    guard let userInfo else { return result }
    let monitor = Unmanaged<KeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()

    // 回调注册在主线程的 RunLoop 上。
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.reenable() }
        return result
    }
    guard type == .keyDown || type == .flagsChanged else { return result }
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    let tag = event.getIntegerValueField(.eventSourceUserData)
    let flags = event.flags.rawValue
    MainActor.assumeIsolated { monitor.handle(type: type, keyCode: keyCode, flags: flags, tag: tag) }
    return result
}
