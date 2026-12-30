import Foundation
internal import PJBridge

private final class PjsipCallbackHub: @unchecked Sendable {
    static let shared = PjsipCallbackHub()

    private let lock = NSLock()
    private var activeToken: UInt64 = 0
    private var nextToken: UInt64 = 1
    private var continuation: AsyncStream<SipEvent>.Continuation?

    func register(continuation: AsyncStream<SipEvent>.Continuation) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let token = nextToken
        nextToken &+= 1
        activeToken = token
        self.continuation = continuation
        return token
    }

    func unregister(token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if activeToken == token {
            continuation = nil
            activeToken = 0
        }
    }

    func emit(_ event: SipEvent) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(event)
    }
}

private func cStringCopy(_ ptr: UnsafePointer<CChar>?) -> String {
    guard let ptr else { return "" }
    return String(cString: ptr)
}

private func decodeCBuffer(_ buf: [CChar]) -> String {
    let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

private func transportFromC(_ raw: Int32) -> SipTransport {
    switch raw {
    case Int32(PJB_TRANSPORT_TCP.rawValue): return .tcp
    case Int32(PJB_TRANSPORT_TLS.rawValue): return .tls
    default: return .udp
    }
}

private func callStateFromC(_ raw: Int32) -> CallStateKind? {
    switch raw {
    case Int32(PJB_CALL_STATE_CALLING.rawValue): return .calling
    case Int32(PJB_CALL_STATE_INCOMING.rawValue): return .incoming
    case Int32(PJB_CALL_STATE_EARLY.rawValue): return .early
    case Int32(PJB_CALL_STATE_CONNECTING.rawValue): return .connecting
    case Int32(PJB_CALL_STATE_CONFIRMED.rawValue): return .confirmed
    case Int32(PJB_CALL_STATE_DISCONNECTED.rawValue): return .disconnected
    default: return nil
    }
}

private let pjbOnRegState: @convention(c) (
    Int32, Bool, Int32, UnsafePointer<CChar>?, Int32, UnsafeMutableRawPointer?
) -> Void = { _, isActive, statusCode, reasonPtr, transportRaw, _ in
    let reason = cStringCopy(reasonPtr)
    let transport = transportFromC(transportRaw)
    let state: RegistrationState
    if isActive {
        state = .registered(transport: transport)
    } else if statusCode == 200 {
        state = .offline
    } else if statusCode == 0 || (statusCode >= 100 && statusCode < 200) {
        state = .registering
    } else {
        state = .failed(code: Int(statusCode), reason: reason)
    }
    PjsipCallbackHub.shared.emit(.registrationChanged(state))
}

private let pjbOnIncomingCall: @convention(c) (
    Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Bool, UnsafeMutableRawPointer?
) -> Void = { callID, remoteURIPtr, displayNamePtr, isLocal, _ in
    let remoteURI = cStringCopy(remoteURIPtr)
    let displayName = cStringCopy(displayNamePtr)
    PjsipCallbackHub.shared.emit(
        .incomingCall(callID: callID, remoteURI: remoteURI, displayName: displayName, isLocal: isLocal)
    )
}

private let pjbOnCallState: @convention(c) (
    Int32, Int32, Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?
) -> Void = { callID, stateRaw, statusCode, statusTextPtr, remoteURIPtr, displayNamePtr, _ in
    guard let state = callStateFromC(stateRaw) else { return }
    let statusText = cStringCopy(statusTextPtr)
    let remoteURI = cStringCopy(remoteURIPtr)
    let displayName = cStringCopy(displayNamePtr)
    PjsipCallbackHub.shared.emit(
        .callStateChanged(
            callID: callID,
            state: state,
            statusCode: Int(statusCode),
            statusText: statusText,
            remoteURI: remoteURI,
            displayName: displayName
        )
    )
}

private let pjbOnCallMediaState: @convention(c) (
    Int32, Bool, Bool, Bool, UnsafePointer<CChar>?, UnsafeMutableRawPointer?
) -> Void = { callID, isActive, isOnHold, isSrtp, codecNamePtr, _ in
    let codecName = cStringCopy(codecNamePtr)
    PjsipCallbackHub.shared.emit(
        .callMediaChanged(
            callID: callID,
            isActive: isActive,
            isOnHold: isOnHold,
            isSrtp: isSrtp,
            codecName: codecName
        )
    )
}

private let pjbOnTransferStatus: @convention(c) (
    Int32, Int32, UnsafePointer<CChar>?, Bool, UnsafeMutableRawPointer?
) -> Void = { callID, statusCode, statusTextPtr, isFinal, _ in
    let statusText = cStringCopy(statusTextPtr)
    PjsipCallbackHub.shared.emit(
        .transferStatus(
            callID: callID,
            statusCode: Int(statusCode),
            statusText: statusText,
            isFinal: isFinal
        )
    )
}

private let pjbOnLog: @convention(c) (
    Int32, UnsafePointer<CChar>?, UnsafeMutableRawPointer?
) -> Void = { level, textPtr, _ in
    let text = cStringCopy(textPtr)
    if !text.isEmpty {
        PjsipCallbackHub.shared.emit(.logMessage(level: Int(level), text: text, timestamp: Date()))
    }
}

public final class PjsipEngine: SipEngineProtocol, @unchecked Sendable {
    public let events: AsyncStream<SipEvent>

    private let continuation: AsyncStream<SipEvent>.Continuation
    private let queue = DispatchQueue(label: "com.microsipmac.pjsip", qos: .userInitiated)

    // State accessed exclusively on `queue`
    private var isStarted = false
    private var callbackToken: UInt64 = 0
    private var currentSettings: AppSettings = .default
    private var prevRxPackets: [Int32: UInt32] = [:]
    private var prevRxLoss: [Int32: UInt32] = [:]

    public init() {
        var cont: AsyncStream<SipEvent>.Continuation!
        self.events = AsyncStream<SipEvent>(bufferingPolicy: .bufferingNewest(2048)) { continuation in
            cont = continuation
        }
        self.continuation = cont
    }

    deinit {
        let token = callbackToken
        if token != 0 {
            PjsipCallbackHub.shared.unregister(token: token)
        }
    }

    private func runOnQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: work())
            }
        }
    }

    private func runThrowingOnQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    cont.resume(returning: try work())
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public var boundUdpPort: UInt16 {
        get async {
            await runOnQueue {
                pjb_get_bound_udp_port()
            }
        }
    }

    public func start(settings: AppSettings) async throws {
        try await runThrowingOnQueue {
            if self.isStarted {
                pjb_destroy()
                self.isStarted = false
            }

            self.currentSettings = settings
            self.prevRxPackets.removeAll()
            self.prevRxLoss.removeAll()

            let token = PjsipCallbackHub.shared.register(continuation: self.continuation)
            self.callbackToken = token

            var callbacks = pjb_callbacks_t()
            callbacks.user_data = nil
            callbacks.on_reg_state = pjbOnRegState
            callbacks.on_incoming_call = pjbOnIncomingCall
            callbacks.on_call_state = pjbOnCallState
            callbacks.on_call_media_state = pjbOnCallMediaState
            callbacks.on_transfer_status = pjbOnTransferStatus
            callbacks.on_log = pjbOnLog

            let uaCStr = strdup(settings.userAgent)
            let stunCStr = strdup(settings.stunServers)
            let dnsCStr = strdup(settings.dnsSrvServers)
            defer {
                free(uaCStr)
                free(stunCStr)
                free(dnsCStr)
            }

            var cfg = pjb_init_config_t()
            cfg.local_port = settings.effectiveBindPort
            cfg.rtp_port_min = settings.rtpPortMin
            cfg.rtp_port_max = settings.rtpPortMax
            cfg.user_agent = UnsafePointer(uaCStr)
            cfg.stun_servers = UnsafePointer(stunCStr)
            cfg.dns_srv_servers = UnsafePointer(dnsCStr)
            cfg.echo_cancellation = settings.echoCancellation
            cfg.vad_enabled = settings.vadEnabled

            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_init(&cfg, &callbacks, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                PjsipCallbackHub.shared.unregister(token: token)
                self.callbackToken = 0
                let msg = decodeCBuffer(errBuf)
                self.continuation.yield(.error(msg))
                throw SipEngineError.initializationFailed(msg)
            }

            self.isStarted = true

            // Configure local account immediately if requested
            if settings.localAccountEnabled {
                var localErr = [CChar](repeating: 0, count: 256)
                _ = pjb_local_account_set(true, &localErr, localErr.count)
            }

            // Apply initial audio gain levels
            pjb_audio_set_levels(settings.inputGain, settings.outputGain)

            // Apply saved codec priorities
            for codec in settings.codecPriorities {
                let prio: UInt8 = codec.enabled ? max(codec.priority, 1) : 0
                _ = codec.id.withCString { cId in
                    pjb_codecs_set_priority(cId, prio)
                }
            }
        }
    }

    public func stop() async {
        await runOnQueue {
            if self.isStarted {
                pjb_destroy()
                self.isStarted = false
            }
            if self.callbackToken != 0 {
                PjsipCallbackHub.shared.unregister(token: self.callbackToken)
                self.callbackToken = 0
            }
            self.prevRxPackets.removeAll()
            self.prevRxLoss.removeAll()
        }
    }

    public func applyAccount(
        _ account: SipAccount?,
        password: String,
        tlsKeyPassword: String,
        localAccountEnabled: Bool,
        localPort: UInt16
    ) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }

            self.currentSettings.localAccountEnabled = localAccountEnabled
            self.currentSettings.localPort = localPort

            var errBuf = [CChar](repeating: 0, count: 512)
            let localRC = pjb_local_account_set(localAccountEnabled, &errBuf, errBuf.count)
            if localRC != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                self.continuation.yield(.error(msg))
                throw SipEngineError.accountRegistrationFailed(msg)
            }

            guard let account else {
                pjb_account_remove()
                self.continuation.yield(.registrationChanged(localAccountEnabled ? .localOnly : .offline))
                return
            }

            if account.transport == .tls {
                let caCStr = strdup(account.tls.caListPath)
                let certCStr = strdup(account.tls.certPath)
                let keyCStr = strdup(account.tls.privKeyPath)
                let keyPassCStr = strdup(tlsKeyPassword)
                let sniCStr = strdup(account.tls.serverName)
                defer {
                    free(caCStr)
                    free(certCStr)
                    free(keyCStr)
                    free(keyPassCStr)
                    free(sniCStr)
                }

                var tlsCfg = pjb_tls_config_t()
                tlsCfg.verify_server = account.tls.verifyServer
                tlsCfg.verify_client = account.tls.verifyClient
                tlsCfg.ca_list_file = UnsafePointer(caCStr)
                tlsCfg.cert_file = UnsafePointer(certCStr)
                tlsCfg.privkey_file = UnsafePointer(keyCStr)
                tlsCfg.password = UnsafePointer(keyPassCStr)
                tlsCfg.server_name = UnsafePointer(sniCStr)
                switch account.tls.method {
                case .auto: tlsCfg.method = Int32(PJB_TLS_METHOD_AUTO.rawValue)
                case .tls12: tlsCfg.method = Int32(PJB_TLS_METHOD_TLS12.rawValue)
                case .tls13: tlsCfg.method = Int32(PJB_TLS_METHOD_TLS13.rawValue)
                }

                errBuf = [CChar](repeating: 0, count: 512)
                let tlsRC = pjb_tls_configure(&tlsCfg, &errBuf, errBuf.count)
                if tlsRC == Int32(PJB_ERR_INVALID_TLS_FILE) {
                    let msg = decodeCBuffer(errBuf)
                    self.continuation.yield(.error(msg))
                    throw SipEngineError.invalidTlsFile(msg)
                } else if tlsRC != Int32(PJB_OK) {
                    let msg = decodeCBuffer(errBuf)
                    self.continuation.yield(.error(msg))
                    throw SipEngineError.tlsTransportFailed(msg)
                }
            }

            let serverCStr = strdup(account.server)
            let domainCStr = strdup(account.effectiveDomain)
            let userCStr = strdup(account.username)
            let authCStr = strdup(account.authID)
            let passCStr = strdup(password)
            let dispCStr = strdup(account.displayName)
            let proxyCStr = strdup(account.outboundProxy)
            defer {
                free(serverCStr)
                free(domainCStr)
                free(userCStr)
                free(authCStr)
                free(passCStr)
                free(dispCStr)
                free(proxyCStr)
            }

            var accCfg = pjb_account_config_t()
            accCfg.server = UnsafePointer(serverCStr)
            accCfg.domain = UnsafePointer(domainCStr)
            accCfg.username = UnsafePointer(userCStr)
            accCfg.auth_id = UnsafePointer(authCStr)
            accCfg.password = UnsafePointer(passCStr)
            accCfg.display_name = UnsafePointer(dispCStr)
            accCfg.outbound_proxy = UnsafePointer(proxyCStr)

            switch account.transport {
            case .udp: accCfg.transport = Int32(PJB_TRANSPORT_UDP.rawValue)
            case .tcp: accCfg.transport = Int32(PJB_TRANSPORT_TCP.rawValue)
            case .tls: accCfg.transport = Int32(PJB_TRANSPORT_TLS.rawValue)
            }

            switch account.srtp {
            case .disabled: accCfg.srtp_mode = Int32(PJB_SRTP_DISABLED.rawValue)
            case .optional: accCfg.srtp_mode = Int32(PJB_SRTP_OPTIONAL.rawValue)
            case .mandatory: accCfg.srtp_mode = Int32(PJB_SRTP_MANDATORY.rawValue)
            case .dtls: accCfg.srtp_mode = Int32(PJB_SRTP_DTLS.rawValue)
            case .dtlsSdes: accCfg.srtp_mode = Int32(PJB_SRTP_DTLS_SDES.rawValue)
            }

            accCfg.ice_enabled = account.iceEnabled
            accCfg.allow_rewrite = account.allowRewrite
            accCfg.reg_timeout = UInt32(max(account.registerRefresh, 30))
            accCfg.ka_interval = UInt32(max(account.keepAlive, 0))
            accCfg.disable_session_timer = account.disableSessionTimer
            accCfg.rtp_port_min = self.currentSettings.rtpPortMin
            accCfg.rtp_port_max = self.currentSettings.rtpPortMax

            self.continuation.yield(.registrationChanged(.registering))

            errBuf = [CChar](repeating: 0, count: 512)
            let accRC = pjb_account_set(&accCfg, &errBuf, errBuf.count)
            if accRC != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                self.continuation.yield(.error(msg))
                throw SipEngineError.accountRegistrationFailed(msg)
            }
        }
    }

    public func handleNetworkChange() async {
        await runOnQueue {
            guard self.isStarted else { return }
            var errBuf = [CChar](repeating: 0, count: 256)
            let rc = pjb_handle_ip_change(&errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                if !msg.isEmpty {
                    self.continuation.yield(.error(msg))
                }
            }
        }
    }

    public func makeCall(uri: String, useLocalAccount: Bool) async throws -> Int32 {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var callID: Int32 = -1
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = uri.withCString { cURI in
                pjb_call_make(cURI, useLocalAccount, &callID, &errBuf, errBuf.count)
            }
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                self.continuation.yield(.error(msg))
                throw SipEngineError.callFailed(msg)
            }
            self.prevRxPackets[callID] = 0
            self.prevRxLoss[callID] = 0
            return callID
        }
    }

    public func answerCall(callID: Int32) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_call_answer(callID, 200, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                self.continuation.yield(.error(msg))
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func hangupCall(callID: Int32, statusCode: UInt32) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_call_hangup(callID, statusCode, &errBuf, errBuf.count)
            self.prevRxPackets.removeValue(forKey: callID)
            self.prevRxLoss.removeValue(forKey: callID)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func hangupAll() async {
        await runOnQueue {
            guard self.isStarted else { return }
            pjb_call_hangup_all()
            self.prevRxPackets.removeAll()
            self.prevRxLoss.removeAll()
        }
    }

    public func setHold(callID: Int32, onHold: Bool) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_call_set_hold(callID, onHold, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func setMute(callID: Int32, muted: Bool) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_call_set_mute(callID, muted, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func sendDtmf(callID: Int32, digits: String, method: DtmfMethod) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            let cMethod: Int32
            switch method {
            case .auto: cMethod = Int32(PJB_DTMF_AUTO.rawValue)
            case .rfc2833: cMethod = Int32(PJB_DTMF_RFC2833.rawValue)
            case .sipInfo: cMethod = Int32(PJB_DTMF_SIP_INFO.rawValue)
            case .inband: cMethod = Int32(PJB_DTMF_INBAND.rawValue)
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = digits.withCString { cDigits in
                pjb_call_send_dtmf(callID, cDigits, cMethod, &errBuf, errBuf.count)
            }
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func blindTransfer(callID: Int32, targetURI: String) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = targetURI.withCString { cDest in
                pjb_call_transfer_blind(callID, cDest, &errBuf, errBuf.count)
            }
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func attendedTransfer(callID: Int32, targetCallID: Int32) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_call_transfer_attended(callID, targetCallID, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.callFailed(msg)
            }
        }
    }

    public func refreshAudioDevices() async -> [PjsipAudioDevice] {
        await runOnQueue {
            guard self.isStarted else { return [] }
            _ = pjb_audio_refresh_devices()
            var rawDevices = [pjb_audio_device_t](repeating: pjb_audio_device_t(), count: 64)
            let count = pjb_audio_list_devices(&rawDevices, Int32(rawDevices.count))
            guard count > 0 else { return [] }
            var result: [PjsipAudioDevice] = []
            result.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                var dev = rawDevices[i]
                let name = withUnsafePointer(to: &dev.name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 256) {
                        String(cString: $0)
                    }
                }
                result.append(
                    PjsipAudioDevice(
                        index: dev.index,
                        name: name,
                        inputChannels: dev.input_channels,
                        outputChannels: dev.output_channels
                    )
                )
            }
            return result
        }
    }

    public func setAudioDevices(captureIndex: Int32, playbackIndex: Int32) async throws {
        try await runThrowingOnQueue {
            guard self.isStarted else {
                throw SipEngineError.notInitialized
            }
            var errBuf = [CChar](repeating: 0, count: 512)
            let rc = pjb_audio_set_devices(captureIndex, playbackIndex, &errBuf, errBuf.count)
            if rc != Int32(PJB_OK) {
                let msg = decodeCBuffer(errBuf)
                throw SipEngineError.audioDeviceFailed(msg)
            }
        }
    }

    public func setNullSoundDevice() async {
        await runOnQueue {
            guard self.isStarted else { return }
            pjb_audio_set_null_dev()
        }
    }

    public func setAudioLevels(inputGain: Float, outputGain: Float) async {
        await runOnQueue {
            guard self.isStarted else { return }
            pjb_audio_set_levels(inputGain, outputGain)
        }
    }

    public func getVuLevels() async -> (tx: Float, rx: Float) {
        await runOnQueue {
            guard self.isStarted else { return (0, 0) }
            var tx: Float = 0
            var rx: Float = 0
            pjb_audio_get_vu_levels(&tx, &rx)
            return (tx, rx)
        }
    }

    public func listCodecs() async -> [CodecInfo] {
        await runOnQueue {
            guard self.isStarted else { return [] }
            var rawCodecs = [pjb_codec_info_t](repeating: pjb_codec_info_t(), count: 64)
            let count = pjb_codecs_list(&rawCodecs, Int32(rawCodecs.count))
            guard count > 0 else { return [] }
            var result: [CodecInfo] = []
            result.reserveCapacity(Int(count))
            for i in 0..<Int(count) {
                var c = rawCodecs[i]
                let id = withUnsafePointer(to: &c.id) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 128) {
                        String(cString: $0)
                    }
                }
                result.append(CodecInfo(id: id, priority: c.priority, enabled: c.priority > 0))
            }
            return result
        }
    }

    public func applyCodecPriorities(_ codecs: [CodecInfo]) async {
        await runOnQueue {
            guard self.isStarted else { return }
            for codec in codecs {
                let prio: UInt8 = codec.enabled ? max(codec.priority, 1) : 0
                _ = codec.id.withCString { cId in
                    pjb_codecs_set_priority(cId, prio)
                }
            }
        }
    }

    public func getCallStats(callID: Int32) async -> CallStats? {
        await runOnQueue {
            guard self.isStarted else { return nil }
            var raw = pjb_call_stats_t()
            let rc = pjb_call_get_stats(callID, &raw)
            guard rc == Int32(PJB_OK) else { return nil }

            let codecName = withUnsafePointer(to: &raw.codec_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 64) {
                    String(cString: $0)
                }
            }
            let remoteAddr = withUnsafePointer(to: &raw.remote_rtp_addr) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) {
                    String(cString: $0)
                }
            }

            let prevPkt = self.prevRxPackets[callID] ?? 0
            let prevLoss = self.prevRxLoss[callID] ?? 0
            let deltaPkt: UInt32 = raw.rx_packets >= prevPkt ? (raw.rx_packets - prevPkt) : raw.rx_packets
            let deltaLoss: UInt32 = raw.rx_loss >= prevLoss ? (raw.rx_loss - prevLoss) : raw.rx_loss
            self.prevRxPackets[callID] = raw.rx_packets
            self.prevRxLoss[callID] = raw.rx_loss

            let totalCumulative = Double(raw.rx_packets) + Double(raw.rx_loss)
            let lossPct = totalCumulative > 0 ? (Double(raw.rx_loss) / totalCumulative) * 100.0 : 0.0

            let mos = Self.computeEModelMOS(
                deltaPackets: deltaPkt,
                deltaLoss: deltaLoss,
                jitterMs: raw.jitter_ms,
                rttMs: raw.rtt_ms
            )

            return CallStats(
                codecName: codecName,
                clockRate: Int(raw.clock_rate),
                isSrtp: raw.is_srtp,
                remoteRtpAddress: remoteAddr,
                rxPackets: raw.rx_packets,
                txPackets: raw.tx_packets,
                rxLoss: raw.rx_loss,
                rxLossPercent: lossPct,
                jitterMs: raw.jitter_ms,
                rttMs: raw.rtt_ms,
                mos: mos
            )
        }
    }

    // ITU-T E-model matching MicroSIP global.cpp:593-648, clamped safely to [1.0, 4.5]
    private static func computeEModelMOS(
        deltaPackets: UInt32,
        deltaLoss: UInt32,
        jitterMs: Double,
        rttMs: Double
    ) -> Double {
        let safeJitter = jitterMs.isFinite ? max(0.0, jitterMs) : 0.0
        let safeRtt = rttMs.isFinite ? max(0.0, rttMs) : 0.0

        let totalDelta = Double(deltaPackets) + Double(deltaLoss)
        let rxLossRatio: Double
        if totalDelta <= 0 {
            rxLossRatio = 0.0
        } else {
            rxLossRatio = min(max(Double(deltaLoss) / totalDelta, 0.0), 1.0)
        }

        // Local delay (30ms) + typical CoreAudio play/rec latency (~40ms) + RTT/2 + jitter
        let avgLatency = (safeRtt / 2.0) + 30.0 + 40.0 + safeJitter
        let d2 = avgLatency - 177.3
        let id = 0.024 * avgLatency + 0.11 * d2 * (d2 < 0.0 ? 0.0 : 1.0)
        let ie = 19.8 * log(1.0 + 29.7 * rxLossRatio)
        let r = 94.2 - id - ie

        let mos: Double
        if !r.isFinite || r <= 0.0 {
            mos = 1.0
        } else if r >= 100.0 {
            mos = 4.5
        } else {
            mos = 1.0 + 0.035 * r + (7.1e-6) * r * (r - 60.0) * (100.0 - r)
        }
        return min(max(mos.isFinite ? mos : 1.0, 1.0), 4.5)
    }
}
