// Loopback HTTP server for the TroiaLens panel.
//
// The Windows plugin serves the React UI and the trace bytes to WebView2
// through two virtual https hosts (troialens.local / troialens-data.local).
// WKWebView has no virtual-host mapping, file:// cannot start the app's
// module worker, and module workers over a custom WKURLSchemeHandler scheme
// are unproven — so this port serves both from one 127.0.0.1 origin instead,
// which also removes the CORS dance (same origin for app and data).
//
// Security: bound to 127.0.0.1 only, and every request must carry the
// per-session random token as its first path segment; anything else is 404.
// The data route additionally requires the per-document token (?v=), exactly
// like the Windows plugin's OnDataRequested.

#pragma once
#import <Foundation/Foundation.h>

@interface TLHttpServer : NSObject

/// Starts listening on 127.0.0.1, an OS-assigned port. Returns NO on failure.
- (BOOL)startWithWebRoot:(NSString *)webRoot;
- (void)stop;

@property(readonly, nonatomic) uint16_t port;
/// Random URL path prefix every request must carry.
@property(readonly, nonatomic) NSString *token;

/// http://127.0.0.1:<port>/<token>/<path>
- (NSString *)urlForPath:(NSString *)path;

/// The one file served under /<token>/data/ (8 MB chunks via ?v=&at=).
/// Pass nil/nil to serve nothing.
- (void)setDataPath:(NSString *)path token:(NSString *)dataToken;

@end
