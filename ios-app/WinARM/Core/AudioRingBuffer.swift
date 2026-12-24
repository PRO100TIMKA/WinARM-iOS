import Foundation
import os

/// Low-overhead stereo float32 ring buffer synchronized with os_unfair_lock
/// (safe for real-time AVAudioSourceNode render callback without ObjC NSLock overhead).
final class AudioRingBuffer {
    private let capacityFrames: Int
    private let channels: Int = 2
    private var storage: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var lock = os_unfair_lock()

    init(capacityFrames: Int = 24576) {
        self.capacityFrames = capacityFrames
        self.storage = [Float](repeating: 0, count: capacityFrames * 2)
    }

    func pushInterleaved(leftRight: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        os_unfair_lock_lock(&lock)
        let avail = capacityFrames - (writeIndex - readIndex)
        let toWrite = min(frames, max(0, avail))
        for i in 0..<toWrite {
            let slot = ((writeIndex + i) % capacityFrames) * channels
            storage[slot] = leftRight[i * 2]
            storage[slot + 1] = leftRight[i * 2 + 1]
        }
        writeIndex += toWrite
        os_unfair_lock_unlock(&lock)
    }

    func pop(into left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        os_unfair_lock_lock(&lock)
        let available = writeIndex - readIndex
        let toRead = min(frames, max(0, available))
        for i in 0..<toRead {
            let slot = ((readIndex + i) % capacityFrames) * channels
            left[i] = storage[slot]
            right[i] = storage[slot + 1]
        }
        if toRead < frames {
            for i in toRead..<frames {
                left[i] = 0
                right[i] = 0
            }
        }
        readIndex += toRead
        if readIndex > capacityFrames * 64 && readIndex == writeIndex {
            readIndex = 0
            writeIndex = 0
        }
        os_unfair_lock_unlock(&lock)
        return toRead
    }

    func clear() {
        os_unfair_lock_lock(&lock)
        readIndex = 0
        writeIndex = 0
        os_unfair_lock_unlock(&lock)
    }
}
