// TrlProbe — in-app probe for TroiaLens.macos. NOT part of the plugin.
// Self-seeded: writes its own fixture .trace, opens it, and verifies the
// panel auto-open, the loopback page load, the web-app mount, the
// chrome.webview bridge (synthetic gotoLine round-trip) and the editor
// syntax colouring. Writes /tmp/claude-502/g09b-probe/trl-probe.log + done.
//
// Compile:
//   clang++ -std=c++17 -fobjc-arc -ObjC++ -dynamiclib -O2 -arch arm64 -arch x86_64 \
//     -I ../../notepad-plus-plus-macos/src -I ../../notepad-plus-plus-macos/scintilla/include \
//     -framework Cocoa -framework WebKit probe/TrlProbe.mm -o probe/TrlProbe.dylib

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <sys/stat.h>
#include <cstdio>
#include <cstring>
#include <string>
#include "Scintilla.h"
#include "NppPluginInterfaceMac.h"

#define IDM_FILE_CLOSE 41003
static const char *kDir = "/tmp/claude-502/g09b-probe";

// Fixture: header (detection), rule, section, field, statement with scope
// mark, and a SYS_STATUS pair — enough for colour + trace-line checks.
static const char *kTrace =
    "TROIA CODE EXECUTION TRACE\n"
    "--------------------------------------\n"
    "TRACE INFORMATION\n"
    "User : [demo]\n"
    "\t[  2 ms]  [demoClass.]method[.1 42] : IF A == 'x' THEN \xE2\x96\x8E\n"
    "\tSYS_STATUS:[0]\n";

static NppData g_npp;
static FuncItem g_item[1];
static FILE *g_log = nullptr;
static int g_pass = 0, g_fail = 0;
static NSTimer *g_pump = nil;
static int g_pending = -1;
static CFAbsoluteTime g_due = 0;
static bool g_inPump = false;
static WKWebView *g_web = nil;
static int g_indColor = -1;
static char g_fixture[256];

static intptr_t npp(uint32_t m, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._nppHandle, m, w, l);
}
static intptr_t sci(uint32_t m, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._scintillaMainHandle, m, w, l);
}
static void logf(const char *fmt, ...) {
    if (!g_log) return;
    va_list a; va_start(a, fmt); vfprintf(g_log, fmt, a); va_end(a);
    fputc('\n', g_log); fflush(g_log);
}
static void check(bool ok, const char *what) {
    (ok ? g_pass : g_fail)++;
    logf("[%s] %s", ok ? "PASS" : "FAIL", what);
}
static void next(int s, double d) { g_pending = s; g_due = CFAbsoluteTimeGetCurrent() + d; }
static void finish() {
    logf("RESULT: %s (%d pass, %d fail)", g_fail ? "FAILURES" : "ALL PASS", g_pass, g_fail);
    if (g_log) fclose(g_log);
    g_log = nullptr;
    char p[256]; snprintf(p, sizeof(p), "%s/trl-probe-done", kDir);
    FILE *f = fopen(p, "w"); if (f) fclose(f);
    [g_pump invalidate]; g_pump = nil;
}

static bool invokeMenu(const char *plugin, const char *item) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if (![top.submenu.title isEqualToString:@"Plugins"]) continue;
        for (NSMenuItem *p in top.submenu.itemArray) {
            if (![p.title isEqualToString:@(plugin)]) continue;
            NSMenu *sub = p.submenu;
            for (NSInteger i = 0; i < (NSInteger)sub.itemArray.count; ++i)
                if ([sub.itemArray[(NSUInteger)i].title isEqualToString:@(item)]) {
                    [sub performActionForItemAtIndex:i];
                    return true;
                }
        }
    }
    return false;
}
static bool menuItemExists(const char *plugin, const char *item) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if (![top.submenu.title isEqualToString:@"Plugins"]) continue;
        for (NSMenuItem *p in top.submenu.itemArray) {
            if (![p.title isEqualToString:@(plugin)]) continue;
            for (NSMenuItem *c in p.submenu.itemArray)
                if ([c.title isEqualToString:@(item)]) return true;
        }
    }
    return false;
}

static WKWebView *findWebView(NSView *v) {
    if ([v isKindOfClass:WKWebView.class]) return (WKWebView *)v;
    for (NSView *sub in v.subviews) {
        WKWebView *w = findWebView(sub);
        if (w) return w;
    }
    return nil;
}
static WKWebView *findWebViewInWindows(void) {
    for (NSWindow *w in NSApp.windows) {
        WKWebView *web = w.contentView ? findWebView(w.contentView) : nil;
        if (web) return web;
    }
    return nil;
}

/// Byte offset of 1-based trace line n in kTrace.
static long traceLineStart(int line) {
    long at = 0;
    const char *p = kTrace;
    for (int i = 1; i < line; i++) {
        const char *nl = strchr(p + at, '\n');
        if (!nl) break;
        at = nl - p + 1;
    }
    return at;
}

static void step(int s) {
    switch (s) {
    case 0: {
        check(menuItemExists("TroiaLens", "TroiaLens paneli"), "menu 'TroiaLens paneli' present");
        check(menuItemExists("TroiaLens", "Aktif dosyayı analiz et"), "menu 'Aktif dosyayı analiz et' present");
        check(menuItemExists("TroiaLens", "Sözdizimi renkleri"), "menu 'Sözdizimi renkleri' present");
        check(menuItemExists("TroiaLens", "Hakkında"), "menu 'Hakkında' present");
        snprintf(g_fixture, sizeof(g_fixture), "%s/fixture.trace", kDir);
        FILE *f = fopen(g_fixture, "w");
        if (f) { fwrite(kTrace, 1, strlen(kTrace), f); fclose(f); }
        check(npp(NPPM_DOOPEN, 0, (intptr_t)g_fixture) != 0, "DOOPEN fixture.trace");
        next(1, 4.0);   // panel auto-open + page load
        break;
    }
    case 1: {
        g_web = findWebViewInWindows();
        check(g_web != nil, "panel auto-opened with a WKWebView");
        check(g_web && [g_web.URL.absoluteString containsString:@"127.0.0.1"],
              "page served from the loopback origin");
        // Editor syntax colouring: find the plugin's text-fore indicator and
        // read a value inside "TROIA CODE EXECUTION TRACE" (coloured span 0-26)
        for (int i = 8; i <= 30; i++) {
            if (sci(SCI_INDICGETSTYLE, (uintptr_t)i) == INDIC_TEXTFORE &&
                (sci(SCI_INDICGETFLAGS, (uintptr_t)i) & SC_INDICFLAG_VALUEFORE)) {
                g_indColor = i;
                break;
            }
        }
        check(g_indColor >= 0, "text-fore colour indicator defined on the editor");
        check(g_indColor >= 0 && sci(SCI_INDICATORVALUEAT, (uintptr_t)g_indColor, 2) != 0,
              "header line carries a colour value");
        next(2, 6.0);   // web app mount (module worker etc.)
        break;
    }
    case 2: {
        if (!g_web) { check(false, "web app mounted (no webview)"); next(4, 0.5); break; }
        [g_web evaluateJavaScript:
            @"(document.getElementById('root')&&document.getElementById('root').children.length>0)"
            @"?'mounted':'empty'"
            completionHandler:^(id result, NSError *err) {
            check([result isKindOfClass:NSString.class] && [result isEqualToString:@"mounted"],
                  "web app mounted into #root");
            // Bridge round-trip: a synthetic page message must move the caret
            [g_web evaluateJavaScript:
                @"window.chrome.webview.postMessage({type:'gotoLine',line:3,focus:false});'sent'"
                completionHandler:^(id r2, NSError *e2) {
                check([r2 isEqualToString:@"sent"], "chrome.webview shim accepted postMessage");
            }];
        }];
        next(3, 2.0);
        break;
    }
    case 3: {
        long want = traceLineStart(3);
        long caret = (long)sci(SCI_GETCURRENTPOS);
        char line[128];
        snprintf(line, sizeof(line),
                 "synthetic gotoLine moved the caret to trace line 3 (want %ld, got %ld)",
                 want, caret);
        check(caret == want, line);
        check(invokeMenu("TroiaLens", "TroiaLens paneli"), "menu toggle (hide panel) invoked");
        next(4, 1.5);
        break;
    }
    case 4: {
        WKWebView *web = findWebViewInWindows();
        check(web == nil, "panel hidden after toggle");
        sci(SCI_SETSAVEPOINT);
        npp(NPPM_MENUCOMMAND, 0, IDM_FILE_CLOSE);
        next(5, 1.0);
        break;
    }
    case 5:
        finish();
        break;
    }
}

static void pump() {
    if (g_inPump) return;
    g_inPump = true;
    if (g_pending >= 0 && CFAbsoluteTimeGetCurrent() >= g_due) {
        int s = g_pending; g_pending = -1; step(s);
    }
    g_inPump = false;
}

extern "C" {
NPP_EXPORT void setInfo(struct NppData d) { g_npp = d; }
NPP_EXPORT const char *getName() { return "TrlProbe"; }
static void noop() {}
NPP_EXPORT FuncItem *getFuncsArray(int *n) {
    strncpy(g_item[0]._itemName, "TrlProbe (no-op)", sizeof(g_item[0]._itemName) - 1);
    g_item[0]._pFunc = &noop;
    *n = 1;
    return g_item;
}
NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n || n->nmhdr.code != NPPN_READY) return;
    mkdir("/tmp/claude-502", 0755); mkdir(kDir, 0755);
    char p[256]; snprintf(p, sizeof(p), "%s/trl-probe.log", kDir);
    g_log = fopen(p, "w");
    logf("TrlProbe start");
    g_pump = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *) { pump(); }];
    [NSRunLoop.mainRunLoop addTimer:g_pump forMode:NSRunLoopCommonModes];
    next(0, 3.0);   // menu built after READY
}
NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }
NPP_EXPORT int isUnicode() { return 1; }
}
