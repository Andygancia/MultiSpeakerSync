import SwiftUI
import MultiSpeakerCore

/// One speaker: checkbox, transport icon, name, status badge and, when selected,
/// volume, delay and mute controls.
struct OutputRowView: View {
    let row: OutputRow
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(get: { row.isSelected },
                                         set: { model.setSelected(row.uid, $0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                Image(systemName: Self.icon(for: row.transport))
                    .frame(width: 20)
                Text(row.name)
                Spacer()
                StatusBadge(status: row.status)
            }
            if row.isSelected {
                controls.padding(.leading, 28)
            }
        }
        .padding(.vertical, 4)
    }

    private var controls: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Volume")
                Slider(value: Binding(get: { row.volume }, set: { model.setVolume(row.uid, $0) }), in: 0...1)
                Button {
                    model.setMuted(row.uid, !row.isMuted)
                } label: {
                    Image(systemName: row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20)
                }
                .help(row.isMuted ? "Riattiva l'audio" : "Silenzia")
            }
            GridRow {
                Text("Ritardo")
                Slider(value: Binding(get: { row.delayMs }, set: { model.setDelay(row.uid, ms: $0) }),
                       in: 0...DelayMath.maxDelayMs, step: 1)
                HStack(spacing: 4) {
                    TextField("ms", value: Binding(get: { Int(row.delayMs.rounded()) },
                                                   set: { model.setDelay(row.uid, ms: Double($0)) }),
                              format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 60)
                    Text("ms")
                }
            }
        }
    }

    static func icon(for transport: AudioDeviceInfo.Transport) -> String {
        switch transport {
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .builtIn: return "laptopcomputer"
        default: return "hifispeaker"
        }
    }
}

private struct StatusBadge: View {
    let status: ConnectionStatus

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private var text: String {
        switch status {
        case .active: return "Attiva"
        case .available: return "Disponibile"
        case .disconnected: return "Disconnessa"
        case .unsupported: return "Non supportata"
        }
    }

    private var color: Color {
        switch status {
        case .active: return .green
        case .available: return .secondary
        case .disconnected: return .orange
        case .unsupported: return .red
        }
    }
}
