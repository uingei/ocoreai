// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// ``ResumeOnce``: the exactly-once gate every SDK-callback continuation deadline
/// race rides on (12-04 review: SpeechTools / ScreenshotService / PersonalVoiceTTS).
/// A double resume is a crash and a missed resume parks the caller forever, so both
/// halves are pinned by exact value.

import Foundation
import Testing

@testable import ocoreai

private final class FireCounter: @unchecked Sendable {
    // Justification: every mutation is under `lock`; reads take the same lock.
    private let lock = NSLock()
    private var _value = 0

    func bump() {
        lock.lock()
        _value += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
}

struct ResumeOnceTests {
    @Test("first fire wins and runs the body once; later fires are no-ops")
    func firstFireWins() {
        let box = ResumeOnce()
        let counter = FireCounter()
        #expect(box.fire { counter.bump() } == true)
        #expect(box.fire { counter.bump() } == false)
        #expect(box.fire { counter.bump() } == false)
        #expect(counter.value == 1)
    }

    @Test("concurrent fires elect exactly one winner")
    func concurrentFiresElectOne() async throws {
        let box = ResumeOnce()
        let counter = FireCounter()
        var winners = 0
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0 ..< 64 {
                group.addTask { box.fire { counter.bump() } }
            }
            for await won in group where won {
                winners += 1
            }
        }
        #expect(winners == 1)
        #expect(counter.value == 1)
    }
}
