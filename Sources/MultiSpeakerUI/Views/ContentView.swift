import SwiftUI

/// Main window: toolbar, alert banner, speaker list and system-output bar.
/// `isSimulated` is owned by the App, which replaces the model when it changes.
public struct ContentView: View {
    let model: AppModel
    @Binding var isSimulated: Bool
    @State private var isSavingProfile = false
    @State private var isConfirmingDelete = false

    public init(model: AppModel, isSimulated: Binding<Bool>) {
        self.model = model
        _isSimulated = isSimulated
    }

    public var body: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            if let alert = model.alerts.first {
                AlertBanner(alert: alert) { action in
                    if action == .switchToSimulated { isSimulated = true }
                    model.perform(action, on: alert)
                }
                .padding([.horizontal, .top], 12)
            }
            if model.isSyncTestActive {
                SyncTestBar(model: model, onSaveProfile: { isSavingProfile = true })
                Divider()
            }
            MasterVolumeBar(model: model)
            Divider()
            List(model.outputs) { row in
                OutputRowView(row: row, model: model)
            }
            Divider()
            systemOutputBar
        }
        .background {
            // Drives the meters at 20 Hz while the window is on screen.
            TimelineView(.periodic(from: .now, by: 0.05)) { context in
                Color.clear.onChange(of: context.date) { _, _ in model.refreshLevels() }
            }
        }
        .sheet(isPresented: $isSavingProfile) { SaveProfileSheet(model: model) }
        .sheet(isPresented: $model.isGuidePresented) { GuideView(model: model) }
        .confirmationDialog(
            "Eliminare il profilo «\(model.currentProfile?.name ?? "")»?",
            isPresented: $isConfirmingDelete, titleVisibility: .visible
        ) {
            Button("Elimina", role: .destructive) {
                if let id = model.currentProfileID { model.deleteProfile(id: id) }
            }
            Button("Annulla", role: .cancel) {}
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    if model.isRunning { model.stop() } else { Task { await model.start() } }
                } label: {
                    Label(model.isRunning ? "Ferma" : "Avvia",
                          systemImage: model.isRunning ? "stop.fill" : "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(model.isStarting)
                sourceIndicator
            }
            ToolbarItem(placement: .primaryAction) {
                ProfileMenu(model: model, isSaving: $isSavingProfile, isConfirmingDelete: $isConfirmingDelete)
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Binding(get: { model.isSyncTestActive },
                                     set: { on in Task { await model.setSyncTest(on) } })) {
                    Label("Test di sincronizzazione", systemImage: "metronome")
                }
                .toggleStyle(.button)
                .disabled(model.isStarting)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.isGuidePresented = true } label: {
                    Label("Guida", systemImage: "questionmark.circle")
                }
                .help("Apri la guida")
            }
        }
    }

    /// Where the audio comes from: input meter, source name and sample rate, centred
    /// on one line next to Avvia/Ferma.
    @ViewBuilder private var sourceIndicator: some View {
        switch model.captureStatus {
        case .ready(let rate):
            HStack(spacing: 8) {
                InputMeterView(meters: model.meters)
                VStack(alignment: .leading, spacing: 0) {
                    Text("BlackHole").font(.callout.weight(.medium))
                    Text("\(Self.formatRate(rate)) kHz").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .fixedSize()
            .help("Livello dell'audio ricevuto da BlackHole")
        case .missingDriver:
            Label("BlackHole mancante", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.red)
        case .permissionDenied:
            Label("Accesso all'audio negato", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.red)
        }
    }

    private var systemOutputBar: some View {
        HStack(spacing: 6) {
            if !model.systemOutputIsVirtual {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text("Uscita di sistema: \(model.systemOutputName ?? "nessuna")")
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// 48000 → "48", 44100 → "44,1" (kHz, Italian decimal comma).
    static func formatRate(_ rate: Double) -> String {
        (rate / 1000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "it_IT")))
    }
}
