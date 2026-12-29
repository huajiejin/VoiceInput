import XCTest
@testable import VoiceInputCore

final class HotkeyTests: XCTestCase {
    private func run(_ events: [(HotkeyMachine.Event, TimeInterval)]) -> ([HotkeyMachine.Action], HotkeyMachine.State) {
        var machine = HotkeyMachine()
        var actions: [HotkeyMachine.Action] = []
        for (event, time) in events { actions += machine.handle(event, at: time) }
        return (actions, machine.state)
    }

    func testNormalPress() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.rightOptionUp, 2)])
        XCTAssertEqual(actions, [.beginCapture, .confirm, .finish(.released)])
        XCTAssertEqual(state, .idle)
    }

    func testShortPressDoesNotTrigger() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.rightOptionUp, 0.3)])
        XCTAssertEqual(actions, [.beginCapture, .cancel(.tooShort, wasConfirmed: false)])
        XCTAssertEqual(state, .idle)
    }

    func testReleaseJustAfterThresholdBeforeTimerFires() {
        let (actions, _) = run([(.rightOptionDown(clean: true), 0), (.rightOptionUp, 0.31), (.thresholdReached, 0.32)])
        XCTAssertEqual(actions, [.beginCapture, .confirm, .finish(.released)])
    }

    func testOptionCombinationCancelsAndStaysQuietUntilRelease() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.otherKey, 0.1), (.thresholdReached, 0.3),
                                    (.otherKey, 0.5), (.rightOptionUp, 1), (.rightOptionDown(clean: true), 2)])
        XCTAssertEqual(actions, [.beginCapture, .cancel(.otherKey, wasConfirmed: false), .beginCapture])
        XCTAssertEqual(state, .pressing(since: 2))
    }

    func testEscapeAndOtherKeyWhileRecording() {
        for (event, reason) in [(HotkeyMachine.Event.escape, HotkeyMachine.CancelReason.escape), (.otherKey, .otherKey)] {
            let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (event, 1)])
            XCTAssertEqual(actions, [.beginCapture, .confirm, .cancel(reason, wasConfirmed: true)])
            XCTAssertEqual(state, .waitingForRelease)
        }
    }

    func testCombinationWithOtherModifierHeldIsIgnored() {
        let (actions, state) = run([(.rightOptionDown(clean: false), 0), (.thresholdReached, 0.3), (.rightOptionUp, 1)])
        XCTAssertEqual(actions, [])
        XCTAssertEqual(state, .idle)
    }

    func testLimitAndInterruption() {
        for (event, reason) in [(HotkeyMachine.Event.limitReached, HotkeyMachine.FinishReason.limitReached), (.interrupted, .interrupted)] {
            let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (event, 5), (.rightOptionUp, 6)])
            XCTAssertEqual(actions, [.beginCapture, .confirm, .finish(reason)])
            XCTAssertEqual(state, .idle)
        }
    }

    func testMissedReleaseRecoversOnNextPress() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.interrupted, 5),
                                    (.rightOptionDown(clean: true), 60)])
        XCTAssertEqual(actions.last, .beginCapture)
        XCTAssertEqual(state, .pressing(since: 60))
        let (again, _) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.rightOptionDown(clean: true), 9)])
        XCTAssertEqual(again, [.beginCapture, .confirm, .finish(.released), .beginCapture])
    }

    func testModifierFlags() {
        let option: UInt64 = 0x80000
        XCTAssertTrue(ModifierFlags.isRightOptionDown(flags: option | 0x40))
        XCTAssertFalse(ModifierFlags.isRightOptionDown(flags: option | 0x20), "右边松开、左边还按着")
        XCTAssertFalse(ModifierFlags.isRightOptionDown(flags: 0x100))
        XCTAssertTrue(ModifierFlags.isRightOptionDown(flags: option), "没有左右标志时按总标志判断")
        XCTAssertTrue(ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x10000), "大写锁定不算")
        XCTAssertFalse(ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x20))
        XCTAssertFalse(ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x100000))
    }

    func testWatchdog() {
        var dog = ReleaseWatchdog()
        XCTAssertFalse((0..<10).contains { _ in dog.poll(isDown: false) }, "从没查到过按下，就不可信")
        XCTAssertFalse(dog.poll(isDown: true))
        XCTAssertFalse(dog.poll(isDown: false))
        XCTAssertFalse(dog.poll(isDown: true))
        XCTAssertFalse(dog.poll(isDown: false))
        XCTAssertTrue(dog.poll(isDown: false))
    }
}
