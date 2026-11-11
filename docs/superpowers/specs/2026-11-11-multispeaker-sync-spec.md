# MultiSpeaker Sync — Specifica

> Testo della richiesta originale (2026-11-11), riportato senza modifiche. In fondo: fatti sull'ambiente verificati durante la pianificazione.

Crea un'app macOS nativa chiamata "MultiSpeaker Sync", in Swift/SwiftUI, per riprodurre lo stesso audio di Spotify (e di qualunque altra app) su più casse Bluetooth contemporaneamente, compensando i ritardi individuali.

## Obiettivo
- Spotify deve vedere un'unica uscita audio virtuale, chiamata "MultiSpeaker Sync".
- L'app riceve l'audio inviato a quell'uscita virtuale e lo duplica verso più uscite audio reali selezionate dall'utente.
- Le uscite target saranno casse Bluetooth indipendenti, per esempio: JBL PartyBox On-The-Go, UE BOOM, UE MEGABOOM.
- Ogni uscita deve avere un ritardo regolabile separatamente, in millisecondi, per ridurre l'eco fra casse.

## Piattaforma e stack
- macOS 14+.
- Swift 5.10+, SwiftUI.
- CoreAudio / AudioToolbox / AVFAudio.
- Compatibile Apple Silicon e Intel.
- Non usare API private.
- Non integrare né controllare Spotify: l'app deve funzionare a livello di audio di sistema.
- Per il dispositivo virtuale, usa BlackHole 2ch come dipendenza iniziale documentata invece di scrivere subito un driver audio proprietario. Progetta però il codice in modo che in futuro possa essere sostituito da un Audio Server Plug-in nativo.

## Funzioni richieste
1. Schermata principale con elenco delle uscite audio disponibili.
2. Selezione multipla delle casse destinatarie.
3. Per ogni cassa: nome; stato di connessione; volume indipendente; ritardo regolabile da 0 a 2.000 ms con slider e campo numerico; pulsante mute; indicatore di livello audio.
4. Pulsante "Test di sincronizzazione": riproduce un click/tick periodico; consente di regolare manualmente il ritardo di ogni cassa; salva i valori in un profilo.
5. Profili salvati, ad esempio "Festa soggiorno", con le casse e i ritardi associati.
6. Messaggi chiari quando: BlackHole non è installato; una cassa Bluetooth si disconnette; una cassa non supporta il formato richiesto; un'altra app ha cambiato l'uscita audio.
7. Guida integrata all'uso: installare BlackHole; creare un dispositivo multi-output/macOS con BlackHole e l'uscita locale desiderata, se serve; scegliere "MultiSpeaker Sync" come uscita in Spotify; collegare le casse Bluetooth prima di avviare la riproduzione.

## Requisiti tecnici
- Usa un motore audio con ring buffer per ogni output.
- Duplica il flusso stereo in PCM float32.
- Gestisci sample rate diversi e resampling, preferibilmente 44,1 e 48 kHz.
- Evita blocchi della UI e glitch audio: thread real-time dedicato e nessuna allocazione nel render callback.
- Implementa il ritardo con buffer circolare per ciascuna uscita.
- Rileva cambi di device e riconnessioni attraverso CoreAudio.
- Mantieni una latenza stabile; documenta che Bluetooth non offre sincronizzazione perfetta e che la calibrazione manuale è necessaria.
- Non tentare di aggirare DRM o accedere ai dati/audio interni di Spotify: usa esclusivamente l'audio che macOS consegna all'uscita virtuale.

## Deliverable
- Progetto Xcode compilabile.
- README in italiano con prerequisiti, installazione e uso.
- Architettura del progetto spiegata brevemente.
- Test unitari per calcolo del ritardo, buffer circolare e persistenza dei profili.
- Una modalità simulata, utile senza casse Bluetooth collegate.
- Istruzioni precise per compilare ed eseguire l'app.

## Fasi
Prima una MVP funzionante con: BlackHole come input; due o più output selezionabili; duplicazione audio; ritardo manuale per output; UI SwiftUI essenziale.
Poi: profili, test tone, stato delle connessioni e gestione robusta degli errori.

---

## Fatti sull'ambiente (verificati il 2026-11-11)
- Sul Mac sono installati solo i Command Line Tools (Swift 6.2.4). Manca Xcode completo: `xcodebuild` non funziona, e `swift test` fallisce perché né `XCTest` né `Testing` sono disponibili. `swift build` di un target SwiftUI + CoreAudio invece funziona.
- Mancano anche XcodeGen e Homebrew.
- BlackHole non è installato. Il Mac ha AirPods Pro, utili come dispositivo Bluetooth reale per le prove.
- Spotify per macOS di norma usa l'uscita audio di sistema. Per "sceglierla in Spotify", quindi, si imposta "MultiSpeaker Sync" come uscita in Impostazioni di Sistema › Suono, oppure nelle impostazioni di Spotify, se la versione installata offre il selettore.
