# Volume master globale — design

## Perché
Abbassare o alzare tutte le casse insieme con un solo cursore, senza perdere l'equilibrio
regolato a mano tra una cassa e l'altra.

## Obiettivi
- Un cursore "Volume master" (0–100%) sempre visibile sopra la lista delle casse.
- Volume effettivo di ogni cassa = volume della cassa × master.
- I cursori delle singole casse restano invariati (mostrano il valore della cassa, non quello moltiplicato).
- Il master vale anche per le casse collegate dopo averlo spostato.

## Non obiettivi / anti-obiettivi
- Nessun "mute globale" (non richiesto).
- Il master non deve toccare il volume hardware delle casse né i cursori delle righe:
  se spostarlo cambiasse i cursori, l'equilibrio andrebbe perso (anti-obiettivo).

## Approcci considerati
1. **Guadagno master software nella pipeline (scelto).** Ogni `OutputPipeline` ha un secondo
   guadagno atomico `masterVolume`; il render usa `muted ? 0 : volume × master` con la rampa
   esistente (niente click). Funziona uguale per casse con e senza volume hardware.
2. Scalare i volumi hardware delle casse: comportamento diverso tra casse con/senza volume
   hardware e i cursori delle righe cambierebbero. Scartato.
3. "Imposta tutte uguali": scartato dall'utente, cancella l'equilibrio.

## Design
- **Core** — `OutputPipeline.masterVolume` (clamp 0…1, NaN→0) entra nel guadagno della rampa.
  `AudioEngine.masterVolume`: applicato a tutte le pipeline esistenti e a ogni pipeline nuova
  (`addOutput`, quindi anche `recreateOutputs`).
- **UI model** — `AppModel.masterVolume` osservabile + `setMasterVolume(_:)`, che lo passa
  all'engine. L'ultimo valore viene ricordato tra un avvio e l'altro (UserDefaults).
- **Profili** — `Profile.masterVolume: Float?` opzionale: i profili vecchi si caricano ancora
  (nil = non tocca il master). Salvare un profilo salva il master; applicarlo lo ripristina.
- **Vista** — barra sopra la lista: icona altoparlante piccolo, `Slider`, icona grande,
  percentuale ("Volume master"), con `.help`.
- **Test** — pipeline: il guadagno in uscita è volume × master; engine: una pipeline aggiunta
  dopo eredita il master; AppModel: il master arriva alle pipeline e si salva/ripristina nei profili.

## Lasciato a chi costruisce
Aspetto esatto della barra; chiave UserDefaults.
