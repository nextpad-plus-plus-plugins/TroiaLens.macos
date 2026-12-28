#import "HttpServer.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>

// WebView2 held a whole response in Notepad++'s memory: one stream of a
// 1.4 GB trace ran it out of memory — hence 8 MB chunks (Windows parity).
static const long long kDataChunk = 8ll << 20;

static NSString *RandomToken(void) {
    uint8_t bytes[16];
    arc4random_buf(bytes, sizeof(bytes));
    NSMutableString *s = [NSMutableString stringWithCapacity:32];
    for (size_t i = 0; i < sizeof(bytes); i++) [s appendFormat:@"%02x", bytes[i]];
    return s;
}

static NSString *MimeFor(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"html" : @"text/html; charset=utf-8",
            @"js" : @"text/javascript; charset=utf-8",
            @"mjs" : @"text/javascript; charset=utf-8",
            @"css" : @"text/css; charset=utf-8",
            @"json" : @"application/json",
            @"svg" : @"image/svg+xml",
            @"png" : @"image/png",
            @"ico" : @"image/x-icon",
            @"txt" : @"text/plain; charset=utf-8",
            @"woff" : @"font/woff",
            @"woff2" : @"font/woff2",
            @"map" : @"application/json",
            @"wasm" : @"application/wasm",
        };
    });
    return map[ext] ?: @"application/octet-stream";
}

@implementation TLHttpServer {
    int _listenFd;
    dispatch_source_t _acceptSource;
    dispatch_queue_t _acceptQueue;
    NSString *_webRoot;
    // Guarded by @synchronized(self)
    NSString *_dataPath;
    NSString *_dataToken;
}

- (instancetype)init {
    if ((self = [super init])) {
        _listenFd = -1;
        _token = RandomToken();
        _acceptQueue = dispatch_queue_create("org.nextpad.troialens.http", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)startWithWebRoot:(NSString *)webRoot {
    if (_listenFd >= 0) return YES;
    _webRoot = [webRoot stringByStandardizingPath];

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));

    struct sockaddr_in addr = {};
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;   // OS-assigned
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 16) != 0) {
        close(fd);
        return NO;
    }
    socklen_t len = sizeof(addr);
    if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0) {
        close(fd);
        return NO;
    }
    _port = ntohs(addr.sin_port);
    _listenFd = fd;

    _acceptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _acceptQueue);
    __weak TLHttpServer *weakSelf = self;
    dispatch_source_set_event_handler(_acceptSource, ^{
        TLHttpServer *self2 = weakSelf;
        if (!self2) return;
        int conn = accept(fd, NULL, NULL);
        if (conn < 0) return;
        int one = 1;
        setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval tv = {.tv_sec = 20, .tv_usec = 0};
        setsockopt(conn, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(conn, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self2 serveConnection:conn];
            close(conn);
        });
    });
    dispatch_source_set_cancel_handler(_acceptSource, ^{ close(fd); });
    dispatch_resume(_acceptSource);
    return YES;
}

- (void)stop {
    if (_acceptSource) {
        dispatch_source_cancel(_acceptSource);
        _acceptSource = nil;
        _listenFd = -1;
    }
}

- (NSString *)urlForPath:(NSString *)path {
    return [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/%@", _port, _token, path];
}

- (void)setDataPath:(NSString *)path token:(NSString *)dataToken {
    @synchronized(self) {
        _dataPath = [path copy];
        _dataToken = [dataToken copy];
    }
}

// ── Connection handling (blocking, one worker per connection) ───────────────

static BOOL WriteAll(int fd, const void *buf, size_t n) {
    const char *p = (const char *)buf;
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w <= 0) return NO;
        p += w;
        n -= (size_t)w;
    }
    return YES;
}

static void Respond(int fd, int status, NSString *statusText, NSString *contentType,
                    NSData *body) {
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %d %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\n"
        @"Cache-Control: no-store\r\nConnection: close\r\n\r\n",
        status, statusText, contentType, (unsigned long)body.length];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (WriteAll(fd, headData.bytes, headData.length) && body.length)
        WriteAll(fd, body.bytes, body.length);
}

- (void)serveConnection:(int)fd {
    // Read the request head (GETs only; headers are small)
    NSMutableData *req = [NSMutableData data];
    char buf[4096];
    while (req.length < 65536) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) return;
        [req appendBytes:buf length:(size_t)n];
        if ([req rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4]
                     options:0
                       range:NSMakeRange(0, req.length)].location != NSNotFound)
            break;
    }
    NSString *head = [[NSString alloc] initWithData:req encoding:NSISOLatin1StringEncoding];
    NSRange lineEnd = [head rangeOfString:@"\r\n"];
    if (lineEnd.location == NSNotFound) return;
    NSArray<NSString *> *parts =
        [[head substringToIndex:lineEnd.location] componentsSeparatedByString:@" "];
    if (parts.count < 2 || !([parts[0] isEqualToString:@"GET"] || [parts[0] isEqualToString:@"HEAD"])) {
        Respond(fd, 405, @"Method Not Allowed", @"text/plain", [NSData data]);
        return;
    }

    NSString *target = parts[1];
    NSString *query = @"";
    NSRange q = [target rangeOfString:@"?"];
    if (q.location != NSNotFound) {
        query = [target substringFromIndex:q.location + 1];
        target = [target substringToIndex:q.location];
    }
    target = [target stringByRemovingPercentEncoding] ?: target;

    // First segment must be the session token
    NSString *prefix = [NSString stringWithFormat:@"/%@/", _token];
    if (![target hasPrefix:prefix]) {
        Respond(fd, 404, @"Not Found", @"text/plain", [NSData data]);
        return;
    }
    NSString *rest = [target substringFromIndex:prefix.length];

    if ([rest hasPrefix:@"data/"]) {
        [self serveData:fd query:query];
        return;
    }

    // Static app file. Resolve under webRoot and refuse traversal.
    if (rest.length == 0) rest = @"index.html";
    NSString *path = [[_webRoot stringByAppendingPathComponent:rest] stringByStandardizingPath];
    if (![path hasPrefix:[_webRoot stringByAppendingString:@"/"]] &&
        ![path isEqualToString:_webRoot]) {
        Respond(fd, 404, @"Not Found", @"text/plain", [NSData data]);
        return;
    }
    NSData *body = [NSData dataWithContentsOfFile:path];
    if (!body) {
        Respond(fd, 404, @"Not Found", @"text/plain", [NSData data]);
        return;
    }
    Respond(fd, 200, @"OK", MimeFor(path), body);
}

/// /<token>/data/<name>?v=<dataToken>&at=<offset> — kDataChunk bytes from the
/// shown file; an empty body is the end. An older request finds nothing.
- (void)serveData:(int)fd query:(NSString *)query {
    NSString *path, *token;
    @synchronized(self) {
        path = _dataPath;
        token = _dataToken;
    }
    NSString *v = nil;
    long long at = -1;
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        if ([pair hasPrefix:@"v="]) v = [pair substringFromIndex:2];
        else if ([pair hasPrefix:@"at="])
            at = [[pair substringFromIndex:3] longLongValue];
    }
    if (!path || !v || at < 0 || ![v isEqualToString:token]) {
        Respond(fd, 404, @"Not Found", @"text/plain", [NSData data]);
        return;
    }
    int file = open(path.fileSystemRepresentation, O_RDONLY);
    if (file < 0) {
        Respond(fd, 404, @"Not Found", @"text/plain", [NSData data]);
        return;
    }
    off_t size = lseek(file, 0, SEEK_END);
    long long want = at >= size ? 0 : MIN(kDataChunk, (long long)size - at);
    NSMutableData *body = [NSMutableData dataWithLength:(NSUInteger)want];
    long long got = 0;
    while (got < want) {
        ssize_t n = pread(file, (char *)body.mutableBytes + got, (size_t)(want - got),
                          (off_t)(at + got));
        if (n <= 0) break;
        got += n;
    }
    close(file);
    body.length = (NSUInteger)got;
    Respond(fd, 200, @"OK", @"application/octet-stream", body);
}

@end
