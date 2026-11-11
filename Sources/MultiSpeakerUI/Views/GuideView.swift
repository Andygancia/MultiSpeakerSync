import SwiftUI

/// In-app setup guide: five numbered steps, a green check where the app state confirms it.
public struct GuideView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    public init(model: AppModel) {
        self.model = model
    }

    private var blackHoleInstalled: Bool { model.captureStatus != .missingDriver }
    private var bluetoothReady: Bool {
        model.outputs.contains { $0.transport == .bluetooth && ($0.status == .available || $0.status == .active) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Guida").font(.title2.bold())
                Spacer()
                Button("Chiudi") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "Installa BlackHole 2ch", done: blackHoleInstalled) {
                        Text("Scarica il pacchetto da:")
                        Link("existential.audio/blackhole", destination: URL(string: "https://existential.audio/blackhole/")!)
                        Text("Installalo e riavvia l'audio o il Mac.")
                    }
                    step(2, "Opzionale: dispositivo multi-output", done: nil) {
                        Text("Di solito non serve, perché gli altoparlanti del Mac si possono selezionare direttamente nell'elenco. Se vuoi anche un'uscita locale fuori da MultiSpeaker Sync: apri Configurazione MIDI Audio › «+» › «Crea dispositivo a uscite multiple», spunta BlackHole 2ch e l'uscita desiderata, e imposta BlackHole come dispositivo principale. In questo caso l'uscita di sistema diventa quel dispositivo, non «MultiSpeaker Sync».")
                    }
                    step(3, "Collega le casse Bluetooth prima di avviare la riproduzione", done: bluetoothReady) {
                        Text("Da Impostazioni di Sistema › Bluetooth; ogni cassa deve comparire nell'elenco come «Disponibile».")
                    }
                    step(4, "Scegli «MultiSpeaker Sync» come uscita", done: model.systemOutputIsVirtual) {
                        Text("In Impostazioni di Sistema › Suono › Uscita, oppure nelle impostazioni audio di Spotify se la tua versione offre la scelta del dispositivo. Spotify usa l'uscita di sistema.")
                    }
                    step(5, "Calibra", done: nil) {
                        Text("Avvia il Test di sincronizzazione e regola i ritardi.")
                    }
                    Text("Il Bluetooth non garantisce una sincronizzazione perfetta: ogni cassa ha una latenza propria, che può cambiare a ogni riconnessione. Ricalibra se senti eco.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(20)
            }
        }
        .frame(width: 520, height: 520)
    }

    /// `done == nil`: the app cannot confirm this step, so no check slot is shown.
    private func step<Content: View>(_ number: Int, _ title: String, done: Bool?,
                                     @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.headline)
                .frame(width: 28, height: 28)
                .background(Circle().fill(.tint.opacity(0.2)))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    if done == true {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityLabel("Completato")
                    }
                }
                content().fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
