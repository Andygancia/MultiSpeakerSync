import SwiftUI

/// Global volume above the speaker list: scales every speaker, keeping their balance.
struct MasterVolumeBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Volume master")
            Image(systemName: "speaker.fill")
            Slider(value: Binding(get: { model.masterVolume }, set: { model.setMasterVolume($0) }), in: 0...1)
                .accessibilityLabel("Volume master")
            Image(systemName: "speaker.wave.3.fill")
            Text("\(Int((model.masterVolume * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
        .help("Regola il volume di tutte le casse mantenendo l'equilibrio tra di loro")
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
