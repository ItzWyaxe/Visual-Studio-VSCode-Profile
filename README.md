# VS2026-Profile

**Visual Studio 2026 és 2022 VS Code-stílusban – egy kattintásos telepítő, rendszergazdai jog nélkül.**

A csomag a Visual Studio teljes személyes beállítását viszi át egyik gépről a másikra: témát, színeket, VS Code-billentyűkiosztást, bővítményeket, snippeteket, nyelvtanokat és a bővítmények saját beállításait. A VS Code-ban erre ott a **Profiles → Export Profile**; a Visual Studióhoz nincs ilyen beépített, egyfájlos export, ezt pótolja ez a csomag.

## Főbb jellemzők

- **Rendszergazdai jog nélkül** működik, korlátozott PowerShell-módban (Constrained Language Mode) is, így iskolai vagy munkahelyi gépen is használható.
- **VS 2026-ra és VS 2022-re** is telepít. Ha egy gépen mindkettő megvan, mindkettőt beállítja.
- **19 bővítmény offline telepítése** (VSIX) a saját fiókba, mindig az adott VS-verzióhoz illő változatban.
- **VS Code-élmény:** One Dark Pro Darker téma a teljes felületen, VS Code-billentyűkiosztás, terminál a **Ctrl+Ö**-vel (és a Ctrl+0-val).
- **Snippetek és nyelvtanok:** 28 C#- és 128 jQuery-snippet, Lua-nyelvtan 286 FiveM-snippettel (ESX/QBCore), SCS-nyelvtan és a FiveM `server.cfg` színezése.
- **Biztonságos:** próba mód, biztonsági mentés minden módosítás előtt, napló a futásról.

## Követelmények

- Windows 10 vagy 11, Windows PowerShell 5.1 (a Windows része).
- Visual Studio 2026 vagy 2022 (a Community kiadás is jó). A Visual Studio telepítéséhez rendszergazda kell, a profil telepítéséhez nem.

## Telepítés

1. Töltsd le a csomagot (**Code → Download ZIP**, majd csomagold ki), vagy klónozd a tárolót.
2. Zárd be a Visual Studiót.
3. Kattints duplán az **`Install.cmd`**-re.

A telepítő ezeket csinálja:

- Bemásolja a Lua/FiveM-nyelvtanokat, a profil szerintire írja a fájlban tárolt bővítménybeállításokat és a Git-beállításokat.
- Minden megtalált Visual Studión:
  - eltávolítja a saját fiókba telepített, de a profilban nem szereplő bővítményeket;
  - telepíti a profil bővítményeit, a régebbi változatukat frissíti; ami az adott gépen nem települhet, azt kihagyja, és a végén kiírja;
  - visszamásolja a snippeteket;
  - **elindítja a Visual Studiót, amely beolvassa a profilt, majd magától bezárul.** Ha bejelentkezést kér, jelentkezz be, vagy válaszd a *Skip and add accounts later* lehetőséget;
  - ha ezen a fiókon még sosem futott az adott VS, egyszer rendesen is elindítja és bezárja, majd újra beolvassa a profilt (az első indítás előtt a VS még nem rendezi el a VS Code-billentyűket);
  - beírja a VS 2026 `settings.json`-ját, VS 2022-n pedig ugyanezeket a beállításokat a VS 2022 saját helyére, valamint a bővítmények saját beállításait.
- A végén elindítja a legújabb Visual Studiót.

### Kapcsolók

Például: `Install.cmd -DryRun` vagy `Install.cmd -Version 2022`

| Kapcsoló | Hatás |
|---|---|
| `-DryRun` | Csak kiírja, mit csinálna. Semmit nem módosít, a VS-t sem indítja el. |
| `-Version 2026` / `-Version 2022` | Csak az adott Visual Studiót állítja be (alapból mindet). |
| `-OnlySettings` | Csak a snippetek és a beállítások, bővítménytelepítés nélkül. |
| `-SkipExtensions` | Nem telepít bővítményt. |
| `-NoLaunch` | A végén nem indítja el a VS-t. |

### Ha már van fent bővítmény vagy beállítás

A telepítő nem csak rátelepít, hanem a profil szerintire állítja a Visual Studiót:

- **Bővítmények:** a saját fiókba telepített, de a profilban nem szereplő bővítményeket eltávolítja; a profil bővítményeit felteszi, a régebbi változatukat frissíti, a letiltottat újratelepíti, hogy újra bekapcsoljon.
- **VS-beállítások** (téma, színek, billentyűk, Tools → Options): teljesen lecseréli őket a profil szerintire.
- **VS 2026 `settings.json`:** a profil értékeit beírja, a profilban nem szereplő régi beállításokat törli. Kivétel a gépfüggő megbízható mappák listája, az megmarad. Ha a meglévő fájl hibás, a profil szerintire cseréli.
- **Bővítmények saját beállításai** (Better Comments, Rainbow Braces stb.) és a **Task List szavai:** a profil szerintire írja őket; a profilon kívüli régi opciókat alaphelyzetbe állítja.
- **Claude Code, Discord, VS Pets beállításfájlja:** a profil beállításait átírja; a Claude Code saját előzményei és munkamenetei megmaradnak.
- **Git:** az 5 Git-beállítást a profil szerintire írja, a névhez és az e-mail-címhez nem nyúl. A globális `.gitignore`-hoz csak a hiányzó sorokat fűzi hozzá, oda, ahol a Git keresi.
- **Snippetek és TextMate:** a profil fájljait felülírja, és törli azokat a régieket, amelyeket korábban ő tett fel, de már nincsenek a profilban. A kézzel hozzáadott fájlokhoz nem nyúl.

**Amihez nem nyúl:** a bejelentkezésekhez (Microsoft-fiók, GitHub/Copilot, Claude Code), a Git-hitelesítő adatokhoz, a legutóbbi fájlok és projektek listájához, valamint a rendszergazda által az egész gépre telepített bővítményekhez.

### Biztonsági mentés és napló

- Mielőtt bármit módosítana, mentést készít a VS beállításfájljairól a `%LOCALAPPDATA%\Microsoft\VisualStudio\<verzió>_<azonosító>` mappába: `privateregistry.bin.bak-ÉÉÉÉHHNNóóppmm` és `settings.json.bak-ÉÉÉÉHHNNóóppmm`.
- **Visszaállítás:** zárd be a VS-t, és nevezd vissza a mentést (töröld a `.bak-…` véget).
- A legutolsó futás naplója: `%TEMP%\VS-Profile-Install.log`.
- Az eltávolított bővítmények csak újratelepítéssel jönnek vissza.

## Otthoni gép és más gép

A telepítő felismeri azt a gépet, amelyiken a profil készült (az exportáló gépet), és ott óvatosabb:

| | Az exportáló gépen | Más gépen (pl. iskolai gépen) |
|---|---|---|
| Profilon kívüli bővítmények és `settings.json`-beállítások | megmaradnak, csak kiírja őket | törli őket |
| Letiltott bővítmény | nem kapcsolja vissza | újratelepíti |
| Bővítmények profilon kívüli opciói | nem törli | alaphelyzetbe állítja |
| Biztonsági mentések | a legutóbbi 2 megmarad | sikeres telepítés után törli őket és a régi naplókat; hiba esetén mindent megtart |
| Saját billentyűséma (lásd lent) | rendszergazdai engedéllyel (UAC) felteszi | nincs hozzá jog, kimarad |

UAC-ablak sehol nem jön fel, egyetlen kivétellel: az exportáló gépen a saját billentyűséma bemásolásakor, ha a séma még nincs fent.

## Billentyűzetkiosztás és a Ctrl+Ö

- A terminál gyorsbillentyűje a **Ctrl+Ö**: magyar és német kiosztáson ez ugyanaz a gomb, mint a VS Code-ban a Ctrl+`.
- A terminált a **Ctrl+0** is megnyitja. Így ha munka közben német vagy angol (US) kiosztásra váltasz, a magyar billentyűzet Ö gombja (amely ott „0”-t ír) is a terminált nyitja. Emiatt a Visual Studio régi, Ctrl+0-val kezdődő kétlépéses gyorsbillentyűi (pl. Ctrl+0, G = Git Changes) nincsenek benne; ezek az ablakok a View menüben érhetők el.
- **Az exportáló gépen** a telepítő egy saját billentyűsémát is feltesz a VS mappájába (`Visual Studio Code Terminal.vsk`). Ez a VS Code-séma másolata, csak a Ctrl+Ö gombja a terminált nyitja, így a VS gombkód szerint tárolja, és más kiosztással indítva sem felejti el. Egy VS-frissítés törölheti a sémát; ha utána furcsák a billentyűk, futtasd újra a telepítőt.
- **Más gépen** a VS a Ctrl+Ö-t szövegként menti, és induláskor az éppen aktív kiosztással olvassa vissza. Ha amerikai (US) kiosztás mellett indítod el, a Ctrl+Ö-t elfelejtheti (a Ctrl+0 ilyenkor is megmarad); ezt az `Install.cmd -OnlySettings` hozza vissza.
- A telepítő a gép alapértelmezett beviteli módját nézi, nem a Windows nyelvét: angol nyelvű Windowson, magyar billentyűzettel is Ctrl+Ö lesz. Amerikai (US) kiosztáson a Ctrl+Ö helyett Ctrl+` kerül be, egyéb kiosztáson a Ctrl+0 marad.
- A betűs és számos gyorsbillentyűk minden kiosztáson ugyanott vannak; az írásjeles gombokra tett VS Code-gyorsbillentyűk (pl. a Ctrl+Ü megjegyzés) a VS Code-hoz hasonlóan a kiosztással együtt vándorolnak.

## Különbségek VS 2022-n

Ugyanúgy átjönnek a bővítmények, a téma és a színek, a VS Code-billentyűkiosztás, a snippetek, a Lua/FiveM-nyelvtan, a bővítmények saját beállításai, a Git, és a VS 2026 beállításai közül mindaz, aminek a VS 2022-ben is van megfelelője (pl. a szóközös behúzás, a „fordítási hibánál ne induljon el”, a 2 perces automatikus mentés, a Hot Reload mentéskor, a Task List szavai).

Eltérések:

- **Material Folder Icons:** csak a 17.14-es VS 2022-n megy, régebbin kimarad.
- **File Icons:** régebbi VS 2022-n a 2.8.244-es változat települ.
- **Csak VS 2026-ban:** a `settings.json`, a keresési kizárások, a tömörebb felület, az 1,15-ös sortávolság és a mentetlen fájlok visszaállítása bezárás után.

## Hibaelhárítás

- **„Running scripts is disabled” hiba:** a gép nem engedi a szkripteket. Kézzel ugyanígy megy:
  1. Kattints duplán az `extensions\` mappa `.vsix`-fájljaira (mindegyik a saját fiókba települ).
  2. A `snippets\` mappa tartalmát másold ide: `Dokumentumok\Visual Studio 18\Code Snippets` (VS 2022-nél: `Dokumentumok\Visual Studio 2022\Code Snippets`).
  3. A `textmate\` mappa tartalmát másold ide: `%USERPROFILE%\.vs\Extensions`.
  4. A VS-ben válaszd a **Tools → Import and Export Settings → Import selected environment settings** menüpontot, majd VS 2026-ban a `settings\VS2026-Profile.vssettings`, VS 2022-ben a `settings\VS2022-Profile.vssettings` fájlt. Ha utána a Ctrl+Ö nem a terminált nyitja, importáld még egyszer.
  5. A bővítmények saját beállításait a **Tools → Options** megfelelő oldalán állíthatod be; a Task List szavait (BUG, FIXME, XXX) itt: **Tools → Options → Environment → Task List**.
- **Hiányzó VS-komponens** (pl. Python-támogatás vagy adateszközök): a telepítő kiírja, de pótolni csak rendszergazda tudja. Ilyenkor az ettől függő bővítmény (pl. az SQLite Toolbox) kimarad, minden más rendben visszakerül.
- **Az első VS-indítás után valami nem stimmel, vagy elveszett a Ctrl+Ö:** futtasd újra így: `Install.cmd -OnlySettings`. Ez gyors, és csak a beállításokat írja újra.
- **Mi történt?** A napló: `%TEMP%\VS-Profile-Install.log`.

## Profil frissítése (export)

Ha otthon változtatsz valamit, frissítsd a csomagot:

1. **Futó** Visual Studio 2026 mellett kattints duplán az **`Export.cmd`**-re. Ez frissíti a színeket, a billentyűket, az opciókat (a VS 2022-es `.vssettings`-szel együtt), a `settings.json`-t, a snippeteket, a nyelvtanokat, a bővítménylistát és a `.vsconfig`-ot. Ha otthon egy nyelv összes snippetjét vagy egy egész nyelvtant törölted, azt a csomagból is törli, és ezt sárgával kiírja.
2. **Bezárt** Visual Studio mellett futtasd ezt is: `Export.cmd -OnlyExtensionSettings`. Ez a bővítmények saját beállításait menti.

Új bővítménynél a `.vsix`-fájlt tedd az `extensions\` mappába (a Marketplace-oldalon a „Download” gombbal töltheted le). Ha egy bővítménynek kell régebbi, VS 2022-höz való változata is, azt az `extensions\legacy\` mappába tedd. Az export magától felveszi a `profile.json`-ba.

## A csomag tartalma

| Mappa / fájl | Tartalom |
|---|---|
| `Install.cmd`, `Install-VSProfile.ps1` | A telepítő. |
| `Export.cmd`, `Export-VSProfile.ps1` | A profil frissítése az exportáló gépen. |
| `extensions\` | A 19 bővítmény VSIX-fájlja offline telepítéshez, köztük a VSColorOutput64, amely a Build és a Debug Output ablakot színezi. |
| `extensions\legacy\` | Régebbi bővítményváltozatok régebbi VS 2022-höz (File Icons 2.8.244). |
| `settings\VS2026-Profile.vssettings` | A teljes VS-beállítás: téma, színek, billentyűk, szerkesztő, CodeLens, Task List stb. |
| `settings\VS2022-Profile.vssettings` | Ugyanez VS 2022-höz átalakítva, kézi importhoz (a telepítő magától átalakít). |
| `settings\settings.json` | A VS 2026 új beállításai (pl. Sticky Scroll, minimap, Copilot, mentési kódolás), a gépfüggő megbízható mappák nélkül. |
| `settings\ColorThemes\` | A VS 2026 panelszínei, hogy a One Dark Pro Darker téma az egész felületen látsszon. |
| `settings\legacy-map.json` | Hogy a VS 2026 új beállításai hol vannak a régi tárolókban; ebből kapja meg őket a VS 2022 is. |
| `settings\extension-settings.json` | A bővítmények saját beállításai, amelyeket a VS saját exportja nem ment. |
| `settings\extension-files\` | Fájlban tárolt bővítménybeállítások: Discord Rich Presence, VS Pets, Claude Code (előzmények nélkül). |
| `settings\gitignore_global` | Globális `.gitignore` (`.vs/`). |
| `settings\VSCode-parity.vssettings`, `VSCode-extensions.vssettings` | Csak a VS Code-paritás színei és billentyűi, külön is importálhatók. |
| `snippets\` | 28 C#-snippet (`rl`, `ip`, `cwl` stb.) és 128 jQuery-snippet. |
| `Snippets.md` | A C#-snippetek rövidítései, mindegyik egy mondattal. |
| `textmate\` | Lua-nyelvtan 286 FiveM-snippettel (ESX/QBCore), SCS-nyelvtan, FiveM `server.cfg`-színezés. |
| `VS2026-Profile.vsconfig` | A telepített munkaterhelések és komponensek, plusz a bővítmények listája; a Visual Studio Installer is be tudja olvasni. |
| `profile.json` | A profil adatai: dátum, VS-verzió, a bővítmények változatai és igényei, a Git-beállítások, valamint az exportáló gép azonosítójának SHA-512 lenyomata (ebből ismeri fel a telepítő az otthoni gépet). |
| `.gitattributes` | Megakadályozza, hogy a Git átalakítsa a sorvégeket: a `.cmd` fájloknak Windows-sorvég kell, így a letöltött csomag bájtra azonos marad. |

## Adatvédelem

A csomagban nincs benne a neved, az e-mail-címed, jelszó, token vagy más hitelesítő adat. A Git-beállítások közül a név és az e-mail-cím szándékosan kimarad, a Claude Code előzményei és munkamenetei sem kerülnek bele. A saját mappádra mutató útvonalak `%USERPROFILE%`-ként szerepelnek, és a telepítő mindig az adott gép bejelentkezett felhasználójának mappájára írja át őket. Az otthoni gép felismeréséhez a `profile.json` csak a gép Windows-azonosítójának (MachineGuid) SHA-512 lenyomatát tárolja; magát az azonosítót nem, és a lenyomatból nem lehet visszafejteni.

## Külső bővítmények

Az `extensions\` mappa más szerzők bővítményeinek módosítatlan VSIX-csomagjait tartalmazza. Mindegyik a saját szerzőjéé, és a saját licence alá esik; a licencfájl a VSIX-en belül található. A bővítmények Marketplace-hivatkozásai a `VS2026-Profile.vsconfig`-ban vannak.

## Tudnivalók

- **Miért ír a telepítő a régi beállítás-tárolókba is VS 2026-on?** Mert a VS 2026 indításkor a régi tárolóiból visszaírhat elavult értékeket. A telepítő ezért oda is a jó értékeket írja, így a beállítások a következő indítás után is megmaradnak.
- **Kódkiegészítés internet nélkül:** a Copilot és az IntelliCode egyszerre van bekapcsolva. Ha van internet, a Copilot javasol; ha nincs, a gépen futó IntelliCode egész soros kiegészítése veszi át (ez csak C#-ban működik).
- **Lua:** a Visual Studióban nincs Lua IntelliSense; a csomag a kiemelést és a snippeteket hozza.
- **`VS-Profile-files.txt`:** a telepítő a `Code Snippets` és a `%USERPROFILE%\.vs\Extensions` mappába felírja, mely fájlokat tette fel. Ebből tudja a következő telepítéskor, hogy mely régi példányokat kell törölnie; a kézzel hozzáadott fájlokhoz nem nyúl.
- **Panelszínek VS 2026-ban:** a One Dark Pro Darker téma VS 2022-re készült, ezért a VS 2026 új felületét magától nem színezi. A csomag a VS 2026 „Shell colors” testreszabásával adja ugyanazokat a színeket a teljes felületnek. Visszaállítás: **Tools → Options → Environment → Visual Experience → Shell colors**.
- **Beállítás-szinkron:** ha ugyanazzal a Microsoft-fiókkal jelentkezel be a VS-be, a beállítások egy része magától is átjön; a bővítmények és a fenti extrák viszont csak ezzel a csomaggal.
- **Tesztelve:** Visual Studio 2026 18.12-n és Visual Studio 2022 17.14-en, korlátozott PowerShell-módban is. Régebbi VS 2022-n nem volt tesztelve; ha ott valami nem jön át, a naplóból kiderül, mi történt.

## Ajánlott kiegészítők

Ezek nem részei a csomagnak, de rendszergazda nélkül is telepíthetők:

- **Claude Code CLI** (a Claude Code bővítményhez): PowerShellben `irm https://claude.ai/install.ps1 | iex`. A saját fiókba települ.
- **Python 3.12:** a <https://www.python.org> telepítőjében hagyd kikapcsolva az *Install for all users* opciót, vagy telepítsd a Microsoft Store-ból.
