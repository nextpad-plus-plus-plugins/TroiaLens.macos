// Checks for Ranges.h (painted-line bookkeeping) and for the UTF-8 line
// decoder's offset table (DecodeLineUtf8 in SyntaxPainter.h), which maps
// tokenizer UTF-16 offsets back to Scintilla byte offsets.

#import <Foundation/Foundation.h>
#include <cstdio>
#include <cstring>
#include "Ranges.h"
#include "SyntaxPainter.h"

static int g_pass = 0, g_fail = 0;
#define CHECK(cond, what)                                      \
    do {                                                       \
        if (cond) g_pass++;                                    \
        else { g_fail++; fprintf(stderr, "[FAIL] %s\n", what); } \
    } while (0)

static bool Eq(const std::vector<tl::LineRange> &a,
               std::initializer_list<tl::LineRange> b) {
    return a == std::vector<tl::LineRange>(b);
}

int main() {
    @autoreleasepool {
        using namespace tl;

        // Missing over an empty set
        std::vector<LineRange> p;
        CHECK(Eq(Missing(p, 5, 9), {{5, 9}}), "missing-empty");

        // Add merges touching ranges
        Add(p, 5, 9);
        Add(p, 11, 15);
        CHECK(Eq(p, {{5, 9}, {11, 15}}), "add-two");          // gap of one line (10)
        Add(p, 10, 10);
        CHECK(Eq(p, {{5, 15}}), "add-bridge");

        // Missing with holes
        p = {{2, 4}, {8, 10}};
        CHECK(Eq(Missing(p, 0, 12), {{0, 1}, {5, 7}, {11, 12}}), "missing-holes");
        CHECK(Eq(Missing(p, 3, 9), {{5, 7}}), "missing-inside");
        CHECK(Missing(p, 8, 10).empty(), "missing-covered");

        // Truncate
        p = {{2, 4}, {8, 10}, {12, 20}};
        Truncate(p, 9);
        CHECK(Eq(p, {{2, 4}, {8, 8}}), "truncate-mid");
        Truncate(p, 0);
        CHECK(p.empty(), "truncate-all");

        // Island cap: >64 ranges collapse to the newest
        p.clear();
        for (long i = 0; i < 65; i++) Add(p, i * 10, i * 10 + 2);
        CHECK(p.size() == 1 && p[0] == LineRange(640, 642), "island-cap");

        // ── DecodeLineUtf8: offsets are bytes, output is UTF-16 ──
        LineDecode d;
        const char *ascii = "IF A THEN";
        NSString *s = DecodeLineUtf8((const uint8_t *)ascii, (int)strlen(ascii), d);
        CHECK([s isEqualToString:@"IF A THEN"], "utf8-ascii");
        CHECK(d.at[0] == 0 && d.at[2] == 2 && d.at[9] == 9, "utf8-ascii-at");

        // 2-byte (ü = C3 BC), 3-byte (▎ = E2 96 8E), then 'x'
        const uint8_t mixed[] = {0xC3, 0xBC, 0xE2, 0x96, 0x8E, 'x'};
        s = DecodeLineUtf8(mixed, sizeof(mixed), d);
        CHECK(s.length == 3, "utf8-mixed-len");
        CHECK([s characterAtIndex:1] == 0x258E, "utf8-scope-char");
        CHECK(d.at[0] == 0 && d.at[1] == 2 && d.at[2] == 5 && d.at[3] == 6,
              "utf8-mixed-at");

        // 4-byte (😀 = F0 9F 98 80) becomes a surrogate pair; both units map
        // to the same byte start, the next char to the following byte
        const uint8_t emoji[] = {0xF0, 0x9F, 0x98, 0x80, 'a'};
        s = DecodeLineUtf8(emoji, sizeof(emoji), d);
        CHECK(s.length == 3, "utf8-emoji-len");
        CHECK(d.at[0] == 0 && d.at[1] == 0 && d.at[2] == 4 && d.at[3] == 5,
              "utf8-emoji-at");

        // Invalid byte becomes one U+FFFD occupying one byte
        const uint8_t bad[] = {'a', 0xFF, 'b'};
        s = DecodeLineUtf8(bad, sizeof(bad), d);
        CHECK(s.length == 3 && [s characterAtIndex:1] == 0xFFFD, "utf8-bad");
        CHECK(d.at[1] == 1 && d.at[2] == 2, "utf8-bad-at");

        // Truncated trailing sequence: each byte U+FFFD
        const uint8_t trunc[] = {'a', 0xE2, 0x96};
        s = DecodeLineUtf8(trunc, sizeof(trunc), d);
        CHECK(s.length == 3, "utf8-trunc");

        printf("ranges_test: %d pass, %d fail\n", g_pass, g_fail);
        return g_fail ? 1 : 0;
    }
}
