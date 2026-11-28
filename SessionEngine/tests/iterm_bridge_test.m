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
        puts("iTerm bridge optional window title tests passed.");
        return 0;
    }
}
