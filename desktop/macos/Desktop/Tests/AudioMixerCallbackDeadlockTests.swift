import XCTest
@testable import Omi_Computer

/// Regression tests for the AudioMixer callback-while-locked deadlock (D1b).
///
/// Before the fix, `processBuffers` invoked `onMixedChunk` while holding
/// `bufferLock` (non-reentrant NSLock). A callback that re-entered `stop()` or
/// `setMicAudio()` would deadlock because those methods also acquire the lock.
///
/// After the fix the callback is invoked outside the lock, so re-entrant calls
/// complete without deadlocking.
final class AudioMixerCallbackDeadlockTests: XCTestCase {

    private var now: CFAbsoluteTime = 1000.0
    private func fakeClock() -> CFAbsoluteTime { now }

    private func audioChunk(value: Int16 = 1000, byteCount: Int = 3200) -> Data {
        let sampleCount = byteCount / 2
        var samples = [Int16](repeating: value, count: sampleCount)
        return samples.withUnsafeMutableBufferPointer { Data(buffer: $0) }
    }

    /// Callback that calls `stop()` must not deadlock.
    func testCallbackCallingStopDoesNotDeadlock() {
        let mixer = AudioMixer(outputMode: .mono, clock: fakeClock)
        let expectation = expectation(description: "callback invoked")

        mixer.start { [weak mixer] _ in
            // Re-enter stop() from inside the callback — would deadlock with the old code.
            mixer?.stop()
            expectation.fulfill()
        }

        // Trigger mixing: advance past stall timeout so one source can produce output.
        now += 2.1
        mixer.setMicAudio(audioChunk(value: 500))

        waitForExpectations(timeout: 2.0) { error in
            XCTAssertNil(error, "Callback calling stop() deadlocked or timed out: \(error!)")
        }
    }

    /// Callback that calls `setMicAudio()` must not deadlock.
    func testCallbackCallingSetMicAudioDoesNotDeadlock() {
        let mixer = AudioMixer(outputMode: .mono, clock: fakeClock)
        var callCount = 0
        let expectation = expectation(description: "second chunk received")

        mixer.start { [weak mixer] _ in
            callCount += 1
            if callCount == 1 {
                // Re-enter setMicAudio() from inside the callback.
                // This would deadlock with the old implementation.
                mixer?.setMicAudio(Data(repeating: 0, count: 3200))
            } else {
                expectation.fulfill()
            }
        }

        now += 2.1
        mixer.setMicAudio(audioChunk(value: 300))

        waitForExpectations(timeout: 2.0) { error in
            XCTAssertNil(error, "Callback calling setMicAudio() deadlocked or timed out: \(error!)")
        }
    }

    /// stop() flush callback is invoked outside the lock (no deadlock on re-entry).
    func testStopFlushCallbackDoesNotDeadlock() {
        let mixer = AudioMixer(outputMode: .mono, clock: fakeClock)
        var receivedFlush = false

        mixer.start { [weak mixer] _ in
            receivedFlush = true
            // Re-enter stop() — should be safe now.
            mixer?.stop()
        }

        // Add sub-threshold data so the flush on stop() produces output.
        mixer.setMicAudio(audioChunk(value: 100, byteCount: 1000))
        mixer.setSystemAudio(audioChunk(value: 100, byteCount: 1000))

        // stop() triggers flush; callback is invoked outside the lock.
        mixer.stop()

        XCTAssertTrue(receivedFlush, "Flush callback was not invoked on stop()")
    }
}
