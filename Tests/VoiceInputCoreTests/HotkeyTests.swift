import Foundation
import Testing
@testable import VoiceInputCore

struct HotkeyTests {
    private func run(_ events: [(HotkeyMachine.Event, TimeInterval)]) -> ([HotkeyMachine.Action], HotkeyMachine.State) {
        var machine = HotkeyMachine()
        var actions: [HotkeyMachine.Action] = []
        for (event, time) in events { actions += machine.handle(event, at: time) }
        return (actions, machine.state)
    }

    @Test func normalPress() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.rightOptionUp, 2)])
        #expect(actions == [.beginCapture, .confirm, .finish(.released)])
        #expect(state == .idle)
    }

    @Test func shortPressDoesNotTrigger() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.rightOptionUp, 0.3)])
        #expect(actions == [.beginCapture, .cancel(.tooShort, wasConfirmed: false)])
        #expect(state == .idle)
    }

    @Test func releaseJustAfterThresholdBeforeTimerFires() {
        let (actions, _) = run([(.rightOptionDown(clean: true), 0), (.rightOptionUp, 0.31), (.thresholdReached, 0.32)])
        #expect(actions == [.beginCapture, .confirm, .finish(.released)])
    }

    @Test func optionCombinationCancelsAndStaysQuietUntilRelease() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.otherKey, 0.1), (.thresholdReached, 0.3),
                                    (.otherKey, 0.5), (.rightOptionUp, 1), (.rightOptionDown(clean: true), 2)])
        #expect(actions == [.beginCapture, .cancel(.otherKey, wasConfirmed: false), .beginCapture])
        #expect(state == .pressing(since: 2))
    }

    @Test func escapeAndOtherKeyWhileRecording() {
        for (event, reason) in [(HotkeyMachine.Event.escape, HotkeyMachine.CancelReason.escape), (.otherKey, .otherKey)] {
            let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (event, 1)])
            #expect(actions == [.beginCapture, .confirm, .cancel(reason, wasConfirmed: true)])
            #expect(state == .waitingForRelease)
        }
    }

    @Test func combinationWithOtherModifierHeldIsIgnored() {
        let (actions, state) = run([(.rightOptionDown(clean: false), 0), (.thresholdReached, 0.3), (.rightOptionUp, 1)])
        #expect(actions == [])
        #expect(state == .idle)
    }

    @Test func limitAndInterruption() {
        for (event, reason) in [(HotkeyMachine.Event.limitReached, HotkeyMachine.FinishReason.limitReached), (.interrupted, .interrupted)] {
            let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (event, 5), (.rightOptionUp, 6)])
            #expect(actions == [.beginCapture, .confirm, .finish(reason)])
            #expect(state == .idle)
        }
    }

    @Test func missedReleaseRecoversOnNextPress() {
        let (actions, state) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.interrupted, 5),
                                    (.rightOptionDown(clean: true), 60)])
        #expect(actions.last == .beginCapture)
        #expect(state == .pressing(since: 60))
        let (again, _) = run([(.rightOptionDown(clean: true), 0), (.thresholdReached, 0.3), (.rightOptionDown(clean: true), 9)])
        #expect(again == [.beginCapture, .confirm, .finish(.released), .beginCapture])
    }

    @Test func modifierFlags() {
        let option: UInt64 = 0x80000
        #expect(ModifierFlags.isRightOptionDown(flags: option | 0x40))
        #expect(!ModifierFlags.isRightOptionDown(flags: option | 0x20), "右边松开、左边还按着")
        #expect(!ModifierFlags.isRightOptionDown(flags: 0x100))
        #expect(ModifierFlags.isRightOptionDown(flags: option), "没有左右标志时按总标志判断")
        #expect(ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x10000), "大写锁定不算")
        #expect(!ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x20))
        #expect(!ModifierFlags.isOnlyRightOption(flags: option | 0x40 | 0x100000))
    }

    @Test func watchdog() {
        var dog = ReleaseWatchdog()
        #expect(!(0..<10).contains { _ in dog.poll(isDown: false) }, "从没查到过按下，就不可信")
        let first = dog.poll(isDown: true)
        let second = dog.poll(isDown: false)
        let third = dog.poll(isDown: true)
        let fourth = dog.poll(isDown: false)
        let fifth = dog.poll(isDown: false)
        #expect(!first)
        #expect(!second)
        #expect(!third)
        #expect(!fourth)
        #expect(fifth)
    }
}
