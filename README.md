# Safe Storage Cleaner

Aplikacja w pasku menu macOS, która pokazuje ile miejsca da się odzyskać z cache i plików
tymczasowych — i usuwa **wyłącznie to, co zaznaczysz**. Bez automatycznego czyszczenia.

## Zasada działania

Aplikacja nie przeszukuje dysku. Ma **zamkniętą listę reguł** (`rules.json`), z których każda
wskazuje konkretną ścieżkę, cytuje źródło potwierdzające, że można ją bezpiecznie usunąć, i mówi
jednym zdaniem co tracisz.

Trzy warstwy:

| | |
|---|---|
| **Bezpieczne** | Czysty cache, odtwarza się sam. Zaznaczone domyślnie |
| **Z zastrzeżeniem** | Odtwarza się, ale kosztuje: duże pobranie, długi rebuild. Odznaczone |
| **Chronione** | Tylko pokazane z rozmiarem. Bez możliwości zaznaczenia |

Warstwa „chronione" istnieje po to, żebyś widział gdzie poszło miejsce, nawet jeśli aplikacja
nie tknie tego katalogu — np. `~/.wp-env` czy `~/Library/Application Support/Claude`.

## Pięć warstw zabezpieczeń

Kandydat do usunięcia musi przejść wszystkie pięć. Każda może tylko odrzucić.

1. **Allowlista korzeni** — aplikacja nigdy nie enumeruje `~` ani `~/Library`. Wyłącznie ścieżki
   z `rules.json`.
2. **Twarda denylista** (`denylist.json`) — asercja, nie ustawienie. Nieedytowalna z UI, sprawdzana
   ponownie tuż przed usunięciem. Zawiera m.in. `~/Library/Mobile Documents` i
   `~/Library/CloudStorage` (usunięcie = usunięcie z iCloud na wszystkich urządzeniach),
   pęk kluczy, pocztę, zdjęcia i katalogi dokumentów.
3. **Strażnik ścieżek** — zawieranie sprawdzane leksykalnie (łapie `../`) i przez `realpath`
   (łapie ucieczkę przez dowiązany katalog). Symlinki, aliasy Findera, punkty montowania
   i firmlinki są odrzucane, nigdy podążane.
4. **Strażnik procesów** — jeśli właściciel ścieżki działa, wiersz jest **zablokowany**, nie
   ostrzeżony. Sprawdzany ponownie tuż przed usunięciem, bo werdykt ze skanu sprzed pięciu minut
   jest nieaktualny. GUI przez `NSWorkspace`, demony przez `libproc` — nigdy przez `ps`/`pgrep`.
5. **Bramka wieku** — pomija to, co było zapisywane w ostatnich minutach.

Usuwanie idzie **do Kosza**, nie na trwałe. Kosz nigdy nie jest opróżniany automatycznie — to
skasowałoby twoje niepowiązane pliki.

Ratunkiem jest **„Cofnij" w aplikacji** — sprawdzone na 400 MB prawdziwego cache, przywrócone
co do sumy kontrolnej. Na **„Przywróć" w Finderze nie licz**: sprawdzone empirycznie, że ani
`FileManager.trashItem`, ani `NSWorkspace.recycle` nie zapisują rekordu powrotu (identyczne
atrybuty rozszerzone, brak wpisu `ptbN` w `.DS_Store` Kosza). Wygląda na to, że tę informację
zapisuje wyłącznie sam Finder, gdy to on przenosi plik. Pliki da się przeciągnąć z Kosza ręcznie —
tracisz tylko automatyczny powrót na miejsce.

## Prywatność

- **Zero sieci.** Brak `com.apple.security.network.client`. Sprawdź sam:
  `codesign -d --entitlements - dist/SafeStorageCleaner.app`
- **Zero czytania treści plików.** Wyłącznie metadane przez `URLResourceValues`.
- **Zero shella.** Komendy narzędzi uruchamiane przez `Process` z absolutną ścieżką i minimalnym
  środowiskiem. Aplikacja z Full Disk Access, która oddaje string do shella, jest wektorem
  eskalacji uprawnień.

## Budowanie

Nie wymaga Xcode — wystarczą Command Line Tools.

```bash
swift test                      # 97 testów
swift format lint --strict --recursive Sources Tests
./Scripts/verify-sources.sh     # czy wszystkie 68 cytowań istnieje
./Scripts/bundle.sh             # → dist/SafeStorageCleaner.app
open dist/SafeStorageCleaner.app
```

`verify-sources.sh` istnieje, bo testy jednostkowe tego nie wyłapią: potrafią sprawdzić, że reguła
**ma** źródło `https://`, nie że strona istnieje. Jedna reguła cytowała URL, którego nigdy nie było.
Skrypt sprawdza osiągalność oraz ostrzega, gdy cytowany adres przekierowuje gdzie indziej —
trwałe przekierowanie po `curl -L` wygląda jak zdrowe 200 i ukrywa przedawnione cytowanie.

Czy strona **popiera tezę**, musi ocenić człowiek. Reguła trafia do warstwy „bezpieczne" dopiero
gdy ktoś przeczytał źródło i potwierdził, że mówi ono dokładnie to, co reguła twierdzi — samo 200
znaczy tylko tyle, że serwer odpowiedział.

Tryb bez UI, przydatny do weryfikacji katalogu i w CI:

```bash
swift run SafeStorageApp --scan             # raport
swift run SafeStorageApp --scan --dry-run   # + co by zrobił, bez robienia
swift run SafeStorageApp --clean <id>       # naprawdę wykonuje JEDNĄ regułę
swift run SafeStorageApp --clean <id> --undo # …i natychmiast cofa
```

`--clean` wymaga podania identyfikatora reguły i odmawia wszystkiego spoza warstwy „bezpieczne".
Istnieje po to, żeby egzekutor dało się sprawdzić na prawdziwym cache, a nie tylko na katalogu
tymczasowym zbudowanym przez test — dopóki nikt nie usunął ani jednego prawdziwego pliku,
„działa" jest hipotezą. Wszystko i tak idzie do Kosza.

Przy pierwszym uruchomieniu przyznaj **Full Disk Access**
(Ustawienia systemowe → Prywatność i ochrona → Pełny dostęp do dysku). Bez tego część katalogów
jest niewidoczna i wynik jest zaniżony — aplikacja mówi o tym wprost zamiast pokazywać po cichu
zaniżoną liczbę.

## Architektura

```
Sources/SafeStorageCore/     cała logika, zero UI → testowalne przez swift test
  Safety/     FilePath, Denylist, FirmlinkBoundaries, PathGuard, ProcessGuard,
              AgeGate, FullDiskAccess
  Scanning/   DirectoryMeasurer, VolumeStats, Scanner
  Execution/  ItemRemover, CommandRunner, CleanupExecutor
  Rules/      Rule, RuleCatalog
  Resources/  rules.json, denylist.json
Sources/SafeStorageApp/      NSStatusItem + NSPanel + widoki SwiftUI
```

Podział `Core`/`App` jest wymogiem, nie estetyką: logika bezpieczeństwa musi dać się przetestować
bez `NSApplication`.

## Dlaczego liczby są podawane jako „do X GB"

Klony APFS współdzielą bloki, a żadne publiczne API tego nie ujawnia. Suma rozmiarów jest więc
z definicji **górnym ograniczeniem**.

Po operacji podawane są **dwie** liczby, bo przeniesienie do Kosza niczego nie zwalnia — Kosz leży
na tym samym wolumenie. „Do Kosza: 400 MB" mówi ile przeniesiono, „Zwolnione teraz" pokazuje
zmierzoną zmianę wolnego miejsca i przy usuwaniu do Kosza wynosi zero **z definicji**. Miejsce
wraca dopiero po opróżnieniu Kosza, którego aplikacja nigdy nie opróżnia sama. Niezerowe
„Zwolnione teraz" pochodzi z reguł uruchamiających polecenia (`brew cleanup`, `docker prune`),
które kasują trwale, bo robią to własnym kodem.

Podobnie wolne miejsce podawane jest dwoma liczbami, bo Finder i `df` się nie zgadzają: różnicę
stanowią snapshoty Time Machine i pliki iCloud, które macOS zwalnia sam. Aplikacja to tłumaczy
i **nie próbuje** ich odzyskiwać — nie ma na to publicznego API.

## Rozszerzanie katalogu

Nowa reguła w `Sources/SafeStorageCore/Resources/rules.json`. Testy wymuszają, że każda ma
źródło `https://`, unikalny identyfikator, opis kosztu i że nie przecina denylisty. Reguła
wskazująca nieistniejącą ścieżkę jest po prostu nieaktywna — narzędzie, którego nigdy nie
zainstalowano, nie może wywołać błędu.
