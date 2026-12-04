# AudioBlender

Mixer hlasitosti jednotlivých aplikací pro macOS, podobný tomu ve Windows.
Sedí v menu baru (pravý horní panel). Po kliknutí ukáže **jen aplikace, které
právě hrají zvuk**, a každá má vlastní slider hlasitosti a tlačítko ztlumení.
Pravé kliknutí na ikonu otevře menu: **Reset All to 100 %**, **Launch at Login**
a **Quit AudioBlender**. Texty v aplikaci jsou anglicky.

- Cílový systém: **macOS 27 „Golden Gate“** (funguje od macOS 14.2 Sonoma výš)
- Jazyk: Swift 5 + SwiftUI (`MenuBarExtra`)
- Žádný ovladač ani rozšíření jádra, nic se neinstaluje do systému

---

## 1. Jak to funguje (a proč zrovna takhle)

macOS nemá veřejné API typu „nastav hlasitost aplikaci X“. Existují dva způsoby,
jak to obejít:

| | **Core Audio process taps** (použito) | **Virtuální audio ovladač** (BackgroundMusic, eqMac) |
|---|---|---|
| Od verze | macOS 14.2 | jakákoli |
| Instalace | jen aplikace | aplikace + ovladač do `/Library/Audio/Plug-Ins/HAL`, admin heslo, restart `coreaudiod` |
| Výstupní zařízení | zůstává tvoje (reproduktory, AirPods) | systém se přepne na virtuální zařízení, to pak přeposílá zvuk dál |
| Oprávnění | jednou povolit „Nahrávání zvuku systému“ | žádné TCC, ale instalace ovladače |
| Riziko při pádu | aplikace spadne → macOS sám vrátí zvuk | ovladač zůstane výchozím výstupem, zvuk „zmizí“ |
| Složitost kódu | stovky řádků Swiftu | C++ ovladač + IPC |

**Process taps** jsou moderní, oficiální cesta od Applu, nevyžadují instalaci
ovladače a na Golden Gate jsou plně podporované. Proto je AudioBlender používá.

Postup v kódu (`ProcessTap.swift` a `TapRenderer.swift`):

1. Pro aplikaci, které snížíš hlasitost, se vytvoří **tap** s
   `muteBehavior = .mutedWhenTapped`. macOS její zvuk přestane posílat do
   reproduktorů a předá ho AudioBlenderu.
2. Vytvoří se soukromé **agregátní zařízení**: tap jako vstup + tvoje aktuální
   výstupní zařízení jako výstup.
3. V real-time callbacku se vzorky vynásobí hlasitostí a pošlou na výstup.
   Slider je **logaritmický** (v decibelech, rozsah 50 dB): 100 % = 0 dB,
   75 % ≈ −12,5 dB, 50 % = −25 dB, 0 % = ticho. Odpovídá to tomu, jak ucho
   vnímá hlasitost. Rozsah se mění v `VolumeCurve.dynamicRangeDecibels`.
4. Když vrátíš slider na 100 %, tap se zruší a aplikace hraje zase napřímo.
   Aplikace na 100 % tedy AudioBlender vůbec neovlivňuje.

Kdo zrovna hraje, se zjišťuje přes `kAudioHardwarePropertyProcessObjectList`
a `kAudioProcessPropertyIsRunningOutput`. Pomocné procesy (Safari/WebKit,
Chrome Helper, Discord Helper...) se sloučí pod hlavní aplikaci.

**Omezení:** hlasitost jde jen snížit (0–100 %), ne zesílit. Při přepnutí výstupu
(např. připojení AirPods) se tapy na chvilku přestaví, může to krátce lupnout.

---

## 2. Co potřebuješ

1. **Mac s macOS 27 Golden Gate** (nebo 14.2+).
2. **Xcode** – zdarma v App Storu (hledej „Xcode“, má cca 10+ GB).
   Po instalaci ho jednou spusť, odsouhlas licenci a nech doinstalovat komponenty.
3. **Apple ID** – stačí běžné, placený Developer účet (99 $/rok) **není potřeba**.

> Pro srovnání s Unity: Xcode = Unity Editor + Visual Studio v jednom,
> `.xcodeproj` = projekt, „target“ = build target, „scheme“ = co a jak se spustí.

---

## 3. Stažení a první spuštění

```bash
# Terminál (Cmd+Mezerník → "Terminal")
cd ~/Developer          # nebo jakákoli složka
git clone https://github.com/lukas-urbann/AudioBlender.git
cd AudioBlender
open AudioBlender.xcodeproj
```

V Xcode:

1. Nahoře uprostřed zkontroluj, že je vybráno schéma **AudioBlender** a cíl
   **My Mac**.
2. Stiskni **Cmd+R** (Product → Run).
3. Aplikace se nezobrazí v Docku. Hledej ikonu **tří sliderů** vpravo nahoře
   v menu baru.

Pokud se projekt neotevře (starší Xcode než 16), viz [Řešení problémů](#7-řešení-problémů).

---

## 4. Podepisování (Signing)

Každá aplikace na macOS musí být podepsaná. Projekt je nastavený na
**„Sign to Run Locally“** (ad‑hoc podpis), takže se zkompiluje hned bez účtu.

**Doporučuju ale přepnout na svůj Personal Team**, jinak se tě macOS po
každém novém buildu může znovu ptát na oprávnění ke zvuku (ad‑hoc podpis se
s každým buildem změní a macOS aplikaci „nepozná“):

1. Xcode → **Settings… (Cmd+,)** → **Accounts** → **+** → **Apple ID** → přihlas se.
2. V levém panelu klikni na modrou ikonu projektu **AudioBlender** → target
   **AudioBlender** → záložka **Signing & Capabilities**.
3. Zaškrtni **Automatically manage signing**.
4. **Team:** vyber `Tvoje Jméno (Personal Team)`.
5. **Bundle Identifier:** změň na něco svého, např. `cz.tvojejmeno.AudioBlender`
   (musí být unikátní).

Sandbox ani Hardened Runtime nejsou zapnuté – pro aplikaci, kterou si
spouštíš sám, nejsou potřeba.

---

## 5. Oprávnění: nahrávání zvuku

Process tap technicky „nahrává“ zvuk jiné aplikace, proto macOS chce svolení.

1. Pusť něco (YouTube, Spotify), otevři AudioBlender a posuň slider pod 100 %.
2. macOS zobrazí dotaz, že AudioBlender chce přístup ke zvuku → **Povolit**.
3. Kdybys dotaz zamítl/a nebo se neobjevil:
   **Nastavení systému → Soukromí a zabezpečení → Nahrávání obrazovky a zvuku
   systému** → sekce **Pouze nahrávání zvuku systému** → zapni **AudioBlender**.
   Pak AudioBlender ukonči a spusť znovu.

> **Důležité:** bez oprávnění macOS posílá do tapu ticho. Aplikace, které jsi
> snížil/a hlasitost, pak **úplně ztichne**. Řešení: povol oprávnění, nebo
> klikni v AudioBlenderu na ↺ (vrátí všem 100 %), nebo AudioBlender ukonči –
> zvuk se vždy vrátí.

Text dotazu je v `Config/Info.plist` (`NSAudioCaptureUsageDescription`).

---

## 6. Jak to otestovat

1. Pusť hudbu ve Spotify/Music a video v Safari nebo Chrome.
2. Klikni na ikonu AudioBlenderu – měly by se ukázat jen tyto aplikace.
3. Posuň slider u jedné z nich → mění se jen její hlasitost.
4. Klikni na reproduktor → ztlumení / zrušení ztlumení.
5. Zastav přehrávání → po ~4 s aplikace ze seznamu zmizí.
6. Přepni výstup (Ovládací centrum → Zvuk → např. AirPods) → hlasitosti platí dál.
7. Ukonči AudioBlender (pravé kliknutí na ikonu → Quit AudioBlender) → všechny aplikace hrají
   zase normálně.

Logy: v Xcode dole konzole, nebo aplikace **Console** → filtr `AudioBlender`.

### Instalace „natrvalo“

1. V Xcode: **Product → Archive**. Po dokončení se otevře okno Organizer.
2. **Distribute App → Custom → Copy App** → ulož.
   (Rychlejší alternativa: **Product → Show Build Folder in Finder** →
   `Products/Debug/AudioBlender.app`.)
3. Přetáhni `AudioBlender.app` do složky **Aplikace** a spusť ho odtud.
4. Pravé kliknutí na ikonu → zaškrtni **Launch at Login**.

Po přesunu do Aplikací se může znovu objevit dotaz na oprávnění – povol ho.

---

## 7. Řešení problémů

| Problém | Řešení |
|---|---|
| Projekt nejde otevřít / „damaged project“ | Potřebuješ Xcode 16+. Nebo: `brew install xcodegen` a v kořeni repa `xcodegen` – vygeneruje nový `.xcodeproj` z `project.yml`. |
| „Signing for AudioBlender requires a development team“ | Viz kapitola 4 – vyber Personal Team, nebo nech Manual + „Sign to Run Locally“. |
| Ikona v menu baru není vidět | Menu bar může být plný (hlavně na MacBooku s výřezem). Zavři jiné ikony nebo podrž Cmd a přetáhni ikony. |
| Aplikace po posunutí slideru úplně ztichne | Chybí oprávnění, viz kapitola 5. |
| V seznamu chybí aplikace | Musí opravdu hrát. Některé aplikace (hry, DAW) mohou zvuk posílat přímo na konkrétní zařízení – pak se ukážou, ale chování se může lišit. |
| Červená chyba `OSStatus ...` v okně | Zkopíruj ji a pošli – podle kódu se dá dohledat příčina. |

---

## 8. Struktura projektu

```
AudioBlender/
├── AudioBlender.xcodeproj      projekt pro Xcode
├── AudioBlender/               zdrojáky (Xcode je bere automaticky celou složku)
│   ├── AudioBlenderApp.swift   vstupní bod
│   ├── AppDelegate.swift       ikona v menu baru, okno (levý klik) a menu (pravý klik)
│   ├── MixerView.swift         UI okna (SwiftUI), pevné rozměry v MixerLayout
│   ├── MixerModel.swift        kdo hraje, hlasitosti, správa tapů
│   ├── MixerSettings.swift     ukládání hlasitostí mezi spuštěními
│   ├── VolumeCurve.swift       logaritmický převod slideru na zesílení
│   ├── AudioAppResolver.swift  přiřazení helper procesů k hlavní aplikaci
│   ├── ProcessTap.swift        tap + agregátní zařízení
│   ├── TapRenderer.swift       real-time zpracování zvuku
│   └── CoreAudioHelpers.swift  čtení vlastností z Core Audio
├── Config/Info.plist           LSUIElement (bez Docku) + text oprávnění
└── project.yml                 záloha pro XcodeGen
```

Nový `.swift` soubor stačí uložit do složky `AudioBlender/` – Xcode ho sám
přidá do buildu.

Užitečné zdroje: [Apple – Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps),
[AudioCap (ukázkový projekt)](https://github.com/insidegui/AudioCap).
