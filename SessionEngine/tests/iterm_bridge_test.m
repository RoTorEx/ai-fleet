#import "../src/iterm_bridge.m"

@interface TestWindow : NSObject
@property(nonatomic) NSInteger tabError;
@end

@implementation TestWindow
- (id)currentTab {
    if (self.tabError) {
        @throw [NSException exceptionWithName:FleetEventError reason:nil
                                     userInfo:@{@"code": @(self.tabError)}];
    }
    return self;
}
- (id)currentSession { return self; }
- (NSString *)title { return @"Terminal tab"; }
- (NSString *)name { return @"Terminal session"; }
@end

@interface TestElements : NSObject
@property(nonatomic, copy) NSArray *items;
- (instancetype)initWithItems:(NSArray *)items;
@end

@implementation TestElements
- (instancetype)initWithItems:(NSArray *)items {
    if ((self = [super init])) _items = [items copy];
    return self;
}
- (NSArray *)get { return self.items; }
- (NSUInteger)count { return self.items.count; }
- (id)objectAtIndexedSubscript:(NSUInteger)index { return self.items[index]; }
- (id)objectWithID:(id)identifier {
    for (id item in self.items) {
        if ([[item valueForKey:@"id"] isEqual:identifier]) return item;
    }
    return nil;
}
- (NSArray *)arrayByApplyingSelector:(SEL)selector {
    return [self.items valueForKey:NSStringFromSelector(selector)];
}
@end

@interface TestSession : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic) BOOL stalled;
@end

@implementation TestSession
- (NSString *)id { return self.identifier; }
- (NSString *)tty { return @"/dev/tty"; }
- (NSString *)name { return @"Terminal session"; }
- (NSString *)variableNamed:(NSString *)name {
    if (self.stalled) {
        @throw [NSException exceptionWithName:FleetEventError reason:nil userInfo:@{@"code": @(-1712)}];
    }
    return [name isEqualToString:@"pid"] ? @"42" : nil;
}
@end

@interface TestTab : NSObject
@property(nonatomic, strong) TestElements *panes;
@property(nonatomic) BOOL disappeared;
@end

@implementation TestTab
- (NSString *)title { return @"Terminal tab"; }
- (TestElements *)sessions {
    if (self.disappeared) {
        @throw [NSException exceptionWithName:FleetEventError reason:nil userInfo:@{@"code": @(-1728)}];
    }
    return self.panes;
}
@end

@interface InventoryWindow : TestWindow
@property(nonatomic, strong) TestElements *projectTabs;
@end

@implementation InventoryWindow
- (NSInteger)id { return 21; }
- (TestElements *)tabs { return self.projectTabs; }
@end

@interface TestApplication : NSObject
@property(nonatomic, strong) TestElements *windows;
@end

@implementation TestApplication
@end

static BOOL testBatchedReads(void) {
    struct stat info;
    if (stat("/dev/tty", &info) != 0) return NO;
    TestTab *gone = [TestTab new];
    gone.disappeared = YES;
    NSMutableArray *tabs = [NSMutableArray arrayWithObject:gone];
    TestSession *first = nil;
    for (NSUInteger index = 0; index < 30; index++) {
        TestSession *session = [TestSession new];
        session.identifier = [NSString stringWithFormat:@"pane-%lu", index];
        if (index == 0) first = session;
        TestTab *tab = [TestTab new];
        tab.panes = [[TestElements alloc] initWithItems:@[session]];
        [tabs addObject:tab];
    }
    InventoryWindow *window = [InventoryWindow new];
    window.projectTabs = [[TestElements alloc] initWithItems:tabs];
    TestApplication *app = [TestApplication new];
    app.windows = [[TestElements alloc] initWithItems:@[window]];
    NSArray *devices = @[@((uint32_t)info.st_rdev)];
    NSDictionary *page = listPanes((id)app, @{@"devices": devices}, now());
    if ([page[@"panes"] count] != 0 || !page[@"next"]) return NO;
    page = listPanes((id)app, @{@"devices": devices, @"cursor": page[@"next"]}, now() + 5);
    NSArray *panes = page[@"panes"];
    if (panes.count != 30 || page[@"next"] || ![page[@"incomplete"] boolValue]) return NO;
    if (![panes.firstObject[@"tab_index"] isEqual:@1] || ![panes.lastObject[@"tab_index"] isEqual:@30]) return NO;
    first.stalled = YES;
    NSDictionary *retry = listPanes((id)app, @{@"devices": devices}, now() + 5);
    NSArray *remaining = retry[@"panes"];
    return remaining.count == 29 && [retry[@"incomplete"] boolValue]
        && [remaining.firstObject[@"tab_index"] isEqual:@2] && [remaining.lastObject[@"tab_index"] isEqual:@30];
}

int main(void) {
    @autoreleasepool {
        TestWindow *window = [TestWindow new];
        if (!windowIsNamed((id)window, @"Project window")) return 1;
        if (windowIsNamed((id)window, @"Terminal")) return 1;
        window.tabError = -1728;
        if (windowIsNamed((id)window, @"Project window")) return 1;
        window.tabError = -1743;
        @try {
            windowIsNamed((id)window, @"Project window");
            return 1;
        } @catch (NSException *error) {
            if ([error.userInfo[@"code"] integerValue] != -1743) return 1;
        }
        if (!testBatchedReads()) return 1;
        puts("iTerm bridge window title and batched read tests passed.");
        return 0;
    }
}
