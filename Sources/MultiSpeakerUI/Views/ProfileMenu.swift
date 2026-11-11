import SwiftUI
import MultiSpeakerCore

/// Toolbar menu: the saved profiles (choosing one applies it), "Salva profilo…" and
/// "Elimina profilo corrente". The save sheet and the delete confirmation are presented
/// by `ContentView`, which owns the two flags.
struct ProfileMenu: View {
    let model: AppModel
    @Binding var isSaving: Bool
    @Binding var isConfirmingDelete: Bool

    var body: some View {
        Menu {
            ForEach(model.profiles) { profile in
                Button {
                    model.applyProfile(id: profile.id)
                } label: {
                    if profile.id == model.currentProfileID {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
            Divider()
            Button("Salva profilo…") { isSaving = true }
            Button("Elimina profilo corrente") { isConfirmingDelete = true }
                .disabled(model.currentProfileID == nil)
        } label: {
            Label(model.currentProfile?.name ?? "Profili", systemImage: "person.crop.rectangle.stack")
        }
    }
}

/// Asks for a name and saves the selected speakers as a profile.
struct SaveProfileSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var errorMessage: String?
    /// Trimmed name the user was warned about; a second Salva with it overwrites.
    @State private var confirmedOverwriteName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Salva profilo").font(.headline)
            TextField("Festa soggiorno", text: $name)
                .onSubmit(save)
                .onChange(of: name) { _, _ in
                    confirmedOverwriteName = nil
                    errorMessage = nil
                }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Salva", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { name = model.currentProfile?.name ?? "" }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.profileNameConflicts(trimmed), confirmedOverwriteName != trimmed {
            confirmedOverwriteName = trimmed
            errorMessage = "Esiste già un profilo «\(trimmed)». Premi di nuovo Salva per sostituirlo."
            return
        }
        do {
            try model.saveProfile(named: name)
            dismiss()
        } catch ProfileStoreError.invalidName {
            errorMessage = "Inserisci un nome."
        } catch ProfileStoreError.storeUnavailable {
            errorMessage = "Impossibile salvare: il file dei profili non è leggibile."
        } catch {
            errorMessage = "Impossibile salvare il profilo: \(error.localizedDescription)"
        }
    }
}
