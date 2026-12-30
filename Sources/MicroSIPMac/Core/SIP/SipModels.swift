import Foundation

public enum SipTransport: String, Codable, CaseIterable, Sendable, Identifiable {
    case udp
    case tcp
    case tls

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .udp: return "UDP"
        case .tcp: return "TCP"
        case .tls: return "TLS"
        }
    }
}

public enum SrtpMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case disabled
    case optional
    case mandatory
    case dtls
    case dtlsSdes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return "Disabled"
        case .optional: return "Optional (SDES)"
        case .mandatory: return "Mandatory (SDES)"
        case .dtls: return "Mandatory (DTLS-SRTP)"
        case .dtlsSdes: return "Mandatory (DTLS + SDES)"
        }
    }
}

public enum TlsMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case tls12
    case tls13

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .tls12: return "TLS 1.2"
        case .tls13: return "TLS 1.3"
        }
    }
}

public enum DtmfMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case rfc2833
    case sipInfo
    case inband

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .rfc2833: return "RFC 2833"
        case .sipInfo: return "SIP INFO"
        case .inband: return "In-Band"
        }
    }
}

public struct TlsConfig: Codable, Equatable, Sendable {
    public var verifyServer: Bool
    public var verifyClient: Bool
    public var caListPath: String
    public var certPath: String
    public var privKeyPath: String
    public var method: TlsMethod
    public var serverName: String

    public init(
        verifyServer: Bool = false,
        verifyClient: Bool = false,
        caListPath: String = "",
        certPath: String = "",
        privKeyPath: String = "",
        method: TlsMethod = .auto,
        serverName: String = ""
    ) {
        self.verifyServer = verifyServer
        self.verifyClient = verifyClient
        self.caListPath = caListPath
        self.certPath = certPath
        self.privKeyPath = privKeyPath
        self.method = method
        self.serverName = serverName
    }
}

public struct SipAccount: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var label: String
    public var server: String
    public var domain: String
    public var username: String
    public var authID: String
    public var displayName: String
    public var outboundProxy: String
    public var transport: SipTransport
    public var tls: TlsConfig
    public var srtp: SrtpMode
    public var iceEnabled: Bool
    public var allowRewrite: Bool
    public var registerRefresh: Int
    public var keepAlive: Int
    public var disableSessionTimer: Bool

    public init(
        id: UUID = UUID(),
        label: String = "",
        server: String = "",
        domain: String = "",
        username: String = "",
        authID: String = "",
        displayName: String = "",
        outboundProxy: String = "",
        transport: SipTransport = .udp,
        tls: TlsConfig = TlsConfig(),
        srtp: SrtpMode = .disabled,
        iceEnabled: Bool = false,
        allowRewrite: Bool = true,
        registerRefresh: Int = 300,
        keepAlive: Int = 15,
        disableSessionTimer: Bool = false
    ) {
        self.id = id
        self.label = label
        self.server = server
        self.domain = domain
        self.username = username
        self.authID = authID
        self.displayName = displayName
        self.outboundProxy = outboundProxy
        self.transport = transport
        self.tls = tls
        self.srtp = srtp
        self.iceEnabled = iceEnabled
        self.allowRewrite = allowRewrite
        self.registerRefresh = registerRefresh
        self.keepAlive = keepAlive
        self.disableSessionTimer = disableSessionTimer
    }

    public var effectiveDomain: String {
        let trimmedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDomain.isEmpty {
            return trimmedDomain
        }
        return server.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var title: String {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty { return trimmedLabel }
        if !username.isEmpty && !effectiveDomain.isEmpty {
            return "\(username)@\(effectiveDomain)"
        }
        if !username.isEmpty { return username }
        return "SIP Account"
    }
}

public struct CodecInfo: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var priority: UInt8
    public var enabled: Bool

    public init(id: String, priority: UInt8, enabled: Bool) {
        self.id = id
        self.priority = priority
        self.enabled = enabled
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var activeAccountID: UUID?
    public var localAccountEnabled: Bool
    public var localPort: UInt16
    public var rtpPortMin: UInt16
    public var rtpPortMax: UInt16
    public var stunServers: String
    public var dnsSrvServers: String
    public var userAgent: String
    public var dtmfMethod: DtmfMethod
    public var codecPriorities: [CodecInfo]
    public var ringtoneDeviceUID: String?
    public var outputDeviceUID: String?
    public var inputDeviceUID: String?
    public var customRingtonePath: String
    public var echoCancellation: Bool
    public var vadEnabled: Bool
    public var inputGain: Float
    public var outputGain: Float
    public var autoAnswerEnabled: Bool
    public var autoAnswerDelay: Int
    public var dndEnabled: Bool
    public var callWaitingEnabled: Bool
    public var callPickupCode: String
    public var alwaysOnTop: Bool

    public init(
        activeAccountID: UUID? = nil,
        localAccountEnabled: Bool = true,
        localPort: UInt16 = 5060,
        rtpPortMin: UInt16 = 4000,
        rtpPortMax: UInt16 = 4096,
        stunServers: String = "",
        dnsSrvServers: String = "",
        userAgent: String = "MicroSIPMac/1.0.0",
        dtmfMethod: DtmfMethod = .auto,
        codecPriorities: [CodecInfo] = AppSettings.defaultCodecs,
        ringtoneDeviceUID: String? = nil,
        outputDeviceUID: String? = nil,
        inputDeviceUID: String? = nil,
        customRingtonePath: String = "",
        echoCancellation: Bool = true,
        vadEnabled: Bool = false,
        inputGain: Float = 1.0,
        outputGain: Float = 1.0,
        autoAnswerEnabled: Bool = false,
        autoAnswerDelay: Int = 0,
        dndEnabled: Bool = false,
        callWaitingEnabled: Bool = true,
        callPickupCode: String = "**",
        alwaysOnTop: Bool = false
    ) {
        self.activeAccountID = activeAccountID
        self.localAccountEnabled = localAccountEnabled
        self.localPort = localPort
        self.rtpPortMin = rtpPortMin
        self.rtpPortMax = rtpPortMax
        self.stunServers = stunServers
        self.dnsSrvServers = dnsSrvServers
        self.userAgent = userAgent
        self.dtmfMethod = dtmfMethod
        self.codecPriorities = codecPriorities
        self.ringtoneDeviceUID = ringtoneDeviceUID
        self.outputDeviceUID = outputDeviceUID
        self.inputDeviceUID = inputDeviceUID
        self.customRingtonePath = customRingtonePath
        self.echoCancellation = echoCancellation
        self.vadEnabled = vadEnabled
        self.inputGain = inputGain
        self.outputGain = outputGain
        self.autoAnswerEnabled = autoAnswerEnabled
        self.autoAnswerDelay = autoAnswerDelay
        self.dndEnabled = dndEnabled
        self.callWaitingEnabled = callWaitingEnabled
        self.callPickupCode = callPickupCode
        self.alwaysOnTop = alwaysOnTop
    }

    public static let defaultCodecs: [CodecInfo] = [
        CodecInfo(id: "PCMA/8000/1", priority: 254, enabled: true),
        CodecInfo(id: "PCMU/8000/1", priority: 253, enabled: true),
        CodecInfo(id: "G722/16000/1", priority: 252, enabled: true),
        CodecInfo(id: "opus/48000/2", priority: 251, enabled: true),
        CodecInfo(id: "GSM/8000/1", priority: 0, enabled: false),
        CodecInfo(id: "speex/16000/1", priority: 0, enabled: false),
        CodecInfo(id: "iLBC/8000/1", priority: 0, enabled: false)
    ]

    public static let `default` = AppSettings()

    public var effectiveBindPort: UInt16 {
        localAccountEnabled ? localPort : 0
    }
}

public enum RegistrationState: Equatable, Sendable {
    case offline
    case localOnly
    case registering
    case registered(transport: SipTransport)
    case failed(code: Int, reason: String)

    public var label: String {
        switch self {
        case .offline:
            return "Offline"
        case .localOnly:
            return "Local Mode"
        case .registering:
            return "Registering..."
        case .registered(let transport):
            return "Registered (\(transport.displayName))"
        case .failed(let code, let reason):
            return reason.isEmpty ? "Error \(code)" : "Error \(code): \(reason)"
        }
    }
}

public enum CallStateKind: String, Equatable, Sendable {
    case calling
    case incoming
    case early
    case connecting
    case confirmed
    case disconnected
}

public enum CallDirection: Int, Codable, Equatable, Sendable {
    case outgoing = 0
    case incoming = 1
    case missed = 2
}

public struct CallSession: Identifiable, Equatable, Sendable {
    public let id: Int32
    public var callUUID: String
    public var remoteURI: String
    public var remoteDisplayName: String
    public var direction: CallDirection
    public var state: CallStateKind
    public var isLocalAccount: Bool
    public var isOnHold: Bool
    public var isMuted: Bool
    public var isSrtpActive: Bool
    public var codecName: String
    public var startedAt: Date
    public var connectedAt: Date?
    public var lastStatusCode: Int
    public var lastStatusText: String

    public init(
        id: Int32,
        callUUID: String = UUID().uuidString,
        remoteURI: String,
        remoteDisplayName: String,
        direction: CallDirection,
        state: CallStateKind,
        isLocalAccount: Bool = false,
        isOnHold: Bool = false,
        isMuted: Bool = false,
        isSrtpActive: Bool = false,
        codecName: String = "",
        startedAt: Date = Date(),
        connectedAt: Date? = nil,
        lastStatusCode: Int = 0,
        lastStatusText: String = ""
    ) {
        self.id = id
        self.callUUID = callUUID
        self.remoteURI = remoteURI
        self.remoteDisplayName = remoteDisplayName
        self.direction = direction
        self.state = state
        self.isLocalAccount = isLocalAccount
        self.isOnHold = isOnHold
        self.isMuted = isMuted
        self.isSrtpActive = isSrtpActive
        self.codecName = codecName
        self.startedAt = startedAt
        self.connectedAt = connectedAt
        self.lastStatusCode = lastStatusCode
        self.lastStatusText = lastStatusText
    }
}

public struct CallStats: Equatable, Sendable {
    public var codecName: String
    public var clockRate: Int
    public var isSrtp: Bool
    public var remoteRtpAddress: String
    public var rxPackets: UInt32
    public var txPackets: UInt32
    public var rxLoss: UInt32
    public var rxLossPercent: Double
    public var jitterMs: Double
    public var rttMs: Double
    public var mos: Double

    public init(
        codecName: String,
        clockRate: Int,
        isSrtp: Bool,
        remoteRtpAddress: String,
        rxPackets: UInt32,
        txPackets: UInt32,
        rxLoss: UInt32,
        rxLossPercent: Double,
        jitterMs: Double,
        rttMs: Double,
        mos: Double
    ) {
        self.codecName = codecName
        self.clockRate = clockRate
        self.isSrtp = isSrtp
        self.remoteRtpAddress = remoteRtpAddress
        self.rxPackets = rxPackets
        self.txPackets = txPackets
        self.rxLoss = rxLoss
        self.rxLossPercent = rxLossPercent
        self.jitterMs = jitterMs
        self.rttMs = rttMs
        self.mos = mos
    }
}

public struct AudioDeviceInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public var pjsipIndex: Int32?
    public var name: String
    public var hasInput: Bool
    public var hasOutput: Bool
    public var isDefaultInput: Bool
    public var isDefaultOutput: Bool

    public init(
        id: String,
        pjsipIndex: Int32? = nil,
        name: String,
        hasInput: Bool,
        hasOutput: Bool,
        isDefaultInput: Bool = false,
        isDefaultOutput: Bool = false
    ) {
        self.id = id
        self.pjsipIndex = pjsipIndex
        self.name = name
        self.hasInput = hasInput
        self.hasOutput = hasOutput
        self.isDefaultInput = isDefaultInput
        self.isDefaultOutput = isDefaultOutput
    }
}

public enum AudioRole: String, Sendable {
    case ringtone
    case output
    case input
}

public struct PjsipAudioDevice: Equatable, Sendable {
    public let index: Int32
    public let name: String
    public let inputChannels: Int32
    public let outputChannels: Int32

    public init(index: Int32, name: String, inputChannels: Int32, outputChannels: Int32) {
        self.index = index
        self.name = name
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
    }
}

public enum SipEvent: Sendable {
    case registrationChanged(RegistrationState)
    case incomingCall(callID: Int32, remoteURI: String, displayName: String, isLocal: Bool)
    case callStateChanged(
        callID: Int32,
        state: CallStateKind,
        statusCode: Int,
        statusText: String,
        remoteURI: String,
        displayName: String
    )
    case callMediaChanged(callID: Int32, isActive: Bool, isOnHold: Bool, isSrtp: Bool, codecName: String)
    case transferStatus(callID: Int32, statusCode: Int, statusText: String, isFinal: Bool)
    case logMessage(level: Int, text: String, timestamp: Date)
    case error(String)
}

public enum SipEngineError: Error, LocalizedError, Equatable, Sendable {
    case notInitialized
    case initializationFailed(String)
    case invalidTlsFile(String)
    case tlsTransportFailed(String)
    case accountRegistrationFailed(String)
    case callFailed(String)
    case audioDeviceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notInitialized:
            return "SIP engine is not initialized."
        case .initializationFailed(let msg):
            return "SIP initialization failed: \(msg)"
        case .invalidTlsFile(let msg):
            return "Invalid TLS certificate or key file: \(msg)"
        case .tlsTransportFailed(let msg):
            return "TLS transport configuration failed: \(msg)"
        case .accountRegistrationFailed(let msg):
            return "Account configuration failed: \(msg)"
        case .callFailed(let msg):
            return "Call operation failed: \(msg)"
        case .audioDeviceFailed(let msg):
            return "Audio device error: \(msg)"
        }
    }
}
