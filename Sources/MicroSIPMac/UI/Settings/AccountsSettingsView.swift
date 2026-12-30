import AppKit
import MicroSIPCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct AccountsSettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    @State private var selectedAccountID: UUID?
    @State private var isCreatingNewAccount = false
    @State private var draft = SipAccount()
    @State private var password = ""
    @State private var tlsKeyPassword = ""
    @State private var isTlsSectionExpanded = false
    @State private var localPortText = "5060"
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false
    @State private var isSaving = false

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 215)

            Divider()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            localPortText = String(phoneState.settings.localPort)
            selectInitialAccountIfNeeded()
        }
        .onChange(of: phoneState.settings.localPort) { _, newPort in
            localPortText = String(newPort)
        }
        .onChange(of: draft.transport) { _, newTransport in
            if newTransport == .tls {
                isTlsSectionExpanded = true
            }
        }
        .task(id: selectedAccountID) {
            await loadSelectedAccountIntoDraft()
        }
    }

    // MARK: - Left Column

    private var sidebarColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SIP Accounts")
                    .font(.headline)
                Spacer()
                if phoneState.activeAccountID != nil {
                    Button("Local") {
                        Task {
                            await phoneState.selectAccount(nil)
                            showFeedback("Switched to Local Mode", isError: false)
                        }
                    }
                    .controlSize(.mini)
                    .help("Deactivate SIP account and use Local Mode")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if phoneState.accounts.isEmpty && !isCreatingNewAccount {
                VStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No SIP Accounts")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Click + to add a SIP account, or use Local Mode below.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: Binding(
                    get: { selectedAccountID },
                    set: { newValue in
                        isCreatingNewAccount = false
                        selectedAccountID = newValue
                    }
                )) {
                    ForEach(phoneState.accounts) { account in
                        AccountSidebarRow(
                            account: account,
                            isActive: phoneState.activeAccountID == account.id
                        )
                        .tag(account.id)
                    }

                    if isCreatingNewAccount {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(draft.title.isEmpty ? "New Account" : draft.title)
                                    .font(.callout)
                                Text("Unsaved draft")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(draft.id)
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            HStack(spacing: 6) {
                Button {
                    startNewAccountDraft()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add Account")

                Button {
                    Task { await duplicateSelectedAccount() }
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(selectedAccountID == nil || isCreatingNewAccount)
                .help("Duplicate Selected Account")

                Button {
                    Task { await deleteSelectedAccount() }
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(.borderless)
                .disabled(selectedAccountID == nil)
                .help("Delete Selected Account")

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Local Account (Direct IP/URI)", isOn: Binding(
                    get: { phoneState.settings.localAccountEnabled },
                    set: { newValue in
                        Task {
                            await phoneState.updateSettings { $0.localAccountEnabled = newValue }
                        }
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

                HStack(spacing: 6) {
                    Text("Local Port")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("5060", text: $localPortText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 68)
                        .multilineTextAlignment(.trailing)
                        .onSubmit {
                            applyLocalPort()
                        }
                    Button("Set") {
                        applyLocalPort()
                    }
                    .controlSize(.small)
                }
                .disabled(!phoneState.settings.localAccountEnabled)
            }
            .padding(10)
            .background(.quaternary.opacity(0.35))
        }
    }

    // MARK: - Right Column

    @ViewBuilder
    private var detailColumn: some View {
        if selectedAccountID == nil && !isCreatingNewAccount {
            VStack(spacing: 12) {
                Image(systemName: "phone.connection")
                    .font(.largeTitle)
                    .foregroundStyle(.tertiary)
                Text("Select or create a SIP account")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("You can register with UDP, TCP, or TLS/mTLS servers, or dial SIP URIs directly with Local Mode.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Button("Add SIP Account") {
                    startNewAccountDraft()
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                Form {
                    generalSection
                    transportAndMediaSection
                    tlsSection
                }
                .formStyle(.grouped)

                Divider()

                actionFooter
            }
        }
    }

    private var generalSection: some View {
        Section("General") {
            TextField("Account Label", text: $draft.label, prompt: Text("e.g. Office PBX"))
            TextField("SIP Server", text: $draft.server, prompt: Text("pbx.example.com or pbx.example.com:5061"))
            TextField("Domain", text: $draft.domain, prompt: Text("Optional — defaults to SIP Server"))
            TextField("Username", text: $draft.username, prompt: Text("Extension or SIP username"))
            TextField("Auth ID", text: $draft.authID, prompt: Text("Optional — defaults to Username"))
            SecureField("Password", text: $password, prompt: Text("Stored securely in macOS Keychain"))
            TextField("Display Name", text: $draft.displayName, prompt: Text("Optional Caller ID name"))
            TextField("Outbound Proxy", text: $draft.outboundProxy, prompt: Text("Optional proxy host[:port]"))
        }
    }

    private var transportAndMediaSection: some View {
        Section("Transport & Media") {
            Picker("Transport", selection: $draft.transport) {
                ForEach(SipTransport.allCases) { transport in
                    Text(transport.displayName).tag(transport)
                }
            }

            Picker("SRTP Mode", selection: $draft.srtp) {
                ForEach(SrtpMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("Enable ICE", isOn: $draft.iceEnabled)
            Toggle("Allow Contact / Via Rewrite (NAT)", isOn: $draft.allowRewrite)
            Toggle("Disable Session Timers", isOn: $draft.disableSessionTimer)

            LabeledContent("Register Refresh (sec)") {
                Stepper(value: $draft.registerRefresh, in: 30...3600, step: 30) {
                    Text("\(draft.registerRefresh) s")
                        .monospacedDigit()
                }
            }

            LabeledContent("Keep-Alive Interval (sec)") {
                Stepper(value: $draft.keepAlive, in: 0...300, step: 5) {
                    Text(draft.keepAlive == 0 ? "Off" : "\(draft.keepAlive) s")
                        .monospacedDigit()
                }
            }
        }
    }

    private var tlsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $isTlsSectionExpanded) {
                Toggle("Verify Server Certificate", isOn: $draft.tls.verifyServer)
                Text("Turn off to accept self-signed certificates on lab or internal PBXs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Verify Client Certificate", isOn: $draft.tls.verifyClient)

                Picker("TLS Version", selection: $draft.tls.method) {
                    ForEach(TlsMethod.allCases) { method in
                        Text(method.displayName).tag(method)
                    }
                }

                TextField("SNI Server Name", text: $draft.tls.serverName, prompt: Text("Optional TLS SNI hostname"))

                filePickerRow(
                    title: "CA Certificate File",
                    path: $draft.tls.caListPath,
                    emptyLabel: "System / Homebrew CA",
                    clearLabel: "System/Homebrew CA",
                    allowedExtensions: ["pem", "crt", "cer"],
                    includeX509: true
                )

                filePickerRow(
                    title: "Client Certificate (mTLS)",
                    path: $draft.tls.certPath,
                    emptyLabel: "None",
                    clearLabel: "Clear",
                    allowedExtensions: ["pem", "crt", "cer"],
                    includeX509: true
                )

                filePickerRow(
                    title: "Client Private Key (mTLS)",
                    path: $draft.tls.privKeyPath,
                    emptyLabel: "None",
                    clearLabel: "Clear",
                    allowedExtensions: ["key", "pem"],
                    includeX509: false
                )

                SecureField("Private Key Passphrase", text: $tlsKeyPassword, prompt: Text("Optional — stored in Keychain"))
            } label: {
                HStack(spacing: 6) {
                    Label("TLS / mTLS Configuration", systemImage: "lock.shield")
                        .fontWeight(draft.transport == .tls ? .semibold : .regular)
                    if draft.transport == .tls {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private func filePickerRow(
        title: String,
        path: Binding<String>,
        emptyLabel: String,
        clearLabel: String,
        allowedExtensions: [String],
        includeX509: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                Spacer()
                Button("Browse…") {
                    if let selectedPath = pickFile(
                        title: "Choose \(title)",
                        extensions: allowedExtensions,
                        includeX509: includeX509
                    ) {
                        path.wrappedValue = selectedPath
                    }
                }
                .controlSize(.small)

                if !path.wrappedValue.isEmpty {
                    Button(clearLabel) {
                        path.wrappedValue = ""
                    }
                    .controlSize(.small)
                }
            }

            Text(path.wrappedValue.isEmpty ? emptyLabel : path.wrappedValue)
                .font(.caption.monospaced())
                .foregroundStyle(path.wrappedValue.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private var actionFooter: some View {
        HStack(spacing: 10) {
            if let feedbackMessage {
                Label(
                    feedbackMessage,
                    systemImage: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(feedbackIsError ? .red : .green)
                .lineLimit(1)
            } else if let error = phoneState.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()

            Button("Save") {
                Task { await saveCurrentDraft(andActivate: false) }
            }
            .disabled(isSaving || draft.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button("Save & Activate") {
                Task { await saveCurrentDraft(andActivate: true) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSaving || draft.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Actions & Helpers

    private func selectInitialAccountIfNeeded() {
        guard selectedAccountID == nil, !isCreatingNewAccount else { return }
        if let activeID = phoneState.activeAccountID,
           phoneState.accounts.contains(where: { $0.id == activeID }) {
            selectedAccountID = activeID
        } else {
            selectedAccountID = phoneState.accounts.first?.id
        }
    }

    private func loadSelectedAccountIntoDraft() async {
        guard !isCreatingNewAccount else { return }
        guard let id = selectedAccountID,
              let account = phoneState.accounts.first(where: { $0.id == id }) else {
            return
        }

        draft = account
        isTlsSectionExpanded = (account.transport == .tls)
        password = ""
        tlsKeyPassword = ""

        let loadedPassword = await phoneState.loadAccountPassword(id: id)
        let loadedTlsPass = await phoneState.loadTlsKeyPassword(id: id)
        guard selectedAccountID == id, !isCreatingNewAccount else { return }
        password = loadedPassword
        tlsKeyPassword = loadedTlsPass
    }

    private func startNewAccountDraft() {
        let fresh = SipAccount()
        isCreatingNewAccount = true
        draft = fresh
        password = ""
        tlsKeyPassword = ""
        selectedAccountID = fresh.id
        isTlsSectionExpanded = false
        feedbackMessage = nil
    }

    private func duplicateSelectedAccount() async {
        guard let id = selectedAccountID,
              let existing = phoneState.accounts.first(where: { $0.id == id }) else {
            return
        }

        let existingPass = await phoneState.loadAccountPassword(id: id)
        let existingTlsPass = await phoneState.loadTlsKeyPassword(id: id)

        var copy = existing
        copy.id = UUID()
        copy.label = "\(existing.title) Copy"

        await phoneState.saveAccount(
            copy,
            password: existingPass,
            tlsKeyPassword: existingTlsPass
        )

        isCreatingNewAccount = false
        selectedAccountID = copy.id
        showFeedback("Duplicated account", isError: false)
    }

    private func deleteSelectedAccount() async {
        guard let id = selectedAccountID else { return }

        if isCreatingNewAccount {
            isCreatingNewAccount = false
            selectedAccountID = phoneState.accounts.first?.id
            return
        }

        await phoneState.deleteAccount(id)
        selectedAccountID = phoneState.activeAccountID ?? phoneState.accounts.first?.id
        showFeedback("Account deleted", isError: false)
    }

    private func saveCurrentDraft(andActivate: Bool) async {
        isSaving = true
        defer { isSaving = false }

        var cleaned = draft
        cleaned.label = cleaned.label.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.server = cleaned.server.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.domain = cleaned.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.username = cleaned.username.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.authID = cleaned.authID.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.displayName = cleaned.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.outboundProxy = cleaned.outboundProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.tls.serverName = cleaned.tls.serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.tls.caListPath = cleaned.tls.caListPath.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.tls.certPath = cleaned.tls.certPath.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.tls.privKeyPath = cleaned.tls.privKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = cleaned

        await phoneState.saveAccount(
            cleaned,
            password: password,
            tlsKeyPassword: tlsKeyPassword
        )

        if let error = phoneState.lastError {
            showFeedback(error, isError: true)
            return
        }

        isCreatingNewAccount = false
        selectedAccountID = cleaned.id

        if andActivate {
            await phoneState.selectAccount(cleaned.id)
            if let error = phoneState.lastError {
                showFeedback(error, isError: true)
            } else {
                showFeedback("Saved & Activated", isError: false)
            }
        } else {
            showFeedback("Account saved", isError: false)
        }
    }

    private func applyLocalPort() {
        let trimmed = localPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmed), port > 0 else {
            localPortText = String(phoneState.settings.localPort)
            showFeedback("Invalid local port (1–65535)", isError: true)
            return
        }
        Task {
            await phoneState.updateSettings { $0.localPort = port }
            showFeedback("Local port set to \(port)", isError: false)
        }
    }

    private func pickFile(title: String, extensions: [String], includeX509: Bool) -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        var types: [UTType] = []
        if includeX509 {
            types.append(.x509Certificate)
        }
        for ext in extensions {
            if let dynamic = UTType(tag: ext, tagClass: .filenameExtension, conformingTo: .data) {
                types.append(dynamic)
            } else if let direct = UTType(filenameExtension: ext) {
                types.append(direct)
            }
        }
        if !includeX509 {
            types.append(.plainText)
        }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        return url.path
    }

    private func showFeedback(_ message: String, isError: Bool) {
        feedbackMessage = message
        feedbackIsError = isError
    }
}

@MainActor
private struct AccountSidebarRow: View {
    let account: SipAccount
    let isActive: Bool

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.title)
                    .font(.callout)
                    .fontWeight(isActive ? .semibold : .regular)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(account.transport.displayName)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 3))

                    Text(account.effectiveDomain.isEmpty ? "No server" : account.effectiveDomain)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("Active Account")
            }
        }
        .padding(.vertical, 2)
    }
}
