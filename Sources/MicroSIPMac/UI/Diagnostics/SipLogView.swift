import AppKit
import MicroSIPCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SipLogView: View {
    let isEmbedded: Bool

    @Environment(PhoneState.self) private var phoneState
    @Environment(SipLogStore.self) private var logStore
    @Environment(\.openWindow) private var openWindow

    @State private var selectedEntryID: UUID?
    @State private var statusBanner: String?
    @State private var bannerTask: Task<Void, Never>?

    init(isEmbedded: Bool = false) {
        self.isEmbedded = isEmbedded
    }

    private var selectedEntry: SipLogEntry? {
        guard let selectedEntryID else { return nil }
        return logStore.filteredEntries.first(where: { $0.id == selectedEntryID })
            ?? logStore.entries.first(where: { $0.id == selectedEntryID })
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarView
            Divider()

            if isEmbedded {
                embeddedBody
            } else {
                detachedBody
            }
        }
        .frame(
            minWidth: isEmbedded ? 280 : 720,
            minHeight: isEmbedded ? 220 : 480
        )
        .onDisappear {
            bannerTask?.cancel()
            bannerTask = nil
        }
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbarView: some View {
        @Bindable var store = logStore
        if isEmbedded {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Picker("Filter", selection: $store.filter) {
                        ForEach(SipLogFilter.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)

                    Spacer(minLength: 4)

                    pauseButton
                    clearButton
                    copySelectedButton
                    exportButton

                    Button {
                        openWindow(id: "sip-log")
                    } label: {
                        Label("Pop Out", systemImage: "arrow.up.right.square")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Pop Out SIP Log Window")
                }

                HStack(spacing: 6) {
                    searchField(text: $store.searchText)
                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.bar)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Filter", selection: $store.filter) {
                        ForEach(SipLogFilter.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)

                    Spacer(minLength: 8)

                    searchField(text: $store.searchText)
                        .frame(minWidth: 160, maxWidth: 240)
                }

                HStack(spacing: 8) {
                    Text("\(logStore.filteredEntries.count) of \(logStore.entries.count) entries")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if logStore.isPaused && logStore.pendingCount > 0 {
                        Text("(\(logStore.pendingCount) buffered)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .monospacedDigit()
                    }

                    if let statusBanner {
                        Text("• \(statusBanner)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        logStore.setPaused(!logStore.isPaused)
                    } label: {
                        Label(
                            logStore.isPaused ? "Resume" : "Pause",
                            systemImage: logStore.isPaused ? "play.fill" : "pause.fill"
                        )
                    }
                    .controlSize(.small)

                    Button {
                        copySelectedEntry()
                    } label: {
                        Label("Copy Selected", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                    .disabled(selectedEntry == nil)

                    Button {
                        exportLogs()
                    } label: {
                        Label("Export .log", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                    .disabled(logStore.entries.isEmpty)

                    Button(role: .destructive) {
                        selectedEntryID = nil
                        logStore.clear()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(logStore.entries.isEmpty && logStore.pendingCount == 0)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var pauseButton: some View {
        Button {
            logStore.setPaused(!logStore.isPaused)
        } label: {
            Image(systemName: logStore.isPaused ? "play.fill" : "pause.fill")
                .foregroundStyle(logStore.isPaused ? .orange : .primary)
        }
        .buttonStyle(.borderless)
        .help(logStore.isPaused ? "Resume Auto-Scroll (\(logStore.pendingCount) buffered)" : "Pause Auto-Scroll")
    }

    private var clearButton: some View {
        Button {
            selectedEntryID = nil
            logStore.clear()
        } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .disabled(logStore.entries.isEmpty && logStore.pendingCount == 0)
        .help("Clear SIP Log")
    }

    private var copySelectedButton: some View {
        Button {
            copySelectedEntry()
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .disabled(selectedEntry == nil)
        .help("Copy Selected Packet")
    }

    private var exportButton: some View {
        Button {
            exportLogs()
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .buttonStyle(.borderless)
        .disabled(logStore.entries.isEmpty)
        .help("Export .log File")
    }

    private func searchField(text: Binding<String>) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.caption)
            TextField("Search SIP, Call-ID, SDP…", text: text)
                .textFieldStyle(.plain)
                .font(.caption)
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Log Stream & Inspector

    private var embeddedBody: some View {
        VStack(spacing: 0) {
            logStreamView
            if let entry = selectedEntry {
                Divider()
                SipLogInspectorView(
                    entry: entry,
                    isCompact: true,
                    onCopy: { copyText(entry.rawText) },
                    onClose: { selectedEntryID = nil }
                )
                .frame(height: 150)
            }
        }
    }

    private var detachedBody: some View {
        VSplitView {
            logStreamView
                .frame(minHeight: 200)

            Group {
                if let entry = selectedEntry {
                    SipLogInspectorView(
                        entry: entry,
                        isCompact: false,
                        onCopy: { copyText(entry.rawText) },
                        onClose: nil
                    )
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("Select a log entry to inspect raw SIP headers and SDP payload")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                }
            }
            .frame(minHeight: 150, idealHeight: 210)
        }
    }

    private var logStreamView: some View {
        let entries = logStore.filteredEntries
        return ScrollViewReader { proxy in
            Group {
                if entries.isEmpty {
                    emptyStateView
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(entries) { entry in
                                SipLogRowView(
                                    entry: entry,
                                    isSelected: selectedEntryID == entry.id,
                                    isCompact: isEmbedded
                                )
                                .id(entry.id)
                                .onTapGesture {
                                    if isEmbedded && selectedEntryID == entry.id {
                                        selectedEntryID = nil
                                    } else {
                                        selectedEntryID = entry.id
                                    }
                                }
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .onChange(of: entries.last?.id) { _, lastID in
                guard !logStore.isPaused, let lastID else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
            .onChange(of: logStore.isPaused) { _, paused in
                if !paused, let lastID = logStore.filteredEntries.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(logStore.entries.isEmpty ? "No SIP logs captured yet" : "No log entries match the current filter")
                .font(.callout)
                .foregroundStyle(.secondary)
            if !logStore.entries.isEmpty {
                Button("Reset Filter") {
                    logStore.filter = .all
                    logStore.searchText = ""
                }
                .controlSize(.small)
            } else {
                Text("Status: \(phoneState.registrationState.label)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Actions

    private func copySelectedEntry() {
        guard let entry = selectedEntry else { return }
        copyText(entry.rawText)
    }

    private func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showStatusBanner("Copied packet to clipboard")
    }

    private func exportLogs() {
        let panel = NSSavePanel()
        panel.title = "Export SIP Log"
        panel.nameFieldStringValue = "microsip-sip-log.log"
        panel.canCreateDirectories = true

        var allowedTypes: [UTType] = []
        if let logType = UTType(filenameExtension: "log") {
            allowedTypes.append(logType)
        }
        allowedTypes.append(.plainText)
        panel.allowedContentTypes = allowedTypes

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content = logStore.exportLogText()
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            showStatusBanner("Exported \(url.lastPathComponent)")
        } catch {
            showStatusBanner("Export failed: \(error.localizedDescription)")
        }
    }

    private func showStatusBanner(_ message: String) {
        bannerTask?.cancel()
        statusBanner = message
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            statusBanner = nil
        }
    }
}

// MARK: - Row & Inspector Subviews

@MainActor
private enum SipLogFormatting {
    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    static func color(for entry: SipLogEntry) -> Color {
        if entry.level <= 1 || (entry.statusCode ?? 0) >= 400 {
            return .red
        }
        if entry.isSipPacket {
            switch entry.direction {
            case .tx:
                return .blue
            case .rx:
                return .green
            case .system:
                return .secondary
            }
        }
        return .secondary
    }

    static func directionBadge(for entry: SipLogEntry) -> String {
        if entry.level <= 1 {
            return "ERR"
        }
        switch entry.direction {
        case .tx:
            return "TX"
        case .rx:
            return "RX"
        case .system:
            return "SYS"
        }
    }
}

@MainActor
private struct SipLogRowView: View {
    let entry: SipLogEntry
    let isSelected: Bool
    let isCompact: Bool

    var body: some View {
        let tint = SipLogFormatting.color(for: entry)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(SipLogFormatting.timestampFormatter.string(from: entry.timestamp))
                .foregroundStyle(.secondary)

            Text(SipLogFormatting.directionBadge(for: entry))
                .fontWeight(.semibold)
                .foregroundStyle(tint)
                .frame(width: 26, alignment: .leading)

            Text(entry.summary)
                .foregroundStyle(tint)
                .lineLimit(1)

            if !isCompact, let callID = entry.callID, !callID.isEmpty {
                Text("[\(callID)]")
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .font(.system(size: isCompact ? 10.5 : 11.5, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

@MainActor
private struct SipLogInspectorView: View {
    let entry: SipLogEntry
    let isCompact: Bool
    let onCopy: () -> Void
    let onClose: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(SipLogFormatting.directionBadge(for: entry))
                    .font(.caption.bold().monospaced())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(SipLogFormatting.color(for: entry).opacity(0.15))
                    .foregroundStyle(SipLogFormatting.color(for: entry))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                Text(entry.summary)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if !isCompact, let callID = entry.callID {
                    Text("Call-ID: \(callID)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }

                Button {
                    onCopy()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)

                if let onClose {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Close Inspector")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(entry.rawText)
                    .font(.system(size: isCompact ? 10.5 : 11.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
