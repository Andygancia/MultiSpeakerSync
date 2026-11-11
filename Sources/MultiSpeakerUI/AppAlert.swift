import Foundation
import MultiSpeakerCore

/// A user-facing alert shown in the banner, with the exact Italian copy.
public struct AppAlert: Identifiable, Equatable {
    public enum Kind: Equatable {
        case blackHoleMissing, permissionDenied, deviceDisconnected(uid: String), deviceReconnected(uid: String),
             unsupportedFormat(uid: String), defaultOutputChanged, engineFailure, profileFileCorrupted,
             tooManyOutputs, profileError
    }

    public enum Action: Equatable {
        case openGuide, switchToSimulated, restoreDefaultOutput, openPrivacySettings, dismiss
    }

    public let id: UUID
    public let kind: Kind
    public let title: String
    public let message: String
    public let actions: [Action]

    public init(kind: Kind, title: String, message: String, actions: [Action]) {
        id = UUID()
        self.kind = kind
        self.title = title
        self.message = message
        self.actions = actions
    }

    public static func blackHoleMissing() -> AppAlert {
        AppAlert(kind: .blackHoleMissing,
                 title: "BlackHole non è installato",
                 message: "MultiSpeaker Sync usa BlackHole 2ch per ricevere l'audio delle altre app. Installalo seguendo la guida e riapri l'app, oppure prova la modalità simulata.",
                 actions: [.openGuide, .switchToSimulated])
    }

    public static func permissionDenied() -> AppAlert {
        AppAlert(kind: .permissionDenied,
                 title: "Accesso all'audio negato",
                 message: "macOS richiede il permesso «Microfono» per leggere l'audio dall'uscita virtuale. Concedilo in Impostazioni di Sistema › Privacy e sicurezza › Microfono, poi premi Avvia.",
                 actions: [.openPrivacySettings, .dismiss])
    }

    public static func deviceDisconnected(uid: String, name: String) -> AppAlert {
        AppAlert(kind: .deviceDisconnected(uid: uid),
                 title: "«\(name)» si è disconnessa",
                 message: "La riproduzione continua sulle altre casse. Quando la cassa si ricollega, MultiSpeaker Sync la riattiva con le stesse impostazioni.",
                 actions: [.dismiss])
    }

    public static func deviceReconnected(uid: String, name: String) -> AppAlert {
        AppAlert(kind: .deviceReconnected(uid: uid),
                 title: "«\(name)» è di nuovo collegata",
                 message: "Volume, ritardo e mute sono stati ripristinati.",
                 actions: [.dismiss])
    }

    public static func unsupportedFormat(uid: String, name: String, issue: FormatIssue) -> AppAlert {
        let message: String
        switch issue {
        case .handsFreeMode(let rate):
            message = "La cassa lavora a \(Int(rate)) Hz: probabilmente è in modalità vivavoce. Scegli un altro microfono in Impostazioni di Sistema › Suono › Ingresso, poi scollega e ricollega la cassa."
        case .noOutputChannels:
            message = "Il dispositivo non ha canali di uscita."
        case .rateTooHigh(let rate):
            message = "La frequenza di campionamento \(Int(rate)) Hz non è supportata (massimo 192.000 Hz)."
        case .unsupportedStreamFormat:
            message = "Il dispositivo non usa un formato PCM float compatibile."
        }
        return AppAlert(kind: .unsupportedFormat(uid: uid),
                        title: "«\(name)» non supporta il formato richiesto",
                        message: message,
                        actions: [.dismiss])
    }

    public static func defaultOutputChanged(newName: String) -> AppAlert {
        AppAlert(kind: .defaultOutputChanged,
                 title: "L'uscita audio di sistema è cambiata",
                 message: "Ora il suono va a «\(newName)» invece che a MultiSpeaker Sync, quindi le casse non ricevono più audio.",
                 actions: [.restoreDefaultOutput, .dismiss])
    }

    /// `whileRunning`: the audio was already playing (a speaker failed to attach, a hot-plug
    /// failed) rather than failing to start.
    public static func engineFailure(_ error: Error, whileRunning: Bool = false) -> AppAlert {
        AppAlert(kind: .engineFailure,
                 title: whileRunning ? "Errore audio" : "Impossibile avviare l'audio",
                 message: "\(error.localizedDescription)",
                 actions: [.dismiss])
    }

    public static func tooManyOutputs() -> AppAlert {
        AppAlert(kind: .tooManyOutputs,
                 title: "Troppe casse selezionate",
                 message: EngineError.tooManyOutputs.localizedDescription,
                 actions: [.dismiss])
    }

    public static func profileError(_ error: Error) -> AppAlert {
        AppAlert(kind: .profileError,
                 title: "Errore nei profili",
                 message: error.localizedDescription,
                 actions: [.dismiss])
    }

    public static func profileFileCorrupted(backup: URL) -> AppAlert {
        AppAlert(kind: .profileFileCorrupted,
                 title: "Profili non leggibili",
                 message: "Il file dei profili era danneggiato. Ne è stata salvata una copia in \(backup.path) e si riparte con un elenco vuoto.",
                 actions: [.dismiss])
    }
}
