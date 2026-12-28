#import "ShortcutsWindow.h"

@interface TLShortcutsTableOwner : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, copy) NSArray<NSArray<NSString *> *> *items;
@end

@implementation TLShortcutsTableOwner
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)self.items.count;
}
- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSString *ident = col.identifier;
    NSTableCellView *cell = [tv makeViewWithIdentifier:ident owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = ident;
        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        [cell addSubview:tf];
        cell.textField = tf;
        [NSLayoutConstraint activateConstraints:@[
            [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-2],
            [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    NSArray<NSString *> *item = self.items[(NSUInteger)row];
    cell.textField.stringValue = [ident isEqualToString:@"cmd"] ? item[0] : item[1];
    return cell;
}
@end

@implementation TLShortcutsWindow

static NSWindow *g_window;
static TLShortcutsTableOwner *g_owner;

+ (void)showWithItems:(NSArray<NSArray<NSString *> *> *)items {
    if (g_window) {
        g_owner.items = items;
        [g_window makeKeyAndOrderFront:nil];
        return;
    }
    g_owner = [[TLShortcutsTableOwner alloc] init];
    g_owner.items = items;

    NSWindow *w = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 560, 440)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    w.title = @"TroiaLens klavye kısayolları";
    w.releasedWhenClosed = NO;
    w.minSize = NSMakeSize(420, 320);

    NSTextField *note = [NSTextField wrappingLabelWithString:
        @"TroiaLens komutlarının varsayılan kısayolları. "
        @"Komutlar Eklentiler > TroiaLens menüsünden de çalıştırılabilir."];
    note.translatesAutoresizingMaskIntoConstraints = NO;

    NSTableView *table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSTableColumn *c1 = [[NSTableColumn alloc] initWithIdentifier:@"cmd"];
    c1.title = @"Komut";
    c1.width = 360;
    NSTableColumn *c2 = [[NSTableColumn alloc] initWithIdentifier:@"key"];
    c2.title = @"Kısayol";
    c2.width = 150;
    [table addTableColumn:c1];
    [table addTableColumn:c2];
    table.dataSource = g_owner;
    table.delegate = g_owner;
    table.allowsMultipleSelection = NO;
    table.usesAlternatingRowBackgroundColors = YES;

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *close = [NSButton buttonWithTitle:@"Kapat" target:self action:@selector(closeWindow:)];
    close.keyEquivalent = @"\033";
    close.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *content = w.contentView;
    [content addSubview:note];
    [content addSubview:scroll];
    [content addSubview:close];
    [NSLayoutConstraint activateConstraints:@[
        [note.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [note.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [note.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [scroll.topAnchor constraintEqualToAnchor:note.bottomAnchor constant:8],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [scroll.bottomAnchor constraintEqualToAnchor:close.topAnchor constant:-8],
        [close.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [close.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12],
    ]];

    g_window = w;
    [table reloadData];
    [w center];
    [w makeKeyAndOrderFront:nil];
}

+ (void)closeWindow:(id)sender {
    [g_window close];
}

@end
