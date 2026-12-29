import Foundation

/// 右 Option 的按住说话逻辑。不涉及系统接口，时间由外部传入，方便测试。
///
/// 按下后立即开始采集（否则会丢掉开头的字），但按住满 `threshold` 才算有效；
/// 期间按下其他键或 Esc 则取消，直到右 Option 松开之前都不再响应。
public struct HotkeyMachine: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// `clean` 表示按下时没有同时按着其他修饰键。
        case rightOptionDown(clean: Bool)
        case rightOptionUp
        case otherKey
        case escape
        /// 按住时间到了 `threshold`。
        case thresholdReached
        /// 达到单次录音上限。
        case limitReached
        /// 锁屏、睡眠、切换用户、麦克风断开等，必须结束录音。
        case interrupted
    }

    public enum CancelReason: Equatable, Sendable {
        case tooShort, otherKey, escape, interrupted
    }

    public enum FinishReason: Equatable, Sendable {
        case released, limitReached, interrupted
    }

    public enum Action: Equatable, Sendable {
        /// 开始采集声音，还不能算数。
        case beginCapture
        /// 按够时间了，正式开始录音。
        case confirm
        case cancel(CancelReason, wasConfirmed: Bool)
        case finish(FinishReason)
    }

    public enum State: Equatable, Sendable {
        case idle
        case pressing(since: TimeInterval)
        case recording
        /// 已经取消或结束，但右 Option 还没松开。
        case waitingForRelease
    }

    public private(set) var state: State = .idle
    public let threshold: TimeInterval

    public init(threshold: TimeInterval = 0.3) { self.threshold = threshold }

    public mutating func handle(_ event: Event, at now: TimeInterval) -> [Action] {
        switch (state, event) {
        case (.idle, .rightOptionDown(let clean)):
            guard clean else {
                state = .waitingForRelease
                return []
            }
            state = .pressing(since: now)
            return [.beginCapture]

        case (.pressing(let since), .rightOptionUp):
            state = .idle
            if now - since > threshold { return [.confirm, .finish(.released)] }
            return [.cancel(.tooShort, wasConfirmed: false)]
        case (.pressing, .thresholdReached):
            state = .recording
            return [.confirm]
        case (.pressing, .otherKey):
            state = .waitingForRelease
            return [.cancel(.otherKey, wasConfirmed: false)]
        case (.pressing, .escape):
            state = .waitingForRelease
            return [.cancel(.escape, wasConfirmed: false)]
        case (.pressing, .interrupted):
            state = .waitingForRelease
            return [.cancel(.interrupted, wasConfirmed: false)]

        case (.recording, .rightOptionUp):
            state = .idle
            return [.finish(.released)]
        case (.recording, .rightOptionDown(let clean)):
            // 录音中又收到按下，说明漏掉了松开事件：结束这一次，再开始新的。
            state = .idle
            return [.finish(.released)] + handle(.rightOptionDown(clean: clean), at: now)
        case (.recording, .otherKey):
            state = .waitingForRelease
            return [.cancel(.otherKey, wasConfirmed: true)]
        case (.recording, .escape):
            state = .waitingForRelease
            return [.cancel(.escape, wasConfirmed: true)]
        case (.recording, .limitReached):
            state = .waitingForRelease
            return [.finish(.limitReached)]
        case (.recording, .interrupted):
            state = .waitingForRelease
            return [.finish(.interrupted)]

        case (.waitingForRelease, .rightOptionUp):
            state = .idle
            return []
        case (.waitingForRelease, .rightOptionDown(let clean)):
            // 又收到按下，说明中间漏掉了松开事件。
            state = .idle
            return handle(.rightOptionDown(clean: clean), at: now)

        default:
            return []
        }
    }
}

/// 从键盘事件的标志位判断右 Option 的状态。
public enum ModifierFlags {
    public static let rightOptionKeyCode: Int64 = 61
    public static let escapeKeyCode: Int64 = 53

    // 与设备相关的标志位（IOKit 的 NX_DEVICE*KEYMASK），能区分左右。
    static let leftOptionBit: UInt64 = 0x20
    static let rightOptionBit: UInt64 = 0x40
    // 与设备无关的标志位（CGEventFlags）。
    static let shift: UInt64 = 0x0002_0000
    static let control: UInt64 = 0x0004_0000
    static let option: UInt64 = 0x0008_0000
    static let command: UInt64 = 0x0010_0000

    /// 收到 keyCode 61 的 flagsChanged 时，右 Option 现在是不是按着。
    public static func isRightOptionDown(flags: UInt64) -> Bool {
        if flags & (leftOptionBit | rightOptionBit) != 0 { return flags & rightOptionBit != 0 }
        // 个别键盘或改键软件不带左右标志，只能看总的 Option 标志。
        return flags & option != 0
    }

    /// 除右 Option 外没有按着其他修饰键（大写锁定不算）。
    public static func isOnlyRightOption(flags: UInt64) -> Bool {
        flags & (shift | control | command | leftOptionBit) == 0
    }

    /// 有任何会影响 ⌘V 的修饰键按着。
    public static func hasAnyModifier(flags: UInt64) -> Bool {
        flags & (shift | control | option | command) != 0
    }
}

/// 定时查看按键是否真的还按着，弥补漏掉的松开事件。
///
/// 只有在这次按住期间查到过「按着」，之后的「没按着」才可信；
/// 这样即使查询接口在某些键盘上不准，也不会误停录音。
public struct ReleaseWatchdog: Equatable, Sendable {
    private var seenDown = false
    private var missCount = 0
    public init() {}

    public mutating func reset() { self = ReleaseWatchdog() }

    /// 返回 true 表示右 Option 已经松开，但没有收到事件。
    public mutating func poll(isDown: Bool) -> Bool {
        if isDown {
            seenDown = true
            missCount = 0
            return false
        }
        guard seenDown else { return false }
        missCount += 1
        return missCount >= 2
    }
}
