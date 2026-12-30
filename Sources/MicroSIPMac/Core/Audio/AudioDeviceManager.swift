import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

public struct AudioDeviceResolution: Equatable, Sendable {
    public var captureDevice: AudioDeviceInfo?
    public var playbackDevice: AudioDeviceInfo?
    public var ringtoneDevice: AudioDeviceInfo?
    public var fellBackToDefault: Bool
    public var fallbackReason: String?

    public init(
        captureDevice: AudioDeviceInfo?,
        playbackDevice: AudioDeviceInfo?,
        ringtoneDevice: AudioDeviceInfo?,
        fellBackToDefault: Bool,
        fallbackReason: String?
    ) {
        self.captureDevice = captureDevice
        self.playbackDevice = playbackDevice
        self.ringtoneDevice = ringtoneDevice
        self.fellBackToDefault = fellBackToDefault
        self.fallbackReason = fallbackReason
    }
}

public protocol AudioDeviceManaging: Sendable {
    var devicesChanged: AsyncStream<[AudioDeviceInfo]> { get }
    func currentDevices() -> [AudioDeviceInfo]
    func coreAudioDeviceID(forUID uid: String) -> AudioDeviceID?
    func resolveSelection(
        savedInputUID: String?,
        savedOutputUID: String?,
        savedRingtoneUID: String?,
        available: [AudioDeviceInfo]
    ) -> AudioDeviceResolution
    func matchPjsipDeviceIndex(
        for device: AudioDeviceInfo?,
        in pjsipDevices: [PjsipAudioDevice],
        isInput: Bool
    ) -> Int32
    func startMicTest(deviceUID: String?, onLevel: @escaping @Sendable (Float) -> Void) throws
    func stopMicTest()
}

public final class AudioDeviceManager: AudioDeviceManaging, @unchecked Sendable {
    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.microsipmac.audio.coreaudio-listener")
    private var continuations: [UUID: AsyncStream<[AudioDeviceInfo]>.Continuation] = [:]
    private var registeredListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var micTestEngine: AVAudioEngine?

    public init() {
        registerCoreAudioListeners()
    }

    deinit {
        unregisterCoreAudioListeners()
        stopMicTest()
        let activeContinuations = lock.withLock { () -> [AsyncStream<[AudioDeviceInfo]>.Continuation] in
            let values = Array(continuations.values)
            continuations.removeAll()
            return values
        }
        for continuation in activeContinuations {
            continuation.finish()
        }
    }

    public var devicesChanged: AsyncStream<[AudioDeviceInfo]> {
        let id = UUID()
        return AsyncStream { [weak self] continuation in
            guard let self else {
                continuation.finish()
                return
            }
            self.lock.withLock {
                self.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock {
                    _ = self.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func currentDevices() -> [AudioDeviceInfo] {
        Self.enumerateCoreAudioDevices()
    }

    public func coreAudioDeviceID(forUID uid: String) -> AudioDeviceID? {
        Self.coreAudioDeviceID(forUID: uid)
    }

    public static func coreAudioDeviceID(forUID uid: String) -> AudioDeviceID? {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        for deviceID in allCoreAudioDeviceIDs() {
            if copyStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID) == trimmed {
                return deviceID
            }
        }
        return nil
    }

    public func resolveSelection(
        savedInputUID: String?,
        savedOutputUID: String?,
        savedRingtoneUID: String?,
        available: [AudioDeviceInfo]
    ) -> AudioDeviceResolution {
        let defaultInput = available.first(where: { $0.hasInput && $0.isDefaultInput })
            ?? available.first(where: { $0.hasInput })
        let defaultOutput = available.first(where: { $0.hasOutput && $0.isDefaultOutput })
            ?? available.first(where: { $0.hasOutput })

        var fallbackRoles: [String] = []

        let resolvedInput: AudioDeviceInfo?
        if let uid = normalizedUID(savedInputUID) {
            if let matched = available.first(where: { $0.id == uid && $0.hasInput }) {
                resolvedInput = matched
            } else {
                resolvedInput = defaultInput
                fallbackRoles.append("Input")
            }
        } else {
            resolvedInput = defaultInput
        }

        let resolvedOutput: AudioDeviceInfo?
        if let uid = normalizedUID(savedOutputUID) {
            if let matched = available.first(where: { $0.id == uid && $0.hasOutput }) {
                resolvedOutput = matched
            } else {
                resolvedOutput = defaultOutput
                fallbackRoles.append("Output")
            }
        } else {
            resolvedOutput = defaultOutput
        }

        let resolvedRingtone: AudioDeviceInfo?
        if let uid = normalizedUID(savedRingtoneUID) {
            if let matched = available.first(where: { $0.id == uid && $0.hasOutput }) {
                resolvedRingtone = matched
            } else {
                resolvedRingtone = defaultOutput
                fallbackRoles.append("Ringtone")
            }
        } else {
            resolvedRingtone = defaultOutput
        }

        let fellBack = !fallbackRoles.isEmpty
        let reason: String? = fellBack
            ? "\(fallbackRoles.joined(separator: ", ")) device unavailable; fell back to System Default."
            : nil

        return AudioDeviceResolution(
            captureDevice: resolvedInput,
            playbackDevice: resolvedOutput,
            ringtoneDevice: resolvedRingtone,
            fellBackToDefault: fellBack,
            fallbackReason: reason
        )
    }

    public func matchPjsipDeviceIndex(
        for device: AudioDeviceInfo?,
        in pjsipDevices: [PjsipAudioDevice],
        isInput: Bool
    ) -> Int32 {
        guard let device else { return -1 }

        let targetName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else { return -1 }

        let candidates = pjsipDevices.filter { candidate in
            isInput ? candidate.inputChannels > 0 : candidate.outputChannels > 0
        }

        if let exact = candidates.first(where: { $0.name == targetName }) {
            return exact.index
        }

        if let caseInsensitiveExact = candidates.first(where: {
            $0.name.caseInsensitiveCompare(targetName) == .orderedSame
        }) {
            return caseInsensitiveExact.index
        }

        if let partial = candidates.first(where: {
            $0.name.localizedCaseInsensitiveContains(targetName)
                || targetName.localizedCaseInsensitiveContains($0.name)
        }) {
            return partial.index
        }

        return -1
    }

    public func startMicTest(deviceUID: String?, onLevel: @escaping @Sendable (Float) -> Void) throws {
        stopMicTest()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let uid = normalizedUID(deviceUID),
           let deviceID = coreAudioDeviceID(forUID: uid),
           let audioUnit = inputNode.audioUnit {
            var mutableID = deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                throw SipEngineError.audioDeviceFailed(
                    "Unable to bind microphone test to selected CoreAudio device (OSStatus \(status))."
                )
            }
        }

        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw SipEngineError.audioDeviceFailed("Selected input device has no active audio format.")
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let level = Self.computeNormalizedRMS(from: buffer)
            onLevel(level)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw SipEngineError.audioDeviceFailed("Failed to start microphone test: \(error.localizedDescription)")
        }

        lock.withLock {
            micTestEngine = engine
        }
    }

    public func stopMicTest() {
        let engineToStop = lock.withLock { () -> AVAudioEngine? in
            let current = micTestEngine
            micTestEngine = nil
            return current
        }

        guard let engineToStop else { return }
        engineToStop.inputNode.removeTap(onBus: 0)
        engineToStop.stop()
        engineToStop.reset()
    }

    // MARK: - CoreAudio Listeners

    private func registerCoreAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice
        ]

        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.broadcastCurrentDevices()
            }
            let status = AudioObjectAddPropertyListenerBlock(
                systemObject,
                &address,
                listenerQueue,
                block
            )
            if status == noErr {
                lock.withLock {
                    registeredListeners.append((address, block))
                }
            }
        }
    }

    private func unregisterCoreAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let listeners = lock.withLock { () -> [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] in
            let current = registeredListeners
            registeredListeners.removeAll()
            return current
        }

        for (address, block) in listeners {
            var mutableAddress = address
            _ = AudioObjectRemovePropertyListenerBlock(
                systemObject,
                &mutableAddress,
                listenerQueue,
                block
            )
        }
    }

    private func broadcastCurrentDevices() {
        let devices = currentDevices()
        let activeContinuations = lock.withLock { Array(continuations.values) }
        for continuation in activeContinuations {
            continuation.yield(devices)
        }
    }

    // MARK: - CoreAudio Helpers

    private func normalizedUID(_ uid: String?) -> String? {
        guard let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func enumerateCoreAudioDevices() -> [AudioDeviceInfo] {
        let defaultInputID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        let defaultOutputID = defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let deviceIDs = allCoreAudioDeviceIDs()

        var result: [AudioDeviceInfo] = []
        result.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs {
            guard let uid = copyStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty else {
                continue
            }

            let inputChannels = channelCount(for: deviceID, scope: kAudioDevicePropertyScopeInput)
            let outputChannels = channelCount(for: deviceID, scope: kAudioDevicePropertyScopeOutput)
            guard inputChannels > 0 || outputChannels > 0 else {
                continue
            }

            let name = copyStringProperty(objectID: deviceID, selector: kAudioObjectPropertyName) ?? uid
            let hasInput = inputChannels > 0
            let hasOutput = outputChannels > 0

            result.append(
                AudioDeviceInfo(
                    id: uid,
                    pjsipIndex: nil,
                    name: name,
                    hasInput: hasInput,
                    hasOutput: hasOutput,
                    isDefaultInput: hasInput && deviceID == defaultInputID,
                    isDefaultOutput: hasOutput && deviceID == defaultOutputID
                )
            )
        }

        return result.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order == .orderedSame {
                return lhs.id < rhs.id
            }
            return order == .orderedAscending
        }
    }

    private static func allCoreAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        let dataStatus = deviceIDs.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                baseAddress
            )
        }

        guard dataStatus == noErr else { return [] }
        return deviceIDs.filter { $0 != AudioDeviceID(kAudioObjectUnknown) }
    }

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func copyStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }

        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfValue)
        guard status == noErr, let retained = cfValue?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }

    private static func channelCount(for deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return 0 }

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }

        let dataStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer)
        guard dataStatus == noErr else { return 0 }

        let bufferList = UnsafeMutableAudioBufferListPointer(
            rawPointer.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let channelData = buffer.floatChannelData else {
            return 0.0
        }

        let samples = channelData[0]
        var sumOfSquares: Float = 0.0
        for index in 0..<frameLength {
            let sample = samples[index]
            sumOfSquares += sample * sample
        }

        let rms = sqrt(sumOfSquares / Float(frameLength))
        guard rms.isFinite, rms > 1e-6 else {
            return 0.0
        }

        // Map -50 dBFS ... 0 dBFS smoothly to 0.0 ... 1.0 for natural microphone VU metering.
        let decibels = 20.0 * log10(rms)
        let normalized = (decibels + 50.0) / 50.0
        return min(1.0, max(0.0, normalized))
    }
}
