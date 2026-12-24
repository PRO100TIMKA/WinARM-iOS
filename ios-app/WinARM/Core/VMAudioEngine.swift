import Foundation
import AVFoundation

final class VMAudioEngine {
    private let engine = AVAudioEngine()
    private let ring = AudioRingBuffer(capacityFrames: 24576)
    private var sourceNode: AVAudioSourceNode?
    private var isStarted = false
    private var interruptionObserver: NSObjectProtocol?
    private(set) var samplesPlayed: Int64 = 0
    private var convertScratch = [Float](repeating: 0, count: 8192)

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func start() {
        guard !isStarted else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setPreferredSampleRate(48000)
        // 20 ms buffer cuts audio render wakeups 4x vs 5 ms, freeing CPU headroom for QEMU TCG/TCTI.
        try? session.setPreferredIOBufferDuration(0.020)
        try? session.setActive(true)

        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self = self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .ended && self.isStarted && !self.engine.isRunning {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    try? self.engine.start()
                }
            }
        }

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else { return }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let read = self.ring.pop(into: left, right: right, frames: Int(frameCount))
            self.samplesPlayed += Int64(read)
            return noErr
        }
        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try? engine.start()
        isStarted = true
    }

    func stop() {
        guard isStarted else { return }
        engine.stop()
        if let node = sourceNode {
            engine.detach(node)
            sourceNode = nil
        }
        ring.clear()
        isStarted = false
    }

    func enqueuePCM(data: UnsafeRawPointer, numBytes: Int, sampleRate: Int,
                    channels: Int, bitsPerSample: Int, isFloat: Bool, isSigned: Bool) {
        guard numBytes > 0, channels > 0, bitsPerSample > 0 else { return }
        let bytesPerSample = bitsPerSample / 8
        let frameBytes = bytesPerSample * channels
        guard frameBytes > 0 else { return }
        let frames = numBytes / frameBytes
        guard frames > 0 else { return }

        if convertScratch.count < frames * 2 {
            convertScratch = [Float](repeating: 0, count: frames * 2)
        }

        if isFloat && bitsPerSample == 32 {
            let src = data.assumingMemoryBound(to: Float.self)
            for i in 0..<frames {
                let l = src[i * channels]
                let r = channels >= 2 ? src[i * channels + 1] : l
                convertScratch[i * 2] = l
                convertScratch[i * 2 + 1] = r
            }
        } else if bitsPerSample == 16 && isSigned {
            let src = data.assumingMemoryBound(to: Int16.self)
            let inv: Float = 1.0 / 32768.0
            for i in 0..<frames {
                let l = Float(src[i * channels]) * inv
                let r = channels >= 2 ? Float(src[i * channels + 1]) * inv : l
                convertScratch[i * 2] = l
                convertScratch[i * 2 + 1] = r
            }
        } else if bitsPerSample == 32 && isSigned {
            let src = data.assumingMemoryBound(to: Int32.self)
            let inv: Float = 1.0 / 2147483648.0
            for i in 0..<frames {
                let l = Float(src[i * channels]) * inv
                let r = channels >= 2 ? Float(src[i * channels + 1]) * inv : l
                convertScratch[i * 2] = l
                convertScratch[i * 2 + 1] = r
            }
        } else {
            return
        }

        convertScratch.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                ring.pushInterleaved(leftRight: base, frames: frames)
            }
        }
    }
}
