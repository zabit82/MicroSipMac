import Foundation
import MicroSIPCore

@MainActor
final class AppContainer {
    let dataDirectoryURL: URL
    let engine: PjsipEngine
    let keychain: KeychainService
    let accountStore: AccountStore
    let settingsStore: SettingsStore
    let callHistoryStore: CallHistoryStore
    let contactsStore: ContactsStore
    let audioDeviceManager: AudioDeviceManager
    let ringtonePlayer: RingtonePlayer
    let networkMonitor: NetworkMonitor
    let notificationService: NotificationService
    let logStore: SipLogStore
    let phoneState: PhoneState

    init(dataDirectoryURL: URL? = nil) {
        let resolvedDirectory: URL
        if let dataDirectoryURL {
            resolvedDirectory = dataDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            resolvedDirectory = appSupport.appendingPathComponent("MicroSIPMac", isDirectory: true)
        }

        try? FileManager.default.createDirectory(
            at: resolvedDirectory,
            withIntermediateDirectories: true
        )
        self.dataDirectoryURL = resolvedDirectory

        let databaseURL = resolvedDirectory.appendingPathComponent("history.sqlite", isDirectory: false)

        let engine = PjsipEngine()
        let keychain = KeychainService()
        let accountStore = AccountStore(directoryURL: resolvedDirectory, keychain: keychain)
        let settingsStore = SettingsStore(directoryURL: resolvedDirectory)

        let (callHistoryStore, contactsStore): (CallHistoryStore, ContactsStore) = {
            do {
                let history = try CallHistoryStore(databaseURL: databaseURL)
                let contacts = try ContactsStore(databaseURL: databaseURL)
                return (history, contacts)
            } catch {
                let fallbackURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MicroSIPMac-fallback-\(UUID().uuidString).sqlite", isDirectory: false)
                let history = try! CallHistoryStore(databaseURL: fallbackURL)
                let contacts = try! ContactsStore(databaseURL: fallbackURL)
                return (history, contacts)
            }
        }()

        let audioDeviceManager = AudioDeviceManager()
        let ringtonePlayer = RingtonePlayer { uid in
            audioDeviceManager.coreAudioDeviceID(forUID: uid)
        }
        let networkMonitor = NetworkMonitor()
        let notificationService = NotificationService()
        let logStore = SipLogStore()

        self.engine = engine
        self.keychain = keychain
        self.accountStore = accountStore
        self.settingsStore = settingsStore
        self.callHistoryStore = callHistoryStore
        self.contactsStore = contactsStore
        self.audioDeviceManager = audioDeviceManager
        self.ringtonePlayer = ringtonePlayer
        self.networkMonitor = networkMonitor
        self.notificationService = notificationService
        self.logStore = logStore
        self.phoneState = PhoneState(
            engine: engine,
            accountStore: accountStore,
            settingsStore: settingsStore,
            callHistoryStore: callHistoryStore,
            contactsStore: contactsStore,
            audioDeviceManager: audioDeviceManager,
            ringtonePlayer: ringtonePlayer,
            networkMonitor: networkMonitor,
            notificationService: notificationService,
            logStore: logStore
        )
    }
}
