# Volume master Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Un cursore "Volume master" che scala il volume di tutte le casse mantenendo l'equilibrio tra di loro.

**Architecture:** Ogni `OutputPipeline` riceve un secondo guadagno atomico `masterVolume`; il guadagno effettivo è `muted ? 0 : volume × master`, con la rampa già esistente. `AudioEngine` tiene il master e lo applica a tutte le pipeline (anche a quelle create dopo). `AppModel` lo espone alla UI, lo ricorda in UserDefaults e lo salva nei profili.

**Tech Stack:** Swift 5.10+/SwiftPM, SwiftUI, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-19-master-volume-design.md`

## Global Constraints

- Range master 0…1, NaN → 0, default 1 (stesso clamp di `OutputPipeline.volume`).
- Il master non modifica `OutputRow.volume`, né il volume hardware (`system.setHardwareVolume`).
- `Profile.masterVolume` è `Float?`: i JSON salvati prima di questa modifica devono ancora caricarsi.
- Testi UI in italiano.
- **Niente commit:** il working tree contiene molte modifiche dell'utente non salvate negli stessi file (OutputPipeline, AppModel, ContentView, test). Lasciare tutto non committato.
- Test: `swift test` dalla radice del progetto (se manca Xcode selezionato: `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`).

## Review Focus

1. Master spostato mentre la cassa è muta → rimane muta, nessun "burst" all'unmute (il guadagno di partenza della rampa include il master) — test in Task 1.
2. Cassa con volume hardware (pipeline.volume = 1) → il master la abbassa lo stesso — test in Task 3.
3. Cassa collegata/riavviata dopo aver spostato il master (`addOutput`, `recreateOutputs`) → eredita il master — test in Task 1.
4. Profilo salvato prima della modifica (senza chiave `masterVolume`) → si carica, applicarlo non cambia il master — test in Task 2 e 3.
5. Riapertura dell'app → master ripristinato da UserDefaults; valore corrotto/assente → 1 — test in Task 3.

---

### Task 1: Master nella pipeline e nell'engine

**Files:**
- Modify: `Sources/MultiSpeakerCore/Engine/OutputPipeline.swift`
- Modify: `Sources/MultiSpeakerCore/Engine/AudioEngine.swift`
- Test: `Tests/MultiSpeakerCoreTests/OutputPipelineTests.swift`, `Tests/MultiSpeakerCoreTests/AudioEngineTests.swift`

**Interfaces:**
- Produces: `OutputPipeline.masterVolume: Float { get set }` (clamp 0…1, NaN→0, default 1); `AudioEngine.masterVolume: Float { get set }` (stesso clamp, default 1; il setter lo scrive su ogni pipeline esistente; `addOutput` lo imposta sulla pipeline nuova).

- [ ] **Step 1: Test che falliscono**
  - `OutputPipelineTests.testMasterMultipliesVolume`: come `testVolumeScales`, con `p.volume = 0.5; p.masterVolume = 0.5` → picco della coda ≈ 0.25 (accuracy 0.01).
  - `OutputPipelineTests.testMasterClamps`: `masterVolume = 2` → 1; `= -1` → 0; `= .nan` → 0.
  - `OutputPipelineTests.testMutedStaysSilentWhenMasterChanges`: `isMuted = true`, drive 1 s, `masterVolume = 0.3`, drive ancora → tutti i campioni dopo il primo blocco sono 0.
  - `AudioEngineTests.testMasterAppliesToExistingAndNewOutputs`: con l'engine avviato come negli altri test, aggiungi output A, `engine.masterVolume = 0.4` → `pipeline(A).masterVolume == 0.4`; aggiungi output B dopo → `pipeline(B).masterVolume == 0.4`.
- [ ] **Step 2:** `swift test --filter "OutputPipelineTests|AudioEngineTests"` → FAIL (proprietà inesistente).
- [ ] **Step 3: Implementa.** In `OutputPipeline`: `masterStore = RTAtomicFloat(1)`; un helper privato `targetGain() -> Float` = `muted ? 0 : volume * master`, usato sia in `applyGainAndMap` sia nel reset di `previousGain` al priming. In `AudioEngine`: proprietà memorizzata, applicata in `addOutput` (quindi coperta anche da `recreateOutputs`).
- [ ] **Step 4:** `swift test` → tutto PASS.

### Task 2: Master nei profili

**Files:**
- Modify: `Sources/MultiSpeakerCore/Profiles/Profile.swift`, `Sources/MultiSpeakerCore/Profiles/ProfileStore.swift`
- Test: `Tests/MultiSpeakerCoreTests/ProfileStoreTests.swift`

**Interfaces:**
- Produces: `Profile.masterVolume: Float?` (init param `masterVolume: Float? = nil`); `ProfileStore.upsert(name: String, outputs: [OutputSettings], masterVolume: Float? = nil) throws -> Profile` (valore clampato 0…1, NaN→0, salvato nel profilo).

- [ ] **Step 1: Test che falliscono**
  - `testUpsertStoresMasterVolume`: `upsert(name: "A", outputs: [], masterVolume: 0.6)`, nuovo `ProfileStore` sulla stessa cartella, `load()` → `profiles.first?.masterVolume == 0.6`.
  - `testLegacyProfileWithoutMasterLoads`: scrivi nel file del negozio un JSON nel formato attuale senza la chiave `masterVolume` (genera il formato salvando un profilo e rimuovendo la chiave dal JSON) → `load()` non lancia, `masterVolume == nil`.
- [ ] **Step 2:** `swift test --filter ProfileStoreTests` → FAIL.
- [ ] **Step 3:** Implementa (decodifica sintetizzata di `Optional` accetta la chiave mancante).
- [ ] **Step 4:** `swift test` → tutto PASS.

### Task 3: AppModel, persistenza e barra nella finestra

**Files:**
- Modify: `Sources/MultiSpeakerUI/AppModel.swift`, `Sources/MultiSpeakerUI/Views/ContentView.swift`
- Create: `Sources/MultiSpeakerUI/Views/MasterVolumeBar.swift`
- Test: `Tests/MultiSpeakerUITests/AppModelTests.swift`

**Interfaces:**
- Consumes: `AudioEngine.masterVolume` (Task 1), `Profile.masterVolume` / `ProfileStore.upsert(name:outputs:masterVolume:)` (Task 2).
- Produces: `AppModel.masterVolume: Float { get }` (public private(set), osservabile); `AppModel.setMasterVolume(_ v: Float)`; nuovo parametro di init `defaults: UserDefaults? = nil` (chiave `"masterVolume"`); `live()` e `simulated()` passano `.standard` solo per `live()`, `nil` per `simulated()`.

- [ ] **Step 1: Test che falliscono**
  - `testMasterVolumeForwardedToPipelines`: avvia, seleziona `sim.jbl` e `sim.boom`, `setVolume("sim.boom", 0.5)`, `setMasterVolume(0.5)` → per entrambe `pipeline.masterVolume == 0.5`; `row(sim.boom).volume` resta 0.5; `sim.hardwareVolume(uid:)` invariato rispetto a prima del master.
  - `testMasterVolumeAppliedToLaterSpeaker`: `setMasterVolume(0.3)` prima di `start()`, poi seleziona e avvia → `pipeline.masterVolume == 0.3`.
  - `testMasterVolumeClamps`: `setMasterVolume(1.5)` → 1; `.nan` → 0.
  - `testMasterVolumeRemembered`: `UserDefaults(suiteName: UUID().uuidString)!` (rimosso in teardown); modello 1 `setMasterVolume(0.7)`; modello 2 con gli stessi defaults → `masterVolume == 0.7`. Valore assente → 1.
  - `testProfileSavesAndRestoresMaster`: `setMasterVolume(0.6)`, seleziona una cassa, `saveProfile(named: "M")`, `setMasterVolume(1)`, `applyProfile` → 0.6.
  - `testLegacyProfileKeepsMaster`: `store.upsert(name:outputs:)` senza master, `setMasterVolume(0.4)`, `applyProfile` → resta 0.4.
- [ ] **Step 2:** `swift test --filter AppModelTests` → FAIL.
- [ ] **Step 3: Implementa** `AppModel`: all'init legge il valore da `defaults` (se presente e finito, clamp), lo imposta su `engine.masterVolume`; `setMasterVolume` clampa, aggiorna proprietà, engine e defaults; `saveProfile` passa `masterVolume`; `applyProfile` chiama `setMasterVolume` solo se il profilo ne ha uno.
- [ ] **Step 4: Vista.** `MasterVolumeBar(model:)`: `HStack` con `Text("Volume master")`, `Image(systemName: "speaker.fill")`, `Slider(value: Binding(get: { model.masterVolume }, set: { model.setMasterVolume($0) }), in: 0...1)`, `Image(systemName: "speaker.wave.3.fill")`, `Text("\(Int((model.masterVolume * 100).rounded()))%")` monospacedDigit a larghezza fissa; `.help("Regola il volume di tutte le casse mantenendo l'equilibrio tra di loro")`; padding orizzontale 12, verticale 8. In `ContentView` inseriscila subito prima della `List`, seguita da `Divider()`.
- [ ] **Step 5:** `swift test` → tutto PASS; `swift build -c release` senza errori.
