# Zasoby pakietu aplikacji

## `SafeStorageCleaner.entitlements`

Celowo minimalne. Zweryfikuj sam:

```
codesign -d --entitlements - dist/SafeStorageCleaner.app
```

Powinieneś zobaczyć wyłącznie `com.apple.security.app-sandbox = false` i nic więcej.

**Brak sandboxa** — App Sandbox nie sięga `~/Library/Containers`, gdzie leży spora część
odzyskiwalnego miejsca. Aplikacja opiera się na przyznanym ręcznie Full Disk Access, a w zamian
nigdy nie skanuje poza zadeklarowanymi korzeniami z `rules.json`.

**Brak `com.apple.security.network.client`** — aplikacja nie ma powodu rozmawiać z siecią, a
brak tego uprawnienia jest czymś, co możesz sprawdzić, zamiast brać na słowo.

Plik nie zawiera komentarzy XML celowo: parser AMFI używany przez `codesign` wywala się na nich
(`AMFIUnserializeXML: syntax error`).

## `Info.plist`

`LSUIElement = true` — aplikacja agenta: pasek menu, bez ikony w Docku i bez wpisu w przełączniku
aplikacji.

## `AppIcon.icns`

Opcjonalny, jeszcze nie dodany. Buduje się przez `iconutil -c icns AppIcon.iconset`, bo `actool`
(kompilator katalogów zasobów) jest wyłącznie w pełnym Xcode. Format `.icon` z Tahoe wymaga Icon
Composera, również tylko z Xcode — dlatego klasyczny `.icns`.
