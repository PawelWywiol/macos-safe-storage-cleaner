# App bundle resources

## `SafeStorageCleaner.entitlements`

Deliberately minimal. Check for yourself:

```
codesign -d --entitlements - dist/SafeStorageCleaner.app
```

You should see `com.apple.security.app-sandbox = false` and nothing else.

**No sandbox** — App Sandbox cannot reach `~/Library/Containers`, where a large share of the
reclaimable space lives. The app relies on manually granted Full Disk Access instead, and in
exchange never scans outside the roots declared in `rules.json`.

**No `com.apple.security.network.client`** — the app has no reason to talk to the network, and the
absence of that entitlement is something you can verify rather than take on trust.

The file deliberately contains no XML comments: the AMFI parser used by `codesign` chokes on them
(`AMFIUnserializeXML: syntax error`).

## `Info.plist`

`LSUIElement = true` — an agent app: menu bar only, no Dock icon and no entry in the app switcher.

## `AppIcon.icns`

Drawn in code (`Scripts/make-icon.swift`, CoreGraphics) and committed, so a fresh clone builds
without running the generator. `bundle.sh` regenerates the file when it is missing.

A classic `.icns` via `iconutil -c icns`, because `actool` (the asset catalog compiler) ships only
with the full Xcode, and Tahoe's `.icon` format needs Icon Composer — also Xcode only.
