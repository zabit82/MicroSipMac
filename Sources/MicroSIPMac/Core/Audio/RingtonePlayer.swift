import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

public final class RingtonePlayer: @unchecked Sendable {
    private let lock = NSLock()
    private let deviceIDResolver: @Sendable (String) -> AudioDeviceID?
    private let timerQueue = DispatchQueue(label: "com.microsipmac.audio.ringtone-timer")

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var stopWorkItem: DispatchWorkItem?
    private var ringing = false

    public init(
        deviceIDResolver: @escaping @Sendable (String) -> AudioDeviceID? = {
            AudioDeviceManager.coreAudioDeviceID(forUID: $0)
        }
    ) {
        self.deviceIDResolver = deviceIDResolver
    }

    deinit {
        stopRinging()
    }

    public var isRinging: Bool {
        lock.withLock { ringing }
    }

    public func startRinging(deviceUID: String?, customFilePath: String?) {
        startPlayback(deviceUID: deviceUID, customFilePath: customFilePath, testDuration: nil)
    }

    public func playTestRingtone(deviceUID: String?, customFilePath: String?) {
        startPlayback(deviceUID: deviceUID, customFilePath: customFilePath, testDuration: 2.0)
    }

    public func stopRinging() {
        let resources = lock.withLock { () -> (AVAudioEngine?, AVAudioPlayerNode?, DispatchWorkItem?) in
            let currentEngine = engine
            let currentPlayer = playerNode
            let currentWorkItem = stopWorkItem
            engine = nil
            playerNode = nil
            stopWorkItem = nil
            ringing = false
            return (currentEngine, currentPlayer, currentWorkItem)
        }

        resources.2?.cancel()
        resources.1?.stop()
        if let engineToStop = resources.0 {
            engineToStop.stop()
            engineToStop.reset()
        }
    }

    // MARK: - Playback Setup

    private func startPlayback(deviceUID: String?, customFilePath: String?, testDuration: TimeInterval?) {
        stopRinging()

        guard let buffer = makeRingBuffer(
            customFilePath: customFilePath,
            isTestMode: testDuration != nil
        ) else {
            return
        }

        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)

        if let uid = deviceUID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !uid.isEmpty,
           let deviceID = deviceIDResolver(uid),
           let outputUnit = newEngine.outputNode.audioUnit {
            var mutableDeviceID = deviceID
            _ = AudioUnitSetProperty(
                outputUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: buffer.format)
        newEngine.prepare()

        do {
            try newEngine.start()
        } catch {
            newEngine.stop()
            newEngine.reset()
            return
        }

        let options: AVAudioPlayerNodeBufferOptions = testDuration == nil ? .loops : []
        newPlayer.scheduleBuffer(buffer, at: nil, options: options)
        newPlayer.play()

        var scheduledStop: DispatchWorkItem?
        if let duration = testDuration {
            let workItem = DispatchWorkItem { [weak self] in
                self?.stopRinging()
            }
            scheduledStop = workItem
            timerQueue.asyncAfter(deadline: .now() + duration, execute: workItem)
        }

        lock.withLock {
            engine = newEngine
            playerNode = newPlayer
            stopWorkItem = scheduledStop
            ringing = true
        }
    }

    private func makeRingBuffer(customFilePath: String?, isTestMode: Bool) -> AVAudioPCMBuffer? {
        if let rawPath = customFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawPath.isEmpty,
           FileManager.default.fileExists(atPath: rawPath),
           let customBuffer = loadAudioFileBuffer(path: rawPath, maxDurationSeconds: isTestMode ? 2.0 : 30.0) {
            return customBuffer
        }

        // Classic dual-tone ring cadence: 440 Hz + 480 Hz, 1.0s on / 2.0s off (1.0s off for 2s test).
        return synthesizeDualToneBuffer(
            sampleRate: 44_100,
            toneDurationSeconds: 1.0,
            silenceDurationSeconds: isTestMode ? 1.0 : 2.0
        )
    }

    private func loadAudioFileBuffer(path: String, maxDurationSeconds: Double) -> AVAudioPCMBuffer? {
        let url = URL(fileURLWithPath: path)
        guard let file = try? AVAudioFile(forReading: url) else {
            return nil
        }

        let format = file.processingFormat
        guard format.sampleRate > 0, file.length > 0 else {
            return nil
        }

        let maxFrames = Int64(format.sampleRate * maxDurationSeconds)
        let frameCount = AVAudioFrameCount(min(file.length, maxFrames))
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return nil
        }

        do {
            try file.read(into: buffer, frameCount: frameCount)
            return buffer.frameLength > 0 ? buffer : nil
        } catch {
            return nil
        }
    }

    private func synthesizeDualToneBuffer(
        sampleRate: Double,
        toneDurationSeconds: Double,
        silenceDurationSeconds: Double
    ) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            return nil
        }

        let toneFrames = Int(sampleRate * toneDurationSeconds)
        let silenceFrames = Int(sampleRate * silenceDurationSeconds)
        let totalFrames = toneFrames + silenceFrames
        guard totalFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let samples = buffer.floatChannelData?[0] else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(totalFrames)

        let freqA = 440.0
        let freqB = 480.0
        let amplitude: Double = 0.22
        let fadeFrames = min(Int(sampleRate * 0.015), toneFrames / 4)
        let twoPi = 2.0 * Double.pi

        for i in 0..<toneFrames {
            let t = Double(i) / sampleRate
            var envelope = 1.0
            if fadeFrames > 0 {
                if i < fadeFrames {
                    envelope = Double(i) / Double(fadeFrames)
                } else if i >= toneFrames - fadeFrames {
                    envelope = Double(toneFrames - i) / Double(fadeFrames)
                }
            }
            let sample = (sin(twoPi * freqA * t) + sin(twoPi * freqB * t)) * amplitude * envelope
            samples[i] = Float(sample)
        }

        for i in toneFrames..<totalFrames {
            samples[i] = 0.0
        }

        return buffer
    }
}
