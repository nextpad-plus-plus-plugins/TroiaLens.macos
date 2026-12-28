// TroiaLens — Canias ERP Troia trace analyzer, native macOS port of
// https://github.com/ufukt51/TroiaLensPlugin (MIT). Port of Plugin.cs +
// SyntaxColors.cs; the analysis UI is the upstream React app (resources/web)
// hosted in a WKWebView (PanelController.mm).
//
// Deliberate divergences from Windows, all plugin-side:
//  - NPPM_GETCURRENTDOCINDEX is never used (upstream bug on this host): each
//    view's current buffer is tracked from NPPN_BUFFERACTIVATED instead.
//  - The parent-view submenu is flat checkable items (no HMENU on macOS).
//  - The self-updater is dropped (the plugin catalog handles updates), and the
//    Shortcuts window is informational (no Shortcut Mapper here).
//  - Styles are re-applied per editor on every buffer activation: this host
//    has one Scintilla view per tab, not two global views.

#import <Cocoa/Cocoa.h>
#include "Scintilla.h"
#include "NppPluginInterfaceMac.h"

#import "PanelController.h"
#import "Settings.h"
#import "ShortcutsWindow.h"
#include "Ranges.h"
#include "Syntax.h"
#include "SyntaxPainter.h"

#include <dlfcn.h>
#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <vector>

static NSString *const kName = @"TroiaLens";
static NSString *const kVersion = @"1.0.0";

static NppData g_npp;

static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._nppHandle, msg, w, l);
}
static intptr_t sci(NppHandle h, uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(h, msg, w, l);
}

// ── Error guard (C# Safe / SafeSyntax) ───────────────────────────────────────

static void ShowError(NSString *title, NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = title;
        a.informativeText = text;
        [a runModal];
    });
}

static void Safe(void (^block)(void)) {
    @try {
        try {
            block();
        } catch (const std::exception &e) {
            ShowError(@"TroiaLens hata", @(e.what()));
        }
    } @catch (NSException *ex) {
        ShowError(@"TroiaLens hata", ex.description);
    }
}

// ── State (port of the C# statics) ───────────────────────────────────────────

static TLSettings *g_settings;
static NSString *g_configDir;
static TLPanelController *g_panel;
static intptr_t g_panelHandle;
static bool g_ready, g_panelVisible, g_autoOpened;

// Trace buffers where the user closed the automatically opened panel
static std::set<uintptr_t> g_dismissed;

// Document shown in the panel. Line starts map trace lines ("\r?\n" separated,
// as the parser counts them) to editor byte positions.
static uintptr_t g_docBuffer;
static NSString *g_docPath, *g_docName;
static long long g_docLength = -1;
static int g_docGen;
static std::shared_ptr<std::vector<long long>> g_lineStarts;   // null = none

// Edits to each open document, counted (page keeps analyses per version).
static std::map<uintptr_t, int> g_generations;
struct RecentStarts {
    uintptr_t buffer;
    int gen;
    std::shared_ptr<std::vector<long long>> starts;
};
static std::vector<RecentStarts> g_recentLineStarts;
static const int kRecentLineStartsKept = 4;

static int g_caretLine = -1;

// Editor marks for the selected tree row
static int g_markSpan = -1, g_markRow, g_markBar, g_indWord, g_indPick;
static NSString *g_pickedWord;
static int g_marksDark = -1;   // -1 unset, else 0/1
static NSString *g_markedSpan;
static long long g_spanFirst = -1, g_spanLast = -1, g_drawnFirst = -1, g_drawnLast = -1;
static NSString *g_spanWord;
static const long long kSpanWhole = 50000;
static const long long kSpanReach = 5000;
static const int kAmber = 0x0B9EF5;        // #F59E0B as Scintilla BGR
static const int kLightYellow = 0x9DF5FF;  // #FFF59D
static const int kTeal = 0xA9BB27;         // #27BBA9
static const int kFuchsia = 0xEF46D9;      // #D946EF

// Menu item indices
static int g_cmdPanel, g_cmdAutoOpen, g_cmdTabSwitch, g_cmdSlideOver, g_cmdRowHighlight,
    g_cmdSyntax;
static int g_cmdParentView[4];
// Names match PARENT_VIEWS in the page's CallTree.tsx
static NSArray<NSArray<NSString *> *> *ParentViewChoices(void) {
    return @[
        @[ @"off", @"Kapalı" ], @[ @"sticky", @"Yapışkan başlıklar" ],
        @[ @"guides", @"Tıklanır kılavuz çizgileri" ], @[ @"jump", @"Üste git, geri dön" ],
    ];
}

// Per-view (main, second) current buffer, tracked from NPPN_BUFFERACTIVATED.
// Replaces NPPM_GETCURRENTDOCINDEX (not dispatched on this host; the literal
// Windows port would mix colour state up between tabs).
static uintptr_t g_viewBuffer[2];

// ── Notepad++ helpers ────────────────────────────────────────────────────────

static NppHandle ViewHandle(int view) {
    return view == 1 ? g_npp._scintillaSecondHandle : g_npp._scintillaMainHandle;
}
static int ViewOf(NppHandle h) { return h == g_npp._scintillaSecondHandle ? 1 : 0; }

static NppHandle CurrentScintilla(void) {
    int which = 0;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    return ViewHandle(which);
}
static uintptr_t CurrentBufferId(void) { return (uintptr_t)npp(NPPM_GETCURRENTBUFFERID); }

static NSString *CurrentPath(void) {
    char buf[4096] = {0};
    npp(NPPM_GETFULLCURRENTPATH, sizeof(buf), (intptr_t)buf);
    return @(buf);
}

static NSString *BufferPath(uintptr_t buffer) {
    char buf[4096] = {0};
    if (npp(NPPM_GETFULLPATHFROMBUFFERID, buffer, (intptr_t)buf) <= 0) return @"";
    return @(buf);
}

static uintptr_t ViewBuffer(int view) { return g_viewBuffer[view & 1]; }

static bool IsDarkMode(void) { return npp(NPPM_ISDARKMODEENABLED) != 0; }

static std::vector<FuncItem> g_items;
static void SetCheck(int index, bool on) {
    npp(NPPM_SETMENUITEMCHECK, (uintptr_t)g_items[(size_t)index]._cmdID, on ? 1 : 0);
}

/// Reserves marker / indicator ids no other plugin uses; a host without the
/// message gets fixed fallbacks (Windows parity).
static int Allocate(uint32_t msg, int count, int fallback) {
    int start = 0;
    return npp(msg, (uintptr_t)count, (intptr_t)&start) != 0 ? start : fallback;
}

static NSString *PluginDir(void) {
    Dl_info info = {};
    if (dladdr((const void *)&ViewHandle, &info) && info.dli_fname)
        return @(info.dli_fname).stringByDeletingLastPathComponent;
    return @"";
}

// ── Syntax colouring state (SyntaxColors.cs) ─────────────────────────────────

static int g_indColor = -1, g_indWarn, g_markBand;
static int g_syntaxDark = -1;   // -1 none yet
static int g_syntaxBgr[tl::kPaletteSize];
static int g_syntaxGeneration;
static bool g_syntaxBroken;
static const long kSyntaxReach = 100;

struct SyntaxDoc {
    bool trace = false;
    int generation = -1;   // -1: carries no colours
    long long length = -1;
    std::vector<tl::LineRange> painted;
};
static std::map<uintptr_t, SyntaxDoc> g_syntaxDocs;
static uintptr_t g_syntaxBuffer[2];
static long g_syntaxEdited[2] = {-1, -1};

static void SafeSyntax(void (^block)(void)) {
    if (g_syntaxBroken) return;
    @try {
        try {
            block();
        } catch (const std::exception &e) {
            g_syntaxBroken = true;
            ShowError(@"TroiaLens hata",
                      [@"Sözdizimi renkleri bu oturumda durduruldu.\n\n"
                          stringByAppendingString:@(e.what())]);
        }
    } @catch (NSException *ex) {
        g_syntaxBroken = true;
        ShowError(@"TroiaLens hata",
                  [@"Sözdizimi renkleri bu oturumda durduruldu.\n\n"
                      stringByAppendingString:ex.description]);
    }
}

// ── Trace detection ──────────────────────────────────────────────────────────

static const uint8_t kTraceHeader[] = "TROIA CODE EXECUTION TRACE";
static const uint8_t kScopeOpen[] = {0xE2, 0x96, 0x8E};   // "▎" in UTF-8

static bool StartsWith(const uint8_t *b, long n, long at, const uint8_t *prefix, long plen) {
    if (n - at < plen) return false;
    return memcmp(b + at, prefix, (size_t)plen) == 0;
}

static bool LooksLikeTrace(const uint8_t *b, long n, bool utf8) {
    long start = n >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
    if (StartsWith(b, n, start, kTraceHeader, (long)sizeof(kTraceHeader) - 1)) return true;
    if (!utf8) return false;
    long limit = std::min(n, (long)(1 << 20)) - (long)sizeof(kScopeOpen);
    for (long i = 0; i <= limit; i++)
        if (b[i] == kScopeOpen[0] && b[i + 1] == kScopeOpen[1] && b[i + 2] == kScopeOpen[2])
            return true;
    return false;
}

/// Active document has a trace extension, or its beginning looks like a trace
/// (Canias also saves traces as .txt). Reads only the first 64 KB.
static bool IsTraceDocumentIn(NppHandle h, NSString *path) {
    if ([g_settings isTraceExtension:path]) return true;
    long length = (long)std::min<long long>(sci(h, SCI_GETLENGTH), 1 << 16);
    if (length <= 0) return false;
    const uint8_t *p = (const uint8_t *)sci(h, SCI_GETRANGEPOINTER, 0, length);
    if (!p) return false;
    return LooksLikeTrace(p, length, sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8);
}
static bool IsTraceDocument(void) { return IsTraceDocumentIn(CurrentScintilla(), CurrentPath()); }

// ── Temp copies and exports ──────────────────────────────────────────────────

static NSString *TempRoot(void) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:kName];
}

/// Removes exported CSV and Excel files older than a day.
static void CleanExports(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:TempRoot() error:NULL]) {
        NSString *ext = name.pathExtension.lowercaseString;
        if (![ext isEqualToString:@"csv"] && ![ext isEqualToString:@"xlsx"]) continue;
        NSString *file = [TempRoot() stringByAppendingPathComponent:name];
        NSDate *mod = [fm attributesOfItemAtPath:file error:NULL].fileModificationDate;
        if (mod && -mod.timeIntervalSinceNow > 24 * 3600) [fm removeItemAtPath:file error:NULL];
    }
}

/// Removes copies left behind by an earlier session.
static void CleanTemp(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:TempRoot() isDirectory:&isDir] || !isDir) return;
    for (NSString *name in [fm contentsOfDirectoryAtPath:TempRoot() error:NULL]) {
        NSString *dir = [TempRoot() stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
        NSDate *mod = [fm attributesOfItemAtPath:dir error:NULL].fileModificationDate;
        // Another Nextpad++ instance may still be showing a recent one
        if (mod && -mod.timeIntervalSinceNow > 12 * 3600) [fm removeItemAtPath:dir error:NULL];
    }
    CleanExports();
}

static NSString *SanitizeFileName(NSString *name) {
    NSMutableString *s = [name mutableCopy] ?: [NSMutableString string];
    [s replaceOccurrencesOfString:@"/" withString:@"_" options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@":" withString:@"_" options:0 range:NSMakeRange(0, s.length)];
    return s;
}

/// Writes the document as UTF-8 to a folder of its own under the temp root,
/// piece by piece. (This host's Scintilla is always UTF-8; the non-UTF-8
/// fallback converts from windows-1254, the Windows plugin's ANSI code page.)
static NSString *WriteCopy(const uint8_t *text, long long length, bool utf8, NSString *name) {
    NSString *dir = [TempRoot() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    NSString *clean = SanitizeFileName(name);
    NSString *file = [dir stringByAppendingPathComponent:clean.length ? clean : @"trace.txt"];

    if (!utf8) {
        NSData *raw = [NSData dataWithBytes:text length:(NSUInteger)length];
        NSStringEncoding enc = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingWindowsLatin5);
        NSString *s = [[NSString alloc] initWithData:raw encoding:enc]
                          ?: [[NSString alloc] initWithData:raw encoding:NSISOLatin1StringEncoding];
        [s writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        return file;
    }
    NSOutputStream *out = [NSOutputStream outputStreamToFileAtPath:file append:NO];
    [out open];
    const long long chunk = 4ll << 20;
    for (long long at = 0; at < length; at += chunk) {
        NSInteger n = (NSInteger)std::min(chunk, length - at);
        if ([out write:text + at maxLength:(NSUInteger)n] != n) break;
    }
    [out close];
    return file;
}

/// Writes a page export under the temp root and reveals it in Finder.
static void SaveExport(NSString *name, NSString *fallback, BOOL (^write)(NSString *file)) {
    Safe(^{
        [NSFileManager.defaultManager createDirectoryAtPath:TempRoot()
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:NULL];
        CleanExports();
        NSString *clean = SanitizeFileName(name);
        if (clean.length == 0) clean = fallback;
        NSString *stem = clean.stringByDeletingPathExtension;
        NSString *ext = clean.pathExtension;
        NSString *file = [TempRoot() stringByAppendingPathComponent:clean];
        for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:file]; n++)
            file = [TempRoot() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@ (%d).%@", stem, n, ext]];
        if (write(file))
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:
                @[ [NSURL fileURLWithPath:file] ]];
    });
}

// ── Forward declarations ─────────────────────────────────────────────────────

static void Analyze(bool force);
static void HidePanel(void);
static void ShowPanel(void);
static void DrawSpan(NppHandle h);
static void DefineMarks(void);
static void DefineMarkStyles(void);
static void ClearMarksIn(NppHandle h);
static void ClearPick(NppHandle h);
static void PaintSyntax(NppHandle h, int view);
static void PaintSyntaxViews(void);
static void SyntaxActivated(uintptr_t buffer, bool isTrace);
static void SyntaxThemeChanged(void);
static void ClearSyntaxViews(void);
static void SyntaxClosed(uintptr_t buffer);

// ── Line starts / trace lines ────────────────────────────────────────────────

static int Generation(uintptr_t buffer) {
    auto it = g_generations.find(buffer);
    return it == g_generations.end() ? 0 : it->second;
}

/// Start of every "\n" separated line.
static std::shared_ptr<std::vector<long long>> LineStarts(const uint8_t *text, long long length) {
    auto starts = std::make_shared<std::vector<long long>>();
    starts->push_back(0);
    const uint8_t *p = text;
    const uint8_t *end = text + length;
    while (p < end) {
        const uint8_t *nl = (const uint8_t *)memchr(p, '\n', (size_t)(end - p));
        if (!nl) break;
        starts->push_back((long long)(nl - text) + 1);
        p = nl + 1;
    }
    return starts;
}

static std::shared_ptr<std::vector<long long>> LineStartsOf(uintptr_t buffer, int gen,
                                                            const uint8_t *text,
                                                            long long length) {
    auto it = std::find_if(g_recentLineStarts.begin(), g_recentLineStarts.end(),
                           [&](const RecentStarts &r) { return r.buffer == buffer; });
    std::shared_ptr<std::vector<long long>> starts =
        it != g_recentLineStarts.end() && it->gen == gen ? it->starts
                                                         : LineStarts(text, length);
    if (it != g_recentLineStarts.end()) g_recentLineStarts.erase(it);
    g_recentLineStarts.push_back({buffer, gen, starts});
    if ((int)g_recentLineStarts.size() > kRecentLineStartsKept)
        g_recentLineStarts.erase(g_recentLineStarts.begin());
    return starts;
}

/// Editor position of a 1-based trace line.
static long long TracePos(NppHandle h, int line) {
    long long count = (long long)g_lineStarts->size();
    long long index = std::max(0ll, std::min(count - 1, (long long)line - 1));
    return std::min((*g_lineStarts)[(size_t)index], (long long)sci(h, SCI_GETLENGTH));
}

static long long DocLine(NppHandle h, int traceLine) {
    return sci(h, SCI_LINEFROMPOSITION, (uintptr_t)TracePos(h, traceLine));
}

/// Last editor line of a 1-based trace line (a trace line spans several when
/// it holds bare CRs).
static long long DocLineEnd(NppHandle h, int traceLine) {
    long long length = sci(h, SCI_GETLENGTH);
    long long count = (long long)g_lineStarts->size();
    long long end = traceLine >= 1 && traceLine < count ? (*g_lineStarts)[(size_t)traceLine] - 1
                                                        : length;
    return sci(h, SCI_LINEFROMPOSITION, (uintptr_t)std::max(0ll, std::min(end, length)));
}

/// 1-based trace line containing an editor position.
static int TraceLineAt(long long pos) {
    const auto &v = *g_lineStarts;
    auto it = std::upper_bound(v.begin(), v.end(), pos);
    return (int)(it - v.begin());
}

// ── Marks (selected tree row, double-clicked word) ───────────────────────────

static NSString *TLTextRange(NppHandle h, long long start, long long end) {
    long long len = end - start;
    const uint8_t *p = (const uint8_t *)sci(h, SCI_GETRANGEPOINTER, (uintptr_t)start, (intptr_t)len);
    if (!p) return @"";
    bool utf8 = sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8;
    NSData *data = [NSData dataWithBytes:p length:(NSUInteger)len];
    return [[NSString alloc] initWithData:data
                                 encoding:utf8 ? NSUTF8StringEncoding : NSISOLatin1StringEncoding]
               ?: @"";
}

static void DefineBox(NppHandle h, int indicator, int color, int alpha) {
    sci(h, SCI_INDICSETSTYLE, (uintptr_t)indicator, INDIC_ROUNDBOX);
    sci(h, SCI_INDICSETFORE, (uintptr_t)indicator, color);
    sci(h, SCI_INDICSETALPHA, (uintptr_t)indicator, alpha);
    sci(h, SCI_INDICSETOUTLINEALPHA, (uintptr_t)indicator, 220);
    sci(h, SCI_INDICSETUNDER, (uintptr_t)indicator, 1);
}

static void DefineBackground(NppHandle h, int marker, int color, int alpha, int layer) {
    sci(h, SCI_MARKERDEFINE, (uintptr_t)marker, SC_MARK_BACKGROUND);
    sci(h, SCI_MARKERSETBACK, (uintptr_t)marker, color);
    sci(h, SCI_MARKERSETALPHA, (uintptr_t)marker, alpha);
    sci(h, SCI_MARKERSETBACKTRANSLUCENT, (uintptr_t)marker, color | (alpha << 24));
    sci(h, SCI_MARKERSETLAYER, (uintptr_t)marker, layer);
}

/// Styles belong to each editor view, the marks themselves to the document.
/// Editors are per tab here, so this runs for both pane handles on every use
/// site that could meet a fresh editor.
static void DefineMarkStyles(void) {
    bool dark = IsDarkMode();
    g_marksDark = dark;
    NppHandle handles[2] = {g_npp._scintillaMainHandle, g_npp._scintillaSecondHandle};
    for (NppHandle h : handles) {
        if (g_settings.rowHighlight) {
            DefineBackground(h, g_markSpan, kAmber, 0x24, SC_LAYER_OVER_TEXT);
            // The selected row's whole block in light yellow, under the text so
            // it stays crisp; a dark theme gets a fainter tint
            DefineBackground(h, g_markRow, kLightYellow, dark ? 0x48 : 0xB4, SC_LAYER_UNDER_TEXT);
        } else {
            sci(h, SCI_MARKERDEFINE, (uintptr_t)g_markSpan, SC_MARK_EMPTY);
            sci(h, SCI_MARKERDEFINE, (uintptr_t)g_markRow, SC_MARK_EMPTY);
        }
        sci(h, SCI_MARKERDEFINE, (uintptr_t)g_markBar, SC_MARK_LEFTRECT);
        sci(h, SCI_MARKERSETBACK, (uintptr_t)g_markBar, kAmber);
        DefineBox(h, g_indWord, kTeal, 90);
        DefineBox(h, g_indPick, kFuchsia, dark ? 110 : 80);
    }
}

static void DefineMarks(void) {
    if (g_markSpan < 0) {
        g_markSpan = Allocate(NPPM_ALLOCATEMARKER, 3, 10);
        g_markRow = g_markSpan + 1;
        g_markBar = g_markSpan + 2;
        g_indWord = Allocate(NPPM_ALLOCATEINDICATOR, 2, 9);
        g_indPick = g_indWord + 1;
    }
    // Per-tab editors: redefine on every use, not only when the theme flips
    DefineMarkStyles();
}

/// Scintilla draws a background marker in the text only when some margin's
/// mask holds it, so all marks go to the symbol margin (1). The host may
/// reset the mask (and every tab has its own editor), so this runs before
/// every mark.
static void ShowMarksInText(NppHandle h) {
    int bits = (1 << g_markSpan) | (1 << g_markRow) | (1 << g_markBar);
    int mask = (int)sci(h, SCI_GETMARGINMASKN, 1);
    if ((mask & bits) != bits) sci(h, SCI_SETMARGINMASKN, 1, mask | bits);
}

static void ClearPick(NppHandle h) {
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indPick);
    sci(h, SCI_INDICATORCLEARRANGE, 0, sci(h, SCI_GETLENGTH));
    g_pickedWord = nil;
}

static void ClearMarksIn(NppHandle h) {
    sci(h, SCI_MARKERDELETEALL, (uintptr_t)g_markSpan);
    sci(h, SCI_MARKERDELETEALL, (uintptr_t)g_markRow);
    sci(h, SCI_MARKERDELETEALL, (uintptr_t)g_markBar);
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indWord);
    sci(h, SCI_INDICATORCLEARRANGE, 0, sci(h, SCI_GETLENGTH));
    g_markedSpan = nil;
    g_spanFirst = g_spanLast = g_drawnFirst = g_drawnLast = -1;
    g_spanWord = nil;
}

/// Removes the row marks (and with pick the double-clicked word's marks) from
/// the analysed document, if it is the active one.
static void ClearMarks(bool pick) {
    Safe(^{
        if (g_markSpan < 0 || !g_lineStarts || CurrentBufferId() != g_docBuffer) return;
        ClearMarksIn(CurrentScintilla());
        if (pick) ClearPick(CurrentScintilla());
    });
}

/// Fills an indicator over every match of word between start and end.
static void MarkAll(NppHandle h, int indicator, long long start, long long end,
                    NSString *word, int flags) {
    NSData *needle = [word dataUsingEncoding:
        sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8 ? NSUTF8StringEncoding : NSISOLatin1StringEncoding];
    if (!needle.length) return;
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)indicator);
    sci(h, SCI_SETSEARCHFLAGS, (uintptr_t)flags);
    for (int hits = 0; hits < 20000 && start < end; hits++) {
        sci(h, SCI_SETTARGETRANGE, (uintptr_t)start, (intptr_t)end);
        if (sci(h, SCI_SEARCHINTARGET, (uintptr_t)needle.length, (intptr_t)needle.bytes) < 0)
            break;
        long long s = sci(h, SCI_GETTARGETSTART);
        long long e = sci(h, SCI_GETTARGETEND);
        sci(h, SCI_INDICATORFILLRANGE, (uintptr_t)s, (intptr_t)(e - s));
        start = std::max(e, s + 1);
    }
}

/// Adds or deletes the span background and margin bar on editor lines first..last.
static void SetSpanLines(NppHandle h, long long first, long long last, uint32_t msg) {
    for (long long l = first; l <= last; l++) {
        sci(h, msg, (uintptr_t)l, g_markSpan);
        sci(h, msg, (uintptr_t)l, g_markBar);
    }
}

/// Marks the span's lines: all of a short span; of a long one the lines around
/// the view, redrawn whenever the view nears the edge of what is marked.
static void DrawSpan(NppHandle h) {
    if (g_spanFirst < 0) return;
    long long first = g_spanFirst, last = g_spanLast;
    if (last - first >= kSpanWhole) {
        // The span's line numbers no longer fit an edited document
        if ((long long)sci(h, SCI_GETLENGTH) != g_docLength) return;
        long long screen = sci(h, SCI_LINESONSCREEN);
        long long visible = sci(h, SCI_GETFIRSTVISIBLELINE);
        long long top = sci(h, SCI_DOCLINEFROMVISIBLE, (uintptr_t)visible);
        long long bottom = std::min(
            (long long)sci(h, SCI_DOCLINEFROMVISIBLE, (uintptr_t)(visible + screen)),
            top + screen);
        bool covered = g_drawnFirst >= 0 &&
            (g_drawnFirst == first || top - g_drawnFirst > kSpanReach / 2) &&
            (g_drawnLast == last || g_drawnLast - bottom > kSpanReach / 2);
        if (covered) return;
        first = std::max(first, top - kSpanReach);
        last = std::min(last, bottom + kSpanReach);
        // The view is away from the span; whatever is marked is off screen
        if (first > last) return;
    } else if (g_drawnFirst >= 0) {
        return;
    }

    ShowMarksInText(h);
    // Only the lines leaving and entering the window change
    bool overlap = g_drawnFirst >= 0 && g_drawnFirst <= last && first <= g_drawnLast;
    if (g_drawnFirst >= 0) {
        if (overlap) {
            SetSpanLines(h, g_drawnFirst, first - 1, SCI_MARKERDELETE);
            SetSpanLines(h, last + 1, g_drawnLast, SCI_MARKERDELETE);
        } else {
            SetSpanLines(h, g_drawnFirst, g_drawnLast, SCI_MARKERDELETE);
        }
        sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indWord);
        long long from = sci(h, SCI_POSITIONFROMLINE, (uintptr_t)g_drawnFirst);
        sci(h, SCI_INDICATORCLEARRANGE, (uintptr_t)from,
            (intptr_t)(sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)g_drawnLast) - from));
    }
    if (overlap) {
        SetSpanLines(h, first, g_drawnFirst - 1, SCI_MARKERADD);
        SetSpanLines(h, g_drawnLast + 1, last, SCI_MARKERADD);
    } else {
        SetSpanLines(h, first, last, SCI_MARKERADD);
    }
    if (g_spanWord.length)
        MarkAll(h, g_indWord, sci(h, SCI_POSITIONFROMLINE, (uintptr_t)first),
                sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)last), g_spanWord,
                SCFIND_WHOLEWORD | SCFIND_MATCHCASE);
    g_drawnFirst = first;
    g_drawnLast = last;
}

/// Marks a tree row in the analysed document: trace lines from..to (its
/// method, 0 = none) get a tinted background and a margin bar, line..lineEnd a
/// stronger tint, and whole-word matches of word inside the span a box.
static void Mark(int from, int to, int line, int lineEnd, NSString *word) {
    Safe(^{
        if (!g_lineStarts || CurrentBufferId() != g_docBuffer) return;
        NppHandle h = CurrentScintilla();
        DefineMarks();
        ShowMarksInText(h);

        NSString *span = [NSString stringWithFormat:@"%d:%d:%@", from, to, word ?: @""];
        if (![span isEqualToString:g_markedSpan]) {
            ClearMarksIn(h);
            if (from > 0 && to >= from) {
                g_spanFirst = DocLine(h, from);
                g_spanLast = DocLineEnd(h, to);
                g_spanWord = [word copy];
            }
            g_markedSpan = span;
        }
        DrawSpan(h);

        sci(h, SCI_MARKERDELETEALL, (uintptr_t)g_markRow);
        if (line > 0) {
            long long first = DocLine(h, line), last = DocLineEnd(h, std::max(line, lineEnd));
            for (long long l = first; l <= last && l - first < 1000; l++)
                sci(h, SCI_MARKERADD, (uintptr_t)l, g_markRow);
        }
    });
}

// ── Syntax colouring (SyntaxColors.cs) ───────────────────────────────────────

static int Bgr(int rgb) { return ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF); }

/// Reserves the ids once, refreshes the palette when the editor background
/// flips, and (per-tab editors) re-applies the styles to the given editor.
static void DefineSyntax(NppHandle h) {
    if (g_indColor < 0) {
        g_markBand = Allocate(NPPM_ALLOCATEMARKER, 1, 9);
        g_indColor = Allocate(NPPM_ALLOCATEINDICATOR, 2, 11);
        g_indWarn = g_indColor + 1;
    }
    int back = (int)sci(h, SCI_STYLEGETBACK, STYLE_DEFAULT);
    bool dark =
        (299 * (back & 0xFF) + 587 * ((back >> 8) & 0xFF) + 114 * ((back >> 16) & 0xFF)) / 1000 <
        128;
    if ((int)dark != g_syntaxDark) {
        g_syntaxDark = dark;
        // The colours are in the documents; every one is repainted when next coloured
        g_syntaxGeneration++;
        for (int i = 0; i < tl::kPaletteSize; i++) g_syntaxBgr[i] = Bgr(tl::Rgb(dark, i));
    }
    // Style application is per editor view — run it for this editor every time
    sci(h, SCI_INDICSETSTYLE, (uintptr_t)g_indColor, INDIC_TEXTFORE);
    sci(h, SCI_INDICSETFLAGS, (uintptr_t)g_indColor, SC_INDICFLAG_VALUEFORE);
    sci(h, SCI_INDICSETSTYLE, (uintptr_t)g_indWarn, INDIC_SQUIGGLE);
    sci(h, SCI_INDICSETFORE, (uintptr_t)g_indWarn, g_syntaxBgr[tl::kWarning]);
    // The band is the line's own background (base layer), so the selected
    // row's and its method's tints still draw over it
    sci(h, SCI_MARKERDEFINE, (uintptr_t)g_markBand, SC_MARK_BACKGROUND);
    sci(h, SCI_MARKERSETBACK, (uintptr_t)g_markBand, g_syntaxBgr[tl::kBand]);
    sci(h, SCI_MARKERSETALPHA, (uintptr_t)g_markBand, SC_ALPHA_NOALPHA);
    sci(h, SCI_MARKERSETLAYER, (uintptr_t)g_markBand, SC_LAYER_BASE);
}

/// Like ShowMarksInText for the error band.
static void ShowBandInText(NppHandle h) {
    int bit = 1 << g_markBand;
    int mask = (int)sci(h, SCI_GETMARGINMASKN, 1);
    if ((mask & bit) == 0) sci(h, SCI_SETMARGINMASKN, 1, mask | bit);
}

static void ClearSyntax(NppHandle h, SyntaxDoc &doc) {
    intptr_t length = sci(h, SCI_GETLENGTH);
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indColor);
    sci(h, SCI_INDICATORCLEARRANGE, 0, length);
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indWarn);
    sci(h, SCI_INDICATORCLEARRANGE, 0, length);
    sci(h, SCI_MARKERDELETEALL, (uintptr_t)g_markBand);
    doc.generation = -1;
    doc.painted.clear();
}

/// Document lines on screen and reach screen lines around it, as runs; folded
/// lines are left out.
static std::vector<tl::LineRange> VisibleLines(NppHandle h, long reach) {
    std::vector<tl::LineRange> runs;
    long long count = sci(h, SCI_GETLINECOUNT);
    long long top = sci(h, SCI_GETFIRSTVISIBLELINE);
    long long from = std::max(0ll, top - reach);
    long long to = top + sci(h, SCI_LINESONSCREEN) + reach;
    if (sci(h, SCI_GETALLLINESVISIBLE)) {
        long long a = sci(h, SCI_DOCLINEFROMVISIBLE, (uintptr_t)from);
        long long b = std::min((long long)sci(h, SCI_DOCLINEFROMVISIBLE, (uintptr_t)to), count - 1);
        if (a <= b) runs.push_back({(long)a, (long)b});
        return runs;
    }
    long long start = -1, previous = -1;
    for (long long v = from; v <= to; v++) {
        long long line = sci(h, SCI_DOCLINEFROMVISIBLE, (uintptr_t)v);
        if (line >= count) break;
        if (line == previous) continue;
        if (line != previous + 1 || start < 0) {
            if (start >= 0) runs.push_back({(long)start, (long)previous});
            start = line;
        }
        previous = line;
    }
    if (start >= 0) runs.push_back({(long)start, (long)previous});
    return runs;
}

static void PaintLine(NppHandle h, long long line, bool utf8) {
    // Deleting a line end merges the two lines' markers, so a line may carry
    // the band more than once, and MARKERDELETE takes away only one
    int band = 1 << g_markBand;
    while (((int)sci(h, SCI_MARKERGET, (uintptr_t)line) & band) != 0)
        sci(h, SCI_MARKERDELETE, (uintptr_t)line, g_markBand);
    long long start = sci(h, SCI_POSITIONFROMLINE, (uintptr_t)line);
    long long length = sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)line) - start;
    long n = (long)std::min<long long>(length, utf8 ? tl::kMaxLine * 3 : tl::kMaxLine);
    if (n <= 0) return;
    const uint8_t *bytes = (const uint8_t *)sci(h, SCI_GETRANGEPOINTER, (uintptr_t)start, n);
    if (!bytes) return;

    tl::LineDecode d;
    NSString *text;
    if (utf8) {
        text = tl::DecodeLineUtf8(bytes, (int)n, d);
    } else {
        // Single-byte fallback (never hit on this host's UTF-8 Scintilla)
        std::vector<unichar> chars((size_t)n);
        d.at.resize((size_t)n + 1);
        for (long i = 0; i < n; i++) {
            chars[(size_t)i] = bytes[i] < 0x80 ? bytes[i] : 0xFFFD;
            d.at[(size_t)i] = (int)i;
        }
        d.at[(size_t)n] = (int)n;
        text = [NSString stringWithCharacters:chars.data() length:chars.size()];
    }

    tl::Result r = tl::TokenizeLine(text);
    if (r.band) sci(h, SCI_MARKERADD, (uintptr_t)line, g_markBand);
    if (!r.color.empty()) {
        sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indColor);
        int value = 0;
        for (const tl::Span &s : r.color) {
            int v = SC_INDICVALUEBIT | g_syntaxBgr[(int)s.kind];
            if (v != value) sci(h, SCI_SETINDICATORVALUE, (uintptr_t)(value = v));
            sci(h, SCI_INDICATORFILLRANGE, (uintptr_t)(start + d.at[(size_t)s.start]),
                d.at[(size_t)s.end] - d.at[(size_t)s.start]);
        }
    }
    if (!r.deco.empty()) {
        sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indWarn);
        sci(h, SCI_SETINDICATORVALUE, 1);
        for (const tl::Span &s : r.deco)
            sci(h, SCI_INDICATORFILLRANGE, (uintptr_t)(start + d.at[(size_t)s.start]),
                d.at[(size_t)s.end] - d.at[(size_t)s.start]);
    }
}

/// Replaces the colours of document lines first..last.
static void PaintLines(NppHandle h, long long first, long long last, bool utf8) {
    long long start = sci(h, SCI_POSITIONFROMLINE, (uintptr_t)first);
    long long end = sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)last);
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indColor);
    sci(h, SCI_INDICATORCLEARRANGE, (uintptr_t)start, (intptr_t)(end - start));
    sci(h, SCI_SETINDICATORCURRENT, (uintptr_t)g_indWarn);
    sci(h, SCI_INDICATORCLEARRANGE, (uintptr_t)start, (intptr_t)(end - start));
    for (long long line = first; line <= last; line++) PaintLine(h, line, utf8);
    // Other fills (the host's, the marks above) keep the default value
    sci(h, SCI_SETINDICATORVALUE, 1);
}

/// Colours the lines on screen (and reach lines around them) of the view's
/// document that need it.
static void PaintSyntax(NppHandle h, int view) {
    uintptr_t buffer = ViewBuffer(view);
    if (!buffer) return;

    // Edits went to the document this view showed when they were made
    long edited = g_syntaxEdited[view];
    g_syntaxEdited[view] = -1;
    bool editedHere = edited >= 0 && g_syntaxBuffer[view] == buffer;
    if (edited >= 0) {
        auto it = g_syntaxDocs.find(g_syntaxBuffer[view]);
        if (it != g_syntaxDocs.end()) tl::Truncate(it->second.painted, edited);
    }
    g_syntaxBuffer[view] = buffer;

    auto ins = g_syntaxDocs.try_emplace(buffer);
    SyntaxDoc &doc = ins.first->second;
    if (ins.second) doc.trace = IsTraceDocumentIn(h, BufferPath(buffer));
    if (!doc.trace) return;

    DefineSyntax(h);
    long long length = sci(h, SCI_GETLENGTH);
    if (doc.generation != g_syntaxGeneration) {
        if (doc.generation >= 0) ClearSyntax(h, doc);
        doc.generation = g_syntaxGeneration;
    } else if (length != doc.length && !editedHere) {
        // Changed where no view of ours saw it (reloaded in the background)
        doc.painted.clear();
    }
    doc.length = length;

    ShowBandInText(h);
    bool utf8 = sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8;
    // Right after an edit only the screen, so typing stays quick
    for (const auto &[first, last] : VisibleLines(h, editedHere ? 0 : kSyntaxReach)) {
        for (const auto &[a, b] : tl::Missing(doc.painted, first, last))
            PaintLines(h, a, b, utf8);
        tl::Add(doc.painted, first, last);
    }
}

static void PaintSyntaxViews(void) {
    if (!g_ready) return;
    SafeSyntax(^{
        for (int view = 0; view < 2; view++)
            if (ViewBuffer(view)) PaintSyntax(ViewHandle(view), view);
    });
}

/// Removes the colours from the documents on screen; the others lose them
/// when they become active.
static void ClearSyntaxViews(void) {
    g_syntaxGeneration++;
    if (!g_ready || g_indColor < 0) return;
    SafeSyntax(^{
        for (int view = 0; view < 2; view++) {
            uintptr_t buffer = ViewBuffer(view);
            if (!buffer) continue;
            auto it = g_syntaxDocs.find(buffer);
            if (it != g_syntaxDocs.end() && it->second.generation >= 0)
                ClearSyntax(ViewHandle(view), it->second);
        }
    });
}

/// A document became active in the current view.
static void SyntaxActivated(uintptr_t buffer, bool isTrace) {
    SafeSyntax(^{
        NppHandle h = CurrentScintilla();
        SyntaxDoc &doc = g_syntaxDocs.try_emplace(buffer).first->second;
        doc.trace = isTrace;
        // Colours left from when it was a trace, or from before they were switched off
        if (doc.generation >= 0 && (!isTrace || !g_settings.syntaxColors)) ClearSyntax(h, doc);
        if (g_settings.syntaxColors) PaintSyntax(h, ViewOf(h));
    });
}

static void SyntaxClosed(uintptr_t buffer) { g_syntaxDocs.erase(buffer); }

/// Dark mode or the style configurator changed.
static void SyntaxThemeChanged(void) {
    if (!g_ready || !g_settings.syntaxColors || g_indColor < 0) return;
    g_syntaxDark = -1;
    PaintSyntaxViews();
}

/// SCN_UPDATEUI: colours what scrolled into view or changed.
static void OnSyntaxUpdate(NppHandle h, int updated) {
    if (!g_ready || !g_settings.syntaxColors || g_syntaxBroken) return;
    int view = ViewOf(h);
    // Caret and horizontal moves show no new lines. Our own marks also report
    // CONTENT; that pass finds everything done.
    if ((updated & (SC_UPDATE_CONTENT | SC_UPDATE_V_SCROLL)) == 0 && g_syntaxEdited[view] < 0)
        return;
    SafeSyntax(^{ PaintSyntax(h, view); });
}

/// SCN_MODIFIED: the next update redoes the colours from that line on.
static void OnSyntaxModified(NppHandle h, int type, long long position) {
    if ((type & (SC_MOD_INSERTTEXT | SC_MOD_DELETETEXT)) == 0) return;
    if (!g_ready || !g_settings.syntaxColors || g_syntaxBroken) return;
    SafeSyntax(^{
        int view = ViewOf(h);
        long line = (long)sci(h, SCI_LINEFROMPOSITION, (uintptr_t)position);
        if (g_syntaxEdited[view] < 0 || line < g_syntaxEdited[view]) g_syntaxEdited[view] = line;
    });
}

// ── Analysis / panel lifecycle ───────────────────────────────────────────────

/// The document is unmodified and its file has the editor's UTF-8 bytes (an
/// optional BOM aside), so the page can read the file from disk.
static bool IsSavedAsIs(NppHandle h, uintptr_t buffer, NSString *path, long long length) {
    if (path.length == 0) return false;
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) return false;
    if (sci(h, SCI_GETCODEPAGE) != SC_CP_UTF8) return false;
    if (sci(h, SCI_GETMODIFY) != 0) return false;
    // UniMode: 1 = UTF-8 with BOM, 4 = UTF-8 without, 5 = pure ASCII
    intptr_t encoding = npp(NPPM_GETBUFFERENCODING, buffer);
    if (encoding != 1 && encoding != 4 && encoding != 5) return false;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
    if (!attrs) return false;
    return (long long)attrs.fileSize == length + (encoding == 1 ? 3 : 0);
}

static void SendDocument(void) {
    NppHandle h = CurrentScintilla();
    const uint8_t *text = (const uint8_t *)sci(h, SCI_GETCHARACTERPOINTER);
    bool utf8 = sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8;
    if (IsSavedAsIs(h, g_docBuffer, g_docPath, g_docLength))
        [g_panel showTrace:g_docBuffer gen:g_docGen name:g_docName
                      path:g_docPath temporary:NO];
    else
        [g_panel showTrace:g_docBuffer gen:g_docGen name:g_docName
                      path:WriteCopy(text, g_docLength, utf8, g_docName) temporary:YES];
}

static void Analyze(bool force) {
    if (!g_panel) return;
    uintptr_t buffer = CurrentBufferId();
    NppHandle h = CurrentScintilla();
    long long length = sci(h, SCI_GETLENGTH);
    int gen = Generation(buffer);
    if (!force && buffer == g_docBuffer && gen == g_docGen && length == g_docLength) return;

    // The page starts over without a selection
    if (g_markSpan >= 0) {
        ClearMarksIn(h);
        ClearPick(h);
    }
    g_caretLine = -1;

    NSString *path = CurrentPath();
    NSString *name = path.length == 0 ? @"?" : path.lastPathComponent;
    if (name.length == 0) name = path;

    g_docBuffer = buffer;
    g_docPath = path;
    g_docName = name;
    g_docLength = length;
    g_docGen = gen;
    g_lineStarts = nullptr;

    // The document is never copied whole into memory. The character pointer
    // stays valid until the document changes, which cannot happen during this call.
    const uint8_t *text = (const uint8_t *)sci(h, SCI_GETCHARACTERPOINTER);
    bool utf8 = sci(h, SCI_GETCODEPAGE) == SC_CP_UTF8;
    long headLen = (long)std::min<long long>(length, 1 << 20);

    if (![g_settings isTraceExtension:path] &&
        !(text && LooksLikeTrace(text, headLen, utf8))) {
        [g_panel showNotTrace:buffer name:name];
        return;
    }

    g_lineStarts = LineStartsOf(buffer, gen, text, length);
    // The page may still hold this version's analysis
    if (force) SendDocument();
    else [g_panel showDocument:buffer gen:gen name:name];
}

/// Text was inserted or deleted in a view: its document is another version now.
static void OnTextModified(NppHandle h, int type) {
    if ((type & (SC_MOD_INSERTTEXT | SC_MOD_DELETETEXT)) == 0 || !g_ready) return;
    Safe(^{
        uintptr_t buffer = ViewBuffer(ViewOf(h));
        if (buffer) g_generations[buffer] = Generation(buffer) + 1;
    });
}

/// Brings the analysed document to the front.
static bool ActivateDoc(void) {
    if (!g_lineStarts || g_lineStarts->empty()) return false;
    if (CurrentBufferId() == g_docBuffer) return true;
    if (g_docPath.length == 0) return false;
    npp(NPPM_SWITCHTOFILE, 0, (intptr_t)g_docPath.UTF8String);
    return CurrentBufferId() == g_docBuffer;
}

/// Moves the editor to a 1-based trace line of the analysed document.
static void GotoLine(int line, bool focus) {
    Safe(^{
        if (!ActivateDoc()) return;
        NppHandle h = CurrentScintilla();
        long long pos = TracePos(h, line);
        long long docLine = sci(h, SCI_LINEFROMPOSITION, (uintptr_t)pos);
        // The caret move below must not come back to the page as a caret report
        g_caretLine = TraceLineAt(pos);
        sci(h, SCI_ENSUREVISIBLE, (uintptr_t)docLine);
        long long visible = sci(h, SCI_VISIBLEFROMDOCLINE, (uintptr_t)docLine);
        long long onScreen = sci(h, SCI_LINESONSCREEN);
        sci(h, SCI_SETFIRSTVISIBLELINE, (uintptr_t)std::max(0ll, visible - onScreen / 3));
        sci(h, SCI_GOTOPOS, (uintptr_t)pos);
        if (focus) {
            sci(h, SCI_GRABFOCUS);
            npp(NPPM_FOCUSEDITOR);   // 1.1.5+; harmless 0 on older hosts
        }
    });
}

/// Copies 1-based trace lines from..to of the analysed document to the clipboard.
static void CopyLines(int from, int to) {
    Safe(^{
        if (!ActivateDoc()) return;
        NppHandle h = CurrentScintilla();
        sci(h, SCI_COPYRANGE,
            (uintptr_t)sci(h, SCI_POSITIONFROMLINE, (uintptr_t)DocLine(h, from)),
            sci(h, SCI_GETLINEENDPOSITION, (uintptr_t)DocLineEnd(h, to)));
    });
}

/// Reports caret moves in the analysed document so the call tree can select
/// the matching row.
static void OnEditorUpdate(NppHandle h) {
    if (!g_panelVisible || !g_panel || !g_lineStarts) return;
    Safe(^{
        if (h != CurrentScintilla() || CurrentBufferId() != g_docBuffer) return;
        DrawSpan(h);
        int line = TraceLineAt(sci(h, SCI_GETCURRENTPOS));
        if (line == g_caretLine) return;
        g_caretLine = line;
        [g_panel postCaret:line];
    });
}

/// Double-clicking a word in the analysed document marks all its occurrences
/// (whole word, any case); the same word again or outside a word removes them.
static void OnDoubleClick(NppHandle h, long long pos) {
    if (!g_panelVisible || !g_lineStarts) return;
    Safe(^{
        if (h != CurrentScintilla() || CurrentBufferId() != g_docBuffer) return;
        DefineMarks();
        long long start = sci(h, SCI_WORDSTARTPOSITION, (uintptr_t)pos, 1);
        long long end = sci(h, SCI_WORDENDPOSITION, (uintptr_t)pos, 1);
        NSString *word = end > start && end - start <= 200 ? TLTextRange(h, start, end) : nil;
        NSString *previous = g_pickedWord;

        ClearPick(h);
        if (word.length == 0 ||
            (previous && [word compare:previous options:NSCaseInsensitiveSearch] == NSOrderedSame))
            return;
        g_pickedWord = word;
        MarkAll(h, g_indPick, 0, sci(h, SCI_GETLENGTH), word, SCFIND_WHOLEWORD);
    });
}

// ── Panel show/hide ──────────────────────────────────────────────────────────

@interface TLHostAdapter : NSObject <TLPanelHost>
@end

static TLHostAdapter *g_hostAdapter;

static void OnPanelClosedByHostUI(void);

static void ShowPanel(void) {
    if (!g_panel) {
        g_hostAdapter = [[TLHostAdapter alloc] init];
        NSString *webRoot = [PluginDir() stringByAppendingPathComponent:@"web"];
        g_panel = [[TLPanelController alloc] initWithWebRoot:webRoot
                                                        host:g_hostAdapter
                                                        dark:IsDarkMode()
                                                    devTools:g_settings.devTools
                                                   slideOver:g_settings.detailSlideOver
                                                rowHighlight:g_settings.rowHighlight
                                                  parentView:g_settings.parentView];
        g_panelHandle = npp(NPPM_DMM_REGISTERPANEL, (uintptr_t)g_panel.containerView,
                            (intptr_t)kName.UTF8String);
        if (g_panelHandle) {
            NppPanelInfo info = {kName.UTF8String, g_cmdPanel};
            npp(NPPM_DMM_SETPANELINFO, (uintptr_t)g_panelHandle, (intptr_t)&info);
        }
        [g_panel start];
    }
    [g_panel setExpectingDetach:YES];
    npp(NPPM_DMM_SHOWPANEL, (uintptr_t)g_panelHandle);
    dispatch_async(dispatch_get_main_queue(), ^{ [g_panel setExpectingDetach:NO]; });
    g_panelVisible = true;
    SetCheck(g_cmdPanel, true);
    if (g_ready) Analyze(false);
}

static void HidePanel(void) {
    ClearMarks(true);
    if (g_panel) {
        [g_panel setExpectingDetach:YES];
        npp(NPPM_DMM_HIDEPANEL, (uintptr_t)g_panelHandle);
        dispatch_async(dispatch_get_main_queue(), ^{ [g_panel setExpectingDetach:NO]; });
    }
    g_panelVisible = false;
    g_autoOpened = false;
    SetCheck(g_cmdPanel, false);
}

/// The user closed the panel through the host's own UI.
static void OnPanelClosedByHostUI(void) {
    if (!g_panelVisible) return;
    if (IsTraceDocument()) g_dismissed.insert(CurrentBufferId());
    ClearMarks(true);
    g_panelVisible = false;
    g_autoOpened = false;
    SetCheck(g_cmdPanel, false);
}

// ── Buffer activation ────────────────────────────────────────────────────────

static void OnBufferActivated(uintptr_t buffer) {
    int view = (int)npp(NPPM_GETCURRENTVIEW) & 1;
    g_viewBuffer[view] = buffer;

    bool isTrace = IsTraceDocument();
    SyntaxActivated(buffer, isTrace);
    // Mark styles live per editor view; a fresh tab's editor has none yet
    if (g_markSpan >= 0) DefineMarkStyles();

    if (isTrace && g_settings.autoOpen && !g_panelVisible && !g_dismissed.count(buffer)) {
        ShowPanel();
        g_autoOpened = true;
        return;
    }
    if (!isTrace && g_autoOpened && g_panelVisible) {
        HidePanel();
        return;
    }
    if (g_panelVisible && (isTrace || g_settings.analyzeOnTabSwitch)) Analyze(false);
}

// ── Menu commands ────────────────────────────────────────────────────────────

static void TogglePanel(void) {
    Safe(^{
        if (g_panelVisible) {
            if (IsTraceDocument()) g_dismissed.insert(CurrentBufferId());
            HidePanel();
        } else {
            g_dismissed.erase(CurrentBufferId());
            ShowPanel();
        }
        g_autoOpened = false;
    });
}

static void AnalyzeCommand(void) {
    Safe(^{
        g_dismissed.erase(CurrentBufferId());
        if (!g_panelVisible) {
            ShowPanel();
            g_autoOpened = false;
        }
        Analyze(true);
    });
}

static void ToggleAutoOpen(void) {
    Safe(^{
        g_settings.autoOpen = !g_settings.autoOpen;
        SetCheck(g_cmdAutoOpen, g_settings.autoOpen);
        [g_settings save];
    });
}

static void ToggleTabSwitch(void) {
    Safe(^{
        g_settings.analyzeOnTabSwitch = !g_settings.analyzeOnTabSwitch;
        SetCheck(g_cmdTabSwitch, g_settings.analyzeOnTabSwitch);
        [g_settings save];
    });
}

static void SetDetailSlideOver(bool on) {
    g_settings.detailSlideOver = on;
    SetCheck(g_cmdSlideOver, on);
    [g_settings save];
    [g_panel setDetailSlideOver:on];
}
static void ToggleSlideOver(void) { Safe(^{ SetDetailSlideOver(!g_settings.detailSlideOver); }); }

static void SetRowHighlight(bool on) {
    g_settings.rowHighlight = on;
    SetCheck(g_cmdRowHighlight, on);
    [g_settings save];
    [g_panel setRowHighlight:on];
    if (g_markSpan >= 0) DefineMarkStyles();
}
static void ToggleRowHighlight(void) { Safe(^{ SetRowHighlight(!g_settings.rowHighlight); }); }

static void CheckParentView(void) {
    NSArray *views = ParentViewChoices();
    for (NSUInteger i = 0; i < views.count; i++)
        SetCheck(g_cmdParentView[i], [views[i][0] isEqualToString:g_settings.parentView]);
}

static void SetParentView(NSString *view) {
    if (![TLSettings.parentViews containsObject:view]) return;
    g_settings.parentView = view;
    CheckParentView();
    [g_settings save];
    [g_panel setParentView:view];
}
static void ParentView0(void) { Safe(^{ SetParentView(@"off"); }); }
static void ParentView1(void) { Safe(^{ SetParentView(@"sticky"); }); }
static void ParentView2(void) { Safe(^{ SetParentView(@"guides"); }); }
static void ParentView3(void) { Safe(^{ SetParentView(@"jump"); }); }

static void ToggleSyntax(void) {
    Safe(^{
        g_settings.syntaxColors = !g_settings.syntaxColors;
        SetCheck(g_cmdSyntax, g_settings.syntaxColors);
        [g_settings save];
        if (g_settings.syntaxColors) PaintSyntaxViews();
        else ClearSyntaxViews();
    });
}

static NSString *ShortcutText(const ShortcutKey *key) {
    if (!key || !key->_key) return @"—";
    NSMutableString *s = [NSMutableString string];
    if (key->_isCtrl) [s appendString:@"⌃"];
    if (key->_isAlt) [s appendString:@"⌥"];
    if (key->_isShift) [s appendString:@"⇧"];
    if (key->_isCmd) [s appendString:@"⌘"];
    [s appendFormat:@"%c", key->_key];
    return s;
}

static void ShowShortcuts(void) {
    Safe(^{
        NSMutableArray *items = [NSMutableArray array];
        for (const FuncItem &item : g_items) {
            if (!item._pFunc) continue;
            [items addObject:@[ @(item._itemName), ShortcutText(item._pShKey) ]];
        }
        [TLShortcutsWindow showWithItems:items];
    });
}

static void OpenDevTools(void) {
    Safe(^{
        if (!g_panelVisible) ShowPanel();
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"Geliştirici araçları";
        a.informativeText = @"Panelde sağ tıklayın ve \"Öğeyi Denetle\" (Inspect Element) seçin. "
                            @"Web denetçisi için Safari'nin geliştirici menüsü etkin olmalıdır.";
        [a runModal];
    });
}

static void About(void) {
    Safe(^{
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = [NSString stringWithFormat:@"TroiaLens %@", kVersion];
        a.informativeText = [NSString stringWithFormat:
            @"Canias ERP Troia trace dosyalarını analiz eder.\n"
            @"Uzantılar: %@\n\nAyarlar: %@\n\n"
            @"macOS portu — özgün eklenti: ufukt51 (MIT)",
            [g_settings.extensions componentsJoinedByString:@", "], g_settings.filePath];
        [a runModal];
    });
}

// ── Panel host adapter ───────────────────────────────────────────────────────

@implementation TLHostAdapter
- (void)panelGotoLine:(int)line focus:(BOOL)focus { GotoLine(line, focus); }
- (void)panelMarkFrom:(int)from to:(int)to line:(int)line lineEnd:(int)lineEnd word:(NSString *)word {
    Mark(from, to, line, lineEnd, word);
}
- (void)panelCopyLinesFrom:(int)from to:(int)to { CopyLines(from, to); }
- (void)panelClearMarks { ClearMarks(false); }
- (void)panelReloadRequested { Safe(^{ Analyze(true); }); }
- (void)panelDocumentRequested:(uint64_t)doc gen:(int)gen {
    Safe(^{
        if (!g_panel || !g_lineStarts || (uintptr_t)doc != g_docBuffer || gen != g_docGen) return;
        if (CurrentBufferId() != (uintptr_t)doc || Generation((uintptr_t)doc) != gen) return;
        SendDocument();
    });
}
- (void)panelSetDetailSlideOver:(NSNumber *)on rowHighlight:(NSNumber *)tint parentView:(NSString *)view {
    Safe(^{
        if (on) SetDetailSlideOver(on.boolValue);
        if (tint) SetRowHighlight(tint.boolValue);
        if (view) SetParentView(view);
    });
}
- (void)panelSaveCsv:(NSString *)name text:(NSString *)text {
    SaveExport(name, @"dump.csv", ^BOOL(NSString *file) {
        // UTF-8 with BOM, so Excel reads Turkish letters
        NSMutableData *data = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:3];
        [data appendData:[text dataUsingEncoding:NSUTF8StringEncoding]];
        return [data writeToFile:file atomically:NO];
    });
}
- (void)panelSaveXlsx:(NSString *)name data:(NSString *)base64 {
    SaveExport(name, @"dump.xlsx", ^BOOL(NSString *file) {
        NSData *data = [[NSData alloc] initWithBase64EncodedString:base64
                                                           options:NSDataBase64DecodingIgnoreUnknownCharacters];
        return data && [data writeToFile:file atomically:NO];
    });
}
- (void)panelClosedByUser {
    // Debounce: a dock move detaches and reattaches within the same turn
    dispatch_async(dispatch_get_main_queue(), ^{
        if (g_panel && !g_panel.containerView.window) Safe(^{ OnPanelClosedByHostUI(); });
    });
}
@end

// ── Notifications ────────────────────────────────────────────────────────────

static void OnNotification(uint32_t code, uintptr_t id_) {
    Safe(^{
        switch (code) {
        case NPPN_READY:
            g_ready = true;
            g_viewBuffer[(int)npp(NPPM_GETCURRENTVIEW) & 1] = CurrentBufferId();
            CheckParentView();
            OnBufferActivated(CurrentBufferId());
            // The other view may show a trace as well
            PaintSyntaxViews();
            break;
        case NPPN_BUFFERACTIVATED:
            if (g_ready) OnBufferActivated(id_);
            break;
        case NPPN_FILESAVED:
            // Analysed anew if it was edited since
            if (g_ready && g_panelVisible && id_ == CurrentBufferId()) Analyze(false);
            break;
        case NPPN_DARKMODECHANGED:
            [g_panel applyTheme:IsDarkMode()];
            if (g_markSpan >= 0) DefineMarkStyles();
            SyntaxThemeChanged();
            break;
        case NPPN_WORDSTYLESUPDATED:
            SyntaxThemeChanged();
            break;
        case NPPN_FILECLOSED: {
            SyntaxClosed(id_);
            g_generations.erase(id_);
            g_recentLineStarts.erase(
                std::remove_if(g_recentLineStarts.begin(), g_recentLineStarts.end(),
                               [&](const RecentStarts &r) { return r.buffer == id_; }),
                g_recentLineStarts.end());
            [g_panel forget:id_];
            g_dismissed.erase(id_);
            for (int v = 0; v < 2; v++)
                if (g_viewBuffer[v] == id_) g_viewBuffer[v] = 0;
            // Closing the last tab opens a new empty document without
            // announcing it. No trace in front after a close: the panel closes
            // as well; it opens again on a trace when it opens automatically.
            if (g_ready && g_panelVisible) {
                if (IsTraceDocument()) OnBufferActivated(CurrentBufferId());
                else HidePanel();
            }
            break;
        }
        case NPPN_SHUTDOWN:
            // Not saving the settings here: menu changes are saved as they happen
            [g_panel setExpectingDetach:YES];
            [g_panel shutdown];
            if (g_panelHandle) npp(NPPM_DMM_UNREGISTERPANEL, (uintptr_t)g_panelHandle);
            break;
        }
    });
}

// ── Plugin exports ───────────────────────────────────────────────────────────

static ShortcutKey g_keys[16];
static int g_keyCount;

static int AddItem(const char *name, PFUNCPLUGINCMD fn, bool checked, char key) {
    FuncItem item = {};
    strlcpy(item._itemName, name, sizeof(item._itemName));
    item._pFunc = fn;
    item._init2Check = checked;
    if (key && g_keyCount < (int)(sizeof(g_keys) / sizeof(g_keys[0]))) {
        // Ctrl+Alt+Shift with a letter or digit: free on Notepad++ for Windows,
        // and off the host's Cmd-chord space here
        g_keys[g_keyCount] = {true, true, true, false, (UCHAR)key};
        item._pShKey = &g_keys[g_keyCount++];
    }
    g_items.push_back(item);
    return (int)g_items.size() - 1;
}

extern "C" {

NPP_EXPORT void setInfo(struct NppData nppData) {
    g_npp = nppData;

    char cfg[4096] = {0};
    npp(NPPM_GETPLUGINSCONFIGDIR, sizeof(cfg), (intptr_t)cfg);
    g_configDir = cfg[0]
        ? @(cfg)
        : [NSHomeDirectory() stringByAppendingPathComponent:
              @"Library/Application Support/Nextpad++/plugins/Config"];
    g_settings = [[TLSettings alloc] initWithConfigDir:g_configDir];
    [g_settings load];
    CleanTemp();

    g_cmdPanel = AddItem("TroiaLens paneli", TogglePanel, false, 'T');
    AddItem("Aktif dosyayı analiz et", AnalyzeCommand, false, 'Y');
    AddItem("-", nullptr, false, 0);
    g_cmdAutoOpen = AddItem("Trace dosyalarında paneli otomatik aç", ToggleAutoOpen,
                            g_settings.autoOpen, 'O');
    g_cmdTabSwitch = AddItem("Sekme değişince yeniden analiz et", ToggleTabSwitch,
                             g_settings.analyzeOnTabSwitch, 'E');
    g_cmdSlideOver = AddItem("Satır ayrıntısını sağda kayan panelde aç", ToggleSlideOver,
                             g_settings.detailSlideOver, 'D');
    g_cmdRowHighlight = AddItem("Seçili satırın kod bloğunu renklendir", ToggleRowHighlight,
                                g_settings.rowHighlight, 'V');
    NSArray *views = ParentViewChoices();
    PFUNCPLUGINCMD viewFns[4] = {ParentView0, ParentView1, ParentView2, ParentView3};
    for (NSUInteger i = 0; i < views.count; i++) {
        NSString *label = [NSString stringWithFormat:@"Üst öğe görünümü: %@", views[i][1]];
        g_cmdParentView[i] = AddItem(label.UTF8String, viewFns[i],
                                     [views[i][0] isEqualToString:g_settings.parentView],
                                     (char)('0' + i));
    }
    g_cmdSyntax = AddItem("Sözdizimi renkleri", ToggleSyntax, g_settings.syntaxColors, 'S');
    AddItem("-", nullptr, false, 0);
    AddItem("Klavye kısayolları…", ShowShortcuts, false, 0);
    // F12 belongs to the host; DevTools is opt-in through the ini
    if (g_settings.devTools) AddItem("Geliştirici araçları", OpenDevTools, false, 0);
    AddItem("Hakkında", About, false, 0);
}

NPP_EXPORT const char *getName(void) { return "TroiaLens"; }

NPP_EXPORT struct FuncItem *getFuncsArray(int *nbF) {
    *nbF = (int)g_items.size();
    return g_items.data();
}

NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n) return;
    NppHandle from = (NppHandle)n->nmhdr.hwndFrom;
    if (from == g_npp._nppHandle) {
        OnNotification(n->nmhdr.code, (uintptr_t)n->nmhdr.idFrom);
    } else if (from == g_npp._scintillaMainHandle || from == g_npp._scintillaSecondHandle) {
        switch (n->nmhdr.code) {
        case SCN_UPDATEUI:
            OnEditorUpdate(from);
            OnSyntaxUpdate(from, n->updated);
            break;
        case SCN_DOUBLECLICK:
            OnDoubleClick(from, n->position);
            break;
        case SCN_MODIFIED:
            OnTextModified(from, n->modificationType);
            OnSyntaxModified(from, n->modificationType, n->position);
            break;
        }
    }
}

NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }

NPP_EXPORT int isUnicode(void) { return 1; }

}  // extern "C"
