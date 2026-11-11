import SwiftUI

/// Shows one alert with a button per action.
struct AlertBanner: View {
    let alert: AppAlert
    let onAction: (AppAlert.Action) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.title).font(.headline)
                Text(alert.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack {
                    ForEach(alert.actions.indices, id: \.self) { index in
                        let action = alert.actions[index]
                        Button(Self.label(for: action)) { onAction(action) }
                    }
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    static func label(for action: AppAlert.Action) -> String {
        switch action {
        case .openGuide: return "Apri la guida"
        case .switchToSimulated: return "Prova la modalità simulata"
        case .restoreDefaultOutput: return "Ripristina MultiSpeaker Sync"
        case .openPrivacySettings: return "Apri Impostazioni di Sistema"
        case .dismiss: return "OK"
        }
    }
}
