# Architettura

## Moduli (SwiftPM)

| Target | Ruolo |
|---|---|
| `RTAtomics` | Target C con le atomiche usate nei callback real-time. |
| `MultiSpeakerCore` | Motore: `Engine/` (`AudioEngine`, `OutputPipeline`, `EngineConfig`), `DSP/` (`StereoRingBuffer`, `SincResampler`, `DriftController`, `DelayMath`, `ClickGenerator`), `Devices/` (`AudioSystem`, `AudioDeviceInfo`, `FormatValidator`, `VirtualDeviceProvider`), `CoreAudio/` (`CoreAudioSystem`, `BlackHoleVirtualDevice`), `Profiles/`, `Simulation/`, `Support/Atomics.swift`. |
| `MultiSpeakerUI` | `AppModel` (stato osservabile, azioni, avvisi) e viste SwiftUI (`ContentView`, `OutputRowView`, `SyncTestBar`, `ProfileMenu`, `GuideView`...). |
| `MultiSpeakerSyncApp` | Punto d'ingresso dell'app (`App.swift`); il bundle è prodotto dal progetto Xcode o da `scripts/build-app.sh`. |
| `msync-diag` | CLI di diagnostica. |

## Thread

- **Main / UI**: `AppModel` (`@MainActor`), viste, aggiornamento dei livelli a 20 Hz. `start()` è asincrono: creazione dell'uscita virtuale e avvio dell'input (che può bloccarsi sul permesso Microfono) girano su un task separato.
- **IO di cattura**: l'IOProc di BlackHole. Legge i blocchi e li distribuisce.
- **IO di uscita**: un IOProc per ogni cassa, che legge dal proprio `OutputPipeline`.

## Flusso dei dati e regole real-time

Cattura IOProc → 8 slot di fan-out preallocati (puntatori `Unmanaged` in `rt_atomic_i64`) → per ogni uscita un `OutputPipeline` → IOProc della cassa. Nessun lock tra i thread: i parametri (ritardo, volume, mute) passano per `RTAtomicInt/Float/Bool`; gli slot vengono attivati e disattivati dal main con operazioni atomiche.

Nei callback: niente allocazioni, lock, `print`, closure/array/stringhe Swift create sul momento, chiamate al main actor. Solo memoria preallocata e atomiche. Il `grep` di verifica sui file `OutputPipeline`, `SincResampler` e `StereoRingBuffer` controlla che nei percorsi push/render/read/write/discard non compaiano `Array(`, `append(`, `print(`, `DispatchQueue`, `Task {`.

## Il ritardo come livello di riempimento

Ogni `OutputPipeline` ha uno `StereoRingBuffer` (capacità 2560 ms alla frequenza dell'ingresso). Il ritardo non è una linea di delay separata: è il livello di riempimento obiettivo del ring, cioè **60 ms di latenza base + ritardo utente**. All'avvio il ring viene riempito (priming, anche a sotto-blocchi) fino al target prima di iniziare a restituire audio; se il livello si scosta dal target di oltre 20 ms (soglia di salto) l'uscita scarta o ri-primea invece di inseguire lentamente. Cambiare il ritardo sposta il target.

## Deriva e resampling

Le casse possono lavorare a 44,1 o 48 kHz e i clock dei dispositivi derivano l'uno rispetto all'altro. Il `SincResampler` (filtro sinc con finestra di Kaiser, 64 coefficienti, rapporto variabile, calcolato con vDSP) converte dalla frequenza di ingresso a quella della cassa con oltre 95 dB di pulizia in tutta la banda udibile e taglia ciò che non può esistere alla frequenza della cassa (niente aliasing); un `DriftController` PI (kp 4e-6, ki 4e-9, limite ±0,5%) corregge il rapporto per mantenere il riempimento sul target. Il gain ramp evita click su volume e mute; un peak meter alimenta gli indicatori di livello.

## Estensione: `VirtualDeviceProvider`

Il protocollo `VirtualDeviceProvider` isola la sorgente dell'audio: dice quale dispositivo catturare, quale uscita pubblicare, quali UID interni escludere dall'elenco casse. `BlackHoleVirtualDevice` crea un aggregate pubblico «MultiSpeaker Sync» (UID `com.multispeakersync.virtual`) che incapsula `BlackHole2ch_UID`. Un futuro Audio Server Plug-in proprietario può sostituirlo implementando lo stesso protocollo, senza toccare motore e UI.

## Modalità simulata e testabilità

`SimulatedAudioSystem` implementa `AudioSystem` con dispositivi finti e due clock: `.manual` (nulla procede finché il test chiama `advance(seconds:)`, quindi test deterministici) e `.realtime` (per la modalità simulata dell'app, `--simulated`). `SimulatedVirtualDevice` e `TimerDrivenInput` completano il quadro. `AppModel` e motore dipendono solo dai protocolli, per questo l'intera suite gira senza hardware né BlackHole.
