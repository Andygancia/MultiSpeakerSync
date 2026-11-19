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
                OutputMeterView(meters: model.meters, uid: row.uid)
                    .padding(.leading, 28)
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
                // No `step:` here: on macOS it becomes one tick mark per step (2001 of them),
                // which renders as a solid line and makes the slider ignore drags.
                // Whole milliseconds come from rounding in the setter instead.
                Slider(value: Binding(get: { row.delayMs }, set: { model.setDelay(row.uid, ms: $0.rounded()) }),
                       in: 0...DelayMath.maxDelayMs)
                HStack(spacing: 4) {
                    // Fine steps for calibration (the slider moves several ms per pixel).
                    ForEach([-10.0, -1.0, 1.0, 10.0], id: \.self) { delta in
                        Button(Self.nudgeLabel(delta)) { model.nudgeDelay(row.uid, by: delta) }
                            .controlSize(.small)
                            .help(delta < 0 ? "Riduci il ritardo di \(Int(-delta)) ms"
                                            : "Aumenta il ritardo di \(Int(delta)) ms")
                    }
                    DelayField(delayMs: row.delayMs) { model.setDelay(row.uid, ms: $0) }
                    Text("ms")
                }
            }
        }
    }

    static func nudgeLabel(_ delta: Double) -> String {
        (delta < 0 ? "−" : "+") + "\(Int(abs(delta)))"
    }

    static func icon(for transport: AudioDeviceInfo.Transport) -> String {
        switch transport {
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .builtIn: return "laptopcomputer"
        default: return "hifispeaker"
        }
    }
}

/// Delay in whole milliseconds. Commits on Return or focus loss, then always shows the
/// stored (clamped) value, even when it equals the previous one (e.g. 5000 → 2000 → 2000).
private struct DelayField: View {
    let delayMs: Double
    let commit: (Double) -> Void

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("ms", text: $text)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in
                if !focused { apply() }
            }
            .onChange(of: delayMs) { _, _ in
                if !isFocused { text = Self.format(delayMs) }
            }
            .onAppear { text = Self.format(delayMs) }
    }

    private func apply() {
        // Unedited (focus loss without an edit, or after Return): no commit, so a fractional
        // stored value is not rounded and Return + focus loss do not commit twice.
        guard text != Self.format(delayMs) else { return }
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(typed), value.isFinite else {
            text = Self.format(delayMs)
            return
        }
        // Same clamp as the model; `delayMs` still holds the pre-commit value here.
        let clamped = DelayMath.clampDelayMs(value)
        commit(clamped)
        text = Self.format(clamped)
    }

    private static func format(_ ms: Double) -> String {
        String(Int(ms.rounded()))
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
