import MicroSIPCore
import SwiftUI

struct CallsHistoryView: View {
    @Environment(PhoneState.self) private var phoneState
    @State private var searchText: String = ""
    @State private var showClearConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            // Search & Clear toolbar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    TextField("Search calls…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                )

                Button {
                    showClearConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .disabled(phoneState.callHistory.isEmpty)
                .opacity(phoneState.callHistory.isEmpty ? 0.4 : 1)
                .help("Clear Call History")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if phoneState.callHistory.isEmpty {
                ContentUnavailableView {
                    Label(
                        searchText.isEmpty ? "No Recent Calls" : "No Matching Calls",
                        systemImage: "clock"
                    )
                } description: {
                    Text(
                        searchText.isEmpty
                            ? "Completed and missed SIP calls will appear here."
                            : "Try a different name, number, or status."
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(phoneState.callHistory) { record in
                    CallHistoryRow(record: record) {
                        redial(record)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        redial(record)
                    }
                    .contextMenu {
                        Button {
                            redial(record)
                        } label: {
                            Label("Call \(record.number)", systemImage: "phone.fill")
                        }

                        Button {
                            phoneState.dialInput = record.number
                        } label: {
                            Label("Copy to Dialer", systemImage: "square.and.pencil")
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                }
                .listStyle(.plain)
            }
        }
        .onChange(of: searchText) { _, newValue in
            Task { await phoneState.refreshCallHistory(search: newValue) }
        }
        .confirmationDialog(
            "Clear all call history?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                Task { await phoneState.clearCallHistory() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved call log entries from this Mac.")
        }
    }

    private func redial(_ record: CallRecord) {
        let target = record.number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        phoneState.dialInput = target
        Task { await phoneState.dial(target) }
    }
}

private struct CallHistoryRow: View {
    let record: CallRecord
    let onCall: () -> Void

    private var titleText: String {
        let trimmedName = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName.isEmpty ? record.number : trimmedName
    }

    private var showSubtitleNumber: Bool {
        let trimmedName = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedName.isEmpty && trimmedName != record.number
    }

    var body: some View {
        HStack(spacing: 9) {
            directionIcon
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(titleText)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(record.direction == .missed ? .red : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if record.statusCode > 0 {
                        statusCodePill(code: record.statusCode)
                    }
                }

                HStack(spacing: 5) {
                    if showSubtitleNumber {
                        Text(record.number)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·")
                            .foregroundStyle(.tertiary)
                    }

                    Text(formattedTimestamp(record.timestamp))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)

                    if record.duration > 0 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(formattedDuration(record.duration))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            Button(action: onCall) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(Color.green.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)
            .help("Call \(record.number)")
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private var directionIcon: some View {
        switch record.direction {
        case .outgoing:
            Image(systemName: "phone.arrow.up.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.blue)
        case .incoming:
            Image(systemName: "phone.arrow.down.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.green)
        case .missed:
            Image(systemName: "phone.arrow.down.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.red)
        }
    }

    private func statusCodePill(code: Int) -> some View {
        let tint: Color
        switch code {
        case 200..<300: tint = .green
        case 300..<400: tint = .orange
        case 400..<700: tint = .red
        default: tint = .secondary
        }

        return Text("\(code)")
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(
                Capsule()
                    .fill(tint.opacity(0.13))
            )
    }

    private func formattedTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func formattedDuration(_ seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
}
