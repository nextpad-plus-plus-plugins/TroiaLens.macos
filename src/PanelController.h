// Dockable panel hosting the analysis UI (resources/web) in a WKWebView —
// port of the Windows PanelForm.cs (WebView2). The page runs unmodified: a
// user script shims window.chrome.webview onto WKScriptMessageHandler, and
// the app + trace bytes are served from one loopback origin (see HttpServer.h).
//
// Page → host: ready, gotoLine, mark, clearMarks, copyLines, reload, setPrefs,
// need, saveCsv, saveXlsx. Host → page: theme, prefs, show, loadUrl, notTrace,
// caret, forget.

#pragma once
#import <Cocoa/Cocoa.h>

@protocol TLPanelHost <NSObject>
- (void)panelGotoLine:(int)line focus:(BOOL)focus;
- (void)panelMarkFrom:(int)from to:(int)to line:(int)line lineEnd:(int)lineEnd word:(NSString *)word;
- (void)panelCopyLinesFrom:(int)from to:(int)to;
- (void)panelClearMarks;
- (void)panelReloadRequested;
- (void)panelDocumentRequested:(uint64_t)doc gen:(int)gen;
- (void)panelSetDetailSlideOver:(NSNumber *)on rowHighlight:(NSNumber *)tint parentView:(NSString *)view;
- (void)panelSaveCsv:(NSString *)name text:(NSString *)text;
- (void)panelSaveXlsx:(NSString *)name data:(NSString *)base64;
/// The panel's view left the window without the plugin asking (user closed it).
- (void)panelClosedByUser;
@end

@interface TLPanelController : NSObject

- (instancetype)initWithWebRoot:(NSString *)webRoot
                           host:(id<TLPanelHost>)host
                           dark:(BOOL)dark
                       devTools:(BOOL)devTools
                      slideOver:(BOOL)slideOver
                   rowHighlight:(BOOL)rowHighlight
                     parentView:(NSString *)parentView;

/// The view to register with NPPM_DMM_REGISTERPANEL.
@property(readonly, nonatomic) NSView *containerView;

/// Starts the loopback server and loads the page. NO on failure (the panel
/// then shows the error text instead).
- (BOOL)start;

/// The plugin is about to show/hide the panel itself; a detach right after is
/// not a user close.
- (void)setExpectingDetach:(BOOL)expecting;

- (void)showDocument:(uint64_t)doc gen:(int)gen name:(NSString *)name;
- (void)showTrace:(uint64_t)doc gen:(int)gen name:(NSString *)name
             path:(NSString *)path temporary:(BOOL)temporary;
- (void)showNotTrace:(uint64_t)doc name:(NSString *)name;
- (void)forget:(uint64_t)doc;
- (void)postCaret:(int)line;
- (void)applyTheme:(BOOL)dark;
- (void)setDetailSlideOver:(BOOL)on;
- (void)setRowHighlight:(BOOL)on;
- (void)setParentView:(NSString *)view;
- (void)shutdown;

@end
