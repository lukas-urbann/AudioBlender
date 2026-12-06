import Foundation
import os

// Gain handed from the main thread to the audio thread without data races.
// The audio thread never waits: if the lock is busy it keeps the previous gain for one buffer.
struct SharedGain {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let target: UnsafeMutablePointer<Float>

    // Only touched by the audio thread.
    private let current: UnsafeMutablePointer<Float>

    init(_ gain: Float) {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())

        target = .allocate(capacity: 1)
        target.initialize(to: gain)

        current = .allocate(capacity: 1)
        current.initialize(to: gain)
    }

    func deallocate() {
        lock.deallocate()
        target.deallocate()
        current.deallocate()
    }

    // MARK: - Main thread

    var targetGain: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return target.pointee
    }

    func setTargetGain(_ gain: Float) {
        os_unfair_lock_lock(lock)
        target.pointee = gain
        os_unfair_lock_unlock(lock)
    }

    // MARK: - Audio thread

    // The gain to ramp from and to over the next buffer.
    func nextRamp() -> (start: Float, end: Float) {
        let start = current.pointee
        var end = start

        if os_unfair_lock_trylock(lock) {
            end = target.pointee
            os_unfair_lock_unlock(lock)
        }

        current.pointee = end
        return (start, end)
    }
}
