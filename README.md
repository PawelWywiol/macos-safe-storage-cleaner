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

Usuwanie idzie **do Kosza**, nie na trwałe. Działa „Przywróć" w Finderze i „Cofnij" w aplikacji.
Kosz nigdy nie jest opróżniany automatycznie — to skasowałoby twoje niepowiązane pliki.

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
```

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
z definicji **górnym ograniczeniem**. Po operacji aplikacja pokazuje **zmierzoną** różnicę wolnego
miejsca, nie swoją wcześniejszą prognozę.

Podobnie wolne miejsce podawane jest dwoma liczbami, bo Finder i `df` się nie zgadzają: różnicę
stanowią snapshoty Time Machine i pliki iCloud, które macOS zwalnia sam. Aplikacja to tłumaczy
i **nie próbuje** ich odzyskiwać — nie ma na to publicznego API.

## Rozszerzanie katalogu

Nowa reguła w `Sources/SafeStorageCore/Resources/rules.json`. Testy wymuszają, że każda ma
źródło `https://`, unikalny identyfikator, opis kosztu i że nie przecina denylisty. Reguła
wskazująca nieistniejącą ścieżkę jest po prostu nieaktywna — narzędzie, którego nigdy nie
zainstalowano, nie może wywołać błędu.
