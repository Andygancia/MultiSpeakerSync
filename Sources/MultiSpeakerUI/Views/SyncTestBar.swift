import SwiftUI
import MultiSpeakerCore

/// Shown under the toolbar while the sync test is active: instructions, click interval,
/// suggested delays and save. The fine −10/−1/+1/+10 ms steps live in each speaker's row.
struct SyncTestBar: View {
    let model: AppModel
    /// Opens the save-profile sheet (same as the toolbar menu).
    let onSaveProfile: () -> Void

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
                Button("Salva nel profilo…", action: onSaveProfile)
            }
            Text("Per regolare di precisione usa i pulsanti −10, −1, +1, +10 accanto al Ritardo di ogni cassa.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        // Keeps its full height: the speaker list below must not squash it.
        .fixedSize(horizontal: false, vertical: true)
        .background(.quaternary.opacity(0.5))
    }
}
