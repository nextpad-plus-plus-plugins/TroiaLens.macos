# TroiaLens for Nextpad++ (macOS)

Native macOS port of [TroiaLens](https://github.com/ufukt51/TroiaLensPlugin)
(MIT, by ufukt51) — an analyzer for Canias ERP **TROIA CODE EXECUTION TRACE**
files. Opening a trace shows a right-hand panel with Özet / Çağrı ağacı /
SQL / Tekrarlar / Mesajlar / Hata-Uyarı / Dump tabs; panel rows and the editor
stay in sync (jump to line, method tint, caret tracking), and trace text is
syntax-coloured in the editor whether the panel is open or not.

The panel UI is the upstream **TroiaLens web app**
(https://github.com/ufukt51/TroiaLens, MIT), built from the same commit the
Windows plugin pins as its `web` submodule —
`b0036b31e8925757675d3cd23110c3bd549565af` (v0.1.4) — and vendored prebuilt in
`resources/web/` (see `resources/web/VENDORED.md`). The app runs unmodified in
a WKWebView: a user script shims `window.chrome.webview`, and the app plus the
trace bytes are served from a token-guarded 127.0.0.1 loopback origin
(WebView2's virtual-host mapping has no WKWebView equivalent, and file:// can't
start the app's module worker).

## Build

```sh
cmake -S . -B build-rel -DCMAKE_BUILD_TYPE=Release
cmake --build build-rel -j8
cmake --install build-rel   # → ~/Library/Application Support/Nextpad++/plugins/TroiaLens
```

Universal (arm64 + x86_64), minOS 11.0, version stamped into the dylib.

## Tests

```sh
cmake --build build-rel --target syntax_test ranges_test http_test
./build-rel/syntax_test test/fixtures/syntax.json   # 83 checks — golden fixtures shared with the web app
./build-rel/ranges_test                             # 19 checks — painted-range + UTF-8 offset table
./build-rel/http_test resources/web test/fixtures/syntax.json   # 12 checks — loopback server
```

`test/fixtures/syntax.json` is copied verbatim from the upstream web repo at
the pinned SHA; the web app, the Windows plugin and this port are all held to
the same colourings. The in-app probe lives in `probe/` (see probe/PROBE.md).

## Divergences from the Windows plugin (all deliberate)

- `NPPM_GETCURRENTDOCINDEX` is never used; each view's buffer is tracked from
  `NPPN_BUFFERACTIVATED` (the literal port would mix colours between tabs on
  this host).
- The parent-view submenu is flat checkable menu items; the self-updater and
  the Shortcut Mapper launcher are dropped (plugin catalog / no mapper here).
- CSV/XLSX exports are revealed in Finder instead of launched in Excel.
- Styles (marks, colour indicators) are re-applied per editor view on buffer
  activation — this host has one Scintilla view per tab.
- Settings file: `plugins/Config/TroiaLens.ini`, same section and keys, minus
  the updater keys.

## License

MIT — original plugin and web app © ufukt51; macOS port © Andrew Letov.
