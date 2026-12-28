// 1:1 port of the Windows plugin's Syntax.cs (see Syntax.h). Group numbers,
// branch order and offset arithmetic follow the C# source so the golden
// fixtures (shared with the web app) hold all three implementations together.

#import "Syntax.h"
#include <unordered_set>
#include <string>

namespace tl {

// Palette as RGB: one colour per Kind, then the warning underline and the error band.
static const int kLightPalette[kPaletteSize] = {
    0xB91C1C, 0x7C3AED, 0x1D4ED8, 0xBE185D, 0x795E26, 0x15803D, 0xB4540A,
    0x0E7490, 0x8A94A6, 0xD97706, 0xE11D48, 0xEA580C, 0xFEE2E2,
};
static const int kDarkPalette[kPaletteSize] = {
    0xFCA5A5, 0xC9A2FF, 0x78AEFF, 0xF58CC4, 0xDCDCAA, 0x4ADE80, 0xFDBA74,
    0x67D8EE, 0x7C8696, 0xFBBF24, 0xFB7185, 0xFB923C, 0x4A1D1F,
};

int Rgb(bool dark, int entry) { return (dark ? kDarkPalette : kLightPalette)[entry]; }

// ── JavaScript regex semantics under ICU (port of C# Js()) ──────────────────

static NSString *const kJsWord = @"A-Za-z0-9_";
static NSString *const kJsDigit = @"0-9";
// JavaScript's \s set. \u000B spelled out: ICU's \v is a *class* of vertical
// whitespace, not the single character the C# source means.
static NSString *const kJsSpace =
    @"\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF";

NSString *JsPattern(NSString *pattern) {
    NSString *jsBoundary = [NSString stringWithFormat:
        @"(?:(?<=[%@])(?![%@])|(?<![%@])(?=[%@]))", kJsWord, kJsWord, kJsWord, kJsWord];
    NSMutableString *sb = [NSMutableString stringWithCapacity:pattern.length * 2];
    BOOL inClass = NO;
    NSUInteger n = pattern.length;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [pattern characterAtIndex:i];
        if (c == '\\' && i + 1 < n) {
            unichar nx = [pattern characterAtIndex:++i];
            unichar lower = (unichar)tolower(nx);
            NSString *set = lower == 'w' ? kJsWord : lower == 'd' ? kJsDigit
                          : lower == 's' ? kJsSpace : nil;
            if (set) {
                BOOL negated = nx != lower;
                if (!inClass) [sb appendFormat:@"%@%@]", negated ? @"[^" : @"[", set];
                else if (!negated) [sb appendString:set];
                else [NSException raise:NSInvalidArgumentException
                                 format:@"Negated class escape inside a class: %@", pattern];
            } else if (nx == 'b' && !inClass) {
                [sb appendString:jsBoundary];
            } else if (nx == 'B') {
                [NSException raise:NSInvalidArgumentException
                             format:@"\\B is not supported: %@", pattern];
            } else {
                [sb appendFormat:@"\\%C", nx];
            }
        } else if (inClass) {
            if (c == ']') inClass = NO;
            [sb appendFormat:@"%C", c];
        } else if (c == '[') {
            inClass = YES;
            [sb appendFormat:@"%C", c];
            if (i + 1 < n && [pattern characterAtIndex:i + 1] == '^')
                [sb appendFormat:@"%C", [pattern characterAtIndex:++i]];
        } else if (c == '.') {
            [sb appendString:@"[^\\n\\r\\u2028\\u2029]"];
        } else if (c == '$') {
            [sb appendString:@"\\z"];
        } else {
            [sb appendFormat:@"%C", c];
        }
    }
    return sb;
}

static NSRegularExpression *Js(NSString *pattern) {
    NSError *err = nil;
    NSRegularExpression *re =
        [NSRegularExpression regularExpressionWithPattern:JsPattern(pattern) options:0 error:&err];
    if (!re)
        [NSException raise:NSInvalidArgumentException
                     format:@"Bad pattern %@: %@", pattern, err];
    return re;
}

// ── C#-shaped match results ──────────────────────────────────────────────────

struct MGroup {
    NSInteger index = 0, length = 0;
    bool success = false;
    NSInteger end() const { return index + length; }
};

struct M {
    bool success = false;
    NSInteger index = 0, length = 0;
    std::vector<MGroup> g;
    NSString *source = nil;

    NSString *val(size_t i) const {
        if (i >= g.size() || !g[i].success || g[i].length == 0) return @"";
        return [source substringWithRange:NSMakeRange((NSUInteger)g[i].index,
                                                      (NSUInteger)g[i].length)];
    }
};

static M Match(NSRegularExpression *re, NSString *s, NSInteger from = 0) {
    M m;
    m.source = s;
    if (from > (NSInteger)s.length) return m;
    NSTextCheckingResult *r =
        [re firstMatchInString:s options:0
                         range:NSMakeRange((NSUInteger)from, s.length - (NSUInteger)from)];
    if (!r) return m;
    m.success = true;
    m.index = (NSInteger)r.range.location;
    m.length = (NSInteger)r.range.length;
    m.g.resize(r.numberOfRanges);
    for (NSUInteger i = 0; i < r.numberOfRanges; i++) {
        NSRange gr = [r rangeAtIndex:i];
        if (gr.location != NSNotFound) {
            m.g[i].success = true;
            m.g[i].index = (NSInteger)gr.location;
            m.g[i].length = (NSInteger)gr.length;
        }
    }
    return m;
}

static M NextMatch(NSRegularExpression *re, const M &prev) {
    NSInteger from = prev.index + prev.length;
    if (prev.length == 0) from = prev.index + 1;   // C# empty-match advance
    return Match(re, prev.source, from);
}

static bool IsMatch(NSRegularExpression *re, NSString *s) { return Match(re, s).success; }

// ── Word sets and regexes (built once) ───────────────────────────────────────

static std::unordered_set<std::string> Words(const char *list) {
    std::unordered_set<std::string> set;
    std::string s(list), word;
    for (size_t i = 0; i <= s.size(); i++) {
        if (i == s.size() || s[i] == ' ') {
            if (!word.empty()) set.insert(word);
            word.clear();
        } else word.push_back(s[i]);
    }
    return set;
}

struct Res {
    std::unordered_set<std::string> ctrl, sqlk, tableAfter;
    NSRegularExpression *codeRe, *trailRe, *timeRe, *scopeRe, *stmtRe, *assignRe;
    NSRegularExpression *sqlStart, *sqlCont, *blockRe, *titleRe, *sectionRe, *ruleRe;
    NSRegularExpression *fieldRe, *refRe, *oldNewRe, *messageRe, *errorsRe, *errorItemRe;
    NSRegularExpression *warningsRe, *dbRe, *missingRe, *paramRe, *rowsRe, *selectedRe;
    NSRegularExpression *changedRe, *logicRe, *pairRe;
};

static const Res &R() {
    static Res *r = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        r = new Res;
        r->ctrl = Words(
            "IF THEN ELSE ENDIF LOOP AT WHILE BEGIN SWITCH CASE RETURN BREAK CONTINUE PARSE FOR WHERE INTO TO WITH "
            "WITHFLAGS DELIMITER THIS SUPER MOVE APPEND APPENDSTRING LOCATERECORD COPY CLEAR CLEARTABLE SORT DUMP AGGREGATE REMOVE ADDELEMENT READ "
            "RUNCODE BEGINTRAN COMMITTRAN ROLLBACKTRAN ROLLBACK ENQUE DEQUE CALL DIALOG MESSAGE TRACEON TRACEOFF TRACEPAUSE SET SHUTDOWN TABLE "
            "SEQUENTIAL COLUMNS VALUES ON INDEXED INDEX DELETEFILE");
        r->sqlk = Words(
            "SELECT DISTINCT TOP FROM WHERE AND OR NOT IN LIKE BETWEEN IS NULL INNER LEFT RIGHT OUTER CROSS JOIN ON AS "
            "ORDER GROUP BY HAVING INTO VALUES SET UPDATE DELETE INSERT UNION ALL EXISTS CASE WHEN THEN ELSE END ASC DESC COUNT SUM MAX MIN AVG");
        r->tableAfter = Words("FROM JOIN INTO UPDATE");
        NSString *types = @"STRING|INTEGER|DECIMAL|DATETIME|DATE|TIME|TABLE|VECTOR|LONG|STRINGBUILDER";

        r->codeRe = Js([NSString stringWithFormat:
            @"('(?:[^']|'')*')"
            @"|\\b([A-Za-z_][\\w$]*)\\.([A-Za-z_][\\w$]*)(?=\\s*\\()"
            @"|(OBJECT:|LOCAL:|\\bPARAMETERS\\b)"
            @"|\\b(%@)(\\s+)([A-Za-z_@][\\w@]*)(?=\\s*[,;])"
            @"|\\b(CLASS\\[[\\w.]+\\])(\\s+)([A-Za-z_@][\\w@]*)"
            @"|\\b([A-Za-z_][\\w$]*)\\b"
            @"|\\b(\\d+(?:\\.\\d+)?)\\b"
            @"|([▎▏])", types]);
        r->trailRe = Js(@"([A-Za-z_@][\\w.@]*)?\\[([^\\[\\]]*)\\]|->\\s*([01])(?=\\s*(?:,|$|[▎▏]))|([▎▏])");
        r->timeRe = Js(@"\\[\\s*(\\d+)\\s*(ms|sec|min)");
        r->scopeRe = Js(@"^(\\s*)(\\([^)]*\\)\\s*)?([\\w$]+)\\.([\\w$]+)(\\.\\d+)$");
        r->stmtRe = Js(@"^(\\s*\\[[^\\]]*\\])?(\\s+)(\\[(?:\\([\\w.]+\\)\\s+)?[\\w$]+\\.)([\\w$]+)(\\.\\d+ \\d+\\])( : )(.*)$");
        r->assignRe = Js(@"^([\\w.@]+)(\\s*=)(?!=)(\\s*.*?;)(\\s*)(\\[.*\\])?$");
        r->sqlStart = Js(@"^(SELECT|INSERT\\s+INTO|UPDATE|DELETE)\\b");
        r->sqlCont = Js(@"^\\t+\\s*(?:FROM|WHERE|AND|OR|SET|INTO|VALUES|HAVING|JOIN|ORDER\\s+BY|GROUP\\s+BY|(?:INNER|LEFT|RIGHT|OUTER|CROSS)\\s+JOIN)\\b");
        r->blockRe = Js(@"^\\t(?:[+-](?:TRUE|ELSE) BLOCK (?:STARTED|ENDED)|\\+CASE\\s*:\\s*\\S*|-?END(?:LOOP|WHILE|SWITCH|PARSE|FOR)|[+-](?:START|END) ITERATION\\{\\d+\\}|\\+ACTIVE ROW:\\s*\\d+\\s+at\\s+\\S+|> CONDITION:|PARSE \\d+\\. ELEMENT OF\\b)");
        r->titleRe = Js(@"^TROIA CODE EXECUTION TRACE\\b");
        r->sectionRe = Js(@"^(?:(?:TRACE|LOGIN|GENERAL) INFORMATION|(?:DIALOG|CLASS) CROSS REFERENCES)\\s*$");
        r->ruleRe = Js(@"^-{10,}\\s*$");
        r->fieldRe = Js(@"^([A-Za-z][\\w ./]*?)(\\s*:\\s*)\\[(.*)\\](\\s*)$");
        r->refRe = Js(@"^(\\S+)(\\s*->\\s*)(\\S+?)(,\\s*\\(SYS\\w*REF\\))\\s*$");
        r->oldNewRe = Js(@"^\\[Old (?:Dialog|Class)\\]\\s*->\\s*\\[New (?:Dialog|Class)\\]");
        r->messageRe = Js(@"^MESSAGE\\s+\\w+\\s+([EWIQSC])\\d+");
        r->errorsRe = Js(@"^\\tErrors?\\s*:");
        r->errorItemRe = Js(@"^\\t\\t\\s*\\*");
        r->warningsRe = Js(@"^\\tWarnings?\\s*:");
        r->dbRe = Js(@"^\\t(->DB)( CACHE)?(\\s*\\[)(.*?)(\\]?)((?:\\s*[▎▏])*\\s*)$");
        r->missingRe = Js(@"^\\t([\\w@]+)\\[([^\\]]*)\\](\\s*<=\\s*)(\\?\\?\\?\\s*!!Missing Parameter!!)");
        r->paramRe = Js(@"^\\t([\\w@]+)\\[(.*?)\\](\\s*<=\\s*)(.*)$");
        r->rowsRe = Js(@"^\\t\\[(Number of rows|AFFECTED ROW COUNT)(\\s*:\\s*)(\\d+)\\]");
        r->selectedRe = Js(@"^\\t\\[(?:SELECTED|NOTSELECTED|SYS_AFFECTEDROWCOUNT|DELETED)\\[");
        r->changedRe = Js(@"^\\t(CHANGED COLUMNS:)(.*)$");
        r->logicRe = Js(@"^\\t+\\s*(?:&&|\\|\\|)");
        r->pairRe = Js(@"^\\t([A-Z_][A-Z0-9_]*):(\\S*)\\s*$");
    });
    return *r;
}

// ── Helpers (port of the C# private statics) ─────────────────────────────────

static bool IsScope(unichar c) { return c == 0x258E /* ▎ */ || c == 0x258F /* ▏ */; }

/// JavaScript's white space and line terminators: what its \s matches and trim() removes.
static bool IsSpace(unichar c) {
    return c == ' ' || (c >= '\t' && c <= '\r') || c == 0x00A0 || c == 0x1680 ||
           (c >= 0x2000 && c <= 0x200A) || c == 0x2028 || c == 0x2029 || c == 0x202F ||
           c == 0x205F || c == 0x3000 || c == 0xFEFF;
}

static NSInteger TrimEndLength(NSString *s) {
    NSInteger n = (NSInteger)s.length;
    while (n > 0 && IsSpace([s characterAtIndex:(NSUInteger)(n - 1)])) n--;
    return n;
}

static NSInteger TrimStartLength(NSString *s) {
    NSInteger i = 0, n = (NSInteger)s.length;
    while (i < n && IsSpace([s characterAtIndex:(NSUInteger)i])) i++;
    return n - i;
}

static NSInteger FirstNonSpace(NSString *s) {
    for (NSUInteger i = 0; i < s.length; i++)
        if (!IsSpace([s characterAtIndex:i])) return (NSInteger)i;
    return -1;
}

static NSInteger End(const MGroup &g) { return g.index + g.length; }

struct Out {
    Result r;

    void C(NSInteger s, NSInteger e, int kind) {   // kind -1 = C# null Kind?
        if (kind >= 0 && e > s)
            r.color.push_back({(int)s, (int)e, (Kind)kind});
    }
    void C(NSInteger s, NSInteger e, Kind k) { C(s, e, (int)k); }
    void C(const MGroup &g, Kind k, NSInteger at = 0) {
        C(at + g.index, at + g.index + g.length, k);
    }
    void D(NSInteger s, NSInteger e) {
        if (e > s) r.deco.push_back({(int)s, (int)e, Kind::Hata});
    }
};

// Code part of a statement (before its " : "); at is its offset in the line.
static void Code(Out &o, NSString *str, NSInteger at, bool sql) {
    const Res &re = R();
    bool tbl = false;
    for (M m = Match(re.codeRe, str); m.success; m = NextMatch(re.codeRe, m)) {
        const auto &g = m.g;
        if (g[1].success) o.C(g[1], Kind::Deger, at);
        else if (g[2].success) {
            NSString *obj = m.val(2);
            o.C(g[2], [obj isEqualToString:@"THIS"] || [obj isEqualToString:@"SUPER"]
                          ? Kind::Anahtar : Kind::Sinif, at);
            o.C(g[3], Kind::Metod, at);
        } else if (g[4].success) o.C(g[4], Kind::Tanim, at);
        else if (g[5].success) { o.C(g[5], Kind::Sinif, at); o.C(g[7], Kind::Param, at); }
        else if (g[8].success) { o.C(g[8], Kind::Sinif, at); o.C(g[10], Kind::Param, at); }
        else if (g[11].success) {
            std::string w = m.val(11).UTF8String;
            if (sql) {
                if (tbl && !re.sqlk.count(w)) o.C(g[11], Kind::Sinif, at);
                else if (re.sqlk.count(w)) o.C(g[11], Kind::Sql, at);
                tbl = re.tableAfter.count(w) != 0;
                continue;
            }
            if (re.ctrl.count(w)) o.C(g[11], Kind::Anahtar, at);
        } else if (g[12].success) o.C(g[12], Kind::Deger, at);
        else if (g[13].success) o.C(g[13], Kind::Sonuk, at);
        if (sql && !g[11].success) tbl = false;
    }
}

// Evaluation trail and NAME[value] lists.
static void Trail(Out &o, NSString *str, NSInteger at) {
    const Res &re = R();
    for (M m = Match(re.trailRe, str); m.success; m = NextMatch(re.trailRe, m)) {
        const auto &g = m.g;
        if (g[4].success) { o.C(g[4], Kind::Sonuk, at); continue; }
        if (g[3].success) {
            o.C(at + m.index, at + End(g[3]),
                [m.val(3) isEqualToString:@"1"] ? Kind::Sinif : Kind::Sonuk);
            continue;
        }
        o.C(g[2], Kind::Deger, at);
        NSString *v2 = m.val(2);
        if ([m.val(1) isEqualToString:@"SYS_STATUS"] && v2.length > 0 &&
            [v2 characterAtIndex:0] >= '1' && [v2 characterAtIndex:0] <= '9')
            o.D(at + m.index, at + m.index + m.length);
    }
}

// "[12 ms]" before a statement, coloured by how long it took.
static void Time(Out &o, NSString *str, NSInteger at) {
    NSRange open = [str rangeOfString:@"["];
    NSRange close = [str rangeOfString:@"]" options:NSBackwardsSearch];
    NSInteger b = open.location == NSNotFound ? -1 : (NSInteger)open.location;
    NSInteger e = close.location == NSNotFound ? 0 : (NSInteger)close.location + 1;
    M m = Match(R().timeRe, str);
    int k = (int)Kind::Sonuk;
    if (m.success) {
        // Capped: only "1000 or more" matters, and a long digit run must not overflow
        long long n = 0;
        NSString *digits = m.val(1);
        for (NSUInteger i = 0; i < digits.length; i++) {
            long long next = n * 10 + ([digits characterAtIndex:i] - '0');
            n = next < 1000000 ? next : 1000000;
        }
        k = ![m.val(2) isEqualToString:@"ms"] || n >= 1000 ? (int)Kind::T1000
          : n >= 200 ? (int)Kind::T200
          : n == 0 ? (int)Kind::Sonuk : -1;
    }
    o.C(at + b, at + e, k);
}

static void Tail(Out &o, NSString *line, NSInteger cut) {
    for (NSInteger i = cut; i < (NSInteger)line.length; i++)
        if (IsScope([line characterAtIndex:(NSUInteger)i])) o.C(i, i + 1, Kind::Sonuk);
}

// ── Public API ───────────────────────────────────────────────────────────────

Result TokenizeLine(NSString *full) {
    const Res &re = R();
    Out o;
    // A bare CR (multi-line SQL source) counts as a space, as in the web
    NSString *line = full.length > kMaxLine ? [full substringToIndex:kMaxLine] : full;
    line = [line stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    // Trailing scope marks and spaces
    NSInteger cut = (NSInteger)line.length;
    while (cut > 0) {
        unichar c = [line characterAtIndex:(NSUInteger)(cut - 1)];
        if (!IsSpace(c) && !IsScope(c)) break;
        cut--;
    }
    NSString *body = [line substringToIndex:(NSUInteger)cut];
    M m;

    if (IsMatch(re.titleRe, body) || IsMatch(re.sectionRe, body)) {
        o.C(0, TrimEndLength(body), Kind::Anahtar); Tail(o, line, cut);
    } else if (IsMatch(re.ruleRe, body)) {
        o.C(0, (NSInteger)body.length, Kind::Sonuk); Tail(o, line, cut);
    } else if ((m = Match(re.fieldRe, body)).success) {
        o.C(m.g[1], Kind::Sonuk); o.C(m.g[3], Kind::Deger);
    } else if ((m = Match(re.refRe, body)).success) {
        o.C(m.g[1], Kind::Sonuk); o.C(m.g[3], Kind::Sinif); o.C(m.g[4], Kind::Sonuk);
    } else if (IsMatch(re.oldNewRe, body)) {
        o.C(0, TrimEndLength(body), Kind::Sonuk);
    } else if ((m = Match(re.scopeRe, body)).success &&
               [line rangeOfString:@"▎" options:0
                             range:NSMakeRange((NSUInteger)cut, line.length - (NSUInteger)cut)]
                   .location != NSNotFound) {
        const MGroup &lib = m.g[2];
        if (lib.success)
            o.C(lib.index, lib.index + TrimEndLength(m.val(2)), Kind::Sinif);
        o.C(m.g[3], Kind::Sinif); o.C(m.g[4], Kind::Metod); o.C(m.g[5], Kind::Sonuk);
        Tail(o, line, cut);
    } else if ((m = Match(re.stmtRe, body)).success) {
        if (m.g[1].success) Time(o, m.val(1), 0);
        o.C(m.g[3], Kind::Sonuk); o.C(m.g[4], Kind::Metod); o.C(m.g[5], Kind::Sonuk);
        NSInteger rs = m.g[7].index;
        NSString *rest = m.val(7);
        M a;
        if ((a = Match(re.messageRe, rest)).success) {
            NSRange sep = [rest rangeOfString:@" : "];
            NSInteger i = sep.location == NSNotFound ? -1 : (NSInteger)sep.location;
            NSString *head = i >= 0 ? [rest substringToIndex:(NSUInteger)i] : rest;
            if ([a.val(1) isEqualToString:@"E"]) {
                o.r.band = true;
                o.C(rs, rs + (NSInteger)rest.length, Kind::Hata);
            } else {
                Code(o, head, rs, false);
                if ([a.val(1) isEqualToString:@"W"]) o.D(rs, rs + TrimEndLength(head));
                if (i >= 0) Trail(o, [rest substringFromIndex:(NSUInteger)i], rs + i);
            }
        } else if ((a = Match(re.assignRe, rest)).success) {
            o.C(a.g[1], Kind::Param, rs);
            Code(o, a.val(3), rs + a.g[3].index, false);
            const MGroup &value = a.g[5];
            if (value.success)
                o.C(rs + value.index + 1, rs + value.index + value.length - 1, Kind::Deger);
        } else {
            NSRange sep = [rest rangeOfString:@" : "];
            NSInteger i = sep.location == NSNotFound ? -1 : (NSInteger)sep.location;
            NSString *c = i >= 0 ? [rest substringToIndex:(NSUInteger)i] : rest;
            Code(o, c, rs, IsMatch(re.sqlStart, c));
            if (i >= 0) Trail(o, [rest substringFromIndex:(NSUInteger)i], rs + i);
        }
        Tail(o, line, cut);
    } else if (IsMatch(re.errorsRe, body) || IsMatch(re.errorItemRe, body)) {
        o.r.band = true;
        o.C(FirstNonSpace(body), TrimEndLength(body), Kind::Hata);
        Tail(o, line, cut);
    } else if (IsMatch(re.warningsRe, body)) {
        o.D(1, TrimEndLength(body)); Tail(o, line, cut);
    } else if ((m = Match(re.dbRe, line)).success) {
        o.C(m.g[1], Kind::Sql);
        if (m.g[2].success) o.C(m.g[2].index + 1, End(m.g[2]), Kind::Sonuk);
        if (m.g[4].length > 0) Code(o, m.val(4), m.g[4].index, true);
        else o.D(m.g[1].index, End(m.g[5]));
        for (NSInteger i = m.g[6].index; i < (NSInteger)line.length; i++)
            if (IsScope([line characterAtIndex:(NSUInteger)i])) o.C(i, i + 1, Kind::Sonuk);
    } else if ((m = Match(re.missingRe, body)).success) {
        o.C(m.g[1], Kind::Param); o.C(m.g[2], Kind::Deger); o.C(m.g[3], Kind::Sonuk);
        o.D(m.g[4].index, End(m.g[4]));
        Tail(o, line, cut);
    } else if ((m = Match(re.paramRe, body)).success) {
        o.C(m.g[1], Kind::Param); o.C(m.g[2], Kind::Deger); o.C(m.g[3], Kind::Sonuk);
        Trail(o, m.val(4), m.g[4].index);
        Tail(o, line, cut);
    } else if ((m = Match(re.blockRe, body)).success) {
        o.C(1, m.length, Kind::Sonuk);
        Trail(o, [body substringFromIndex:(NSUInteger)m.length], m.length);
        Tail(o, line, cut);
    } else if ((m = Match(re.rowsRe, body)).success) {
        o.C(1, End(m.g[2]), Kind::Sonuk); o.C(m.g[3], Kind::Deger);
        Tail(o, line, cut);
    } else if (IsMatch(re.selectedRe, body)) {
        Trail(o, body, 0); Tail(o, line, cut);
    } else if ((m = Match(re.changedRe, body)).success) {
        o.C(m.g[1], Kind::Sonuk);
        Trail(o, m.val(2), m.g[2].index);
        Tail(o, line, cut);
    } else if (IsMatch(re.sqlCont, body)) {
        Code(o, body, 0, true); Tail(o, line, cut);
    } else if (IsMatch(re.logicRe, body)) {
        Code(o, body, 0, false); Tail(o, line, cut);
    } else if ((m = Match(re.pairRe, body)).success) {
        o.C(m.g[1], Kind::Param); o.C(m.g[2], Kind::Deger);
        Tail(o, line, cut);
    }
    // Anything else (HTML, message text, continuation lines) stays as it is

    // Stable sort by start, as the web app's Array.sort
    auto &color = o.r.color;
    for (size_t i = 1; i < color.size(); i++) {
        Span s = color[i];
        size_t j = i;
        for (; j > 0 && color[j - 1].start > s.start; j--) color[j] = color[j - 1];
        color[j] = s;
    }
    return o.r;
}

std::vector<Span> TokenizeCode(NSString *str, int sql) {
    Out o;
    bool isSql;
    if (sql >= 0) isSql = sql != 0;
    else {
        NSString *trimmed =
            [str substringFromIndex:str.length - (NSUInteger)TrimStartLength(str)];
        isSql = IsMatch(R().sqlStart, trimmed);
    }
    Code(o, str, 0, isSql);
    return o.r.color;
}

Result TokenizeTrail(NSString *str) {
    Out o;
    Trail(o, str, 0);
    return o.r;
}

}  // namespace tl
