# TrlProbe — in-app test package for TroiaLens.macos

## Run (orchestrator only)

1. Install the plugin: `cmake --install build-rel` (dylib + `web/` — the
   built upstream React app; the plugin serves it from `<plugin dir>/web`).
2. Install `probe/TrlProbe.dylib` to `plugins/TrlProbe/TrlProbe.dylib`.
3. ⚠ The slot must have no OTHER WKWebView-bearing plugin installed
   (MarkdownPanel etc.): the probe finds the panel by scanning app windows
   for a WKWebView.
4. `mkdir -p /tmp/claude-502/g09b-probe`; remove stale `trl-*`. Launch with a
   keeper tab; wait for `/tmp/claude-502/g09b-probe/trl-probe-done` (~20 s),
   read `trl-probe.log`.

Self-driving: writes `fixture.trace` (TROIA CODE EXECUTION TRACE header +
section/field/statement lines with a ▎ scope mark), DOOPENs it → the panel
auto-opens (AutoOpen default) → checks the WKWebView and its 127.0.0.1 origin,
the editor's text-fore colour indicator on the header line, the web app's
mount into #root, a synthetic `chrome.webview.postMessage gotoLine` round-trip
(caret must land on trace line 3), then hides the panel via the menu toggle
and closes its tab.

No modals at startup; no config seeding needed (TroiaLens.ini is created with
defaults on first run — remove `plugins/Config/TroiaLens.ini` after the slot
for a pristine state).

## Expected PASS list (14) — validated 2026-12-28, ALL PASS

- menu 'TroiaLens paneli' / 'Aktif dosyayı analiz et' / 'Sözdizimi renkleri' /
  'Hakkında' present (4)
- DOOPEN fixture.trace
- panel auto-opened with a WKWebView
- page served from the loopback origin
- text-fore colour indicator defined on the editor
- header line carries a colour value
- web app mounted into #root
- chrome.webview shim accepted postMessage
- synthetic gotoLine moved the caret to trace line 3
- menu toggle (hide panel) invoked
- panel hidden after toggle

## Cleanup

Remove `plugins/TrlProbe/`, `/tmp/claude-502/g09b-probe/trl-*` +
`fixture.trace`, `plugins/Config/TroiaLens.ini`, and `$TMPDIR/TroiaLens/`
(temp copies/exports) if created.

## Manual checks for the visual pass

Panel tabs (Özet, Çağrı ağacı, SQL, Tekrarlar, Mesajlar, Hata/Uyarı, Dump),
row click → editor jump + yellow method tint + margin bar, caret move →
tree row follows, double-click word → fuchsia boxes, CSV/XLSX export →
revealed in Finder, dark-mode flip (panel + editor palette), the
Kısayollar window, large (>50k-line) trace scroll marking, panel restore at
relaunch (SETPANELINFO cmdIndex 0).
