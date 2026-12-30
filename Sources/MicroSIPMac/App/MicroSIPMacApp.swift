import MicroSIPCore
import SwiftUI

@main
struct MicroSIPMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: AppContainer

    init() {
        let shared = AppDelegate.sharedContainer ?? AppContainer()
        AppDelegate.sharedContainer = shared
        self.container = shared
    }

    var body: some Scene {
        Window("MicroSIP", id: "main") {
            MainWindowView()
                .environment(container.phoneState)
                .environment(container.logStore)
        }
        .defaultSize(width: 360, height: 560)
        .windowResizability(.contentMinSize)

        Window("Live SIP Log", id: "sip-log") {
            SipLogView(isEmbedded: false)
                .environment(container.phoneState)
                .environment(container.logStore)
        }
        .defaultSize(width: 820, height: 520)

        Settings {
            SettingsView()
                .environment(container.phoneState)
                .environment(container.logStore)
        }
    }
}
