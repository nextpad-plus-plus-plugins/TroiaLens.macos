// UTF-8 line decoding for the syntax painter — port of the C# DecodeUtf8 in
// SyntaxColors.cs. Scintilla positions are byte offsets while the tokenizer
// works in UTF-16; DecodeLineUtf8 builds the UTF-16 string and the table
// mapping each UTF-16 index to its byte offset (d.at[utf16] = byte; one extra
// entry at the end holds the byte length). A byte that is not valid UTF-8
// becomes one U+FFFD, as it is one position for Scintilla. Header-only so
// test/ranges_test.mm can check it standalone.

#pragma once
#import <Foundation/Foundation.h>
#include <vector>

namespace tl {

struct LineDecode {
    std::vector<int> at;   // at[utf16 index] = byte offset; at[length] = n
};

inline NSString *DecodeLineUtf8(const uint8_t *b, int n, LineDecode &d) {
    std::vector<unichar> chars;
    chars.reserve((size_t)n);
    d.at.clear();
    d.at.reserve((size_t)n + 1);
    for (int i = 0; i < n;) {
        int c = b[i];
        int len = c < 0x80 ? 1
                : c >= 0xC2 && c <= 0xDF ? 2
                : c >= 0xE0 && c <= 0xEF ? 3
                : c >= 0xF0 && c <= 0xF4 ? 4 : 0;
        int cp = len == 1 ? c : c & (0x7F >> len);
        int j = 1;
        for (; j < len && i + j < n && (b[i + j] & 0xC0) == 0x80; j++)
            cp = (cp << 6) | (b[i + j] & 0x3F);
        bool valid = len > 0 && j == len &&
            (len < 3 || (len == 3 ? cp >= 0x800 && (cp < 0xD800 || cp > 0xDFFF)
                                  : cp >= 0x10000 && cp <= 0x10FFFF));
        d.at.push_back(i);
        if (!valid) {
            chars.push_back(0xFFFD);
            i++;
            continue;
        }
        if (cp >= 0x10000) {
            chars.push_back((unichar)(0xD800 + ((cp - 0x10000) >> 10)));
            d.at.push_back(i);
            chars.push_back((unichar)(0xDC00 + ((cp - 0x10000) & 0x3FF)));
        } else {
            chars.push_back((unichar)cp);
        }
        i += len;
    }
    d.at.push_back(n);
    return [NSString stringWithCharacters:chars.data() length:chars.size()];
}

}  // namespace tl
