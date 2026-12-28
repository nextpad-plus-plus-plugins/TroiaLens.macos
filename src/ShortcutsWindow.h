// "Klavye kısayolları…" window — lists TroiaLens commands with their default
// shortcuts in an NSTableView. The Windows version's "Değiştir…" button drove
// Notepad++'s modal Shortcut Mapper via Win32 window poking; this host has no
// Shortcut Mapper, so the list is informational.

#pragma once
#import <Cocoa/Cocoa.h>

@interface TLShortcutsWindow : NSObject
/// items: pairs of (command name, shortcut text or "—").
+ (void)showWithItems:(NSArray<NSArray<NSString *> *> *)items;
@end
