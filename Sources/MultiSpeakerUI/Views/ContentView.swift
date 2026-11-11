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
                captureLabel
                LevelMeterView(level: model.inputLevel)
                    .frame(width: 80)
                    .help("Livello dell'audio ricevuto")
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
            ToolbarItem(placement: .primaryAction) {
                Toggle("Modalità simulata", isOn: $isSimulated)
            }
        }
    }

    @ViewBuilder private var captureLabel: some View {
        switch model.captureStatus {
        case .ready(let rate):
            Text("BlackHole: \(Self.formatRate(rate)) Hz").foregroundStyle(.secondary)
        case .missingDriver:
            Text("BlackHole mancante").foregroundStyle(.red)
        case .permissionDenied:
            Text("Accesso all'audio negato").foregroundStyle(.red)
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

    /// 48000 → "48.000".
    static func formatRate(_ rate: Double) -> String {
        Int(rate.rounded()).formatted(.number.locale(Locale(identifier: "it_IT")))
    }
}
