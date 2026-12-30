import MicroSIPCore
import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    init() {}

    var body: some View {
        TabView {
            AccountsSettingsView()
                .tabItem {
                    Label("Accounts", systemImage: "person.crop.circle")
                }

            AudioSettingsView()
                .tabItem {
                    Label("Audio", systemImage: "headphones")
                }

            CodecsSettingsView()
                .tabItem {
                    Label("Codecs", systemImage: "waveform")
                }

            NetworkSettingsView()
                .tabItem {
                    Label("Network & SIP", systemImage: "network")
                }

            CallsSettingsView()
                .tabItem {
                    Label("Calls", systemImage: "phone")
                }
        }
        .frame(minWidth: 640, idealWidth: 680, minHeight: 520, idealHeight: 560)
        .onAppear {
            _ = phoneState.settings
        }
    }
}
