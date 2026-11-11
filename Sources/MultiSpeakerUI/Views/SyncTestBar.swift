import SwiftUI
import MultiSpeakerCore

/// Shown under the toolbar while the sync test is active: instructions, click interval,
/// suggested delays and a nudge row (−10/−1/+1/+10 ms) per active speaker.
struct SyncTestBar: View {
    let model: AppModel

    private var activeRows: [OutputRow] {
        model.outputs.filter { $0.isSelected && $0.status == .active }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ascolta i click da un punto centrale della stanza. Aumenta il ritardo delle casse che suonano prima delle altre finché i click coincidono.")
                .font(.callout)
            HStack(spacing: 8) {
                Text("Intervallo")
                Slider(value: Binding(get: { model.clickIntervalMs }, set: { model.clickIntervalMs = $0 }),
                       in: 500...2000, step: 100)
                    .frame(maxWidth: 220)
                Text("\(Int(model.clickIntervalMs)) ms")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button("Suggerisci ritardi") { model.applySuggestedDelays() }
                Text("stima dalla latenza dichiarata dai dispositivi, da rifinire a orecchio")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // Enabled by the profiles task.
                Button("Salva nel profilo…") {}
                    .disabled(true)
                    .help("Disponibile con i profili")
            }
            ForEach(activeRows) { row in
                HStack(spacing: 6) {
                    Text(row.name)
                    Spacer()
                    ForEach([-10.0, -1.0, 1.0, 10.0], id: \.self) { delta in
                        Button(Self.label(delta)) { model.nudgeDelay(row.uid, by: delta) }
                    }
                    Text("\(Int(row.delayMs.rounded())) ms")
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5))
    }

    static func label(_ delta: Double) -> String {
        (delta < 0 ? "−" : "+") + "\(Int(abs(delta))) ms"
    }
}
