// Offline smoke test for TLHttpServer: token gating, static serving with MIME
// types, path-traversal refusal, and chunked data serving with the document
// token. Usage: http_test <webRoot> <dataFile>

#import <Foundation/Foundation.h>
#include <cstdio>
#import "HttpServer.h"

static int g_pass = 0, g_fail = 0;
#define CHECK(cond, what)                                        \
    do {                                                         \
        if (cond) g_pass++;                                      \
        else { g_fail++; fprintf(stderr, "[FAIL] %s\n", what); } \
    } while (0)

static NSHTTPURLResponse *Fetch(NSString *url, NSData **body) {
    __block NSHTTPURLResponse *resp = nil;
    __block NSData *data = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithURL:[NSURL URLWithString:url]
      completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
          data = d;
          resp = (NSHTTPURLResponse *)r;
          dispatch_semaphore_signal(sem);
      }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    if (body) *body = data;
    return resp;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "usage: http_test <webRoot> <dataFile>\n");
            return 2;
        }
        NSString *webRoot = @(argv[1]);
        NSString *dataFile = @(argv[2]);

        TLHttpServer *server = [[TLHttpServer alloc] init];
        CHECK([server startWithWebRoot:webRoot], "server starts");
        CHECK(server.port > 0, "port assigned");

        NSData *body = nil;
        NSHTTPURLResponse *r = Fetch([server urlForPath:@"index.html"], &body);
        CHECK(r.statusCode == 200, "index 200");
        CHECK([(NSString *)r.allHeaderFields[@"Content-Type"] hasPrefix:@"text/html"],
              "index mime html");
        CHECK(body.length > 100, "index body");

        // Wrong token → 404
        r = Fetch([NSString stringWithFormat:@"http://127.0.0.1:%u/not-the-token/index.html",
                                             server.port], NULL);
        CHECK(r.statusCode == 404, "wrong token 404");

        // Path traversal → 404 (never escapes webRoot)
        r = Fetch([server urlForPath:@"..%2F..%2F..%2Fetc%2Fpasswd"], NULL);
        CHECK(r.statusCode == 404, "traversal 404");

        // Data without a token set → 404
        r = Fetch([server urlForPath:@"data/x?v=abc&at=0"], NULL);
        CHECK(r.statusCode == 404, "data unset 404");

        [server setDataPath:dataFile token:@"tok123"];
        NSData *whole = [NSData dataWithContentsOfFile:dataFile];
        r = Fetch([server urlForPath:@"data/x?v=tok123&at=0"], &body);
        CHECK(r.statusCode == 200 && [body isEqualToData:whole], "data chunk matches file");

        // Offset read
        r = Fetch([server urlForPath:@"data/x?v=tok123&at=10"], &body);
        CHECK(r.statusCode == 200 && body.length == whole.length - 10 &&
                  memcmp(body.bytes, (const char *)whole.bytes + 10, body.length) == 0,
              "offset chunk");

        // Past EOF → empty 200 (end-of-stream signal)
        r = Fetch([server urlForPath:
            [NSString stringWithFormat:@"data/x?v=tok123&at=%lu", (unsigned long)whole.length]],
            &body);
        CHECK(r.statusCode == 200 && body.length == 0, "eof empty");

        // Stale document token → 404
        r = Fetch([server urlForPath:@"data/x?v=old&at=0"], NULL);
        CHECK(r.statusCode == 404, "stale token 404");

        [server stop];
        printf("http_test: %d pass, %d fail\n", g_pass, g_fail);
        return g_fail ? 1 : 0;
    }
}
