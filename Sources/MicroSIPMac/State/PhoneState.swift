import Foundation
import Observation

@Observable
@MainActor
public final class PhoneState {
    // MARK: - Published State

    public private(set) var accounts: [SipAccount] = []
    public private(set) var activeAccountID: UUID?
    public private(set) var settings: AppSettings = .default
    public private(set) var registrationState: RegistrationState = .offline
    public private(set) var activeCalls: [CallSession] = []
    public var selectedCallID: Int32?
    public private(set) var incomingCall: CallSession?
    public private(set) var autoAnswerCountdown: Int?
    public private(set) var callStats: [Int32: CallStats] = [:]
    public private(set) var txVuLevel: Float = 0
    public private(set) var rxVuLevel: Float = 0
    public private(set) var audioDevices: [AudioDeviceInfo] = []
    public private(set) var availableCodecs: [CodecInfo] = []
    public var audioNotice: String?
    public private(set) var callHistory: [CallRecord] = []
    public private(set) var contacts: [ContactItem] = []
    public var dialInput: String = ""
    public var lastError: String?

    // MARK: - Computed Properties

    public var activeAccount: SipAccount? {
        guard let activeAccountID else { return nil }
        return accounts.first(where: { $0.id == activeAccountID })
    }

    public var selectedCall: CallSession? {
        if let selectedCallID,
           let matched = activeCalls.first(where: { $0.id == selectedCallID }) {
            return matched
        }
        return activeCalls.first
    }

    public var isAnyCallActive: Bool {
        !activeCalls.isEmpty
    }

    // MARK: - Public Dependencies

    public let logStore: SipLogStore
    public let audioDeviceManager: any AudioDeviceManaging
    public let ringtonePlayer: RingtonePlayer

    // MARK: - Private Dependencies & Runtime State

    private let engine: any SipEngineProtocol
    private let accountStore: AccountStore
    private let settingsStore: SettingsStore
    private let callHistoryStore: CallHistoryStore
    private let contactsStore: ContactsStore
    private let networkMonitor: NetworkMonitor
    private let notificationService: NotificationService

    private let enableRingtonePlayback: Bool
    private let vuPollInterval: Duration
    private let statsPollInterval: Duration

    private var isBootstrapped = false
    private var eventTask: Task<Void, Never>?
    private var audioDevicesTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var vuPollingTask: Task<Void, Never>?
    private var statsPollingTask: Task<Void, Never>?
    private var autoAnswerTask: Task<Void, Never>?

    private var cachedPjsipAudioDevices: [PjsipAudioDevice] = []
    private var lastStatsCounters: [Int32: (rxPackets: UInt32, rxLoss: UInt32)] = [:]
    private var pendingIncomingCalls: [Int32: CallSession] = [:]
    private var autoRejectedCallIDs: Set<Int32> = []
    private var lastCallHistorySearch: String = ""
    private var lastContactsSearch: String = ""

    // MARK: - Initialization

    public init(
        engine: any SipEngineProtocol,
        accountStore: AccountStore,
        settingsStore: SettingsStore,
        callHistoryStore: CallHistoryStore,
        contactsStore: ContactsStore,
        audioDeviceManager: any AudioDeviceManaging,
        ringtonePlayer: RingtonePlayer,
        networkMonitor: NetworkMonitor,
        notificationService: NotificationService,
        logStore: SipLogStore,
        enableRingtonePlayback: Bool = true,
        vuPollInterval: Duration = .milliseconds(150),
        statsPollInterval: Duration = .seconds(1)
    ) {
        self.engine = engine
        self.accountStore = accountStore
        self.settingsStore = settingsStore
        self.callHistoryStore = callHistoryStore
        self.contactsStore = contactsStore
        self.audioDeviceManager = audioDeviceManager
        self.ringtonePlayer = ringtonePlayer
        self.networkMonitor = networkMonitor
        self.notificationService = notificationService
        self.logStore = logStore
        self.enableRingtonePlayback = enableRingtonePlayback
        self.vuPollInterval = vuPollInterval
        self.statsPollInterval = statsPollInterval
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        settings = await settingsStore.load()

        do {
            accounts = try await accountStore.loadAccounts()
        } catch {
            accounts = []
            lastError = error.localizedDescription
        }

        if let savedID = settings.activeAccountID,
           accounts.contains(where: { $0.id == savedID }) {
            activeAccountID = savedID
        } else {
            activeAccountID = nil
        }

        await refreshCallHistory(search: lastCallHistorySearch)
        await refreshContacts(search: lastContactsSearch)

        notificationService.requestAuthorization()
        notificationService.onAction = { [weak self] callID, action in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch action {
                case .answer:
                    await self.answerIncoming(callID: callID)
                case .reject:
                    await self.rejectIncoming(callID: callID)
                }
            }
        }

        let eventStream = engine.events
        eventTask = Task { [weak self] in
            for await event in eventStream {
                guard let self, !Task.isCancelled else { break }
                await self.handleSipEvent(event)
            }
        }

        do {
            try await engine.start(settings: settings)
        } catch {
            lastError = error.localizedDescription
        }

        await syncCodecsWithEngine()
        await syncAudioDevices(applyToEngine: false)
        await engine.setNullSoundDevice()
        await engine.setAudioLevels(inputGain: settings.inputGain, outputGain: settings.outputGain)

        await applyCurrentAccountToEngine()

        let deviceStream = audioDeviceManager.devicesChanged
        audioDevicesTask = Task { [weak self] in
            for await devices in deviceStream {
                guard let self, !Task.isCancelled else { break }
                await self.handleAudioDevicesChanged(devices)
            }
        }

        let netStream = networkMonitor.networkEvents
        networkTask = Task { [weak self] in
            for await event in netStream {
                guard let self, !Task.isCancelled else { break }
                await self.handleNetworkEvent(event)
            }
        }
        networkMonitor.start()
    }

    public func shutdown() async {
        cancelAutoAnswerTimer()
        stopPolling()

        eventTask?.cancel()
        eventTask = nil
        audioDevicesTask?.cancel()
        audioDevicesTask = nil
        networkTask?.cancel()
        networkTask = nil

        notificationService.onAction = nil
        ringtonePlayer.stopRinging()
        audioDeviceManager.stopMicTest()
        networkMonitor.stop()

        await engine.hangupAll()
        await engine.setNullSoundDevice()
        await engine.stop()

        activeCalls.removeAll()
        pendingIncomingCalls.removeAll()
        autoRejectedCallIDs.removeAll()
        selectedCallID = nil
        incomingCall = nil
        callStats.removeAll()
        lastStatsCounters.removeAll()
        txVuLevel = 0
        rxVuLevel = 0
        registrationState = .offline
        isBootstrapped = false
    }

    // MARK: - Accounts & Settings

    public func selectAccount(_ id: UUID?) async {
        if let id, !accounts.contains(where: { $0.id == id }) {
            lastError = "Selected account no longer exists."
            return
        }

        activeAccountID = id
        settings.activeAccountID = id
        await persistSettings()
        await applyCurrentAccountToEngine()
    }

    public func saveAccount(
        _ account: SipAccount,
        password: String?,
        tlsKeyPassword: String?
    ) async {
        do {
            try await accountStore.saveAccount(
                account,
                password: password,
                tlsKeyPassword: tlsKeyPassword
            )
            accounts = try await accountStore.loadAccounts()
            lastError = nil

            if activeAccountID == account.id {
                await applyCurrentAccountToEngine()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteAccount(_ id: UUID) async {
        do {
            try await accountStore.deleteAccount(id: id)
            accounts = try await accountStore.loadAccounts()
            lastError = nil

            if activeAccountID == id {
                activeAccountID = nil
                settings.activeAccountID = nil
                await persistSettings()
                await applyCurrentAccountToEngine()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func loadAccountPassword(id: UUID) async -> String {
        await accountStore.password(for: id)
    }

    public func loadTlsKeyPassword(id: UUID) async -> String {
        await accountStore.tlsKeyPassword(for: id)
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) async {
        let previous = settings
        mutate(&settings)
        await persistSettings()

        if !settings.autoAnswerEnabled {
            cancelAutoAnswerTimer()
        }

        if previous.inputGain != settings.inputGain || previous.outputGain != settings.outputGain {
            await engine.setAudioLevels(inputGain: settings.inputGain, outputGain: settings.outputGain)
        }

        if previous.codecPriorities != settings.codecPriorities {
            availableCodecs = settings.codecPriorities
            await engine.applyCodecPriorities(settings.codecPriorities)
        }

        let audioSelectionChanged =
            previous.inputDeviceUID != settings.inputDeviceUID
            || previous.outputDeviceUID != settings.outputDeviceUID
            || previous.ringtoneDeviceUID != settings.ringtoneDeviceUID

        if audioSelectionChanged {
            let resolution = audioDeviceManager.resolveSelection(
                savedInputUID: settings.inputDeviceUID,
                savedOutputUID: settings.outputDeviceUID,
                savedRingtoneUID: settings.ringtoneDeviceUID,
                available: audioDevices
            )
            audioNotice = resolution.fellBackToDefault ? resolution.fallbackReason : nil

            let callAudioChanged =
                previous.inputDeviceUID != settings.inputDeviceUID
                || previous.outputDeviceUID != settings.outputDeviceUID
            if callAudioChanged && !activeCalls.isEmpty {
                await applyResolvedAudioDevicesToEngine(
                    devices: audioDevices,
                    refreshPjsip: false
                )
            }
        }

        let needsEngineRestart =
            previous.localPort != settings.localPort
            || previous.rtpPortMin != settings.rtpPortMin
            || previous.rtpPortMax != settings.rtpPortMax
            || previous.stunServers != settings.stunServers
            || previous.dnsSrvServers != settings.dnsSrvServers
            || previous.userAgent != settings.userAgent
            || previous.echoCancellation != settings.echoCancellation
            || previous.vadEnabled != settings.vadEnabled

        if needsEngineRestart && activeCalls.isEmpty {
            do {
                try await engine.start(settings: settings)
                await syncCodecsWithEngine()
                await syncAudioDevices(applyToEngine: false)
                await engine.setNullSoundDevice()
                await engine.setAudioLevels(inputGain: settings.inputGain, outputGain: settings.outputGain)
                await applyCurrentAccountToEngine()
            } catch {
                lastError = error.localizedDescription
            }
        } else if previous.localAccountEnabled != settings.localAccountEnabled
            || previous.activeAccountID != settings.activeAccountID {
            if let savedID = settings.activeAccountID,
               accounts.contains(where: { $0.id == savedID }) {
                activeAccountID = savedID
            } else {
                activeAccountID = nil
            }
            await applyCurrentAccountToEngine()
        }
    }

    // MARK: - Calling Actions

    public func dial(_ input: String, useLocalAccount: Bool? = nil) async {
        let localMode: Bool
        if let useLocalAccount {
            localMode = useLocalAccount
        } else {
            localMode = activeAccount == nil
        }

        guard let uri = SipUriFormatter.buildDialURI(
            input: input,
            account: activeAccount,
            useLocalAccount: localMode
        ) else {
            lastError = "Invalid SIP address or destination number."
            return
        }

        // MicroSIP behavior: place any active non-held call on hold before initiating a new call.
        await holdOtherActiveCalls(except: nil)

        await applyResolvedAudioDevicesToEngine(devices: audioDevices, refreshPjsip: false)

        let callID: Int32
        do {
            callID = try await engine.makeCall(uri: uri, useLocalAccount: localMode)
            autoRejectedCallIDs.remove(callID)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            if activeCalls.isEmpty {
                await engine.setNullSoundDevice()
            }
            return
        }

        let extractedNumber = SipUriFormatter.extractDisplayNumber(from: uri)
        let contactName = await resolveContactName(for: uri, fallbackNumber: extractedNumber)
        let displayName = contactName ?? (extractedNumber.isEmpty ? uri : extractedNumber)

        if let existingIndex = activeCalls.firstIndex(where: { $0.id == callID }) {
            activeCalls[existingIndex].remoteURI = uri
            activeCalls[existingIndex].remoteDisplayName = displayName
            activeCalls[existingIndex].direction = .outgoing
            activeCalls[existingIndex].isLocalAccount = localMode
        } else {
            let session = CallSession(
                id: callID,
                remoteURI: uri,
                remoteDisplayName: displayName,
                direction: .outgoing,
                state: .calling,
                isLocalAccount: localMode
            )
            activeCalls.append(session)
        }

        selectedCallID = callID
        startPollingIfNeeded()
    }

    public func redialLast() async {
        let target = callHistory.first(where: { $0.direction == .outgoing })?.number
            ?? callHistory.first?.number
        guard let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        dialInput = target
        await dial(target)
    }

    public func callPickup(target: String) async {
        guard let pickupURI = SipUriFormatter.buildPickupURI(
            target: target,
            prefix: settings.callPickupCode,
            account: activeAccount
        ) else {
            lastError = "Invalid call pickup target."
            return
        }
        await dial(pickupURI, useLocalAccount: false)
    }

    public func answerIncoming(callID: Int32) async {
        cancelAutoAnswerTimer()
        ringtonePlayer.stopRinging()
        notificationService.removeCallNotification(callID: callID)

        await holdOtherActiveCalls(except: callID)
        await applyResolvedAudioDevicesToEngine(devices: audioDevices, refreshPjsip: false)

        let pendingSession = pendingIncomingCalls.removeValue(forKey: callID)
            ?? (incomingCall?.id == callID ? incomingCall : nil)

        if incomingCall?.id == callID {
            incomingCall = nil
        }

        if let existingIndex = activeCalls.firstIndex(where: { $0.id == callID }) {
            if activeCalls[existingIndex].state == .incoming {
                activeCalls[existingIndex].state = .connecting
            }
        } else if var session = pendingSession {
            session.state = .connecting
            activeCalls.append(session)
        }

        selectedCallID = callID

        do {
            try await engine.answerCall(callID: callID)
            lastError = nil
            startPollingIfNeeded()
        } catch {
            lastError = error.localizedDescription
            activeCalls.removeAll { $0.id == callID }
            if selectedCallID == callID {
                selectedCallID = activeCalls.first?.id
            }
            if activeCalls.isEmpty {
                stopPolling()
                await engine.setNullSoundDevice()
            }
        }
    }

    public func rejectIncoming(callID: Int32) async {
        cancelAutoAnswerTimer()
        ringtonePlayer.stopRinging()
        notificationService.removeCallNotification(callID: callID)

        let rejectedSession = pendingIncomingCalls.removeValue(forKey: callID)
            ?? (incomingCall?.id == callID ? incomingCall : nil)

        if incomingCall?.id == callID {
            incomingCall = nil
        }

        autoRejectedCallIDs.insert(callID)

        do {
            try await engine.hangupCall(callID: callID, statusCode: 486)
        } catch {
            lastError = error.localizedDescription
        }

        if let session = rejectedSession {
            await persistCallRecord(
                for: session,
                directionOverride: .missed,
                duration: 0,
                statusCode: 486,
                statusText: "Busy Here"
            )
        }
    }

    public func hangup(callID: Int32) async {
        if incomingCall?.id == callID || pendingIncomingCalls[callID] != nil {
            await rejectIncoming(callID: callID)
            return
        }

        do {
            try await engine.hangupCall(callID: callID, statusCode: 0)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func toggleHold(callID: Int32) async {
        guard let index = activeCalls.firstIndex(where: { $0.id == callID }) else { return }
        let targetHold = !activeCalls[index].isOnHold

        if !targetHold {
            await holdOtherActiveCalls(except: callID)
        }

        do {
            try await engine.setHold(callID: callID, onHold: targetHold)
            updateCall(id: callID) { $0.isOnHold = targetHold }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func toggleMute(callID: Int32) async {
        guard let index = activeCalls.firstIndex(where: { $0.id == callID }) else { return }
        let targetMuted = !activeCalls[index].isMuted

        do {
            try await engine.setMute(callID: callID, muted: targetMuted)
            updateCall(id: callID) { $0.isMuted = targetMuted }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func sendDtmf(digit: String) async {
        let trimmed = digit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let call = selectedCall else { return }

        do {
            try await engine.sendDtmf(callID: call.id, digits: trimmed, method: settings.dtmfMethod)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func blindTransfer(callID: Int32, to: String) async {
        let call = activeCalls.first(where: { $0.id == callID })
        let useLocal = call?.isLocalAccount ?? (activeAccount == nil)

        guard let targetURI = SipUriFormatter.buildDialURI(
            input: to,
            account: activeAccount,
            useLocalAccount: useLocal
        ) else {
            lastError = "Invalid transfer destination."
            return
        }

        do {
            try await engine.blindTransfer(callID: callID, targetURI: targetURI)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func attendedTransfer(callID: Int32, toCallID: Int32) async {
        guard callID != toCallID else { return }

        do {
            try await engine.attendedTransfer(callID: callID, targetCallID: toCallID)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Audio & Quick Toggles

    public func selectAudioDevice(role: AudioRole, uid: String?) async {
        let normalized: String?
        if let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            normalized = trimmed
        } else {
            normalized = nil
        }

        switch role {
        case .ringtone:
            settings.ringtoneDeviceUID = normalized
        case .output:
            settings.outputDeviceUID = normalized
        case .input:
            settings.inputDeviceUID = normalized
        }

        await persistSettings()

        let resolution = audioDeviceManager.resolveSelection(
            savedInputUID: settings.inputDeviceUID,
            savedOutputUID: settings.outputDeviceUID,
            savedRingtoneUID: settings.ringtoneDeviceUID,
            available: audioDevices
        )
        audioNotice = resolution.fellBackToDefault ? resolution.fallbackReason : nil

        if (role == .input || role == .output) && !activeCalls.isEmpty {
            await applyResolvedAudioDevicesToEngine(devices: audioDevices, refreshPjsip: true)
        }
    }

    public func toggleDND() async {
        await updateSettings { $0.dndEnabled.toggle() }
    }

    public func toggleAutoAnswer() async {
        await updateSettings { $0.autoAnswerEnabled.toggle() }
    }

    // MARK: - Contacts & Call History

    public func addOrUpdateContact(_ contact: ContactItem) async {
        do {
            _ = try await contactsStore.upsert(contact)
            await refreshContacts(search: lastContactsSearch)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteContact(id: Int64) async {
        do {
            try await contactsStore.delete(id: id)
            await refreshContacts(search: lastContactsSearch)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func refreshCallHistory(search: String = "") async {
        lastCallHistorySearch = search
        do {
            callHistory = try await callHistoryStore.fetchAll(search: search)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func refreshContacts(search: String = "") async {
        lastContactsSearch = search
        do {
            contacts = try await contactsStore.fetchAll(search: search)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func clearCallHistory() async {
        do {
            try await callHistoryStore.deleteAll()
            callHistory = []
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - SIP Event Handling

    private func handleSipEvent(_ event: SipEvent) async {
        switch event {
        case .registrationChanged(let state):
            registrationState = state

        case .incomingCall(let callID, let remoteURI, let displayName, let isLocal):
            await handleIncomingCall(
                callID: callID,
                remoteURI: remoteURI,
                displayName: displayName,
                isLocal: isLocal
            )

        case .callStateChanged(let callID, let state, let statusCode, let statusText, let remoteURI, let displayName):
            await handleCallStateChanged(
                callID: callID,
                state: state,
                statusCode: statusCode,
                statusText: statusText,
                remoteURI: remoteURI,
                displayName: displayName
            )

        case .callMediaChanged(let callID, let isActive, let isOnHold, let isSrtp, let codecName):
            updateCall(id: callID) { call in
                call.isOnHold = isOnHold
                call.isSrtpActive = isSrtp
                if !codecName.isEmpty {
                    call.codecName = codecName
                }
                if isActive && call.state == .confirmed && call.connectedAt == nil {
                    call.connectedAt = Date()
                }
            }

        case .transferStatus(let callID, let statusCode, let statusText, let isFinal):
            logStore.append(
                level: statusCode >= 400 ? 2 : 4,
                rawText: "Transfer status [call \(callID)]: \(statusCode) \(statusText) (final: \(isFinal))",
                timestamp: Date()
            )
            updateCall(id: callID) { call in
                call.lastStatusCode = statusCode
                call.lastStatusText = statusText
            }
            if isFinal && statusCode >= 300 {
                lastError = "Transfer failed (\(statusCode) \(statusText))."
            }

        case .logMessage(let level, let text, let timestamp):
            logStore.append(level: level, rawText: text, timestamp: timestamp)

        case .error(let message):
            lastError = message
            logStore.append(level: 1, rawText: "ERROR: \(message)", timestamp: Date())
        }
    }

    private func handleIncomingCall(
        callID: Int32,
        remoteURI: String,
        displayName: String,
        isLocal: Bool
    ) async {
        autoRejectedCallIDs.remove(callID)
        let extractedNumber = SipUriFormatter.extractDisplayNumber(from: remoteURI)
        let contactName = await resolveContactName(for: remoteURI, fallbackNumber: extractedNumber)
        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let headerDisplay = trimmedDisplay.isEmpty
            ? SipUriFormatter.extractDisplayName(from: remoteURI)
            : trimmedDisplay
        let resolvedName = contactName
            ?? headerDisplay
            ?? (extractedNumber.isEmpty ? remoteURI : extractedNumber)

        let session = CallSession(
            id: callID,
            remoteURI: remoteURI,
            remoteDisplayName: resolvedName,
            direction: .incoming,
            state: .incoming,
            isLocalAccount: isLocal
        )

        // Review Focus #5: DND immediately rejects incoming calls with 486 Busy Here.
        if settings.dndEnabled {
            autoRejectedCallIDs.insert(callID)
            try? await engine.hangupCall(callID: callID, statusCode: 486)
            await persistCallRecord(
                for: session,
                directionOverride: .missed,
                duration: 0,
                statusCode: 486,
                statusText: "Busy Here (DND)"
            )
            return
        }

        // Call Waiting disabled while another call is already active/ringing -> reject with 486.
        if !settings.callWaitingEnabled && (!activeCalls.isEmpty || incomingCall != nil) {
            autoRejectedCallIDs.insert(callID)
            try? await engine.hangupCall(callID: callID, statusCode: 486)
            await persistCallRecord(
                for: session,
                directionOverride: .missed,
                duration: 0,
                statusCode: 486,
                statusText: "Busy Here"
            )
            return
        }

        pendingIncomingCalls[callID] = session
        incomingCall = session

        if enableRingtonePlayback && activeCalls.isEmpty {
            let resolution = audioDeviceManager.resolveSelection(
                savedInputUID: settings.inputDeviceUID,
                savedOutputUID: settings.outputDeviceUID,
                savedRingtoneUID: settings.ringtoneDeviceUID,
                available: audioDevices
            )
            ringtonePlayer.startRinging(
                deviceUID: resolution.ringtoneDevice?.id,
                customFilePath: settings.customRingtonePath
            )
        }

        notificationService.showIncomingCallNotification(
            callID: callID,
            callerName: resolvedName,
            remoteURI: remoteURI
        )

        // Review Focus #5: Auto-Answer only fires when there is NO already-confirmed or connecting call.
        let hasExistingEstablishedCall = activeCalls.contains {
            $0.state == .confirmed || $0.state == .connecting
        }

        if settings.autoAnswerEnabled && !hasExistingEstablishedCall {
            cancelAutoAnswerTimer()
            let delay = max(0, settings.autoAnswerDelay)
            if delay == 0 {
                await answerIncoming(callID: callID)
            } else {
                autoAnswerCountdown = delay
                autoAnswerTask = Task { [weak self] in
                    var remaining = delay
                    while remaining > 0 {
                        try? await Task.sleep(for: .seconds(1))
                        guard let self, !Task.isCancelled else { return }
                        remaining -= 1
                        self.autoAnswerCountdown = remaining > 0 ? remaining : nil
                    }
                    guard let self, !Task.isCancelled else { return }
                    if self.incomingCall?.id == callID {
                        await self.answerIncoming(callID: callID)
                    }
                }
            }
        }
    }

    private func handleCallStateChanged(
        callID: Int32,
        state: CallStateKind,
        statusCode: Int,
        statusText: String,
        remoteURI: String,
        displayName: String
    ) async {
        if state == .disconnected {
            notificationService.removeCallNotification(callID: callID)

            var disconnectedSession: CallSession?

            if let idx = activeCalls.firstIndex(where: { $0.id == callID }) {
                disconnectedSession = activeCalls.remove(at: idx)
            }

            if let pending = pendingIncomingCalls.removeValue(forKey: callID),
               disconnectedSession == nil {
                disconnectedSession = pending
            }

            if incomingCall?.id == callID {
                cancelAutoAnswerTimer()
                ringtonePlayer.stopRinging()
                if disconnectedSession == nil {
                    disconnectedSession = incomingCall
                }
                incomingCall = nil
            }

            let statsForCall = callStats.removeValue(forKey: callID)
            lastStatsCounters.removeValue(forKey: callID)

            if selectedCallID == callID {
                selectedCallID = activeCalls.first?.id
            }

            if autoRejectedCallIDs.remove(callID) == nil, var session = disconnectedSession {
                session.state = .disconnected
                session.lastStatusCode = statusCode
                session.lastStatusText = statusText
                if session.codecName.isEmpty, let statsCodec = statsForCall?.codecName {
                    session.codecName = statsCodec
                }

                let duration: Int
                if let connectedAt = session.connectedAt {
                    duration = max(0, Int(Date().timeIntervalSince(connectedAt)))
                } else {
                    duration = 0
                }

                let finalDirection: CallDirection =
                    (session.direction == .incoming && session.connectedAt == nil)
                    ? .missed
                    : session.direction

                await persistCallRecord(
                    for: session,
                    directionOverride: finalDirection,
                    duration: duration,
                    statusCode: statusCode,
                    statusText: statusText
                )
            }

            // Idle Mic Protection: stop polling, reset VU meters, and release CoreAudio sound device.
            if activeCalls.isEmpty {
                stopPolling()
                await engine.setNullSoundDevice()
            }
            return
        }

        if let index = activeCalls.firstIndex(where: { $0.id == callID }) {
            activeCalls[index].state = state
            activeCalls[index].lastStatusCode = statusCode
            activeCalls[index].lastStatusText = statusText
            if !remoteURI.isEmpty && activeCalls[index].remoteURI.isEmpty {
                activeCalls[index].remoteURI = remoteURI
            }
            if state == .confirmed && activeCalls[index].connectedAt == nil {
                activeCalls[index].connectedAt = Date()
            }
            startPollingIfNeeded()
            return
        }

        if incomingCall?.id == callID || pendingIncomingCalls[callID] != nil {
            if state == .connecting || state == .confirmed {
                cancelAutoAnswerTimer()
                ringtonePlayer.stopRinging()
                notificationService.removeCallNotification(callID: callID)

                let candidate = pendingIncomingCalls.removeValue(forKey: callID)
                    ?? (incomingCall?.id == callID ? incomingCall : nil)
                if incomingCall?.id == callID {
                    incomingCall = nil
                }
                if var session = candidate {
                    session.state = state
                    session.lastStatusCode = statusCode
                    session.lastStatusText = statusText
                    if state == .confirmed && session.connectedAt == nil {
                        session.connectedAt = Date()
                    }
                    activeCalls.append(session)
                    selectedCallID = callID
                    startPollingIfNeeded()
                }
            } else {
                if incomingCall?.id == callID {
                    incomingCall?.state = state
                    incomingCall?.lastStatusCode = statusCode
                    incomingCall?.lastStatusText = statusText
                }
                if var pending = pendingIncomingCalls[callID] {
                    pending.state = state
                    pending.lastStatusCode = statusCode
                    pending.lastStatusText = statusText
                    pendingIncomingCalls[callID] = pending
                }
            }
            return
        }

        // Handle early outbound state callbacks that arrive before `makeCall` returns.
        if state != .incoming && !autoRejectedCallIDs.contains(callID) {
            let extractedNumber = SipUriFormatter.extractDisplayNumber(from: remoteURI)
            let contactName = await resolveContactName(for: remoteURI, fallbackNumber: extractedNumber)
            let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = contactName
                ?? (trimmedDisplay.isEmpty ? nil : trimmedDisplay)
                ?? (extractedNumber.isEmpty ? remoteURI : extractedNumber)

            let session = CallSession(
                id: callID,
                remoteURI: remoteURI,
                remoteDisplayName: resolvedName,
                direction: .outgoing,
                state: state,
                isLocalAccount: activeAccount == nil,
                connectedAt: state == .confirmed ? Date() : nil,
                lastStatusCode: statusCode,
                lastStatusText: statusText
            )
            activeCalls.append(session)
            if selectedCallID == nil {
                selectedCallID = callID
            }
            startPollingIfNeeded()
        }
    }

    // MARK: - Audio & Network Hot-Plug Handlers

    private func handleAudioDevicesChanged(_ devices: [AudioDeviceInfo]) async {
        cachedPjsipAudioDevices = await engine.refreshAudioDevices()
        audioDevices = enrichDevicesWithPjsipIndex(devices, pjsipDevices: cachedPjsipAudioDevices)

        let resolution = audioDeviceManager.resolveSelection(
            savedInputUID: settings.inputDeviceUID,
            savedOutputUID: settings.outputDeviceUID,
            savedRingtoneUID: settings.ringtoneDeviceUID,
            available: audioDevices
        )

        audioNotice = resolution.fellBackToDefault ? resolution.fallbackReason : nil

        if !activeCalls.isEmpty {
            await applyResolutionToEngine(resolution)
        } else if enableRingtonePlayback && incomingCall != nil && ringtonePlayer.isRinging {
            ringtonePlayer.startRinging(
                deviceUID: resolution.ringtoneDevice?.id,
                customFilePath: settings.customRingtonePath
            )
        }
    }

    private func handleNetworkEvent(_ event: NetworkEvent) async {
        switch event {
        case .pathChanged(let isSatisfied):
            logStore.append(
                level: 4,
                rawText: "Network path changed (satisfied=\(isSatisfied))",
                timestamp: Date()
            )
            if isSatisfied {
                await engine.handleNetworkChange()
            }
        case .systemWillSleep:
            logStore.append(level: 4, rawText: "System will sleep", timestamp: Date())
        case .systemDidWake:
            logStore.append(
                level: 4,
                rawText: "System did wake; refreshing SIP network transports",
                timestamp: Date()
            )
            await engine.handleNetworkChange()
        }
    }

    // MARK: - Polling Loops

    private func startPollingIfNeeded() {
        guard !activeCalls.isEmpty else { return }

        if vuPollingTask == nil {
            let interval = vuPollInterval
            vuPollingTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    guard !self.activeCalls.isEmpty else { break }
                    let levels = await self.engine.getVuLevels()
                    guard !Task.isCancelled, !self.activeCalls.isEmpty else { break }
                    self.txVuLevel = levels.tx
                    self.rxVuLevel = levels.rx
                    try? await Task.sleep(for: interval)
                }
            }
        }

        if statsPollingTask == nil {
            let interval = statsPollInterval
            statsPollingTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let snapshot = self.activeCalls
                    guard !snapshot.isEmpty else { break }

                    for call in snapshot where call.state == .confirmed || call.state == .connecting || call.state == .early {
                        guard !Task.isCancelled else { return }
                        if var stats = await self.engine.getCallStats(callID: call.id) {
                            guard !Task.isCancelled,
                                  self.activeCalls.contains(where: { $0.id == call.id }) else {
                                continue
                            }

                            let previous = self.lastStatsCounters[call.id] ?? (rxPackets: 0, rxLoss: 0)
                            let deltaPackets: UInt32 = stats.rxPackets >= previous.rxPackets
                                ? (stats.rxPackets - previous.rxPackets)
                                : stats.rxPackets
                            let deltaLoss: UInt32 = stats.rxLoss >= previous.rxLoss
                                ? (stats.rxLoss - previous.rxLoss)
                                : stats.rxLoss
                            self.lastStatsCounters[call.id] = (
                                rxPackets: stats.rxPackets,
                                rxLoss: stats.rxLoss
                            )

                            stats.mos = MosCalculator.computeMOS(
                                deltaPackets: deltaPackets,
                                deltaLoss: deltaLoss,
                                jitterMs: stats.jitterMs,
                                rttMs: stats.rttMs
                            )
                            self.callStats[call.id] = stats

                            if !stats.codecName.isEmpty {
                                self.updateCall(id: call.id) { existing in
                                    existing.codecName = stats.codecName
                                    existing.isSrtpActive = stats.isSrtp
                                }
                            }
                        }
                    }

                    try? await Task.sleep(for: interval)
                }
            }
        }
    }

    private func stopPolling() {
        vuPollingTask?.cancel()
        vuPollingTask = nil
        statsPollingTask?.cancel()
        statsPollingTask = nil
        txVuLevel = 0
        rxVuLevel = 0
    }

    private func cancelAutoAnswerTimer() {
        autoAnswerTask?.cancel()
        autoAnswerTask = nil
        autoAnswerCountdown = nil
    }

    // MARK: - Private Helpers

    private func applyCurrentAccountToEngine() async {
        let account = activeAccount
        let password: String
        let tlsKeyPassword: String

        if let account {
            password = await accountStore.password(for: account.id)
            tlsKeyPassword = await accountStore.tlsKeyPassword(for: account.id)
        } else {
            password = ""
            tlsKeyPassword = ""
        }

        do {
            try await engine.applyAccount(
                account,
                password: password,
                tlsKeyPassword: tlsKeyPassword,
                localAccountEnabled: settings.localAccountEnabled,
                localPort: settings.localPort
            )
            if account == nil {
                registrationState = settings.localAccountEnabled ? .localOnly : .offline
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            if account != nil {
                registrationState = .failed(code: 0, reason: error.localizedDescription)
            }
        }
    }

    private func syncCodecsWithEngine() async {
        let engineCodecs = await engine.listCodecs()
        if engineCodecs.isEmpty {
            availableCodecs = settings.codecPriorities
            await engine.applyCodecPriorities(availableCodecs)
            return
        }

        let savedByID = Dictionary(uniqueKeysWithValues: settings.codecPriorities.map { ($0.id, $0) })
        var merged: [CodecInfo] = []

        // Preserve saved priority ordering for codecs supported by the engine.
        for saved in settings.codecPriorities where engineCodecs.contains(where: { $0.id == saved.id }) {
            merged.append(saved)
        }
        // Append any newly discovered engine codecs not yet in saved settings.
        for codec in engineCodecs where savedByID[codec.id] == nil {
            merged.append(codec)
        }

        availableCodecs = merged
        await engine.applyCodecPriorities(merged)
    }

    private func syncAudioDevices(applyToEngine: Bool) async {
        let current = audioDeviceManager.currentDevices()
        cachedPjsipAudioDevices = await engine.refreshAudioDevices()
        audioDevices = enrichDevicesWithPjsipIndex(current, pjsipDevices: cachedPjsipAudioDevices)

        let resolution = audioDeviceManager.resolveSelection(
            savedInputUID: settings.inputDeviceUID,
            savedOutputUID: settings.outputDeviceUID,
            savedRingtoneUID: settings.ringtoneDeviceUID,
            available: audioDevices
        )
        audioNotice = resolution.fellBackToDefault ? resolution.fallbackReason : nil

        if applyToEngine {
            await applyResolutionToEngine(resolution)
        }
    }

    private func applyResolvedAudioDevicesToEngine(
        devices: [AudioDeviceInfo],
        refreshPjsip: Bool
    ) async {
        if refreshPjsip || cachedPjsipAudioDevices.isEmpty {
            cachedPjsipAudioDevices = await engine.refreshAudioDevices()
        }

        let resolution = audioDeviceManager.resolveSelection(
            savedInputUID: settings.inputDeviceUID,
            savedOutputUID: settings.outputDeviceUID,
            savedRingtoneUID: settings.ringtoneDeviceUID,
            available: devices
        )
        audioNotice = resolution.fellBackToDefault ? resolution.fallbackReason : nil

        await applyResolutionToEngine(resolution)
    }

    private func applyResolutionToEngine(_ resolution: AudioDeviceResolution) async {
        let captureIndex = audioDeviceManager.matchPjsipDeviceIndex(
            for: resolution.captureDevice,
            in: cachedPjsipAudioDevices,
            isInput: true
        )
        let playbackIndex = audioDeviceManager.matchPjsipDeviceIndex(
            for: resolution.playbackDevice,
            in: cachedPjsipAudioDevices,
            isInput: false
        )

        do {
            try await engine.setAudioDevices(
                captureIndex: captureIndex,
                playbackIndex: playbackIndex
            )
            await engine.setAudioLevels(inputGain: settings.inputGain, outputGain: settings.outputGain)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func enrichDevicesWithPjsipIndex(
        _ devices: [AudioDeviceInfo],
        pjsipDevices: [PjsipAudioDevice]
    ) -> [AudioDeviceInfo] {
        devices.map { device in
            var copy = device
            let index = audioDeviceManager.matchPjsipDeviceIndex(
                for: device,
                in: pjsipDevices,
                isInput: device.hasInput && !device.hasOutput
            )
            copy.pjsipIndex = index >= 0 ? index : nil
            return copy
        }
    }

    private func holdOtherActiveCalls(except excludedCallID: Int32?) async {
        for call in activeCalls where call.id != excludedCallID
            && !call.isOnHold
            && (call.state == .confirmed || call.state == .connecting) {
            do {
                try await engine.setHold(callID: call.id, onHold: true)
                updateCall(id: call.id) { $0.isOnHold = true }
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func updateCall(id: Int32, _ mutate: (inout CallSession) -> Void) {
        guard let index = activeCalls.firstIndex(where: { $0.id == id }) else { return }
        mutate(&activeCalls[index])
    }

    private func resolveContactName(for remoteURI: String, fallbackNumber: String) async -> String? {
        if let match = try? await contactsStore.resolveName(forNumber: remoteURI) {
            return match
        }
        if !fallbackNumber.isEmpty,
           fallbackNumber != remoteURI,
           let match = try? await contactsStore.resolveName(forNumber: fallbackNumber) {
            return match
        }
        return nil
    }

    private func persistCallRecord(
        for session: CallSession,
        directionOverride: CallDirection,
        duration: Int,
        statusCode: Int,
        statusText: String
    ) async {
        let extractedNumber = SipUriFormatter.extractDisplayNumber(from: session.remoteURI)
        let number = extractedNumber.isEmpty ? session.remoteURI : extractedNumber
        let accountLabel = session.isLocalAccount ? "Local" : (activeAccount?.title ?? "")

        let record = CallRecord(
            callID: session.callUUID,
            accountLabel: accountLabel,
            number: number,
            displayName: session.remoteDisplayName,
            direction: directionOverride,
            timestamp: session.startedAt,
            duration: duration,
            statusCode: statusCode,
            statusText: statusText,
            codec: session.codecName
        )

        do {
            _ = try await callHistoryStore.addOrUpdate(record)
            await refreshCallHistory(search: lastCallHistorySearch)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func persistSettings() async {
        do {
            try await settingsStore.save(settings)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
