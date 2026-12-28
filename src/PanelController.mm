#import "PanelController.h"
#import "HttpServer.h"
#import <WebKit/WebKit.h>

// Tailwind slate-950 / slate-50, the page background, so nothing flashes while it loads.
static NSColor *Background(BOOL dark) {
    return dark ? [NSColor colorWithSRGBRed:2 / 255.0 green:6 / 255.0 blue:23 / 255.0 alpha:1]
                : [NSColor colorWithSRGBRed:248 / 255.0 green:250 / 255.0 blue:252 / 255.0 alpha:1];
}

@class TLPanelController;

/// Container registered with the host; reports leaving the window (user close).
@interface TLPanelContainerView : NSView
@property(weak, nonatomic) TLPanelController *controller;
@end

/// Keeps WKUserContentController from retaining the controller (retain cycle).
@interface TLWeakScriptHandler : NSObject <WKScriptMessageHandler>
@property(weak, nonatomic) id<WKScriptMessageHandler> target;
@end
@implementation TLWeakScriptHandler
- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    [self.target userContentController:ucc didReceiveScriptMessage:message];
}
@end

@interface TLPanelController () <WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate>
- (void)containerLeftWindow;
@end

@implementation TLPanelContainerView
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) [self.controller containerLeftWindow];
}
@end

@implementation TLPanelController {
    __weak id<TLPanelHost> _host;
    TLHttpServer *_server;
    NSString *_webRoot;
    TLPanelContainerView *_container;
    WKWebView *_web;
    BOOL _dark, _devTools, _slideOver, _rowHighlight;
    NSString *_parentView;
    BOOL _pageReady;
    BOOL _expectingDetach;

    // Last document message; sent again whenever the page (re)loads.
    NSDictionary *_state;
    // Trace file the page streams in chunks: the saved document itself, or a
    // temporary copy (its folder is deleted when the panel moves on).
    NSString *_dataPath;
    BOOL _dataTemp;
}

- (instancetype)initWithWebRoot:(NSString *)webRoot
                           host:(id<TLPanelHost>)host
                           dark:(BOOL)dark
                       devTools:(BOOL)devTools
                      slideOver:(BOOL)slideOver
                   rowHighlight:(BOOL)rowHighlight
                     parentView:(NSString *)parentView {
    if ((self = [super init])) {
        _webRoot = [webRoot copy];
        _host = host;
        _dark = dark;
        _devTools = devTools;
        _slideOver = slideOver;
        _rowHighlight = rowHighlight;
        _parentView = [parentView copy];

        _container = [[TLPanelContainerView alloc] initWithFrame:NSMakeRect(0, 0, 420, 600)];
        _container.controller = self;
        _container.wantsLayer = YES;
        _container.layer.backgroundColor = Background(dark).CGColor;
    }
    return self;
}

- (NSView *)containerView { return _container; }

- (void)setExpectingDetach:(BOOL)expecting { _expectingDetach = expecting; }

- (void)containerLeftWindow {
    if (_expectingDetach) return;
    [_host panelClosedByUser];
}

- (BOOL)start {
    NSString *index = [_webRoot stringByAppendingPathComponent:@"index.html"];
    if (![NSFileManager.defaultManager fileExistsAtPath:index])
        return [self showFailure:[@"Arayüz dosyaları bulunamadı: " stringByAppendingString:_webRoot]], NO;

    _server = [[TLHttpServer alloc] init];
    if (![_server startWithWebRoot:_webRoot])
        return [self showFailure:@"TroiaLens paneli başlatılamadı: yerel sunucu açılamadı."], NO;

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    TLWeakScriptHandler *proxy = [[TLWeakScriptHandler alloc] init];
    proxy.target = self;
    [cfg.userContentController addScriptMessageHandler:proxy name:@"troiahost"];

    // window.chrome.webview shim: the page's bridge (src/lib/host.ts) runs
    // unmodified. Host → page goes through window.__troiaDeliver.
    NSString *shim =
        @"(function(){"
        @"const listeners=new Set();"
        @"window.chrome=window.chrome||{};"
        @"window.chrome.webview={"
        @"postMessage:function(m){window.webkit.messageHandlers.troiahost.postMessage(JSON.stringify(m));},"
        @"addEventListener:function(t,f){if(t==='message')listeners.add(f);},"
        @"removeEventListener:function(t,f){listeners.delete(f);}"
        @"};"
        @"window.__troiaDeliver=function(data){"
        @"for(const f of Array.from(listeners)){try{f({data:data});}catch(e){}}"
        @"};"
        @"})();";
    [cfg.userContentController addUserScript:[[WKUserScript alloc]
        initWithSource:shim
         injectionTime:WKUserScriptInjectionTimeAtDocumentStart
      forMainFrameOnly:YES]];

    _web = [[WKWebView alloc] initWithFrame:_container.bounds configuration:cfg];
    _web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    if (@available(macOS 13.3, *)) _web.inspectable = _devTools;
    @try {   // container's colour shows while loading; KVC key may vanish someday
        [_web setValue:@NO forKey:@"drawsBackground"];
    } @catch (NSException *ex) {
    }
    [_container addSubview:_web];

    NSString *url = [_server urlForPath:
        [NSString stringWithFormat:@"index.html?theme=%@", _dark ? @"dark" : @"light"]];
    [_web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    return YES;
}

- (void)showFailure:(NSString *)text {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.frame = NSInsetRect(_container.bounds, 12, 12);
    label.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    label.textColor = _dark ? NSColor.lightGrayColor : NSColor.blackColor;
    [_container addSubview:label];
}

// ── Host → page ──────────────────────────────────────────────────────────────

static NSString *DocKey(uint64_t doc) {
    return [NSString stringWithFormat:@"%llu", (unsigned long long)doc];
}

- (void)post:(NSDictionary *)msg {
    if (!_pageReady || !_web) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:msg options:0 error:NULL];
    if (!json) return;
    NSMutableString *text =
        [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] mutableCopy];
    // JSON is a valid JS literal except for these two separators
    [text replaceOccurrencesOfString:@" " withString:@"\\u2028"
                             options:0 range:NSMakeRange(0, text.length)];
    [text replaceOccurrencesOfString:@" " withString:@"\\u2029"
                             options:0 range:NSMakeRange(0, text.length)];
    NSString *js = [NSString stringWithFormat:@"window.__troiaDeliver(%@)", text];
    [_web evaluateJavaScript:js completionHandler:nil];
}

- (void)dropData {
    if (_dataTemp && _dataPath) {
        // Others may still hold it open; the plugin cleans old copies at start
        [NSFileManager.defaultManager
            removeItemAtPath:_dataPath.stringByDeletingLastPathComponent
                       error:NULL];
    }
    _dataPath = nil;
    _dataTemp = NO;
    [_server setDataPath:nil token:nil];
}

- (void)showDocument:(uint64_t)doc gen:(int)gen name:(NSString *)name {
    [self dropData];
    _state = @{ @"type" : @"show", @"name" : name ?: @"?", @"doc" : DocKey(doc), @"gen" : @(gen) };
    [self post:_state];
}

- (void)showTrace:(uint64_t)doc gen:(int)gen name:(NSString *)name
             path:(NSString *)path temporary:(BOOL)temporary {
    [self dropData];
    _dataPath = [path copy];
    _dataTemp = temporary;
    // A new token each time: the same file name may have new content
    NSString *dataToken = [NSString stringWithFormat:@"%08x%08x", arc4random(), arc4random()];
    [_server setDataPath:path token:dataToken];
    NSString *escaped = [path.lastPathComponent
        stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
    NSString *url = [_server urlForPath:
        [NSString stringWithFormat:@"data/%@?v=%@", escaped, dataToken]];
    _state = @{
        @"type" : @"loadUrl", @"name" : name ?: @"?", @"doc" : DocKey(doc),
        @"gen" : @(gen), @"url" : url,
    };
    [self post:_state];
}

- (void)showNotTrace:(uint64_t)doc name:(NSString *)name {
    [self dropData];
    _state = @{ @"type" : @"notTrace", @"name" : name ?: @"?", @"doc" : DocKey(doc) };
    [self post:_state];
}

- (void)forget:(uint64_t)doc {
    [self post:@{ @"type" : @"forget", @"doc" : DocKey(doc) }];
}

- (void)postCaret:(int)line {
    [self post:@{ @"type" : @"caret", @"line" : @(line) }];
}

- (NSDictionary *)themeMessage {
    return @{ @"type" : @"theme", @"dark" : @(_dark) };
}

- (NSDictionary *)prefsMessage {
    return @{
        @"type" : @"prefs", @"detailSlideOver" : @(_slideOver),
        @"rowHighlight" : @(_rowHighlight), @"parentView" : _parentView ?: @"sticky",
    };
}

- (void)applyTheme:(BOOL)dark {
    _dark = dark;
    _container.layer.backgroundColor = Background(dark).CGColor;
    [self post:[self themeMessage]];
}

- (void)setDetailSlideOver:(BOOL)on { _slideOver = on; [self post:[self prefsMessage]]; }
- (void)setRowHighlight:(BOOL)on { _rowHighlight = on; [self post:[self prefsMessage]]; }
- (void)setParentView:(NSString *)view { _parentView = [view copy]; [self post:[self prefsMessage]]; }

- (void)shutdown {
    [_web removeFromSuperview];
    _web = nil;
    [self dropData];
    [_server stop];
}

// ── Page → host ──────────────────────────────────────────────────────────────

static int IntOf(NSDictionary *msg, NSString *key) {
    id v = msg[key];
    return [v respondsToSelector:@selector(intValue)] ? [v intValue] : 0;
}

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.body isKindOfClass:NSString.class]) return;
    NSData *data = [(NSString *)message.body dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![msg isKindOfClass:NSDictionary.class]) return;
    NSString *type = [msg[@"type"] isKindOfClass:NSString.class] ? msg[@"type"] : nil;
    if (!type) return;
    id<TLPanelHost> host = _host;

    if ([type isEqualToString:@"ready"]) {
        _pageReady = YES;
        [self post:[self themeMessage]];
        [self post:[self prefsMessage]];
        if (_state) [self post:_state];
    } else if ([type isEqualToString:@"gotoLine"]) {
        if (msg[@"line"])
            [host panelGotoLine:IntOf(msg, @"line")
                          focus:[msg[@"focus"] isKindOfClass:NSNumber.class] && [msg[@"focus"] boolValue]];
    } else if ([type isEqualToString:@"mark"]) {
        [host panelMarkFrom:IntOf(msg, @"from") to:IntOf(msg, @"to")
                       line:IntOf(msg, @"line") lineEnd:IntOf(msg, @"lineEnd")
                       word:[msg[@"word"] isKindOfClass:NSString.class] ? msg[@"word"] : nil];
    } else if ([type isEqualToString:@"copyLines"]) {
        [host panelCopyLinesFrom:IntOf(msg, @"from") to:IntOf(msg, @"to")];
    } else if ([type isEqualToString:@"clearMarks"]) {
        [host panelClearMarks];
    } else if ([type isEqualToString:@"reload"]) {
        [host panelReloadRequested];
    } else if ([type isEqualToString:@"need"]) {
        NSString *doc = [msg[@"doc"] isKindOfClass:NSString.class] ? msg[@"doc"] : nil;
        if (doc) [host panelDocumentRequested:strtoull(doc.UTF8String, NULL, 10)
                                          gen:IntOf(msg, @"gen")];
    } else if ([type isEqualToString:@"setPrefs"]) {
        NSNumber *slide = [msg[@"detailSlideOver"] isKindOfClass:NSNumber.class] ? msg[@"detailSlideOver"] : nil;
        NSNumber *tint = [msg[@"rowHighlight"] isKindOfClass:NSNumber.class] ? msg[@"rowHighlight"] : nil;
        NSString *view = [msg[@"parentView"] isKindOfClass:NSString.class] ? msg[@"parentView"] : nil;
        [host panelSetDetailSlideOver:slide rowHighlight:tint parentView:view];
    } else if ([type isEqualToString:@"saveCsv"]) {
        if ([msg[@"name"] isKindOfClass:NSString.class])
            [host panelSaveCsv:msg[@"name"]
                          text:[msg[@"text"] isKindOfClass:NSString.class] ? msg[@"text"] : @""];
    } else if ([type isEqualToString:@"saveXlsx"]) {
        if ([msg[@"name"] isKindOfClass:NSString.class])
            [host panelSaveXlsx:msg[@"name"]
                           data:[msg[@"data"] isKindOfClass:NSString.class] ? msg[@"data"] : @""];
    }
}

// ── Navigation policy: our origin only, no new windows ───────────────────────

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)action
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSString *url = action.request.URL.absoluteString ?: @"";
    NSString *base = [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/", _server.port, _server.token];
    if ([url hasPrefix:base]) {
        if (action.targetFrame.isMainFrame) _pageReady = NO;
        decisionHandler(WKNavigationActionPolicyAllow);
    } else {
        decisionHandler(WKNavigationActionPolicyCancel);
    }
}

- (WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
    return nil;   // target=_blank etc. open nothing (Windows parity)
}

@end
