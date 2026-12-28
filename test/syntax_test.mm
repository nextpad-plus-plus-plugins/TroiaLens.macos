// Holds the native tokenizer to the web app's golden fixtures
// (test/fixtures/syntax.json, copied verbatim from the upstream web repo at
// the pinned SHA — scripts/fixtures/syntax.json). The web app, the Windows
// plugin and this port must colour a line identically.
//
// Usage: syntax_test <path-to-syntax.json>

#import <Foundation/Foundation.h>
#include <cstdio>
#include "Syntax.h"

static const char *kKindNames[] = {
    "hata", "sql", "anahtar", "tanim", "metod", "sinif", "param", "deger",
    "sonuk", "t200", "t1000",
};

static int g_pass = 0, g_fail = 0;

static NSArray *ColorJson(const std::vector<tl::Span> &spans) {
    NSMutableArray *a = [NSMutableArray array];
    for (const auto &s : spans)
        [a addObject:@[ @(s.start), @(s.end), @(kKindNames[(int)s.kind]) ]];
    return a;
}

static NSArray *DecoJson(const std::vector<tl::Span> &spans) {
    NSMutableArray *a = [NSMutableArray array];
    for (const auto &s : spans) [a addObject:@[ @(s.start), @(s.end) ]];
    return a;
}

static void Check(NSString *what, NSString *input, id actual, id expected) {
    if ([actual isEqual:expected]) {
        g_pass++;
        return;
    }
    g_fail++;
    fprintf(stderr, "[FAIL] %s %s\n    expected %s\n    actual   %s\n",
            what.UTF8String,
            [input substringToIndex:MIN(input.length, (NSUInteger)100)].UTF8String,
            [NSString stringWithFormat:@"%@", expected].UTF8String,
            [NSString stringWithFormat:@"%@", actual].UTF8String);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: syntax_test <syntax.json>\n");
            return 2;
        }
        NSData *data = [NSData dataWithContentsOfFile:@(argv[1])];
        if (!data) {
            fprintf(stderr, "cannot read %s\n", argv[1]);
            return 2;
        }
        NSError *err = nil;
        NSDictionary *fx = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
        if (!fx) {
            fprintf(stderr, "bad json: %s\n", err.description.UTF8String);
            return 2;
        }

        // JsPattern sanity: \v must become U+000B alone, never ICU's vertical-ws class
        NSString *p = tl::JsPattern(@"a\\sb");
        Check(@"jspattern-space", p, @([p containsString:@"\\u000B"]), @YES);
        NSString *b = tl::JsPattern(@"\\bX");
        Check(@"jspattern-boundary", b, @([b containsString:@"(?<="]), @YES);

        for (NSDictionary *f in fx[@"lines"]) {
            tl::Result r = tl::TokenizeLine(f[@"in"]);
            NSDictionary *actual = @{
                @"color" : ColorJson(r.color),
                @"deco" : DecoJson(r.deco),
                @"band" : @(r.band),
            };
            NSDictionary *expected = @{
                @"color" : f[@"color"],
                @"deco" : f[@"deco"],
                @"band" : f[@"band"],
            };
            Check(@"line", f[@"in"], actual, expected);
        }
        for (NSDictionary *f in fx[@"code"]) {
            Check(@"code", f[@"in"], ColorJson(tl::TokenizeCode(f[@"in"])), f[@"color"]);
        }
        for (NSDictionary *f in fx[@"trail"]) {
            tl::Result r = tl::TokenizeTrail(f[@"in"]);
            Check(@"trail", f[@"in"],
                  (@{ @"color" : ColorJson(r.color), @"deco" : DecoJson(r.deco) }),
                  (@{ @"color" : f[@"color"], @"deco" : f[@"deco"] }));
        }

        printf("syntax_test: %d pass, %d fail\n", g_pass, g_fail);
        return g_fail ? 1 : 0;
    }
}
