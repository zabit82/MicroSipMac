import MicroSIPCore
import SwiftUI

@MainActor
struct CodecsSettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    @State private var codecs: [CodecInfo] = []

    private var sourceCodecs: [CodecInfo] {
        phoneState.availableCodecs.isEmpty
            ? phoneState.settings.codecPriorities
            : phoneState.availableCodecs
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Audio Codec Priority")
                        .font(.headline)
                    Text("Drag rows or use the arrow buttons to set SDP offer priority. Higher codecs are preferred.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Reset Defaults") {
                    resetToDefaults()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            List {
                ForEach(codecs) { codec in
                    let index = codecs.firstIndex(where: { $0.id == codec.id }) ?? 0
                    CodecRowView(
                        codec: codec,
                        canMoveUp: index > 0,
                        canMoveDown: index < codecs.count - 1,
                        onToggle: { isEnabled in
                            toggleCodec(at: index, enabled: isEnabled)
                        },
                        onMoveUp: {
                            moveCodec(from: index, offset: -1)
                        },
                        onMoveDown: {
                            moveCodec(from: index, offset: 1)
                        }
                    )
                }
                .onMove(perform: moveCodecs)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        .onAppear {
            codecs = recomputedPriorities(for: sourceCodecs)
        }
        .onChange(of: sourceCodecs) { _, updated in
            if updated != codecs {
                codecs = updated
            }
        }
    }

    // MARK: - Reordering & Persistence

    private func toggleCodec(at index: Int, enabled: Bool) {
        guard codecs.indices.contains(index) else { return }
        var updated = codecs
        updated[index].enabled = enabled
        commit(updated)
    }

    private func moveCodec(from index: Int, offset: Int) {
        let destination = index + offset
        guard codecs.indices.contains(index), codecs.indices.contains(destination) else { return }
        var updated = codecs
        let item = updated.remove(at: index)
        updated.insert(item, at: destination)
        commit(updated)
    }

    private func moveCodecs(from source: IndexSet, to destination: Int) {
        var updated = codecs
        updated.move(fromOffsets: source, toOffset: destination)
        commit(updated)
    }

    private func resetToDefaults() {
        let defaults = AppSettings.defaultCodecs
        let defaultIDs = Set(defaults.map(\.id))
        let extraDisabled = codecs
            .filter { !defaultIDs.contains($0.id) }
            .map { CodecInfo(id: $0.id, priority: 0, enabled: false) }
        commit(defaults + extraDisabled)
    }

    private func commit(_ list: [CodecInfo]) {
        let normalized = recomputedPriorities(for: list)
        codecs = normalized
        Task {
            await phoneState.updateSettings { settings in
                settings.codecPriorities = normalized
            }
        }
    }

    private func recomputedPriorities(for list: [CodecInfo]) -> [CodecInfo] {
        var nextPriority = 254
        return list.map { codec in
            var copy = codec
            if copy.enabled {
                copy.priority = UInt8(max(1, nextPriority))
                if nextPriority > 1 {
                    nextPriority -= 1
                }
            } else {
                copy.priority = 0
            }
            return copy
        }
    }
}

@MainActor
private struct CodecRowView: View {
    let codec: CodecInfo
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onToggle: (Bool) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .font(.caption)

            Toggle("", isOn: Binding(
                get: { codec.enabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 1) {
                Text(codec.id)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(codec.enabled ? .primary : .secondary)

                if let description = friendlyDescription(for: codec.id) {
                    Text(description)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text(codec.enabled ? "Priority \(codec.priority)" : "Disabled")
                .font(.caption.monospacedDigit())
                .foregroundStyle(codec.enabled ? .secondary : .tertiary)
                .frame(minWidth: 74, alignment: .trailing)

            HStack(spacing: 2) {
                Button {
                    onMoveUp()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(!canMoveUp)
                .help("Move Up")

                Button {
                    onMoveDown()
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(!canMoveDown)
                .help("Move Down")
            }
        }
        .padding(.vertical, 2)
    }

    private func friendlyDescription(for codecID: String) -> String? {
        let lower = codecID.lowercased()
        if lower.hasPrefix("pcma/") { return "G.711 A-law (8 kHz)" }
        if lower.hasPrefix("pcmu/") { return "G.711 μ-law (8 kHz)" }
        if lower.hasPrefix("g722/") { return "G.722 Wideband (16 kHz)" }
        if lower.hasPrefix("opus/") { return "Opus Fullband Adaptive" }
        if lower.hasPrefix("gsm/") { return "GSM Full Rate (8 kHz)" }
        if lower.hasPrefix("speex/") { return "Speex Speech Codec" }
        if lower.hasPrefix("ilbc/") { return "iLBC Low Bitrate" }
        if lower.hasPrefix("l16/") { return "Linear PCM Uncompressed" }
        return nil
    }
}
