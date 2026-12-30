import Foundation

public protocol SipEngineProtocol: Sendable {
    var events: AsyncStream<SipEvent> { get }
    var boundUdpPort: UInt16 { get async }

    func start(settings: AppSettings) async throws
    func stop() async
    func applyAccount(
        _ account: SipAccount?,
        password: String,
        tlsKeyPassword: String,
        localAccountEnabled: Bool,
        localPort: UInt16
    ) async throws
    func handleNetworkChange() async

    func makeCall(uri: String, useLocalAccount: Bool) async throws -> Int32
    func answerCall(callID: Int32) async throws
    func hangupCall(callID: Int32, statusCode: UInt32) async throws
    func hangupAll() async
    func setHold(callID: Int32, onHold: Bool) async throws
    func setMute(callID: Int32, muted: Bool) async throws
    func sendDtmf(callID: Int32, digits: String, method: DtmfMethod) async throws
    func blindTransfer(callID: Int32, targetURI: String) async throws
    func attendedTransfer(callID: Int32, targetCallID: Int32) async throws

    func refreshAudioDevices() async -> [PjsipAudioDevice]
    func setAudioDevices(captureIndex: Int32, playbackIndex: Int32) async throws
    func setNullSoundDevice() async
    func setAudioLevels(inputGain: Float, outputGain: Float) async
    func getVuLevels() async -> (tx: Float, rx: Float)

    func listCodecs() async -> [CodecInfo]
    func applyCodecPriorities(_ codecs: [CodecInfo]) async
    func getCallStats(callID: Int32) async -> CallStats?
}
