#import "Settings.h"

@implementation TLSettings {
    NSString *_file;
    // Parsed [TroiaLens] section: ordered keys + values, unknown keys kept.
    NSMutableArray<NSString *> *_order;
    NSMutableDictionary<NSString *, NSString *> *_values;
}

+ (NSArray<NSString *> *)parentViews {
    return @[ @"off", @"sticky", @"guides", @"jump" ];
}

- (instancetype)initWithConfigDir:(NSString *)configDir {
    if ((self = [super init])) {
        _file = [configDir stringByAppendingPathComponent:@"TroiaLens.ini"];
        _order = [NSMutableArray array];
        _values = [NSMutableDictionary dictionary];
        _autoOpen = YES;
        _analyzeOnTabSwitch = YES;
        _extensions = @[ @".trace" ];
        _rowHighlight = YES;
        _parentView = @"sticky";
        _syntaxColors = YES;
    }
    return self;
}

- (NSString *)filePath { return _file; }

- (NSString *)read:(NSString *)key or:(NSString *)def {
    return _values[key] ?: def;
}

- (BOOL)readBool:(NSString *)key or:(BOOL)def {
    NSString *v = [[self read:key or:def ? @"1" : @"0"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return [v isEqualToString:@"1"];
}

- (void)set:(NSString *)key to:(NSString *)value {
    if (!_values[key]) [_order addObject:key];
    _values[key] = value;
}

- (void)setIfMissing:(NSString *)key to:(NSString *)value {
    if (!_values[key]) [self set:key to:value];
}

- (void)load {
    NSString *text = [NSString stringWithContentsOfFile:_file
                                               encoding:NSUTF8StringEncoding
                                                  error:NULL];
    BOOL inSection = NO;
    for (NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
                                  NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (line.length == 0 || [line hasPrefix:@";"] || [line hasPrefix:@"#"]) continue;
        if ([line hasPrefix:@"["]) {
            inSection = [line isEqualToString:@"[TroiaLens]"];
            continue;
        }
        if (!inSection) continue;
        NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *key = [[line substringToIndex:eq.location]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *value = [line substringFromIndex:eq.location + 1];
        if (key.length) [self set:key to:value];
    }

    BOOL existed = text != nil;
    _autoOpen = [self readBool:@"AutoOpen" or:_autoOpen];
    _analyzeOnTabSwitch = [self readBool:@"AnalyzeOnTabSwitch" or:_analyzeOnTabSwitch];
    _devTools = [self readBool:@"DevTools" or:_devTools];
    _detailSlideOver = [self readBool:@"DetailSlideOver" or:_detailSlideOver];
    _rowHighlight = [self readBool:@"RowHighlight" or:_rowHighlight];
    NSString *view = [[self read:@"ParentView" or:_parentView]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                         .lowercaseString;
    if ([TLSettings.parentViews containsObject:view]) _parentView = view;
    _syntaxColors = [self readBool:@"SyntaxColors" or:_syntaxColors];

    NSString *ext = [self read:@"Extensions"
                            or:[_extensions componentsJoinedByString:@";"]];
    NSMutableArray *exts = [NSMutableArray array];
    for (NSString *e in [ext componentsSeparatedByCharactersInSet:
                                 [NSCharacterSet characterSetWithCharactersInString:@";, "]]) {
        if (e.length == 0) continue;
        [exts addObject:[e hasPrefix:@"."] ? e : [@"." stringByAppendingString:e]];
    }
    if (exts.count) _extensions = exts;

    // First run: the file shows what can be set. An older file gets the newer switches, on.
    if (!existed) [self save];
    else {
        BOOL missing = !_values[@"RowHighlight"] || !_values[@"ParentView"];
        [self setIfMissing:@"RowHighlight" to:_rowHighlight ? @"1" : @"0"];
        [self setIfMissing:@"ParentView" to:_parentView];
        if (missing) [self save];
    }
}

- (void)save {
    [self set:@"AutoOpen" to:_autoOpen ? @"1" : @"0"];
    [self set:@"AnalyzeOnTabSwitch" to:_analyzeOnTabSwitch ? @"1" : @"0"];
    [self set:@"DetailSlideOver" to:_detailSlideOver ? @"1" : @"0"];
    [self set:@"RowHighlight" to:_rowHighlight ? @"1" : @"0"];
    [self set:@"ParentView" to:_parentView];
    [self set:@"SyntaxColors" to:_syntaxColors ? @"1" : @"0"];
    // No menu item changes these; the file only gets them once, so a hand edit
    // (often made in Nextpad++ itself) is not written over.
    [self setIfMissing:@"Extensions" to:[_extensions componentsJoinedByString:@";"]];
    [self setIfMissing:@"DevTools" to:_devTools ? @"1" : @"0"];

    NSMutableString *out = [NSMutableString stringWithString:@"[TroiaLens]\n"];
    for (NSString *key in _order)
        [out appendFormat:@"%@=%@\n", key, _values[key]];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:_file.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES
                         attributes:nil
                              error:NULL];
    // A read-only config folder must not break Nextpad++
    [out writeToFile:_file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

- (BOOL)isTraceExtension:(NSString *)path {
    if (path.length == 0) return NO;
    for (NSString *e in _extensions) {
        if (path.length >= e.length &&
            [path compare:e
                  options:NSCaseInsensitiveSearch
                    range:NSMakeRange(path.length - e.length, e.length)] == NSOrderedSame)
            return YES;
    }
    return NO;
}

@end
