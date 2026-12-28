// Stored in plugins/Config/TroiaLens.ini — same file name, section and keys
// as the Windows plugin (Settings.cs), minus the updater keys (the plugin
// catalog handles updates on macOS). Unknown keys in an existing file are
// preserved on save.

#pragma once
#import <Foundation/Foundation.h>

@interface TLSettings : NSObject

- (instancetype)initWithConfigDir:(NSString *)configDir;
- (void)load;
- (void)save;

@property(nonatomic) BOOL autoOpen;                    // default YES
@property(nonatomic) BOOL analyzeOnTabSwitch;          // default YES
@property(nonatomic, copy) NSArray<NSString *> *extensions;   // default [".trace"]
@property(nonatomic) BOOL devTools;                    // default NO
@property(nonatomic) BOOL detailSlideOver;             // default NO
@property(nonatomic) BOOL rowHighlight;                // default YES
@property(nonatomic, copy) NSString *parentView;       // off|sticky|guides|jump, default sticky
@property(nonatomic) BOOL syntaxColors;                // default YES

@property(readonly, nonatomic) NSString *filePath;

- (BOOL)isTraceExtension:(NSString *)path;

+ (NSArray<NSString *> *)parentViews;

@end
