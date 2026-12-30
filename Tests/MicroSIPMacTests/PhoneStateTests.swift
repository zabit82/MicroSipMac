import CoreAudio
import Foundation
import Testing
@testable import MicroSIPCore

// MARK: - Test Doubles

private final class InMemoryKeychain: KeychainProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func saveSecret(_ value: String, accountKey: String) throws {
        lock.withLock { storage[accountKey] = value }
    }

    func loadSecret(accountKey: String) throws -> String? {
        lock.withLock { storage[accountKey] }
    }

    func deleteSecret(accountKey: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: accountKey) }
    }
}

private final class MockSipEngine: SipEngineProtocol, @unchecked Sendable {
    struct HungupCall: Equatable, Sendable {
        let callID: Int32
        let statusCode: UInt32
    }

    struct MakeCallRequest: Equatable, Sendable {
        let uri: String
        let useLocalAccount: Bool
    }

    struct AudioDeviceSelection: Equatable, Sendable {
        let captureIndex: Int32
        let playbackIndex: Int32
    }

    struct HoldRequest: Equatable, Sendable {
        let callID: Int32
        let onHold: Bool
    }

    let events: AsyncStream<SipEvent>
    private let continuation: AsyncStream<SipEvent>.Continuation
    private let lock = NSLock()

    private var _boundUdpPort: UInt16 = 5060
    private var _nextCallID: Int32 = 1
    private var _pjsipAudioDevices: [PjsipAudioDevice] = []
    private var _codecs: [CodecInfo] = AppSettings.defaultCodecs
    private var _vuLevels: (tx: Float, rx: Float) = (0, 0)
    private var _callStats: [Int32: CallStats] = [:]

    private var _startedSettings: [AppSettings] = []
    private var _stoppedCount = 0
    private var _makeCallRequests: [MakeCallRequest] = []
    private var _answeredCallIDs: [Int32] = []
    private var _hungupCalls: [HungupCall] = []
    private var _holdRequests: [HoldRequest] = []
    private var _setAudioDevicesCalls: [AudioDeviceSelection] = []
    private var _setNullSoundDeviceCount = 0
    private var _vuPollCount = 0

    init() {
        var cont: AsyncStream<SipEvent>.Continuation!
        self.events = AsyncStream<SipEvent> { continuation in
            cont = continuation
        }
        self.continuation = cont
    }

    var boundUdpPort: UInt16 {
        get async { lock.withLock { _boundUdpPort } }
    }

    // MARK: - Test Configuration & Inspection

    func emit(_ event: SipEvent) {
        continuation.yield(event)
    }

    func setNextCallID(_ id: Int32) {
        lock.withLock { _nextCallID = id }
    }

    func setPjsipAudioDevices(_ devices: [PjsipAudioDevice]) {
        lock.withLock { _pjsipAudioDevices = devices }
    }

    func setVuLevelsToReturn(tx: Float, rx: Float) {
        lock.withLock { _vuLevels = (tx, rx) }
    }

    func setCallStatsToReturn(_ stats: CallStats?, for callID: Int32) {
        lock.withLock { _callStats[callID] = stats }
    }

    var makeCallRequests: [MakeCallRequest] {
        lock.withLock { _makeCallRequests }
    }

    var answeredCallIDs: [Int32] {
        lock.withLock { _answeredCallIDs }
    }

    var hungupCalls: [HungupCall] {
        lock.withLock { _hungupCalls }
    }

    var holdRequests: [HoldRequest] {
        lock.withLock { _holdRequests }
    }

    var setAudioDevicesCalls: [AudioDeviceSelection] {
        lock.withLock { _setAudioDevicesCalls }
    }

    var setNullSoundDeviceCount: Int {
        lock.withLock { _setNullSoundDeviceCount }
    }

    var vuPollCount: Int {
        lock.withLock { _vuPollCount }
    }

    // MARK: - SipEngineProtocol

    func start(settings: AppSettings) async throws {
        lock.withLock { _startedSettings.append(settings) }
    }

    func stop() async {
        lock.withLock { _stoppedCount += 1 }
    }

    func applyAccount(
        _ account: SipAccount?,
        password: String,
        tlsKeyPassword: String,
        localAccountEnabled: Bool,
        localPort: UInt16
    ) async throws {
        if let account {
            continuation.yield(.registrationChanged(.registered(transport: account.transport)))
        } else {
            continuation.yield(.registrationChanged(localAccountEnabled ? .localOnly : .offline))
        }
    }

    func handleNetworkChange() async {}

    func makeCall(uri: String, useLocalAccount: Bool) async throws -> Int32 {
        lock.withLock {
            _makeCallRequests.append(MakeCallRequest(uri: uri, useLocalAccount: useLocalAccount))
            let id = _nextCallID
            _nextCallID += 1
            return id
        }
    }

    func answerCall(callID: Int32) async throws {
        lock.withLock { _answeredCallIDs.append(callID) }
    }

    func hangupCall(callID: Int32, statusCode: UInt32) async throws {
        lock.withLock {
            _hungupCalls.append(HungupCall(callID: callID, statusCode: statusCode))
        }
    }

    func hangupAll() async {}

    func setHold(callID: Int32, onHold: Bool) async throws {
        lock.withLock {
            _holdRequests.append(HoldRequest(callID: callID, onHold: onHold))
        }
    }

    func setMute(callID: Int32, muted: Bool) async throws {}

    func sendDtmf(callID: Int32, digits: String, method: DtmfMethod) async throws {}

    func blindTransfer(callID: Int32, targetURI: String) async throws {}

    func attendedTransfer(callID: Int32, targetCallID: Int32) async throws {}

    func refreshAudioDevices() async -> [PjsipAudioDevice] {
        lock.withLock { _pjsipAudioDevices }
    }

    func setAudioDevices(captureIndex: Int32, playbackIndex: Int32) async throws {
        lock.withLock {
            _setAudioDevicesCalls.append(
                AudioDeviceSelection(captureIndex: captureIndex, playbackIndex: playbackIndex)
            )
        }
    }

    func setNullSoundDevice() async {
        lock.withLock { _setNullSoundDeviceCount += 1 }
    }

    func setAudioLevels(inputGain: Float, outputGain: Float) async {}

    func getVuLevels() async -> (tx: Float, rx: Float) {
        lock.withLock {
            _vuPollCount += 1
            return _vuLevels
        }
    }

    func listCodecs() async -> [CodecInfo] {
        lock.withLock { _codecs }
    }

    func applyCodecPriorities(_ codecs: [CodecInfo]) async {
        lock.withLock { _codecs = codecs }
    }

    func getCallStats(callID: Int32) async -> CallStats? {
        lock.withLock { _callStats[callID] }
    }
}

private final class MockAudioDeviceManager: AudioDeviceManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [AudioDeviceInfo]
    private var continuations: [UUID: AsyncStream<[AudioDeviceInfo]>.Continuation] = [:]

    init(initialDevices: [AudioDeviceInfo]) {
        self.devices = initialDevices
    }

    var devicesChanged: AsyncStream<[AudioDeviceInfo]> {
        let id = UUID()
        return AsyncStream { [weak self] continuation in
            guard let self else {
                continuation.finish()
                return
            }
            self.lock.withLock { self.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { _ = self.continuations.removeValue(forKey: id) }
            }
        }
    }

    func emitDevicesChanged(_ newDevices: [AudioDeviceInfo]) {
        let activeContinuations = lock.withLock { () -> [AsyncStream<[AudioDeviceInfo]>.Continuation] in
            devices = newDevices
            return Array(continuations.values)
        }
        for continuation in activeContinuations {
            continuation.yield(newDevices)
        }
    }

    func currentDevices() -> [AudioDeviceInfo] {
        lock.withLock { devices }
    }

    func coreAudioDeviceID(forUID uid: String) -> AudioDeviceID? {
        nil
    }

    func resolveSelection(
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
        if let uid = savedInputUID, !uid.isEmpty {
            if let match = available.first(where: { $0.id == uid && $0.hasInput }) {
                resolvedInput = match
            } else {
                resolvedInput = defaultInput
                fallbackRoles.append("Input")
            }
        } else {
            resolvedInput = defaultInput
        }

        let resolvedOutput: AudioDeviceInfo?
        if let uid = savedOutputUID, !uid.isEmpty {
            if let match = available.first(where: { $0.id == uid && $0.hasOutput }) {
                resolvedOutput = match
            } else {
                resolvedOutput = defaultOutput
                fallbackRoles.append("Output")
            }
        } else {
            resolvedOutput = defaultOutput
        }

        let resolvedRingtone: AudioDeviceInfo?
        if let uid = savedRingtoneUID, !uid.isEmpty {
            if let match = available.first(where: { $0.id == uid && $0.hasOutput }) {
                resolvedRingtone = match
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

    func matchPjsipDeviceIndex(
        for device: AudioDeviceInfo?,
        in pjsipDevices: [PjsipAudioDevice],
        isInput: Bool
    ) -> Int32 {
        guard let device else { return -1 }
        let candidates = pjsipDevices.filter { isInput ? $0.inputChannels > 0 : $0.outputChannels > 0 }
        if let exact = candidates.first(where: { $0.name == device.name }) {
            return exact.index
        }
        if let partial = candidates.first(where: {
            $0.name.localizedCaseInsensitiveContains(device.name)
                || device.name.localizedCaseInsensitiveContains($0.name)
        }) {
            return partial.index
        }
        return -1
    }

    func startMicTest(deviceUID: String?, onLevel: @escaping @Sendable (Float) -> Void) throws {}
    func stopMicTest() {}
}

// MARK: - Test Harness

@MainActor
private struct PhoneStateHarness {
    let tempDir: URL
    let engine: MockSipEngine
    let audioManager: MockAudioDeviceManager
    let callHistoryStore: CallHistoryStore
    let contactsStore: ContactsStore
    let state: PhoneState

    static func make(
        initialDevices: [AudioDeviceInfo] = [
            AudioDeviceInfo(
                id: "builtin-mic",
                name: "MacBook Pro Microphone",
                hasInput: true,
                hasOutput: false,
                isDefaultInput: true,
                isDefaultOutput: false
            ),
            AudioDeviceInfo(
                id: "builtin-spk",
                name: "MacBook Pro Speakers",
                hasInput: false,
                hasOutput: true,
                isDefaultInput: false,
                isDefaultOutput: true
            )
        ],
        pjsipDevices: [PjsipAudioDevice] = [
            PjsipAudioDevice(index: 0, name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
            PjsipAudioDevice(index: 1, name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2)
        ]
    ) async throws -> PhoneStateHarness {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhoneStateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let dbURL = tempDir.appendingPathComponent("history.sqlite", isDirectory: false)
        let keychain = InMemoryKeychain()
        let accountStore = AccountStore(directoryURL: tempDir, keychain: keychain)
        let settingsStore = SettingsStore(directoryURL: tempDir)
        let callHistoryStore = try CallHistoryStore(databaseURL: dbURL)
        let contactsStore = try ContactsStore(databaseURL: dbURL)

        let engine = MockSipEngine()
        engine.setPjsipAudioDevices(pjsipDevices)

        let audioManager = MockAudioDeviceManager(initialDevices: initialDevices)
        let ringtonePlayer = RingtonePlayer { _ in nil }
        let networkMonitor = NetworkMonitor()
        let notificationService = NotificationService()
        let logStore = SipLogStore()

        let state = PhoneState(
            engine: engine,
            accountStore: accountStore,
            settingsStore: settingsStore,
            callHistoryStore: callHistoryStore,
            contactsStore: contactsStore,
            audioDeviceManager: audioManager,
            ringtonePlayer: ringtonePlayer,
            networkMonitor: networkMonitor,
            notificationService: notificationService,
            logStore: logStore,
            enableRingtonePlayback: false,
            vuPollInterval: .milliseconds(25),
            statsPollInterval: .milliseconds(40)
        )

        await state.bootstrap()

        return PhoneStateHarness(
            tempDir: tempDir,
            engine: engine,
            audioManager: audioManager,
            callHistoryStore: callHistoryStore,
            contactsStore: contactsStore,
            state: state
        )
    }

    func tearDown() async {
        await state.shutdown()
        try? FileManager.default.removeItem(at: tempDir)
    }

    static func withHarness(
        initialDevices: [AudioDeviceInfo] = [
            AudioDeviceInfo(
                id: "builtin-mic",
                name: "MacBook Pro Microphone",
                hasInput: true,
                hasOutput: false,
                isDefaultInput: true,
                isDefaultOutput: false
            ),
            AudioDeviceInfo(
                id: "builtin-spk",
                name: "MacBook Pro Speakers",
                hasInput: false,
                hasOutput: true,
                isDefaultInput: false,
                isDefaultOutput: true
            )
        ],
        pjsipDevices: [PjsipAudioDevice] = [
            PjsipAudioDevice(index: 0, name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
            PjsipAudioDevice(index: 1, name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2)
        ],
        _ body: @MainActor (PhoneStateHarness) async throws -> Void
    ) async throws {
        let harness = try await make(initialDevices: initialDevices, pjsipDevices: pjsipDevices)
        do {
            try await body(harness)
        } catch {
            await harness.tearDown()
            throw error
        }
        await harness.tearDown()
    }
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(2),
    poll: Duration = .milliseconds(10),
    condition: @MainActor () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(for: poll)
    }
    return await condition()
}

// MARK: - PhoneState Integration Tests

@Suite("PhoneState Integration Tests")
@MainActor
struct PhoneStateTests {
    @Test("DND auto-rejects incoming call with 486 Busy Here and logs missed call")
    func testDndAutoRejectsIncomingCallWith486() async throws {
        try await PhoneStateHarness.withHarness { harness in
            await harness.state.toggleDND()
            #expect(harness.state.settings.dndEnabled == true)

            harness.engine.emit(
                .incomingCall(
                    callID: 42,
                    remoteURI: "sip:105@pbx.local",
                    displayName: "Bob",
                    isLocal: false
                )
            )

            let rejected = await waitUntil {
                harness.engine.hungupCalls.contains(.init(callID: 42, statusCode: 486))
                    && harness.state.callHistory.count == 1
            }
            #expect(rejected)
            #expect(harness.state.incomingCall == nil)
            #expect(harness.state.activeCalls.isEmpty)
            #expect(harness.engine.answeredCallIDs.isEmpty)

            let savedRecords = try await harness.callHistoryStore.fetchAll()
            #expect(savedRecords.count == 1)
            #expect(savedRecords[0].number == "105")
            #expect(savedRecords[0].direction == .missed)
            #expect(savedRecords[0].statusCode == 486)
        }
    }

    @Test("Auto-Answer answers when idle but does not auto-answer a second call while already on a confirmed call")
    func testAutoAnswerFiresWhenIdleButSkipsWhenCallAlreadyActive() async throws {
        try await PhoneStateHarness.withHarness { harness in
            await harness.state.updateSettings { settings in
                settings.autoAnswerEnabled = true
                settings.autoAnswerDelay = 0
            }

            // First incoming call while idle -> should auto-answer immediately.
            harness.engine.emit(
                .incomingCall(
                    callID: 1,
                    remoteURI: "sip:101@pbx.local",
                    displayName: "Alice",
                    isLocal: false
                )
            )

            let firstAnswered = await waitUntil {
                harness.engine.answeredCallIDs == [1]
            }
            #expect(firstAnswered)

            // Transition first call to confirmed.
            harness.engine.emit(
                .callStateChanged(
                    callID: 1,
                    state: .confirmed,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:101@pbx.local",
                    displayName: "Alice"
                )
            )

            let firstConfirmed = await waitUntil {
                harness.state.activeCalls.first(where: { $0.id == 1 })?.state == .confirmed
            }
            #expect(firstConfirmed)

            // Second incoming call while first call is confirmed -> must NOT auto-answer.
            harness.engine.emit(
                .incomingCall(
                    callID: 2,
                    remoteURI: "sip:102@pbx.local",
                    displayName: "Charlie",
                    isLocal: false
                )
            )

            let secondRinging = await waitUntil {
                harness.state.incomingCall?.id == 2
            }
            #expect(secondRinging)

            // Give any accidental auto-answer task time to run.
            try? await Task.sleep(for: .milliseconds(80))
            #expect(harness.engine.answeredCallIDs == [1])
            #expect(harness.state.incomingCall?.id == 2)
        }
    }

    @Test("VU and stats polling run only during active calls and release sound device on idle")
    func testActiveCallPollingUpdatesStatsAndVuOnlyDuringCall() async throws {
        try await PhoneStateHarness.withHarness { harness in
            harness.engine.setNextCallID(7)
            harness.engine.setVuLevelsToReturn(tx: 0.65, rx: 0.42)
            harness.engine.setCallStatsToReturn(
                CallStats(
                    codecName: "PCMA/8000/1",
                    clockRate: 8000,
                    isSrtp: true,
                    remoteRtpAddress: "10.0.0.20:4002",
                    rxPackets: 200,
                    txPackets: 195,
                    rxLoss: 0,
                    rxLossPercent: 0,
                    jitterMs: 4.0,
                    rttMs: 22.0,
                    mos: 0.0
                ),
                for: 7
            )

            // Idle: no VU polling, levels remain zero.
            try? await Task.sleep(for: .milliseconds(60))
            #expect(harness.state.txVuLevel == 0)
            #expect(harness.state.rxVuLevel == 0)
            #expect(harness.state.callStats.isEmpty)
            #expect(harness.engine.vuPollCount == 0)

            await harness.state.dial("sip:200@10.0.0.20", useLocalAccount: true)
            harness.engine.emit(
                .callStateChanged(
                    callID: 7,
                    state: .confirmed,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:200@10.0.0.20",
                    displayName: "200"
                )
            )

            let polledActive = await waitUntil {
                harness.state.txVuLevel > 0.5
                    && harness.state.rxVuLevel > 0.3
                    && harness.state.callStats[7] != nil
            }
            #expect(polledActive)

            let stats = try #require(harness.state.callStats[7])
            #expect(stats.codecName == "PCMA/8000/1")
            #expect(stats.isSrtp == true)
            #expect(stats.mos >= 4.0 && stats.mos <= 4.5)

            let nullCountBeforeDisconnect = harness.engine.setNullSoundDeviceCount

            // Disconnect last call -> polling stops, VU resets to 0, sound device set to null.
            harness.engine.emit(
                .callStateChanged(
                    callID: 7,
                    state: .disconnected,
                    statusCode: 200,
                    statusText: "Normal Clearing",
                    remoteURI: "sip:200@10.0.0.20",
                    displayName: "200"
                )
            )

            let returnedToIdle = await waitUntil {
                harness.state.activeCalls.isEmpty
                    && harness.engine.setNullSoundDeviceCount > nullCountBeforeDisconnect
            }
            #expect(returnedToIdle)
            #expect(harness.state.txVuLevel == 0)
            #expect(harness.state.rxVuLevel == 0)
            #expect(harness.state.callStats[7] == nil)

            let pollsAfterIdle = harness.engine.vuPollCount
            try? await Task.sleep(for: .milliseconds(75))
            #expect(harness.engine.vuPollCount == pollsAfterIdle)
        }
    }

    @Test("Headset hot-unplug falls back to System Default, updates audioNotice, and reapplies PJSIP audio devices")
    func testHeadsetUnplugReappliesFallbackAudioDevice() async throws {
        let builtinMic = AudioDeviceInfo(
            id: "builtin-mic",
            name: "MacBook Pro Microphone",
            hasInput: true,
            hasOutput: false,
            isDefaultInput: true,
            isDefaultOutput: false
        )
        let builtinSpk = AudioDeviceInfo(
            id: "builtin-spk",
            name: "MacBook Pro Speakers",
            hasInput: false,
            hasOutput: true,
            isDefaultInput: false,
            isDefaultOutput: true
        )
        let airPods = AudioDeviceInfo(
            id: "airpods-pro-uid",
            name: "AirPods Pro",
            hasInput: true,
            hasOutput: true,
            isDefaultInput: false,
            isDefaultOutput: false
        )

        let initialPjsipDevices = [
            PjsipAudioDevice(index: 0, name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
            PjsipAudioDevice(index: 1, name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2),
            PjsipAudioDevice(index: 2, name: "AirPods Pro", inputChannels: 1, outputChannels: 2)
        ]

        try await PhoneStateHarness.withHarness(
            initialDevices: [builtinMic, builtinSpk, airPods],
            pjsipDevices: initialPjsipDevices
        ) { harness in
            await harness.state.selectAudioDevice(role: .input, uid: airPods.id)
            await harness.state.selectAudioDevice(role: .output, uid: airPods.id)
            #expect(harness.state.audioNotice == nil)

            // Start an active call using AirPods Pro (index 2).
            await harness.state.dial("sip:300@10.0.0.30", useLocalAccount: true)
            #expect(harness.engine.setAudioDevicesCalls.last == .init(captureIndex: 2, playbackIndex: 2))

            // Simulate AirPods Pro disconnecting mid-call.
            harness.engine.setPjsipAudioDevices([
                PjsipAudioDevice(index: 0, name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
                PjsipAudioDevice(index: 1, name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2)
            ])
            harness.audioManager.emitDevicesChanged([builtinMic, builtinSpk])

            let recovered = await waitUntil {
                harness.state.audioNotice != nil
                    && harness.engine.setAudioDevicesCalls.last == .init(captureIndex: 0, playbackIndex: 1)
            }
            #expect(recovered)
            #expect(harness.state.audioNotice?.contains("System Default") == true)
        }
    }

    @Test("Incoming call resolves caller display name from ContactsStore")
    func testCallerNameResolvedFromContactsOnIncomingCall() async throws {
        try await PhoneStateHarness.withHarness { harness in
            await harness.state.addOrUpdateContact(ContactItem(name: "Alice", number: "105"))

            harness.engine.emit(
                .incomingCall(
                    callID: 20,
                    remoteURI: "sip:105@pbx.local",
                    displayName: "",
                    isLocal: false
                )
            )

            let arrived = await waitUntil {
                harness.state.incomingCall?.id == 20
            }
            #expect(arrived)
            #expect(harness.state.incomingCall?.remoteDisplayName == "Alice")
        }
    }

    @Test("Outbound call lifecycle persists duration, codec, and status code to CallHistoryStore on disconnect")
    func testCallLifecyclePersistsToCallHistoryOnDisconnect() async throws {
        try await PhoneStateHarness.withHarness { harness in
            let account = SipAccount(
                label: "Office PBX",
                server: "pbx.local",
                domain: "pbx.local",
                username: "100",
                transport: .udp
            )
            await harness.state.saveAccount(account, password: "secret", tlsKeyPassword: nil)
            await harness.state.selectAccount(account.id)

            harness.engine.setNextCallID(11)
            await harness.state.dial("108")
            #expect(harness.engine.makeCallRequests.last == .init(uri: "sip:108@pbx.local", useLocalAccount: false))

            harness.engine.emit(
                .callStateChanged(
                    callID: 11,
                    state: .confirmed,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:108@pbx.local",
                    displayName: "108"
                )
            )
            harness.engine.emit(
                .callMediaChanged(
                    callID: 11,
                    isActive: true,
                    isOnHold: false,
                    isSrtp: true,
                    codecName: "PCMA/8000/1"
                )
            )

            let confirmed = await waitUntil {
                harness.state.activeCalls.first(where: { $0.id == 11 })?.state == .confirmed
                    && harness.state.activeCalls.first(where: { $0.id == 11 })?.codecName == "PCMA/8000/1"
            }
            #expect(confirmed)

            harness.engine.emit(
                .callStateChanged(
                    callID: 11,
                    state: .disconnected,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:108@pbx.local",
                    displayName: "108"
                )
            )

            let persisted = await waitUntil {
                harness.state.activeCalls.isEmpty && harness.state.callHistory.count == 1
            }
            #expect(persisted)

            let records = try await harness.callHistoryStore.fetchAll()
            #expect(records.count == 1)
            #expect(records[0].number == "108")
            #expect(records[0].accountLabel == "Office PBX")
            #expect(records[0].direction == .outgoing)
            #expect(records[0].statusCode == 200)
            #expect(records[0].statusText == "OK")
            #expect(records[0].codec == "PCMA/8000/1")
            #expect(records[0].duration >= 0)
        }
    }

    @Test("Call Waiting disabled rejects second incoming call with 486 while on an active call")
    func testCallWaitingDisabledRejectsSecondIncomingCall() async throws {
        try await PhoneStateHarness.withHarness { harness in
            await harness.state.updateSettings { $0.callWaitingEnabled = false }

            harness.engine.setNextCallID(1)
            await harness.state.dial("sip:101@10.0.0.5", useLocalAccount: true)
            harness.engine.emit(
                .callStateChanged(
                    callID: 1,
                    state: .confirmed,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:101@10.0.0.5",
                    displayName: "101"
                )
            )
            let active = await waitUntil { harness.state.activeCalls.first?.state == .confirmed }
            #expect(active)

            harness.engine.emit(
                .incomingCall(
                    callID: 2,
                    remoteURI: "sip:102@10.0.0.5",
                    displayName: "102",
                    isLocal: true
                )
            )

            let rejected = await waitUntil {
                harness.engine.hungupCalls.contains(.init(callID: 2, statusCode: 486))
            }
            #expect(rejected)
            #expect(harness.state.incomingCall == nil)
        }
    }

    @Test("Dialing a second call places an existing confirmed call on hold first")
    func testDialingSecondCallHoldsExistingActiveCall() async throws {
        try await PhoneStateHarness.withHarness { harness in
            harness.engine.setNextCallID(1)
            await harness.state.dial("sip:101@10.0.0.5", useLocalAccount: true)
            harness.engine.emit(
                .callStateChanged(
                    callID: 1,
                    state: .confirmed,
                    statusCode: 200,
                    statusText: "OK",
                    remoteURI: "sip:101@10.0.0.5",
                    displayName: "101"
                )
            )
            let firstActive = await waitUntil { harness.state.activeCalls.first?.state == .confirmed }
            #expect(firstActive)

            await harness.state.dial("sip:102@10.0.0.5", useLocalAccount: true)

            #expect(harness.engine.holdRequests.contains(.init(callID: 1, onHold: true)))
            #expect(harness.state.activeCalls.first(where: { $0.id == 1 })?.isOnHold == true)
            #expect(harness.state.activeCalls.count == 2)
            #expect(harness.state.selectedCallID == 2)
        }
    }
}
