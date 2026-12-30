import AppKit
import MicroSIPCore
import SwiftUI

private enum MainTab: String, CaseIterable, Identifiable {
    case dialer = "Dialer"
    case calls = "Calls"
    case contacts = "Contacts"
    case sipLog = "SIP Log"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .dialer: return "circle.grid.3x3.fill"
        case .calls: return "clock.fill"
        case .contacts: return "person.2.fill"
        case .sipLog: return "terminal.fill"
        }
    }
}

struct MainWindowView: View {
    @Environment(PhoneState.self) private var phoneState
    @Environment(SipLogStore.self) private var logStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var selectedTab: MainTab = .dialer

    private var logErrorCount: Int {
        logStore.entries.reduce(into: 0) { count, entry in
            if let code = entry.statusCode, code >= 400 {
                count += 1
            } else if entry.level <= 2 {
                count += 1
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            tabBar
            noticeBanners

            Group {
                switch selectedTab {
                case .dialer:
                    DialerView()
                case .calls:
                    CallsHistoryView()
                case .contacts:
                    ContactsView()
                case .sipLog:
                    SipLogView(isEmbedded: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            FooterAudioBarView()
        }
        .frame(minWidth: 330, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(
            MainWindowAccessor { window in
                AppDelegate.shared?.registerMainWindow(window)
            }
        )
        .onAppear {
            AppDelegate.openWindowHandler = { id in
                openWindow(id: id)
            }
            AppDelegate.openSettingsHandler = {
                openSettings()
            }
        }
        .onChange(of: phoneState.activeCalls.count) { oldCount, newCount in
            if oldCount == 0 && newCount > 0 {
                selectedTab = .dialer
            }
        }
    }

    // MARK: - Top Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    Task { await phoneState.selectAccount(nil) }
                } label: {
                    HStack {
                        Text("Local Only")
                        if phoneState.activeAccountID == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                if !phoneState.accounts.isEmpty {
                    Divider()
                    ForEach(phoneState.accounts) { account in
                        Button {
                            Task { await phoneState.selectAccount(account.id) }
                        } label: {
                            HStack {
                                Text(account.title)
                                if phoneState.activeAccountID == account.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()

                Button {
                    openSettings()
                } label: {
                    Label("Manage Accounts…", systemImage: "person.crop.circle.badge.plus")
                }
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusIndicatorColor)
                        .frame(width: 8, height: 8)
                        .shadow(color: statusIndicatorColor.opacity(0.45), radius: 2)

                    Text(phoneState.activeAccount?.title ?? "Local Only")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .help(phoneState.registrationState.label)

            Spacer(minLength: 4)

            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.001))
                    )
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Segmented Tab Picker

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(MainTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.snappy(duration: 0.16)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)

                        if tab == .dialer && !phoneState.activeCalls.isEmpty {
                            Text("\(phoneState.activeCalls.count)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.green))
                        } else if tab == .sipLog && logErrorCount > 0 {
                            Text(logErrorCount > 99 ? "99+" : "\(logErrorCount)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.red))
                        }
                    }
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                            .shadow(
                                color: isSelected ? Color.black.opacity(0.08) : .clear,
                                radius: 1.5,
                                y: 0.5
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.primary.opacity(0.09) : Color.clear,
                                lineWidth: 0.5
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Dismissible Banners

    @ViewBuilder
    private var noticeBanners: some View {
        VStack(spacing: 4) {
            if let error = phoneState.lastError, !error.isEmpty {
                DismissibleBannerView(
                    icon: "exclamationmark.triangle.fill",
                    message: error,
                    tint: .red
                ) {
                    phoneState.lastError = nil
                }
            }

            if let notice = phoneState.audioNotice, !notice.isEmpty {
                DismissibleBannerView(
                    icon: "speaker.slash.fill",
                    message: notice,
                    tint: .orange
                ) {
                    phoneState.audioNotice = nil
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, (phoneState.lastError != nil || phoneState.audioNotice != nil) ? 6 : 0)
    }

    private var statusIndicatorColor: Color {
        if phoneState.isAnyCallActive {
            return .orange
        }
        if phoneState.settings.dndEnabled {
            return .purple
        }
        switch phoneState.registrationState {
        case .registered:
            return .green
        case .registering:
            return .orange
        case .failed:
            return .red
        case .offline, .localOnly:
            return .gray
        }
    }
}

private struct DismissibleBannerView: View {
    let icon: String
    let message: String
    let tint: Color
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)

            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
        )
    }
}

private final class WindowObserverView: NSView {
    var onResolve: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            onResolve?(window)
        }
    }
}

private struct MainWindowAccessor: NSViewRepresentable {
    let onResolve: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        nsView.onResolve = onResolve
        if let window = nsView.window {
            onResolve(window)
        }
    }
}
