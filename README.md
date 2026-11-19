# MultiSpeaker Sync

## Cos'è

MultiSpeaker Sync è un'app per macOS che prende l'audio di sistema (per esempio quello di Spotify) e lo riproduce contemporaneamente su più casse: gli altoparlanti del Mac, casse Bluetooth, AirPods e qualsiasi altra uscita audio. Ogni cassa ha il suo ritardo regolabile, così puoi compensare la latenza diversa di ciascun dispositivo e farle suonare allineate. Fino a 8 uscite, ritardo da 0 a 2000 ms, volume e mute per cassa.

L'app non si collega a Spotify e non aggira alcun DRM: legge soltanto l'audio che macOS consegna a un'uscita virtuale.

## Come funziona

```
App (Spotify, ...)
      |  uscita di sistema
      v
"MultiSpeaker Sync" (dispositivo aggregate pubblicato dall'app)
      |
      v
BlackHole 2ch (driver virtuale)
      |  cattura
      v
MultiSpeaker Sync (app)
      |  un ring buffer + resampler per ogni cassa
      +--> [ring buffer + ritardo] --> Altoparlanti del Mac
      +--> [ring buffer + ritardo] --> Cassa Bluetooth 1
      +--> [ring buffer + ritardo] --> Cassa Bluetooth 2
```

Il dettaglio tecnico è in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Prerequisiti

- macOS 14 o successivo.
- Xcode 16 o successivo, per compilare e per eseguire i test. I Mac Intel non possono eseguire Xcode 27 (solo Apple silicon): su Intel usa Xcode 26.x, scaricabile da <https://developer.apple.com/download/all/>.
- BlackHole 2ch, dal sito ufficiale <https://existential.audio/blackhole/>. Non serve Homebrew.

## Installazione di BlackHole

1. Scarica il pacchetto di BlackHole 2ch da <https://existential.audio/blackhole/>.
2. Installalo con il pacchetto `.pkg`.
3. Riavvia l'audio di sistema (o il Mac) perché il dispositivo compaia.

## Compilazione con Xcode

```bash
open MultiSpeakerSync.xcodeproj
```

Scegli lo scheme `MultiSpeakerSync` e premi ⌘R.

## Compilazione da terminale

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # se Xcode non è selezionato
xcodebuild -project MultiSpeakerSync.xcodeproj -scheme MultiSpeakerSync -configuration Release build
```

In alternativa `scripts/build-app.sh` compila una build universale (arm64 e x86_64) con SwiftPM, crea `build/MultiSpeaker Sync.app` e la firma ad hoc con Hardened Runtime ed entitlement per l'ingresso audio. Richiede Xcode installato (oppure `DEVELOPER_DIR` che punta a una toolchain di Xcode): la build universale non funziona con i soli Command Line Tools.

Per installarla: `scripts/install-app.sh` esegue `build-app.sh`, copia l'app in `/Applications/MultiSpeaker Sync.app` e crea il collegamento «MultiSpeaker Sync» sulla Scrivania. Rieseguilo dopo ogni aggiornamento del codice.

Nota: se il progetto sta in una cartella sincronizzata con iCloud (per esempio Scrivania o Documenti), non usare un `-derivedDataPath` dentro il progetto, perché `codesign` rifiuta gli attributi estesi del Finder che iCloud aggiunge. La posizione predefinita di DerivedData e `scripts/build-app.sh` (che esegue `xattr -cr`) vanno bene.

## Test

```bash
swift test
```

Serve Xcode selezionato; in alternativa `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`. Puoi anche aprire `Package.swift` in Xcode e premere ⌘U. Lo scheme del progetto Xcode non ha un'azione di test: non usare `xcodebuild test`.

Se il progetto sta in una cartella sincronizzata con iCloud (Scrivania, Documenti) e compare `accessing build database … disk I/O error`, la cartella `.build` è stata danneggiata dalla sincronizzazione e i test girerebbero su un binario vecchio. Compila fuori da iCloud: `swift test --scratch-path ~/Library/Caches/MultiSpeakerSync/test-build`. Per lo stesso motivo `scripts/build-app.sh` compila in `~/Library/Caches/MultiSpeakerSync/build`.

I test girano su un sistema audio simulato e non richiedono BlackHole né altoparlanti.

## Primo avvio e permesso Microfono

Al primo avvio dell'ascolto macOS chiede il permesso «Microfono»: serve per leggere l'audio dall'uscita virtuale, non viene registrato nulla dal microfono. Se lo neghi, concedilo in Impostazioni di Sistema › Privacy e sicurezza › Microfono e premi Avvia.

## Uso

1. Premi **Guida** (icona `?`) nella barra degli strumenti per i cinque passi iniziali.
2. **Selezione delle casse**: nell'elenco spunta le uscite da usare. Ogni riga mostra lo stato (Disponibile, Attiva, Disconnessa, Non supportata) e un indicatore di livello.
3. Premi **Avvia**, poi imposta «MultiSpeaker Sync» come uscita in Impostazioni di Sistema › Suono › Uscita.
4. **Ritardi e volume**: regola il ritardo (0–2000 ms), il volume e il mute di ogni cassa.
5. **Test di sincronizzazione**: attiva il pulsante nella barra degli strumenti. Un click periodico sostituisce l'audio catturato (funziona anche senza BlackHole); l'app suggerisce i ritardi e puoi correggerli con i pulsanti di regolazione fine.
6. **Profili**: il menu Profili salva e ricarica ritardi, volume, mute e casse scelte. Sono in `~/Library/Application Support/MultiSpeakerSync/profiles.json`. Salvare con il nome di un altro profilo esistente chiede conferma: premi di nuovo Salva per sostituirlo.

## Modalità simulata

Attiva «Modalità simulata» dal menu dell'app (MultiSpeaker Sync › Modalità simulata), oppure avvia l'app con l'argomento `--simulated`. Usa dispositivi finti e un generatore al posto di BlackHole: serve per provare l'interfaccia senza driver né casse.

## Limiti noti

- Il Bluetooth non garantisce una sincronizzazione perfetta: ogni cassa ha una latenza propria, che può cambiare a ogni riconnessione. Ricalibra se senti eco.
- La latenza base è di 60 ms, più il ritardo impostato per cassa.
- Con un buffer IO del dispositivo molto grande (per esempio 8192 frame) il primo blocco dopo una (ri)partenza può andare in underrun, perché la latenza base è di 60 ms.
- Il ritardo mostrato è memorizzato internamente come Float (arrotondamento sotto 0,001 ms).
- Se l'app si chiude mentre l'uscita di sistema è «MultiSpeaker Sync», la riproduzione si interrompe: va reimpostata l'uscita di sistema.
- La modalità vivavoce HFP (16 kHz) delle cuffie non è supportata.
- Nessun accesso ai dati di Spotify e nessun aggiramento del DRM.

## Risoluzione problemi

- **«BlackHole non è installato»**: installa BlackHole 2ch (vedi sopra), riavvia l'audio o il Mac e riapri l'app, oppure prova la modalità simulata. Compare anche se BlackHole sparisce mentre l'audio è attivo: l'ascolto si ferma e, quando BlackHole torna disponibile, premi Avvia.
- **«Accesso all'audio negato»**: concedi il permesso Microfono in Impostazioni di Sistema › Privacy e sicurezza › Microfono, poi premi Avvia.
- **«… si è disconnessa»**: la riproduzione continua sulle altre casse; quando la cassa si ricollega viene riattivata con le stesse impostazioni.
- **«… è di nuovo collegata»**: volume, ritardo e mute sono stati ripristinati, nessuna azione richiesta.
- **«… non supporta il formato richiesto»**: se la cassa lavora a 16 kHz è in modalità vivavoce; scegli un altro microfono in Impostazioni di Sistema › Suono › Ingresso, poi scollega e ricollega la cassa. Gli altri casi sono dispositivi senza canali di uscita, con frequenza oltre 192.000 Hz o che non accettano audio PCM float.
- **«Troppe casse selezionate»**: si possono usare al massimo 8 casse contemporaneamente; la cassa in più viene deselezionata. Togline un'altra e riprova.
- **«L'uscita audio di sistema è cambiata»**: il suono non va più a MultiSpeaker Sync; usa «Ripristina MultiSpeaker Sync» nel banner o reimposta l'uscita nelle Impostazioni di Sistema.
- **«Impossibile avviare l'audio»**: il banner riporta il motivo; controlla BlackHole e il permesso Microfono e riprova.
- **«Errore audio»**: una cassa non è partita mentre l'audio era già attivo; il banner riporta il motivo. Deseleziona e riseleziona la cassa, oppure premi Ferma e poi Avvia.
- **«Profili non leggibili»**: il file dei profili era danneggiato; ne viene salvata una copia accanto all'originale e si riparte da un elenco vuoto.
- **«Errore nei profili»**: non è stato possibile leggere o aggiornare `profiles.json`; il banner riporta il motivo. Controlla i permessi della cartella `~/Library/Application Support/MultiSpeakerSync`.

## msync-diag

Strumento da riga di comando per diagnosticare i dispositivi:

```bash
swift run msync-diag list                 # elenca i dispositivi (uid, nome, trasporto, canali, frequenza, latenza)
swift run msync-diag tone <uid> [secondi] # riproduce un tono a 440 Hz sul dispositivo
swift run msync-diag publish              # crea (o riusa) l'uscita «MultiSpeaker Sync»
```

## Verifiche manuali da fare

Queste verifiche non sono state eseguibili in modo automatico:

- Percorso reale con BlackHole e Spotify, per circa 10 minuti, senza glitch udibili.
- L'aggregate «MultiSpeaker Sync» compare in Impostazioni di Sistema › Suono e non si duplica al riavvio dell'app.
- Audio udibile sugli altoparlanti integrati.
- Casse Bluetooth elencate e riprodotte (anche dispositivi multi-buffer).
- Disconnessione e riconnessione degli AirPods, con il ritardo ripristinato.
- Seleziona gli AirPods: nessun pallino arancione del microfono e il dispositivo resta a 48 kHz.
- Gli indicatori di livello si aggiornano.
- Controllo visivo di finestra, barra del test di sincronizzazione, menu Profili e Guida.
