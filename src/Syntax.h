// Syntax colours of trace text — 1:1 port of the Windows plugin's Syntax.cs,
// which is itself the web app's tokenizer carried over verbatim. The three
// implementations (web src/lib/syntax.ts, Windows Syntax.cs, this file) must
// colour a line identically; test/syntax_test.mm holds this one to the web
// app's golden fixtures (test/fixtures/syntax.json).
//
// Offsets are NSString (UTF-16) offsets, exactly as in C#. Colour ranges do
// not overlap; warnings get an underline that keeps the text colour, and
// error lines a background band.

#pragma once
#import <Foundation/Foundation.h>
#include <vector>

namespace tl {

/// Only the first MaxLine characters of a line are coloured.
constexpr int kMaxLine = 4096;

// Order matches C# Kind / the web app's SynClass list.
enum class Kind : uint8_t {
    Hata, Sql, Anahtar, Tanim, Metod, Sinif, Param, Deger, Sonuk, T200, T1000
};

// Palette entries past the Kinds.
constexpr int kWarning = 11;
constexpr int kBand = 12;
constexpr int kPaletteSize = 13;

/// RGB colour of a palette entry (a Kind value, kWarning or kBand).
int Rgb(bool dark, int entry);

struct Span {
    int start, end;   // UTF-16 offsets, [start, end)
    Kind kind;
};

struct Result {
    std::vector<Span> color;
    std::vector<Span> deco;   // warning underlines (kind is meaningless)
    bool band = false;        // the line is an error: it gets the error background
};

/// Colours of one trace line (without its line end).
Result TokenizeLine(NSString *full);

/// Colours of bare code without the line prefix (statement, SQL).
/// sql: 0 = no, 1 = yes, -1 = decide from the text (C# nullable bool).
std::vector<Span> TokenizeCode(NSString *str, int sql = -1);

/// Colours of an evaluation trail and NAME[value] lists.
Result TokenizeTrail(NSString *str);

/// A JavaScript pattern (no flags) rewritten to mean the same under ICU:
/// \w, \d and \b are ASCII, \s is JavaScript's white space, "." stops at
/// every line terminator and "$" matches only at the very end.
/// Exposed for the unit tests.
NSString *JsPattern(NSString *pattern);

}  // namespace tl
