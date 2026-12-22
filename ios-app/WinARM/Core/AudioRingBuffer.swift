import Foundation

/// Single-producer / single-consumer lock-free float32 interleaved stereo ring buffer.
final class AudioRingBuffer {
    private let capacityFrames: Int
    private let channels: Int = 2
    private var storage: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private let lock = NSLock()

    init(capacityFrames: Int = 16384) {
        self.capacityFrames = capacityFrames
        self.storage = [Float](repeating: 0, count: capacityFrames * 2)
    }

    func pushInterleaved(leftRight: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        lock.lock()
        let avail = capacityFrames - (writeIndex - readIndex)
        let toWrite = min(frames, avail)
        for i in 0..<toWrite {
            let slot = ((writeIndex + i) % capacityFrames) * channels
            storage[slot] = leftRight[i * 2]
            storage[slot + 1] = leftRight[i * 2 + 1]
        }
        writeIndex += toWrite
        lock.unlock()
    }

    func pop(into left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        lock.lock()
        let available = writeIndex - readIndex
        let toRead = min(frames, available)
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
        lock.unlock()
        return toRead
    }

    func clear() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        lock.unlock()
    }
}
