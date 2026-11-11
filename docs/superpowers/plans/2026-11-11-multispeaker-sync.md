# MultiSpeaker Sync — Piano di implementazione

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** App macOS nativa che riceve l'audio di sistema da un'uscita virtuale "MultiSpeaker Sync" (basata su BlackHole 2ch) e lo duplica su più casse Bluetooth, con ritardo, volume e mute per ogni cassa.

**Architecture:** Un pacchetto SwiftPM locale contiene tutta la logica: `MultiSpeakerCore` per DSP, dispositivi, motore e profili, e `MultiSpeakerUI` per `AppModel` e le viste SwiftUI. L'app Xcode e l'eseguibile SwiftPM sono solo un guscio `@main`. Il thread di cattura (IOProc di BlackHole) scrive in un ring buffer per ogni uscita. Ogni uscita ha un proprio IOProc real-time che legge dal suo ring buffer e mantiene un livello di riempimento pari a latenza base + ritardo utente: è questo il ritardo con buffer circolare. Il resampling Hermite a rapporto variabile gestisce sia la conversione 44,1↔48 kHz sia la deriva di clock fra casse. Il protocollo `AudioSystem` separa CoreAudio dal resto: `CoreAudioSystem` è l'implementazione reale, `SimulatedAudioSystem` serve per la modalità simulata e per i test. `VirtualDeviceProvider` isola BlackHole, così un futuro Audio Server Plug-in nativo lo potrà sostituire.

**Tech Stack:** Swift (tools 6.0, language mode 5), SwiftUI + Observation, CoreAudio HAL (AudioObject API, `AudioDeviceCreateIOProcIDWithBlock`, `AudioHardwareCreateAggregateDevice`), AVFAudio (permesso microfono), un target C `RTAtomics` (stdatomic), XCTest.

**Spec:** `docs/superpowers/specs/2026-11-11-multispeaker-sync-spec.md`

## Global Constraints

- Root del progetto: `/Users/andygancia/Desktop/claude/MultiSpeakerSync` (repo git creato nel Task 1). Tutti i percorsi sotto sono relativi a questa cartella.
- macOS 14+ (`platforms: [.macOS(.v14)]`, `MACOSX_DEPLOYMENT_TARGET = 14.0`). Build universale: `ARCHS = "arm64 x86_64"` per Release.
- Swift 5.10+: `// swift-tools-version:6.0`, `swiftLanguageModes: [.v5]`.
- Nessuna API privata. Nessuna dipendenza esterna da SwiftPM: le atomiche vengono dal target C `RTAtomics`.
- Nessuna integrazione con Spotify: si usa solo l'audio che macOS consegna al dispositivo virtuale.
- Nome dell'app e dell'uscita virtuale: `MultiSpeaker Sync`. Bundle id `com.multispeakersync.app`.
- Dispositivo di cattura: BlackHole 2ch, UID `BlackHole2ch_UID`. Uscita pubblicata: aggregate device di nome `MultiSpeaker Sync`, UID `com.multispeakersync.virtual`.
- Formato interno: PCM float32 stereo interleaved.
- Ritardo per cassa: 0–2000 ms. Volume: 0–1. Latenza base: 60 ms. Massimo 8 uscite.
- Nei callback real-time (IOProc): nessuna allocazione, nessun lock, nessun `print`, nessuna chiamata a `@MainActor`, nessuna creazione di closure, array o stringhe Swift. Solo memoria preallocata e `RTAtomics`.
- Testo dell'interfaccia e README in italiano. Identificatori del codice in inglese.
- App senza App Sandbox, con Hardened Runtime ed entitlement `com.apple.security.device.audio-input`. `Info.plist` contiene `NSMicrophoneUsageDescription` = "MultiSpeaker Sync legge l'audio inviato all'uscita virtuale MultiSpeaker Sync per ritrasmetterlo alle casse."
- Prerequisito per i test: Xcode 16+ installato e selezionato (`sudo xcode-select -s /Applications/Xcode.app`). Con i soli Command Line Tools `swift test` non funziona (verificato).
- Comando dei test: `swift test` (dalla root). Comando di build dell'app: `xcodebuild -project MultiSpeakerSync.xcodeproj -scheme MultiSpeakerSync -configuration Debug build`.

## Review Focus

1. **L'utente seleziona come uscita il dispositivo virtuale o BlackHole.** Si creerebbe un loop di feedback. Comportamento atteso: questi dispositivi non compaiono mai nell'elenco delle uscite. Test: `testInternalDevicesAreNeverOutputCandidates` (Task 6) e `testVirtualDevicesNotListed` (Task 9).
2. **Una cassa Bluetooth passa in modalità vivavoce (HFP, 16 kHz) o cambia sample rate durante la riproduzione.** Comportamento atteso: la pipeline si ricrea al nuovo rate; sotto i 32 kHz la cassa va in stato "non supportata" con il messaggio dedicato e le altre casse continuano. Test: `testSampleRateChangeRecreatesPipeline` e `testHandsFreeRateMarksUnsupported` (Task 10).
3. **Deriva di clock fra casse in una festa di ore.** Comportamento atteso: il riempimento resta agganciato al target, senza underrun dopo il riscaldamento. Test: `testClockSkewStaysLocked` (Task 5), cioè 600 s simulati con il +0,1 % di skew.
4. **Ritardo cambiato durante la riproduzione, anche 0 → 2000 → 0 ms.** Comportamento atteso: nessun crash e nessuna lettura fuori buffer; il riempimento converge al nuovo target entro 3 s. Test: `testDelayChangeWhileRunningConverges` (Task 5).
5. **Una cassa si ricollega con un nuovo `AudioDeviceID` ma lo stesso UID.** Comportamento atteso: viene riattivata automaticamente con volume, ritardo e mute di prima. Test: `testReconnectRestoresSettings` (Task 10).

Fuori dalla top 5, ma già coperti: permesso microfono negato → messaggio dedicato (Task 9); profilo che cita casse assenti (Task 12); file dei profili corrotto (Task 12).

---

## Mappa dei file

```
Package.swift
Sources/RTAtomics/include/RTAtomics.h, RTAtomics.c          atomiche C lock-free
Sources/MultiSpeakerCore/
  Support/Atomics.swift            RTAtomicInt / RTAtomicFloat / RTAtomicBool (wrapper Swift)
  DSP/DelayMath.swift              conversioni ms↔frame, clamp, normalizzazione
  DSP/StereoRingBuffer.swift       ring buffer SPSC float32 stereo
  DSP/HermiteResampler.swift       resampler a rapporto variabile
  DSP/DriftController.swift        regolatore PI sul riempimento
  DSP/ClickGenerator.swift         tick per il test di sincronizzazione
  Engine/EngineConfig.swift        costanti
  Engine/OutputPipeline.swift      ring+ritardo+resampler+gain+meter per una cassa
  Engine/AudioEngine.swift         fan-out cattura → pipeline, slot, sorgente
  Devices/AudioDeviceInfo.swift    modello dispositivo
  Devices/AudioSystem.swift        protocollo + eventi + errori
  Devices/FormatValidator.swift    validazione formato + filtro candidati uscita
  Devices/VirtualDeviceProvider.swift  protocollo + costanti BlackHole
  CoreAudio/CoreAudioSystem.swift  implementazione HAL (enumerazione, listener, IOProc)
  CoreAudio/BlackHoleVirtualDevice.swift  aggregate "MultiSpeaker Sync"
  Simulation/SimulatedAudioSystem.swift   dispositivi finti, clock manuale/realtime
  Simulation/TimerDrivenInput.swift       sorgente a thread temporizzato
  Profiles/Profile.swift, ProfileStore.swift
Sources/MultiSpeakerUI/
  AppModel.swift, OutputRow.swift, AppAlert.swift
  Views/ContentView.swift, OutputRowView.swift, LevelMeterView.swift,
        ProfileMenu.swift, SyncTestBar.swift, AlertBanner.swift, GuideView.swift
Sources/MultiSpeakerSyncApp/App.swift      @main (eseguibile SwiftPM)
Sources/msync-diag/main.swift              CLI diagnostica (lista dispositivi, tono)
Tests/MultiSpeakerCoreTests/*.swift
Tests/MultiSpeakerUITests/AppModelTests.swift
App/MultiSpeakerSync.swift                 @main per il target Xcode
App/Info.plist, App/MultiSpeakerSync.entitlements
MultiSpeakerSync.xcodeproj/                target app → dipende dal pacchetto locale
scripts/build-app.sh                       .app da SwiftPM (funziona anche senza Xcode)
README.md, docs/ARCHITECTURE.md
```

---

# Fase 1 — MVP

### Task 1: Scaffolding (pacchetto, progetto Xcode, script)

**Files:**
- Create: `Package.swift`, `.gitignore`, `Sources/RTAtomics/include/RTAtomics.h`, `Sources/RTAtomics/RTAtomics.c`, `Sources/MultiSpeakerCore/Support/Atomics.swift`, `Sources/MultiSpeakerUI/Views/ContentView.swift` (placeholder `Text("MultiSpeaker Sync")`), `Sources/MultiSpeakerSyncApp/App.swift`, `App/MultiSpeakerSync.swift`, `App/Info.plist`, `App/MultiSpeakerSync.entitlements`, `MultiSpeakerSync.xcodeproj/project.pbxproj`, `MultiSpeakerSync.xcodeproj/xcshareddata/xcschemes/MultiSpeakerSync.xcscheme`, `scripts/build-app.sh`
- Test: `Tests/MultiSpeakerCoreTests/AtomicsTests.swift`

**Interfaces:**
- Produces:
  - Prodotti SwiftPM: library `MultiSpeakerCore` (dipende da `RTAtomics`), library `MultiSpeakerUI` (dipende da `MultiSpeakerCore`), executable `MultiSpeakerSyncApp`, executable `msync-diag` (Task 6), test target `MultiSpeakerCoreTests` e `MultiSpeakerUITests`.
  - C: `typedef struct { _Atomic int64_t v; } rt_atomic_i64;` con `rt_i64_load` (acquire), `rt_i64_store` (release), `rt_i64_add` e `rt_i64_exchange`; idem `rt_atomic_u32` con `rt_u32_load`, `rt_u32_store` e `rt_u32_exchange`.
  - Swift: `public final class RTAtomicInt { init(_ v: Int = 0); func load() -> Int; func store(_ v: Int); @discardableResult func add(_ d: Int) -> Int /*vecchio valore*/; func exchange(_ v: Int) -> Int }`, `public final class RTAtomicFloat { init(_ v: Float = 0); load(); store(_:); exchange(_:) }` (bit pattern su `u32`), `public final class RTAtomicBool { init(_ v: Bool = false); load(); store(_:) }`. Ogni classe alloca la sua cella C con `UnsafeMutablePointer.allocate` nell'`init` e la libera nel `deinit`.

- [ ] **Step 1: Inizializza il repo e scrivi `Package.swift`, `.gitignore` (`.build/`, `build/`, `*.xcuserstate`, `xcuserdata/`, `DerivedData/`) e il target C**

Run: `cd /Users/andygancia/Desktop/claude/MultiSpeakerSync && git init`

- [ ] **Step 2: Scrivi il test che fallisce**

```swift
final class AtomicsTests: XCTestCase {
    func testIntAddReturnsOldValue() {
        let a = RTAtomicInt(5)
        XCTAssertEqual(a.add(3), 5); XCTAssertEqual(a.load(), 8)
        XCTAssertEqual(a.exchange(0), 8); XCTAssertEqual(a.load(), 0)
    }
    func testFloatRoundTripsBitExact() {
        let f = RTAtomicFloat(0.25); f.store(-0.8125)
        XCTAssertEqual(f.load(), -0.8125); XCTAssertEqual(f.exchange(0), -0.8125)
    }
    func testConcurrentAddsAreNotLost() {
        let a = RTAtomicInt()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in for _ in 0..<100_000 { a.add(1) } }
        XCTAssertEqual(a.load(), 800_000)
    }
}
```

- [ ] **Step 3: Esegui il test e verifica che fallisca**

Run: `swift test --filter AtomicsTests`
Expected: FAIL (errore di compilazione, `RTAtomicInt` non definito)

- [ ] **Step 4: Implementa `Atomics.swift`**

- [ ] **Step 5: Esegui il test e verifica che passi**

Run: `swift test --filter AtomicsTests`
Expected: PASS (3 test)

- [ ] **Step 6: Crea i gusci `@main` e i file dell'app**

`Sources/MultiSpeakerSyncApp/App.swift` e `App/MultiSpeakerSync.swift` contengono lo stesso codice: `@main struct MultiSpeakerSyncApp: App` con un `WindowGroup("MultiSpeaker Sync")` che mostra `ContentView()` (da `MultiSpeakerUI`) e `.defaultSize(width: 760, height: 560)`. `Info.plist` contiene `CFBundleName`, `CFBundleIdentifier` e `LSMinimumSystemVersion` = 14.0, più la `NSMicrophoneUsageDescription` dei Global Constraints. L'entitlements contiene solo `com.apple.security.device.audio-input` = true.

- [ ] **Step 7: Scrivi a mano `project.pbxproj` e lo scheme condiviso**

Requisiti:
- un target app `MultiSpeakerSync` con sorgente `App/MultiSpeakerSync.swift`;
- `XCLocalSwiftPackageReference` con `relativePath = .` e dipendenza dal prodotto `MultiSpeakerUI`;
- `INFOPLIST_FILE = App/Info.plist`, `CODE_SIGN_ENTITLEMENTS = App/MultiSpeakerSync.entitlements`;
- `ENABLE_HARDENED_RUNTIME = YES`, `CODE_SIGN_IDENTITY = "-"` (firma ad hoc), `MACOSX_DEPLOYMENT_TARGET = 14.0`, `SWIFT_VERSION = 5.0`, `PRODUCT_BUNDLE_IDENTIFIER = com.multispeakersync.app`;
- configurazioni Debug e Release.

Lo scheme `MultiSpeakerSync` deve compilare l'app e lanciare in Test i due test target del pacchetto.

- [ ] **Step 8: Scrivi `scripts/build-app.sh`**

Lo script esegue `swift build -c release --arch arm64 --arch x86_64 --product MultiSpeakerSyncApp`. Poi crea `build/MultiSpeaker Sync.app/Contents/{MacOS,Resources}`, copia il binario come `MultiSpeakerSync` e copia `App/Info.plist` aggiungendo `CFBundleExecutable` = `MultiSpeakerSync` tramite `/usr/libexec/PlistBuddy`. Infine esegue `codesign --force --options runtime --entitlements App/MultiSpeakerSync.entitlements -s - "build/MultiSpeaker Sync.app"`. Usa `set -euo pipefail` e stampa il percorso finale.

- [ ] **Step 9: Verifica le tre strade di build**

Run: `xcodebuild -project MultiSpeakerSync.xcodeproj -list` → Expected: elenca target e scheme `MultiSpeakerSync`
Run: `xcodebuild -project MultiSpeakerSync.xcodeproj -scheme MultiSpeakerSync -configuration Debug build` → Expected: `** BUILD SUCCEEDED **`
Run: `scripts/build-app.sh && codesign -dv "build/MultiSpeaker Sync.app"` → Expected: percorso dell'app stampato, `Signature=adhoc`

- [ ] **Step 10: Commit**

```bash
git add -A && git commit -m "chore: scaffold package, Xcode project and app bundle script"
```

---

### Task 2: Calcolo del ritardo (`DelayMath`)

**Files:**
- Create: `Sources/MultiSpeakerCore/DSP/DelayMath.swift`
- Test: `Tests/MultiSpeakerCoreTests/DelayMathTests.swift`

**Interfaces:**
- Produces: `public enum DelayMath { static let maxDelayMs: Double = 2000; static func clampDelayMs(_ ms: Double) -> Double; static func frames(forMs ms: Double, sampleRate: Double) -> Int /*arrotondato*/; static func ms(forFrames frames: Int, sampleRate: Double) -> Double; static func normalized(_ delaysMs: [String: Double]) -> [String: Double]; static func suggestedDelays(latenciesMs: [String: Double]) -> [String: Double] }`. Le chiavi dei dizionari sono UID di dispositivo.

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testFramesAndMsConversion() {
    XCTAssertEqual(DelayMath.frames(forMs: 100, sampleRate: 48_000), 4_800)
    XCTAssertEqual(DelayMath.frames(forMs: 10, sampleRate: 44_100), 441)
    XCTAssertEqual(DelayMath.frames(forMs: 2_000, sampleRate: 48_000), 96_000)
    XCTAssertEqual(DelayMath.frames(forMs: 0.01, sampleRate: 48_000), 0)
    XCTAssertEqual(DelayMath.ms(forFrames: 441, sampleRate: 44_100), 10, accuracy: 1e-9)
}
func testClamp() {
    XCTAssertEqual(DelayMath.clampDelayMs(-5), 0)
    XCTAssertEqual(DelayMath.clampDelayMs(2_500), 2_000)
    XCTAssertEqual(DelayMath.clampDelayMs(.nan), 0)
    XCTAssertEqual(DelayMath.clampDelayMs(.infinity), 2_000)
    XCTAssertEqual(DelayMath.clampDelayMs(123.4), 123.4)
}
func testNormalizedSubtractsMinimum() {
    XCTAssertEqual(DelayMath.normalized(["a": 120, "b": 300, "c": 80]), ["a": 40, "b": 220, "c": 0])
    XCTAssertEqual(DelayMath.normalized([:]), [:])
}
func testSuggestedDelaysAlignToSlowestDevice() {
    XCTAssertEqual(DelayMath.suggestedDelays(latenciesMs: ["jbl": 220, "boom": 180, "mega": 250]),
                   ["jbl": 30, "boom": 70, "mega": 0])
    XCTAssertEqual(DelayMath.suggestedDelays(latenciesMs: ["a": 0, "b": 3_000]), ["a": 2_000, "b": 0])
}
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter DelayMathTests` → Expected: FAIL (`DelayMath` non definito)

- [ ] **Step 3: Implementa `DelayMath`**

Il risultato di `suggestedDelays` passa per `clampDelayMs`.

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter DelayMathTests` → Expected: PASS (4 test)

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat(core): delay math helpers"
```

---

### Task 3: Buffer circolare (`StereoRingBuffer`)

**Files:**
- Create: `Sources/MultiSpeakerCore/DSP/StereoRingBuffer.swift`
- Test: `Tests/MultiSpeakerCoreTests/StereoRingBufferTests.swift`

**Interfaces:**
- Consumes: `RTAtomicInt` (Task 1)
- Produces:
```swift
public final class StereoRingBuffer {   // single producer / single consumer
    public static let channels = 2
    public init(minimumCapacityFrames: Int)          // capacità = potenza di 2 ≥ minimo
    public let capacityFrames: Int
    public var availableFrames: Int { get }          // leggibili
    public var freeFrames: Int { get }
    public var overrunCount: Int { get }; public var underrunCount: Int { get }
    @discardableResult public func write(_ src: UnsafePointer<Float>, frames: Int) -> Int   // scarta l'eccesso, overrun += 1 se scarta
    @discardableResult public func read(into dst: UnsafeMutablePointer<Float>, frames: Int) -> Int // azzera la parte mancante, underrun += 1 se manca
    @discardableResult public func discard(frames: Int) -> Int                             // lato consumer
    public func reset()                              // solo con entrambi i thread fermi
}
```
Gli indici di scrittura e lettura sono contatori monotoni `Int` in `RTAtomicInt` (con release/acquire), mascherati con `capacity-1`. Lo storage è un `UnsafeMutablePointer<Float>` allocato nell'`init`.

- [ ] **Step 1: Scrivi i test che falliscono**

Helper del test: `ramp(_ n: Int, start: Int = 0) -> [Float]` produce frame stereo con L = i, R = -i.

```swift
func testCapacityRoundsUpToPowerOfTwo() { XCTAssertEqual(StereoRingBuffer(minimumCapacityFrames: 1_000).capacityFrames, 1_024) }
func testRoundTrip() { /* write ramp(300), read 300 → identico, available == 0 */ }
func testWrapAround() { /* cap 8: write ramp(6), read 6, write ramp(6, start: 6), read 6 → valori 6..<12 */ }
func testOverflowDropsExcessAndCounts() { /* cap 8: write 10 → ritorna 8, overrunCount 1, available 8 */ }
func testUnderrunZeroFillsAndCounts() { /* write 3, read 5 → ritorna 3, ultimi 2 frame == 0, underrunCount 1 */ }
func testDiscardSkipsOldestFrames() { /* cap 16: write ramp(10), discard 4 → available 6, il primo frame letto ha L == 4 */ }
func testConcurrentProducerConsumerPreservesOrder() {
    // producer: 1_000_000 frame di rampa in blocchi da 512 (riprova quando freeFrames < 512)
    // consumer: blocchi da 480 quando availableFrames >= 480; ogni L deve valere precedente + 1
    // XCTAssertEqual(ultimo L letto, 999_999 - avanzo); nessuna discontinuità
}
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter StereoRingBufferTests` → Expected: FAIL (tipo non definito)

- [ ] **Step 3: Implementa `StereoRingBuffer`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter StereoRingBufferTests` → Expected: PASS (7 test)

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat(core): lock-free stereo ring buffer"
```

---

### Task 4: Resampler e controllo della deriva

**Files:**
- Create: `Sources/MultiSpeakerCore/DSP/HermiteResampler.swift`, `Sources/MultiSpeakerCore/DSP/DriftController.swift`
- Test: `Tests/MultiSpeakerCoreTests/ResamplerTests.swift`, `Tests/MultiSpeakerCoreTests/DriftControllerTests.swift`

**Interfaces:**
- Consumes: `StereoRingBuffer` (Task 3)
- Produces:
  - `public final class HermiteResampler { public static let latencyFrames: Int; init(maxOutputFrames: Int); func render(into out: UnsafeMutablePointer<Float>, frames: Int, ratio: Double, source: StereoRingBuffer); func reset() }`. `ratio` è il numero di frame d'ingresso consumati per frame d'uscita, cioè `inputRate / outputRate × correzione`, con validità 0.25…4. Il resampler tiene 4 frame di storia e la fase frazionaria. Legge dal ring in uno scratch preallocato di `maxOutputFrames × 4 + 8` frame. Nessuna allocazione in `render`.
  - `public struct DriftController { init(targetFrames: Int, maxCorrection: Double = 0.005); var targetFrames: Int; mutating func update(fillFrames: Int) -> Double; mutating func reset() }`. Il valore restituito è un fattore moltiplicativo nell'intervallo `[1 - maxCorrection, 1 + maxCorrection]`: maggiore di 1 se il buffer è troppo pieno (consuma più in fretta). È un regolatore PI su una media esponenziale del riempimento (α = 0.01). Valori iniziali dei guadagni: `kp = 2e-6`, `ki = 1e-9`, da tarare finché passa il test di skew del Task 5. L'integrale va limitato (anti-windup).

Interpolazione: Hermite cubica a 4 punti (Catmull-Rom). Per ogni canale, con `t` = fase frazionaria:
```
c0 = y1;  c1 = 0.5*(y2 - y0);  c2 = y0 - 2.5*y1 + 2*y2 - 0.5*y3;  c3 = 0.5*(y3 - y0) + 1.5*(y1 - y2)
out = ((c3*t + c2)*t + c1)*t + c0
```

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testUnityRatioReproducesInputDelayedByLatency() {
    // ring con ramp(2_000); render 1_000 frame a ratio 1.0
    // per i ≥ latencyFrames: out[i].L == Float(i - latencyFrames) (accuracy 1e-4)
}
func testConsumptionMatchesRatio() {
    // ring alimentato man mano; 48_000 frame d'uscita in blocchi da 512 a ratio 44_100/48_000
    // frame consumati dal ring in 44_095...44_105
}
func testPreservesFrequency44_1To48() {
    // sinusoide 1 kHz a 44,1 kHz → 48_000 frame a 48 kHz
    // attraversamenti dello zero in salita su L: 1_000 ± 1
}
// DriftControllerTests
func testOnTargetGivesUnity() { var d = DriftController(targetFrames: 4_800); for _ in 0..<1_000 { _ = d.update(fillFrames: 4_800) }; XCTAssertEqual(d.update(fillFrames: 4_800), 1.0, accuracy: 1e-9) }
func testOverfullSpeedsUpUnderfullSlowsDown() { /* 500 update con fill 6_000 → > 1; dopo reset, 500 update con fill 3_000 → < 1 */ }
func testCorrectionIsClamped() { /* 10_000 update con fill 1_000_000 → ≤ 1.005; con fill 0 → ≥ 0.995 */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter "ResamplerTests|DriftControllerTests"` → Expected: FAIL (tipi non definiti)

- [ ] **Step 3: Implementa `HermiteResampler` e `DriftController`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter "ResamplerTests|DriftControllerTests"` → Expected: PASS (6 test)

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat(core): variable-ratio Hermite resampler and drift controller"
```

---

### Task 5: Pipeline per uscita (`OutputPipeline`)

**Files:**
- Create: `Sources/MultiSpeakerCore/Engine/EngineConfig.swift`, `Sources/MultiSpeakerCore/Engine/OutputPipeline.swift`
- Test: `Tests/MultiSpeakerCoreTests/OutputPipelineTests.swift`

**Interfaces:**
- Consumes: `DelayMath`, `StereoRingBuffer`, `HermiteResampler`, `DriftController`, `RTAtomic*`
- Produces:
```swift
public enum EngineConfig {
    public static let baseLatencyMs: Double = 60
    public static let jumpThresholdMs: Double = 20
    public static let ringHeadroomMs: Double = 500
    public static let maxOutputs = 8
    public static let maxIOFrames = 8_192
}
public final class OutputPipeline {
    public let deviceUID: String
    public let inputSampleRate: Double, outputSampleRate: Double
    public init(deviceUID: String, inputSampleRate: Double, outputSampleRate: Double)
    // lato UI (qualsiasi thread)
    public var delayMs: Double { get set }   // clamp con DelayMath
    public var volume: Float { get set }     // clamp 0…1
    public var isMuted: Bool { get set }
    public func readPeak() -> Float          // picco dall'ultima lettura (exchange 0)
    public var fillMs: Double { get }
    public var underrunCount: Int { get }
    // thread di cattura
    public func push(_ src: UnsafePointer<Float>, frames: Int)   // stereo interleaved, al rate d'ingresso
    // thread IO dell'uscita
    public func render(into dst: UnsafeMutablePointer<Float>, frames: Int, channels: Int)
}
```

Algoritmo di `render` (unico punto non deciso dalle firme):
1. `target = frames(baseLatencyMs + delayMs, inputRate)` e `fill = ring.availableFrames`.
2. Se `fill > target + jump`: `ring.discard(fill - target)`. Se la pipeline non è "primed" oppure `fill < target - jump`: imposta `primed = false`, scrivi silenzio, non consumare nulla e ritorna. Quando `fill >= target`, imposta `primed = true`.
3. `ratio = inputRate / outputRate × drift.update(fillFrames: fill)`, poi `resampler.render` in uno scratch stereo preallocato.
4. Gain effettivo = `isMuted ? 0 : volume`, con rampa lineare dal gain del callback precedente lungo il blocco (niente zipper noise). Il picco si aggiorna con `max(|campione|)` dopo il gain.
5. Mappa i canali: con 1 canale scrive `(L+R)/2`; con 2 o più scrive L e R sui primi due canali e 0 sugli altri.

Capacità del ring: `frames(maxDelayMs + baseLatencyMs + ringHeadroomMs, inputRate)`.

- [ ] **Step 1: Scrivi i test che falliscono**

Helper del test: `drive(pipeline, seconds:, inRate:, outRate:, block: 512, skew: 1.0, input: (Int) -> (Float, Float)) -> [Float]`. Simula in modo deterministico due clock: chiama `push` a blocchi in base a `inRate × skew` e `render` a blocchi in base a `outRate`, e restituisce l'uscita interleaved concatenata.

```swift
func testDelayShiftsSignalByExactFrames() {
    // impulso a frame 0; pipeline A delay 0, pipeline B delay 250; 48k→48k
    // indice dell'impulso in B - indice in A == 12_000 ± 2
}
func testVolumeScales() { /* sinusoide di ampiezza 1, volume 0.5 → picco a regime 0.5 ± 0.01 */ }
func testMuteSilencesAfterOneBlock() { /* isMuted = true → dopo 1 blocco tutti i campioni == 0 */ }
func testMonoDeviceGetsDownmix() { /* L = 1, R = 0, channels 1 → 0.5 */ }
func testFourChannelDeviceGetsLRThenSilence() { /* channels 4 → [L, R, 0, 0] */ }
func testDifferentRatesKeepPitch() { /* 1 kHz a 44,1 kHz in → 48 kHz out, 2 s → zero-crossing in salita nell'ultimo secondo 1_000 ± 2 */ }
func testDelayChangeWhileRunningConverges() {
    // 2 s a delay 0 → delayMs = 2000 → 3 s → fillMs in 2060 ± 20 → delayMs = 0 → 3 s → fillMs in 60 ± 20; nessun crash
}
func testClockSkewStaysLocked() {
    // skew 1.001 (producer più veloce), 600 s simulati; dopo 30 s |fillMs - 60| < 10 e underrunCount invariato
}
func testPeakMeterReportsAndResets() { /* click di ampiezza 0.8 → readPeak() ≈ 0.8 (±0.01); poi silenzio → readPeak() == 0 */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter OutputPipelineTests` → Expected: FAIL

- [ ] **Step 3: Implementa `EngineConfig` e `OutputPipeline`**

Tara i guadagni del `DriftController` finché passa `testClockSkewStaysLocked`.

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter OutputPipelineTests` → Expected: PASS (9 test). Poi `swift test` → tutto verde.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat(core): per-output pipeline with circular-buffer delay, gain and meter"
```

---

### Task 6: Dispositivi e CoreAudio (`AudioSystem`, `CoreAudioSystem`)

**Files:**
- Create: `Sources/MultiSpeakerCore/Devices/AudioDeviceInfo.swift`, `Devices/AudioSystem.swift`, `Devices/FormatValidator.swift`, `Devices/VirtualDeviceProvider.swift`, `Sources/MultiSpeakerCore/CoreAudio/CoreAudioSystem.swift`, `Sources/msync-diag/main.swift`
- Test: `Tests/MultiSpeakerCoreTests/FormatValidatorTests.swift`

**Interfaces:**
- Produces:
```swift
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public enum Transport: String, Sendable { case builtIn, bluetooth, usb, aggregate, virtual, airPlay, other }
    public var id: String { uid }
    public let uid: String, name: String, transport: Transport
    public let inputChannels: Int, outputChannels: Int
    public let nominalSampleRate: Double
    public let outputLatencyMs: Double     // latency + safety offset + buffer, solo informativo
}
public enum AudioSystemEvent: Equatable, Sendable {
    case devicesChanged, defaultOutputChanged(uid: String?), deviceDied(uid: String), sampleRateChanged(uid: String, rate: Double)
}
public struct IOHandle: Hashable, Sendable { public let id: Int; public let uid: String }
public typealias InputCallback  = (_ data: UnsafePointer<Float>, _ frames: Int, _ channels: Int) -> Void
public typealias OutputCallback = (_ data: UnsafeMutablePointer<Float>, _ frames: Int, _ channels: Int) -> Void
public enum AudioSystemError: Error, Equatable { case deviceNotFound(String), osStatus(Int32, String), permissionDenied }
public protocol AudioSystem: AnyObject {
    var eventHandler: ((AudioSystemEvent) -> Void)? { get set }   // sempre invocato sulla main queue
    func devices() -> [AudioDeviceInfo]
    func defaultOutputUID() -> String?
    func setDefaultOutput(uid: String) throws
    func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle
    func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle
    func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle // sorgente senza dispositivo (test click senza BlackHole)
    func stop(_ handle: IOHandle)
}
public enum FormatIssue: Equatable { case noOutputChannels, handsFreeMode(rate: Double), rateTooHigh(rate: Double) }
public enum FormatValidator {
    public static func validateOutput(_ d: AudioDeviceInfo) -> FormatIssue?   // nil = ok; < 32_000 → handsFreeMode; > 192_000 → rateTooHigh
    public static func outputCandidates(_ all: [AudioDeviceInfo], internalUIDs: Set<String>) -> [AudioDeviceInfo] // outputChannels > 0, esclusi gli interni, ordinati: bluetooth, poi gli altri per nome
}
public protocol VirtualDeviceProvider: AnyObject {
    var displayName: String { get }                                 // "MultiSpeaker Sync"
    func captureDeviceUID(in devices: [AudioDeviceInfo]) -> String? // nil = driver assente
    func publishedOutputUID(in devices: [AudioDeviceInfo]) -> String?
    func ensurePublishedOutput() throws -> String                   // UID visibile alle altre app
    func internalUIDs(in devices: [AudioDeviceInfo]) -> Set<String> // da escludere dalle uscite
}
public enum BlackHoleConstants { public static let captureUID = "BlackHole2ch_UID"; public static let aggregateUID = "com.multispeakersync.virtual"; public static let aggregateName = "MultiSpeaker Sync" }
```
`CoreAudioSystem: AudioSystem` deve:
- enumerare i dispositivi con `kAudioHardwarePropertyDevices`, leggendo UID, nome, transport type, numero di canali dalla stream configuration, nominal sample rate e latenza;
- registrare listener con `AudioObjectAddPropertyListenerBlock` sulla main queue per dispositivi, default output, `kAudioDevicePropertyDeviceIsAlive` e `kAudioDevicePropertyNominalSampleRate` di ogni dispositivo in uso;
- avviare l'I/O con `AudioDeviceCreateIOProcIDWithBlock` (queue `nil`, cioè il thread IO del dispositivo) seguito da `AudioDeviceStart`. Se il dispositivo espone più buffer, l'IOProc copia da/verso uno scratch interleaved preallocato al massimo di `kAudioDevicePropertyBufferFrameSizeRange`. Il callback utente riceve sempre float32 interleaved;
- prima di `startInput`, controllare `AVCaptureDevice.authorizationStatus(for: .audio)`: se è `.denied` o `.restricted` lancia `.permissionDenied`, se è `.notDetermined` attende `requestAccess`. Questa è l'unica chiamata bloccante ed avviene fuori dal main thread;
- tradurre ogni `OSStatus` ≠ 0 in `.osStatus(status, "<operazione>")`;
- implementare `startGenerator` con un `TimerDrivenInput` (Task 7). Fino al Task 7 lancia `.deviceNotFound("generator")`.

`msync-diag` ha due comandi: `list` stampa i dispositivi (`uid | nome | transport | in/out | rate | latenza`); `tone <uid> [secondi]` riproduce una sinusoide a 440 Hz con `CoreAudioSystem.startOutput`.

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testValidateOutput() {
    XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 44_100)))
    XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 48_000)))
    XCTAssertNil(FormatValidator.validateOutput(.fake(rate: 96_000)))
    XCTAssertEqual(FormatValidator.validateOutput(.fake(rate: 16_000)), .handsFreeMode(rate: 16_000))
    XCTAssertEqual(FormatValidator.validateOutput(.fake(rate: 384_000)), .rateTooHigh(rate: 384_000))
    XCTAssertEqual(FormatValidator.validateOutput(.fake(out: 0)), .noOutputChannels)
}
func testInternalDevicesAreNeverOutputCandidates() {
    let all: [AudioDeviceInfo] = [.fake(uid: "BlackHole2ch_UID", name: "BlackHole 2ch"),
        .fake(uid: "com.multispeakersync.virtual", name: "MultiSpeaker Sync", transport: .aggregate),
        .fake(uid: "mic", out: 0), .fake(uid: "mac", name: "Altoparlanti MacBook Pro", transport: .builtIn),
        .fake(uid: "jbl", name: "JBL PartyBox On-The-Go", transport: .bluetooth)]
    let c = FormatValidator.outputCandidates(all, internalUIDs: ["BlackHole2ch_UID", "com.multispeakersync.virtual"])
    XCTAssertEqual(c.map(\.uid), ["jbl", "mac"])
}
```
`AudioDeviceInfo.fake(...)` è un helper solo di test, con default `uid: "x"`, `name: "X"`, `transport: .usb`, `in: 0`, `out: 2`, `rate: 48_000`, `latency: 0`.

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter FormatValidatorTests` → Expected: FAIL

- [ ] **Step 3: Implementa modelli, protocolli, `FormatValidator` e `CoreAudioSystem`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter FormatValidatorTests` → Expected: PASS (2 test)

- [ ] **Step 5: Verifica manuale con hardware reale**

Run: `swift run msync-diag list` → Expected: compaiono almeno "Altoparlanti MacBook Pro" (builtIn) e gli AirPods, se collegati (bluetooth)
Run: `swift run msync-diag tone <uid altoparlanti> 2` → Expected: tono udibile per 2 s, exit 0

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat(core): AudioSystem abstraction, CoreAudio HAL backend and diag CLI"
```

---

### Task 7: Modalità simulata e motore (`SimulatedAudioSystem`, `AudioEngine`)

**Files:**
- Create: `Sources/MultiSpeakerCore/Simulation/TimerDrivenInput.swift`, `Simulation/SimulatedAudioSystem.swift`, `Sources/MultiSpeakerCore/Engine/AudioEngine.swift`, `Sources/MultiSpeakerCore/DSP/ClickGenerator.swift`
- Modify: `Sources/MultiSpeakerCore/CoreAudio/CoreAudioSystem.swift` (`startGenerator` reale con `TimerDrivenInput`)
- Test: `Tests/MultiSpeakerCoreTests/AudioEngineTests.swift`, `Tests/MultiSpeakerCoreTests/ClickGeneratorTests.swift`

**Interfaces:**
- Consumes: `AudioSystem` e i tipi collegati (Task 6), `OutputPipeline` ed `EngineConfig` (Task 5)
- Produces:
```swift
public final class SimulatedAudioSystem: AudioSystem {
    public enum Clock { case manual, realtime }
    public init(clock: Clock, devices: [AudioDeviceInfo] = SimulatedAudioSystem.defaultDevices)
    public static let defaultDevices: [AudioDeviceInfo]
      // "BlackHole 2ch" (BlackHole2ch_UID, in 2/out 2, 48k), "MultiSpeaker Sync" (com.multispeakersync.virtual, aggregate),
      // "JBL PartyBox On-The-Go" (sim.jbl, bt, 48k, 220 ms), "UE BOOM" (sim.boom, bt, 44.1k, 180 ms),
      // "UE MEGABOOM" (sim.megaboom, bt, 48k, 250 ms), "Altoparlanti (simulati)" (sim.mac, builtIn, 48k, 10 ms)
    public var inputSignal: (Int /*frame*/) -> (Float, Float)   // default: 440 Hz a 0.3 modulato a 2 Hz
    public func advance(seconds: Double)                        // solo con .manual: esegue i callback in modo sincrono, blocchi da 512, al rate di ogni dispositivo × skew
    public func setClockSkew(_ skew: Double, for uid: String)
    public func recordedOutput(uid: String) -> [Float]          // .manual: uscita interleaved registrata (2 canali)
    public func simulateDisconnect(uid: String)                 // rimuove il dispositivo, emette deviceDied + devicesChanged
    public func simulateReconnect(uid: String)
    public func simulateSampleRate(_ rate: Double, for uid: String)  // emette sampleRateChanged
    public func simulateDefaultOutput(uid: String?)             // emette defaultOutputChanged
}
public final class TimerDrivenInput {   // thread dedicato QoS .userInteractive, blocchi da 256 frame
    public init(sampleRate: Double, callback: @escaping InputCallback); public func start(); public func stop()
}
public struct ClickGenerator {
    public init(sampleRate: Double, intervalMs: Double = 1_000, frequency: Double = 1_000, durationMs: Double = 15, amplitude: Float = 0.8)
    public mutating func render(into dst: UnsafeMutablePointer<Float>, frames: Int)   // stereo; click al frame 0 e poi ogni intervallo; inviluppo con decadimento esponenziale
}
public enum EngineError: Error, Equatable { case tooManyOutputs, alreadyRunning, notRunning }
public final class AudioEngine {
    public enum Source: Equatable { case capture, testClick }
    public init(system: AudioSystem)
    public private(set) var isRunning: Bool
    public private(set) var inputSampleRate: Double
    public var source: Source                    // flag atomico letto nel thread di cattura
    public var clickIntervalMs: Double
    public func start(captureUID: String?) throws // nil → system.startGenerator(sampleRate: 48_000), che produce silenzio o click (nel simulato segue il clock manuale)
    public func stop()
    @discardableResult public func addOutput(uid: String, outputSampleRate: Double) throws -> OutputPipeline
    public func removeOutput(uid: String)
    public func pipeline(for uid: String) -> OutputPipeline?
    public func readInputPeak() -> Float
}
```
Il fan-out usa 8 slot preallocati: `UnsafeMutablePointer<UnsafeMutableRawPointer?>` con un puntatore `Unmanaged<OutputPipeline>` per slot, letto e scritto in modo atomico tramite `rt_i64` (il bit pattern del puntatore). Il thread di cattura itera sugli slot non nulli e chiama `push`. `removeOutput` azzera lo slot, ferma l'IOProc d'uscita e rilascia la pipeline dopo 250 ms con `DispatchQueue.main.asyncAfter`, così nessun callback in volo resta con un puntatore pendente. Con `source == .testClick`, il thread di cattura sostituisce l'ingresso con l'uscita del `ClickGenerator`, preallocato con l'engine.

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
// ClickGeneratorTests
func testClickTimingAndShape() {
    // 48 kHz, intervallo 1000 ms, 3 s renderizzati in blocchi da 333
    // campioni ≠ 0 solo in [0, 720), [48_000, 48_720), [96_000, 96_720), [144_000, 144_720)
    // max |campione| ≤ 0.8, L == R
}
// AudioEngineTests (tutti con SimulatedAudioSystem(clock: .manual))
func testSamplesReachAllOutputs() { /* start(captureUID: BlackHole), addOutput sim.jbl e sim.mac, advance 1 s → entrambe le uscite hanno picco > 0.2 */ }
func testPerOutputDelay() {
    // inputSignal = impulso al frame 24_000; jbl delay 0, mac delay 300; advance 2 s
    // posizione impulso mac - posizione jbl == 14_400 ± 48 frame (300 ms a 48 kHz)
}
func testDifferentOutputRates() { /* sinusoide 1 kHz; sim.boom (44,1k) e sim.jbl (48k); advance 2 s → zero-crossing in salita nell'ultimo secondo 1_000 ± 2 su entrambe */ }
func testRemoveOutputWhileRunning() { /* advance 0.5, removeOutput(mac), advance 0.5 → jbl continua (picco > 0.2), recordedOutput(mac) non cresce più */ }
func testNinthOutputThrows() { /* sistema simulato con 9 dispositivi d'uscita → il nono addOutput lancia .tooManyOutputs */ }
func testTestClickWithoutCapture() { /* start(captureUID: nil), source = .testClick, addOutput jbl, advance 3 s → 3 click distanti 1 s ± 1 ms */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter "AudioEngineTests|ClickGeneratorTests"` → Expected: FAIL

- [ ] **Step 3: Implementa `ClickGenerator`, `TimerDrivenInput`, `SimulatedAudioSystem` e `AudioEngine`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter "AudioEngineTests|ClickGeneratorTests"` → Expected: PASS (7 test). Poi `swift test` → tutto verde.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat(core): audio engine fan-out, click generator and simulated audio system"
```

---

### Task 8: Uscita virtuale "MultiSpeaker Sync" su BlackHole

**Files:**
- Create: `Sources/MultiSpeakerCore/CoreAudio/BlackHoleVirtualDevice.swift`, `Sources/MultiSpeakerCore/Simulation/SimulatedVirtualDevice.swift`
- Modify: `Sources/msync-diag/main.swift` (aggiunge il comando `publish`)
- Test: `Tests/MultiSpeakerCoreTests/VirtualDeviceTests.swift`

**Interfaces:**
- Consumes: `VirtualDeviceProvider`, `BlackHoleConstants`, `CoreAudioSystem` (Task 6)
- Produces:
  - `public final class BlackHoleVirtualDevice: VirtualDeviceProvider { init(system: CoreAudioSystem) }`. `ensurePublishedOutput()` riusa l'aggregate se esiste già un dispositivo con UID `com.multispeakersync.virtual`. Altrimenti chiama `AudioHardwareCreateAggregateDevice` con: nome `MultiSpeaker Sync`, UID `com.multispeakersync.virtual`, sotto-dispositivo e main device `BlackHole2ch_UID`, `kAudioAggregateDeviceIsPrivateKey = 0`. Restituisce l'UID. Se BlackHole manca, lancia `AudioSystemError.deviceNotFound("BlackHole2ch_UID")`. `internalUIDs` contiene BlackHole, l'aggregate e qualunque altro dispositivo `.aggregate` che includa BlackHole.
  - `public final class SimulatedVirtualDevice: VirtualDeviceProvider { init(system: SimulatedAudioSystem) }`, con la stessa logica sugli UID simulati.
  - Punto di estensione documentato in un commento in testa al file: un futuro `NativePluginVirtualDevice` implementa lo stesso protocollo, restituendo lo stesso UID sia come cattura sia come uscita pubblicata.

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testCaptureUIDPresentOnlyWithBlackHole() {
    let sim = SimulatedAudioSystem(clock: .manual); let v = SimulatedVirtualDevice(system: sim)
    XCTAssertEqual(v.captureDeviceUID(in: sim.devices()), "BlackHole2ch_UID")
    let noBH = SimulatedAudioSystem(clock: .manual, devices: SimulatedAudioSystem.defaultDevices.filter { $0.uid != "BlackHole2ch_UID" })
    XCTAssertNil(SimulatedVirtualDevice(system: noBH).captureDeviceUID(in: noBH.devices()))
}
func testInternalUIDsCoverCaptureAndPublished() {
    let sim = SimulatedAudioSystem(clock: .manual); let v = SimulatedVirtualDevice(system: sim)
    XCTAssertEqual(v.internalUIDs(in: sim.devices()), ["BlackHole2ch_UID", "com.multispeakersync.virtual"])
    XCTAssertEqual(v.displayName, "MultiSpeaker Sync")
}
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter VirtualDeviceTests` → Expected: FAIL

- [ ] **Step 3: Implementa entrambi i provider e `msync-diag publish`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter VirtualDeviceTests` → Expected: PASS (2 test)

- [ ] **Step 5: Verifica manuale (richiede BlackHole 2ch installato)**

Run: `swift run msync-diag publish && swift run msync-diag list` → Expected: compare "MultiSpeaker Sync | aggregate". Se si lancia `publish` una seconda volta, non nasce un duplicato. In Impostazioni di Sistema › Suono › Uscita compare "MultiSpeaker Sync". Senza BlackHole: messaggio d'errore ed exit code ≠ 0.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat(core): publish 'MultiSpeaker Sync' aggregate output backed by BlackHole"
```

---

### Task 9: UI MVP e `AppModel`

**Files:**
- Create: `Sources/MultiSpeakerUI/AppModel.swift`, `OutputRow.swift`, `AppAlert.swift`, `Views/OutputRowView.swift`, `Views/AlertBanner.swift`
- Modify: `Sources/MultiSpeakerUI/Views/ContentView.swift`, `Sources/MultiSpeakerSyncApp/App.swift`, `App/MultiSpeakerSync.swift`
- Test: `Tests/MultiSpeakerUITests/AppModelTests.swift`

**Interfaces:**
- Consumes: `AudioSystem`, `VirtualDeviceProvider`, `AudioEngine`, `FormatValidator`, `DelayMath`
- Produces:
```swift
public enum ConnectionStatus: Equatable { case available, active, disconnected, unsupported(FormatIssue) }
public struct OutputRow: Identifiable, Equatable {
    public var id: String { uid }
    public let uid: String; public var name: String; public var transport: AudioDeviceInfo.Transport
    public var status: ConnectionStatus; public var isSelected: Bool
    public var delayMs: Double; public var volume: Float; public var isMuted: Bool
    public var level: Float          // 0…1 per la UI (dBFS -60…0 mappati linearmente, decadimento 20 dB/s)
    public var sampleRate: Double
}
public enum CaptureStatus: Equatable { case ready(rate: Double), missingDriver, permissionDenied }
public struct AppAlert: Identifiable, Equatable {
    public enum Kind: Equatable { case blackHoleMissing, permissionDenied, deviceDisconnected(uid: String), deviceReconnected(uid: String),
                                       unsupportedFormat(uid: String), defaultOutputChanged, engineFailure, profileFileCorrupted }
    public enum Action: Equatable { case openGuide, switchToSimulated, restoreDefaultOutput, openPrivacySettings, dismiss }
    public let id: UUID; public let kind: Kind; public let title: String; public let message: String; public let actions: [Action]
    public static func blackHoleMissing() -> AppAlert
    public static func permissionDenied() -> AppAlert
    public static func deviceDisconnected(uid: String, name: String) -> AppAlert
    public static func deviceReconnected(uid: String, name: String) -> AppAlert
    public static func unsupportedFormat(uid: String, name: String, issue: FormatIssue) -> AppAlert
    public static func defaultOutputChanged(newName: String) -> AppAlert
    public static func engineFailure(_ error: Error) -> AppAlert
    public static func profileFileCorrupted(backup: URL) -> AppAlert
}
@MainActor @Observable public final class AppModel {
    public init(system: AudioSystem, virtualDevice: VirtualDeviceProvider, profileStore: ProfileStore?, isSimulated: Bool)
    public static func live() -> AppModel; public static func simulated() -> AppModel
    public let isSimulated: Bool
    let engine: AudioEngine                               // internal: i test usano engine.pipeline(for:) via @testable
    public private(set) var outputs: [OutputRow]
    public private(set) var isRunning: Bool
    public private(set) var captureStatus: CaptureStatus
    public private(set) var systemOutputName: String?; public private(set) var systemOutputIsVirtual: Bool
    public private(set) var alerts: [AppAlert]            // il banner mostra il primo; nessun duplicato con lo stesso Kind
    public func start(); public func stop()
    public func setSelected(_ uid: String, _ selected: Bool)
    public func setDelay(_ uid: String, ms: Double); public func setVolume(_ uid: String, _ v: Float); public func setMuted(_ uid: String, _ m: Bool)
    public func perform(_ action: AppAlert.Action, on alert: AppAlert)
    public func refreshLevels()                           // chiamata dalla vista a 20 Hz
    func handle(_ event: AudioSystemEvent)                // internal, visibile ai test con @testable
}
```
`ProfileStore` è definito nel Task 12. In questo task il parametro `profileStore` resta `nil` e il tipo esiste come stub vuoto `public final class ProfileStore {}`, che il Task 12 sostituisce.

Comportamento:
- `start()` chiede `virtualDevice.ensurePublishedOutput()` e avvia l'engine sulla cattura.
- Se il driver manca, `captureStatus = .missingDriver` e viene accodato `blackHoleMissing`.
- `AudioSystemError.permissionDenied` diventa `permissionDenied`. Ogni altro errore diventa `engineFailure`.
- Una riga selezionata mentre l'engine gira riceve subito la sua pipeline, con i valori di ritardo, volume e mute della riga.
- Le uscite valide sono quelle per cui `FormatValidator.validateOutput` restituisce `nil`. Selezionare una riga non valida la marca `.unsupported` e accoda `unsupportedFormat`.
- Default delle righe nuove: ritardo 0, volume 1, mute off.
- `perform(.restoreDefaultOutput)` chiama `system.setDefaultOutput(uid: published)`. `perform(.openPrivacySettings)` apre `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone` con `NSWorkspace`.

Testo esatto degli avvisi (titolo / messaggio / azioni):
- `blackHoleMissing`: "BlackHole non è installato" / "MultiSpeaker Sync usa BlackHole 2ch per ricevere l'audio delle altre app. Installalo seguendo la guida e riapri l'app, oppure prova la modalità simulata." / [.openGuide, .switchToSimulated]
- `permissionDenied`: "Accesso all'audio negato" / "macOS richiede il permesso «Microfono» per leggere l'audio dall'uscita virtuale. Concedilo in Impostazioni di Sistema › Privacy e sicurezza › Microfono, poi premi Avvia." / [.openPrivacySettings, .dismiss]
- `deviceDisconnected`: "«\(name)» si è disconnessa" / "La riproduzione continua sulle altre casse. Quando la cassa si ricollega, MultiSpeaker Sync la riattiva con le stesse impostazioni." / [.dismiss]
- `deviceReconnected`: "«\(name)» è di nuovo collegata" / "Volume, ritardo e mute sono stati ripristinati." / [.dismiss]
- `unsupportedFormat`: "«\(name)» non supporta il formato richiesto". Il messaggio dipende da `issue`: `.handsFreeMode(r)` → "La cassa lavora a \(Int(r)) Hz: probabilmente è in modalità vivavoce. Scegli un altro microfono in Impostazioni di Sistema › Suono › Ingresso, poi scollega e ricollega la cassa."; `.noOutputChannels` → "Il dispositivo non ha canali di uscita."; `.rateTooHigh(r)` → "La frequenza di campionamento \(Int(r)) Hz non è supportata (massimo 192.000 Hz)." / [.dismiss]
- `defaultOutputChanged`: "L'uscita audio di sistema è cambiata" / "Ora il suono va a «\(newName)» invece che a MultiSpeaker Sync, quindi le casse non ricevono più audio." / [.restoreDefaultOutput, .dismiss]
- `engineFailure`: "Impossibile avviare l'audio" / "\(error.localizedDescription)" / [.dismiss]
- `profileFileCorrupted`: "Profili non leggibili" / "Il file dei profili era danneggiato. Ne è stata salvata una copia in \(backup.path) e si riparte con un elenco vuoto." / [.dismiss]

UI (`ContentView`):
- Toolbar: pulsante Avvia/Ferma (`play.fill`/`stop.fill`); etichetta di stato della cattura ("BlackHole: 48.000 Hz", oppure in rosso "BlackHole mancante"); `Toggle("Modalità simulata")`, che sostituisce l'`AppModel` nell'`App` tramite un `@State` chiamando `stop()` sul vecchio.
- Sotto la toolbar, l'`AlertBanner` con i pulsanti delle azioni.
- `List` delle `outputs`. Ogni `OutputRowView` mostra checkbox, icona del transport (`dot.radiowaves.left.and.right` per Bluetooth, `laptopcomputer` per builtIn, `hifispeaker` per gli altri), nome e badge di stato ("Attiva", "Disponibile", "Disconnessa", "Non supportata").
- Se la riga è selezionata, mostra anche: `Slider` del volume, `Slider` del ritardo 0…2000 con step 1, un `TextField` numerico in ms (formatter intero, valore passato a `setDelay` che fa il clamp) e un pulsante mute (`speaker.slash.fill`/`speaker.wave.2.fill`).
- Barra in basso: "Uscita di sistema: \(systemOutputName)", con un triangolo arancione se `!systemOutputIsVirtual`.
- La riga del livello (`LevelMeterView`) arriva nel Task 10. Qui l'`App` accetta l'argomento di avvio `--simulated`.

- [ ] **Step 1: Scrivi i test che falliscono** (tutti con `SimulatedAudioSystem(clock: .manual)` e `SimulatedVirtualDevice`)

```swift
func testVirtualDevicesNotListed() { /* outputs.map(\.uid) non contiene BlackHole2ch_UID né com.multispeakersync.virtual; contiene sim.jbl, sim.boom, sim.megaboom, sim.mac */ }
func testSelectingWhileRunningCreatesPipeline() { /* start(); setSelected(sim.jbl, true); advance 1 s → row.status == .active, recordedOutput(sim.jbl) con picco > 0.2 */ }
func testTwoOutputsReceiveSameAudio() { /* jbl + megaboom selezionate, delay 0 → dopo advance 1 s le ultime 4.800 coppie coincidono entro 1e-3 */ }
func testSetDelayClampsAndForwards() { /* setDelay(sim.jbl, 2_500) → row.delayMs == 2_000 e engine.pipeline(for:)!.delayMs == 2_000 */ }
func testVolumeAndMuteForwarded() { /* setVolume 0.25 → pipeline.volume 0.25; setMuted true → pipeline.isMuted */ }
func testStartWithoutBlackHoleRaisesAlert() { /* dispositivi senza BlackHole → start() → captureStatus == .missingDriver, alerts.first?.title == "BlackHole non è installato", isRunning == false */ }
func testPermissionDeniedRaisesAlert() { /* AudioSystem stub che lancia .permissionDenied in startInput → alerts.first?.kind == .permissionDenied */ }
func testAlertsAreDeduplicated() { /* due start() falliti → alerts.count == 1 */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter AppModelTests` → Expected: FAIL

- [ ] **Step 3: Implementa `AppAlert`, `OutputRow`, `AppModel` e le viste**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test --filter AppModelTests` → Expected: PASS (8 test). Poi `swift test` → tutto verde.

- [ ] **Step 5: Verifica manuale dell'MVP**

Run: `scripts/build-app.sh && open "build/MultiSpeaker Sync.app" --args --simulated`. Expected: compaiono le 4 casse simulate; dopo "Avvia" si possono selezionarne due e regolare ritardo e volume senza blocchi.

Con BlackHole installato, lancia l'app senza `--simulated`:
1. seleziona "Altoparlanti MacBook Pro" e gli AirPods;
2. imposta l'uscita di sistema su "MultiSpeaker Sync" e riproduci da Spotify.

Expected: audio da entrambe le uscite. Alzando il ritardo degli altoparlanti si sente l'eco cambiare.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat(ui): MVP window with output selection, per-output delay/volume/mute"
```

**Fine dell'MVP.**

---

# Fase 2 — Robustezza e funzioni complete

### Task 10: Stato delle connessioni, hot-plug e indicatori di livello

**Files:**
- Create: `Sources/MultiSpeakerUI/Views/LevelMeterView.swift`
- Modify: `Sources/MultiSpeakerUI/AppModel.swift`, `Views/OutputRowView.swift`, `Views/ContentView.swift`
- Test: `Tests/MultiSpeakerUITests/AppModelTests.swift` (aggiunte)

**Interfaces:**
- Consumes: `AudioSystemEvent` (Task 6), `SimulatedAudioSystem.simulate*` (Task 7), `AppAlert` (Task 9)
- Produces: logica di `AppModel.handle(_:)`. Nessuna nuova API pubblica oltre a `LevelMeterView(level: Float)`, una barra orizzontale verde/gialla/rossa con soglie a -12 e -3 dBFS.

Comportamento di `handle`:
- **`.deviceDied(uid)` su una riga selezionata:** rimuove la pipeline, imposta lo stato `.disconnected`, conserva le impostazioni e accoda `deviceDisconnected`.
- **`.devicesChanged`:** riallinea `outputs`. Le righe selezionate ma sparite restano come `.disconnected`. Se ricompare un UID selezionato e disconnesso, ricrea la pipeline con le impostazioni della riga e il nuovo rate, imposta `.active`, rimuove l'avviso `deviceDisconnected` per quell'UID e accoda `deviceReconnected`.
- **`.sampleRateChanged(uid, rate)` su un'uscita attiva:** rivalida. Se c'è un problema di formato, stato `.unsupported` più avviso. Altrimenti `removeOutput` + `addOutput` al nuovo rate, con le stesse impostazioni.
- **`.sampleRateChanged` sulla cattura:** riavvia l'engine e ricrea tutte le pipeline.
- **`.defaultOutputChanged(uid)`:** aggiorna `systemOutputName`. Se `isRunning`, il default precedente era l'uscita pubblicata e il nuovo è diverso, accoda `defaultOutputChanged`.
- **`refreshLevels()`:** legge `readPeak()` di ogni pipeline e `readInputPeak()`, poi applica la mappatura dBFS e il decadimento definiti per `OutputRow.level`.

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testDisconnectKeepsOthersPlaying() { /* jbl + boom attive; simulateDisconnect(sim.boom) → boom .disconnected, alerts contiene deviceDisconnected(sim.boom); advance 1 s → jbl picco > 0.2 */ }
func testReconnectRestoresSettings() { /* boom delay 340, volume 0.6, mute on; disconnect; reconnect → status .active, pipeline.delayMs 340, volume 0.6, isMuted true; alerts contiene deviceReconnected e non più deviceDisconnected(sim.boom) */ }
func testSampleRateChangeRecreatesPipeline() { /* jbl attiva a 48k; simulateSampleRate(44_100, sim.jbl) → pipeline(for:)!.outputSampleRate == 44_100, delay invariato */ }
func testHandsFreeRateMarksUnsupported() { /* simulateSampleRate(16_000, sim.jbl) → status == .unsupported(.handsFreeMode(rate: 16_000)), alert con titolo "«JBL PartyBox On-The-Go» non supporta il formato richiesto"; boom resta attiva */ }
func testDefaultOutputChangeAlertsOnlyWhenRunning() {
    // default = virtuale, non in esecuzione: simulateDefaultOutput(sim.mac) → nessun avviso
    // reimposta il virtuale, start(), simulateDefaultOutput(sim.mac) → alerts.first?.kind == .defaultOutputChanged
    // perform(.restoreDefaultOutput) → sim.defaultOutputUID() == "com.multispeakersync.virtual"
}
func testRefreshLevelsReflectsAudio() { /* jbl attiva, advance 0.5 s, refreshLevels() → row.level > 0.5; mute on, advance 3 s, refreshLevels() → row.level < 0.05 */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter AppModelTests` → Expected: FAIL (i 6 test nuovi)

- [ ] **Step 3: Implementa `handle`, `refreshLevels` e `LevelMeterView`, e collega il timer a 20 Hz nella vista con `TimelineView(.periodic(from: .now, by: 0.05))`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test` → Expected: tutto verde

- [ ] **Step 5: Verifica manuale con gli AirPods**

Avvia con gli AirPods selezionati, poi rimettili nella custodia. Expected: banner "«AirPods Pro …» si è disconnessa" e gli altoparlanti continuano. Riaprendo la custodia, la riga torna "Attiva" con il ritardo di prima.

- [ ] **Step 6: Commit**

```bash
git add -A && git commit -m "feat: connection status, hot-plug recovery, format checks and level meters"
```

---

### Task 11: Test di sincronizzazione

**Files:**
- Create: `Sources/MultiSpeakerUI/Views/SyncTestBar.swift`
- Modify: `Sources/MultiSpeakerUI/AppModel.swift`, `Views/ContentView.swift`
- Test: `Tests/MultiSpeakerUITests/AppModelTests.swift` (aggiunte)

**Interfaces:**
- Consumes: `AudioEngine.source`, `.clickIntervalMs`, `.start(captureUID: nil)` (Task 7); `DelayMath.suggestedDelays` (Task 2)
- Produces: in `AppModel`:
  - `public private(set) var isSyncTestActive: Bool`
  - `public func setSyncTest(_ on: Bool)`
  - `public var clickIntervalMs: Double` (500…2000, default 1000)
  - `public func applySuggestedDelays()`, che usa `outputLatencyMs` delle righe selezionate attive
  - `public func nudgeDelay(_ uid: String, by deltaMs: Double)`

Comportamento:
- `setSyncTest(true)` imposta `engine.source = .testClick`. Se l'engine è fermo, lo avvia: sulla cattura se BlackHole c'è, altrimenti con `captureUID: nil`. In entrambi i casi il test funziona anche senza BlackHole.
- `setSyncTest(false)` torna a `.capture` e ripristina lo stato di esecuzione precedente al test.
- `SyncTestBar` compare sotto la toolbar quando il test è attivo e contiene:
  - le istruzioni "Ascolta i click da un punto centrale della stanza. Aumenta il ritardo delle casse che suonano prima delle altre finché i click coincidono.";
  - uno slider per l'intervallo;
  - il pulsante "Suggerisci ritardi" (`applySuggestedDelays`) con la nota "stima dalla latenza dichiarata dai dispositivi, da rifinire a orecchio";
  - il pulsante "Salva nel profilo…" (Task 12);
  - per ogni cassa attiva, i pulsanti −10/−1/+1/+10 ms (`nudgeDelay`).
- Nella toolbar c'è il pulsante "Test di sincronizzazione" (`metronome`).

- [ ] **Step 1: Scrivi i test che falliscono**

```swift
func testSyncTestStartsEngineWithClicks() { /* senza BlackHole: setSyncTest(true) → isRunning, engine.source == .testClick; jbl selezionata, advance 3 s → 3 click in recordedOutput */ }
func testSyncTestRestoresPreviousState() { /* fermo → on → off → isRunning == false; avviato → on → off → isRunning == true, source == .capture */ }
func testNudgeDelayClamps() { /* delay 5 → nudge -10 → 0; delay 1995 → nudge +10 → 2000 */ }
func testApplySuggestedDelays() { /* jbl (220), boom (180), megaboom (250) attive → delay 30 / 70 / 0 */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter AppModelTests` → Expected: FAIL (i 4 test nuovi)

- [ ] **Step 3: Implementa la logica e `SyncTestBar`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test` → Expected: tutto verde

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: sync test with periodic click, suggested delays and nudge controls"
```

---

### Task 12: Profili

**Files:**
- Create: `Sources/MultiSpeakerCore/Profiles/Profile.swift`, `Profiles/ProfileStore.swift` (sostituisce lo stub del Task 9, che va spostato da `MultiSpeakerUI`), `Sources/MultiSpeakerUI/Views/ProfileMenu.swift`
- Modify: `Sources/MultiSpeakerUI/AppModel.swift`, `Views/ContentView.swift`, `Views/SyncTestBar.swift`
- Test: `Tests/MultiSpeakerCoreTests/ProfileStoreTests.swift`, `Tests/MultiSpeakerUITests/AppModelTests.swift` (aggiunte)

**Interfaces:**
- Produces:
```swift
public struct OutputSettings: Codable, Equatable, Sendable { public var deviceUID: String; public var deviceName: String; public var delayMs: Double; public var volume: Float; public var isMuted: Bool }
public struct Profile: Codable, Equatable, Identifiable, Sendable { public let id: UUID; public var name: String; public var outputs: [OutputSettings]; public var updatedAt: Date }
public enum ProfileStoreError: Error, Equatable { case invalidName, notFound, corruptedFileBackedUp(URL) }
public final class ProfileStore {
    public static func defaultDirectory() -> URL          // ~/Library/Application Support/MultiSpeakerSync
    public init(directory: URL)                           // file: <directory>/profiles.json
    public private(set) var profiles: [Profile]           // ordinati per nome (localizedStandardCompare)
    public private(set) var lastUsedProfileID: UUID?
    public func load() throws                             // crea la cartella se manca; file assente → []; JSON non valido → rinomina in profiles.corrupt-<yyyyMMdd-HHmmss>.json, profiles = [], lancia .corruptedFileBackedUp(url)
    @discardableResult public func upsert(name: String, outputs: [OutputSettings]) throws -> Profile // trim; vuoto → .invalidName; stesso nome senza distinzione di maiuscole → sostituisce mantenendo l'id
    public func rename(id: UUID, to name: String) throws
    public func delete(id: UUID) throws
    public func markUsed(id: UUID?) throws
}
// file su disco: { "version": 1, "profiles": [...], "lastUsedProfileID": "..." }, scrittura con .atomic, date in ISO 8601
```
`AppModel`:
- `public private(set) var profiles: [Profile]` e `currentProfileID: UUID?`
- `func saveProfile(named: String) throws`: salva le righe selezionate, comprese quelle disconnesse
- `func applyProfile(id: UUID)`, `func deleteProfile(id: UUID)`

`applyProfile` deseleziona tutto e poi, per ogni `OutputSettings`:
- se l'UID è presente, seleziona la riga e applica ritardo, volume e mute;
- se è assente, crea una riga `.disconnected` con nome e impostazioni salvati, che si riattiverà da sola quando la cassa compare (logica del Task 10).

All'avvio dell'`AppModel` live viene applicato `lastUsedProfileID`. Gli errori `corruptedFileBackedUp` diventano l'avviso `profileFileCorrupted`. Il `ProfileMenu` nella toolbar contiene: l'elenco dei profili (selezione = applica), "Salva profilo…" (sheet con `TextField`, segnaposto "Festa soggiorno"), "Elimina profilo corrente" (con conferma). "Salva nel profilo…" della `SyncTestBar` apre lo stesso sheet. Il simulato usa un `ProfileStore` in una cartella temporanea.

- [ ] **Step 1: Scrivi i test che falliscono** (`ProfileStoreTests` usa una cartella temporanea nuova per ogni test)

```swift
func testRoundTrip() { /* upsert "Festa soggiorno" con 3 OutputSettings (jbl 0, boom 70, mega 30); nuovo store sulla stessa cartella; load() → profiles identici */ }
func testUpsertByNameIsCaseInsensitiveAndKeepsID() { /* upsert "Festa soggiorno", poi "  festa SOGGIORNO " → profiles.count 1, id invariato, outputs nuovi */ }
func testInvalidNameRejected() { /* upsert "   " → lancia .invalidName */ }
func testCorruptedFileIsBackedUp() { /* scrivi "{not json" in profiles.json → load() lancia .corruptedFileBackedUp(u), il file u esiste, profiles == [] */ }
func testValuesClampedOnLoad() { /* JSON scritto a mano con delayMs 5000, volume 1.5 → dopo load 2000 e 1.0 */ }
func testMissingDirectoryIsCreated() { /* directory/annidata/inesistente → upsert riesce e il file esiste */ }
func testLastUsedPersists() { /* markUsed(id) → nuovo store, load() → lastUsedProfileID == id */ }
func testDeleteAndRename() { /* rename → nome nuovo; delete → assente; delete di un id inesistente → .notFound */ }
// AppModelTests
func testApplyProfileWithMissingDevice() { /* profilo con sim.jbl (delay 30) e "uid.assente" (nome "UE BOOM vecchia", delay 70) → jbl selezionata delay 30; riga "uid.assente" .disconnected con delay 70 */ }
func testSaveProfileCapturesSelectedRows() { /* jbl delay 30, megaboom mute → saveProfile("Test") → store.profiles[0].outputs ha 2 elementi con quei valori */ }
func testCorruptedProfilesRaiseAlert() { /* store con file corrotto → AppModel.init → alerts.first?.kind == .profileFileCorrupted */ }
```

- [ ] **Step 2: Esegui i test e verifica che falliscano**

Run: `swift test --filter "ProfileStoreTests|AppModelTests"` → Expected: FAIL (i test nuovi)

- [ ] **Step 3: Implementa `Profile`, `ProfileStore`, la logica dei profili nell'`AppModel` e `ProfileMenu`**

- [ ] **Step 4: Esegui i test e verifica che passino**

Run: `swift test` → Expected: tutto verde

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "feat: saved profiles with devices, delays, volume and mute"
```

---

### Task 13: Guida integrata, README, architettura e verifica finale

**Files:**
- Create: `Sources/MultiSpeakerUI/Views/GuideView.swift`, `README.md`, `docs/ARCHITECTURE.md`
- Modify: `Sources/MultiSpeakerUI/Views/ContentView.swift` (pulsante "Guida", `questionmark.circle`, che apre uno sheet; l'azione `.openGuide` apre lo stesso sheet)

**Interfaces:**
- Consumes: `AppModel.captureStatus`, `systemOutputIsVirtual` (Task 9)
- Produces: `public struct GuideView: View { public init(model: AppModel) }`. Mostra 5 passi numerati, ognuno con un segno di spunta verde quando lo stato dell'app lo conferma (passi 1, 3 e 4).

Contenuto della guida (in italiano):
1. **Installa BlackHole 2ch.** Scarica il pacchetto da existential.audio/blackhole (link con `Link`), installalo e riavvia l'audio o il Mac. Spunta: `captureStatus != .missingDriver`.
2. **Opzionale: dispositivo multi-output.** Di solito non serve, perché gli altoparlanti del Mac si possono selezionare direttamente nell'elenco. Se vuoi anche un'uscita locale fuori da MultiSpeaker Sync: apri Configurazione MIDI Audio › "+" › "Crea dispositivo a uscite multiple", spunta BlackHole 2ch e l'uscita desiderata, e imposta BlackHole come dispositivo principale. In questo caso l'uscita di sistema diventa quel dispositivo, non "MultiSpeaker Sync".
3. **Collega le casse Bluetooth prima di avviare la riproduzione.** Da Impostazioni di Sistema › Bluetooth; ogni cassa deve comparire nell'elenco come "Disponibile". Spunta: almeno una riga Bluetooth `.available` o `.active`.
4. **Scegli "MultiSpeaker Sync" come uscita.** In Impostazioni di Sistema › Suono › Uscita, oppure nelle impostazioni audio di Spotify se la tua versione offre la scelta del dispositivo. Spotify usa l'uscita di sistema. Spunta: `systemOutputIsVirtual`.
5. **Calibra.** Avvia il Test di sincronizzazione e regola i ritardi. Nota fissa: "Il Bluetooth non garantisce una sincronizzazione perfetta: ogni cassa ha una latenza propria, che può cambiare a ogni riconnessione. Ricalibra se senti eco."

`README.md` (in italiano), sezioni:
- Cos'è.
- Come funziona, con uno schema ASCII: App → "MultiSpeaker Sync" (aggregate) → BlackHole → app → ring buffer → casse.
- Prerequisiti: macOS 14+, Xcode 16+ per compilare e per i test, BlackHole 2ch.
- Installazione di BlackHole.
- Compilazione con Xcode: `open MultiSpeakerSync.xcodeproj`, scheme MultiSpeakerSync, ⌘R.
- Compilazione da terminale: `xcodebuild …` e `scripts/build-app.sh`, che funziona anche con i soli Command Line Tools.
- Test: `swift test`, richiede Xcode selezionato.
- Primo avvio e permesso Microfono.
- Uso: selezione delle casse, ritardi, test di sincronizzazione, profili.
- Modalità simulata: toggle o `--simulated`.
- Limiti noti: niente sincronizzazione perfetta via Bluetooth; latenza base 60 ms; la riproduzione si interrompe se l'app si chiude con l'uscita di sistema su "MultiSpeaker Sync", quindi va reimpostata l'uscita; la modalità vivavoce HFP non è supportata; nessun accesso ai dati di Spotify né aggiramento del DRM.
- Risoluzione problemi: un punto per ciascun avviso del Task 9.
- `msync-diag`.

`docs/ARCHITECTURE.md` è di circa 1 pagina:
- moduli e responsabilità, dalla mappa dei file;
- thread: main/UI, cattura IO, IO per ogni uscita;
- flusso dei dati e regole real-time;
- come il ritardo diventa livello di riempimento del ring;
- deriva e resampling;
- punto di estensione `VirtualDeviceProvider` per un futuro Audio Server Plug-in;
- modalità simulata e testabilità.

- [ ] **Step 1: Implementa `GuideView` e collega pulsante e azione `.openGuide`**

- [ ] **Step 2: Scrivi `README.md` e `docs/ARCHITECTURE.md`**

- [ ] **Step 3: Verifica finale completa**

Run: `swift test` → Expected: tutti i test passano (nessun fallimento)
Run: `xcodebuild -project MultiSpeakerSync.xcodeproj -scheme MultiSpeakerSync -configuration Release build` → Expected: `** BUILD SUCCEEDED **`
Run: `lipo -archs "$(find ~/Library/Developer/Xcode/DerivedData -path '*Release/MultiSpeakerSync.app/Contents/MacOS/MultiSpeakerSync' | head -1)"` → Expected: `x86_64 arm64`
Run: `scripts/build-app.sh` → Expected: app firmata ad hoc
Run: `grep -nE "Array\(|\[Float\]\(|append\(|print\(|DispatchQueue|Task \{" Sources/MultiSpeakerCore/Engine/OutputPipeline.swift Sources/MultiSpeakerCore/DSP/HermiteResampler.swift Sources/MultiSpeakerCore/DSP/StereoRingBuffer.swift` → Expected: nessuna occorrenza dentro `push`, `render`, `read`, `write` o `discard` (le occorrenze in `init` vanno bene)

Verifica manuale: segui la guida dal passo 1 al 5 con BlackHole, gli AirPods e gli altoparlanti del Mac, riproducendo da Spotify per 10 minuti. Expected: nessun glitch udibile e `fillMs` stabile; per ispezionarlo serve un breakpoint, oppure un `os_signpost` già presente fuori dal callback.

- [ ] **Step 4: Commit**

```bash
git add -A && git commit -m "docs: in-app guide, Italian README and architecture overview"
```
