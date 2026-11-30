#import <AppKit/AppKit.h>
#import <ScriptingBridge/ScriptingBridge.h>
#include <string.h>
#include <sys/stat.h>

// The installed iTerm scripting dictionary implements these selectors. The build
// has no dependency on iTerm being installed on the compiler's host.
@protocol FleetITermSession
- (NSString *)id;
- (NSString *)name;
- (NSString *)tty;
- (NSString *)contents;
- (NSString *)variableNamed:(NSString *)name;
- (void)select;
@end

@protocol FleetITermTab
- (SBElementArray *)sessions;
- (NSString *)title;
- (void)select;
@end

@protocol FleetITermWindow
- (NSInteger)id;
- (NSString *)name;
- (SBElementArray *)tabs;
- (id<FleetITermTab>)currentTab;
- (id<FleetITermSession>)currentSession;
- (void)select;
@end

@protocol FleetITermApplication
- (SBElementArray *)windows;
- (id<FleetITermWindow>)currentWindow;
- (BOOL)frontmost;
@end

static NSString *const FleetEventError = @"FleetAppleEvent";

@interface FleetITermErrors : NSObject <SBApplicationDelegate>
@end

@implementation FleetITermErrors
- (id)eventDidFail:(const AppleEvent *)event withError:(NSError *)error {
    (void)event;
    @throw [NSException exceptionWithName:FleetEventError reason:nil userInfo:@{@"code": @(error.code)}];
}
@end

static NSTimeInterval now(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

static void checkDeadline(NSTimeInterval deadline) {
    if (now() >= deadline) {
        @throw [NSException exceptionWithName:FleetEventError reason:nil userInfo:@{@"code": @(-1712)}];
    }
}

static BOOL timedOut(NSException *exception) {
    return [exception.userInfo[@"code"] integerValue] == -1712;
}

static BOOL missingObject(NSException *exception) {
    NSInteger code = [exception.userInfo[@"code"] integerValue];
    return code == -1728 || code == -1719 || [exception.name isEqualToString:NSRangeException];
}

static NSString *textValue(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static uint32_t rootPID(id<FleetITermSession> session) {
    id value = [session variableNamed:@"pid"];
    long long pid = [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
    return pid > 0 && pid <= UINT32_MAX ? (uint32_t)pid : 0;
}

static BOOL stillLinked(id<FleetITermSession> session, NSDictionary *pane) {
    return [textValue([session id]) isEqualToString:pane[@"id"]]
        && [textValue([session tty]) isEqualToString:pane[@"tty"]]
        && rootPID(session) == [pane[@"root_pid"] unsignedIntValue];
}

static NSDictionary *targetInWindow(id<FleetITermWindow> window, NSUInteger index, NSDictionary *pane) {
    @try {
        SBElementArray *tabs = [window tabs];
        id<FleetITermTab> tab = tabs[index];
        id<FleetITermSession> session = [[tab sessions] objectWithID:pane[@"id"]];
        if (stillLinked(session, pane)) return @{@"window": window, @"tab": tab, @"session": session};
    } @catch (NSException *exception) {
        if (!missingObject(exception)) @throw;
    }
    return nil;
}

static NSDictionary *resolve(id<FleetITermApplication> app, NSDictionary *pane, NSTimeInterval deadline) {
    SBElementArray *windows = [app windows];
    id<FleetITermWindow> window = [windows objectWithID:pane[@"window_id"]];
    NSDictionary *target = targetInWindow(window, [pane[@"tab_index"] unsignedIntegerValue], pane);
    if (target) return target;

    // A pane can move between tabs and windows after discovery. Resolve its
    // exact UUID and recheck TTY and root PID before reading or selecting it.
    for (id<FleetITermWindow> candidate in [windows get]) {
        NSUInteger tabs = [candidate tabs].count;
        for (NSUInteger index = 0; index < tabs; index++) {
            checkDeadline(deadline);
            target = targetInWindow(candidate, index, pane);
            if (target) return target;
        }
    }
    return nil;
}

static BOOL trackedDevice(id value, NSSet *devices) {
    if (![value isKindOfClass:NSString.class] || ![value hasPrefix:@"/dev/tty"]) return NO;
    struct stat info;
    return stat([value fileSystemRepresentation], &info) == 0 && S_ISCHR(info.st_mode)
        && [devices containsObject:@((uint32_t)info.st_rdev)];
}

static BOOL windowIsNamed(id<FleetITermWindow> window, NSString *name) {
    if (name.length == 0) return NO;
    @try {
        NSString *activeTab = textValue([[window currentTab] title]);
        NSString *activeSession = textValue([[window currentSession] name]);
        return activeTab && activeSession && ![activeTab hasPrefix:name] && ![activeSession hasPrefix:name];
    } @catch (NSException *exception) {
        // A window can report no current tab even though its tab list is readable.
        if (!missingObject(exception)) @throw;
        return NO;
    }
}

static NSDictionary *listPanes(id<FleetITermApplication> app, NSDictionary *input, NSTimeInterval deadline) {
    NSSet *tracked = [NSSet setWithArray:input[@"devices"]];
    NSUInteger firstWindow = [input[@"cursor"][@"window"] unsignedIntegerValue];
    NSUInteger firstTab = [input[@"cursor"][@"tab"] unsignedIntegerValue];
    NSUInteger firstPane = [input[@"cursor"][@"pane"] unsignedIntegerValue];
    NSMutableArray *rows = [NSMutableArray array];
    BOOL incomplete = NO;
    NSArray *windows = [[app windows] get];
    for (NSUInteger wi = firstWindow; wi < windows.count; wi++) {
        if (now() >= deadline) {
            return @{@"panes": rows, @"next": @{@"window": @(wi), @"tab": @0, @"pane": @0}, @"incomplete": @(incomplete)};
        }
        id<FleetITermWindow> window = windows[wi];
        NSArray *tabs;
        @try {
            tabs = [[window tabs] get];
        } @catch (NSException *exception) {
            if (!missingObject(exception) && !timedOut(exception)) @throw;
            incomplete = YES;
            continue;
        }
        NSNumber *windowID = nil;
        NSString *windowName = nil;
        BOOL named = NO;
        for (NSUInteger ti = wi == firstWindow ? firstTab : 0; ti < tabs.count; ti++) {
            if (now() >= deadline) {
                return @{@"panes": rows, @"next": @{@"window": @(wi), @"tab": @(ti), @"pane": @0}, @"incomplete": @(incomplete)};
            }
            @try {
                id<FleetITermTab> tab = tabs[ti];
                SBElementArray *sessions = [tab sessions];
                NSArray *ttys = [sessions arrayByApplyingSelector:@selector(tty)];
                NSIndexSet *matches = [ttys indexesOfObjectsPassingTest:^BOOL(id tty, NSUInteger index, BOOL *stop) {
                    (void)index;
                    (void)stop;
                    return trackedDevice(tty, tracked);
                }];
                if (matches.count == 0) continue;

                if (!windowID) {
                    windowName = textValue([window name]) ?: @"";
                    named = windowIsNamed(window, windowName);
                    windowID = @([window id]);
                }
                NSString *tabTitle = textValue([tab title]) ?: @"";
                NSArray *ids = [sessions arrayByApplyingSelector:@selector(id)];
                NSArray *names = [sessions arrayByApplyingSelector:@selector(name)];
                NSUInteger offset = wi == firstWindow && ti == firstTab ? firstPane : 0;
                for (NSUInteger index = [matches indexGreaterThanOrEqualToIndex:offset]; index != NSNotFound && index < ids.count;
                     index = [matches indexGreaterThanIndex:index]) {
                    // Finish at least the pane we resumed on. Some window and
                    // tab lookups are repeated to reconstruct its specifier.
                    if (now() >= deadline && (wi != firstWindow || ti != firstTab || index != firstPane)) {
                        return @{@"panes": rows, @"next": @{@"window": @(wi), @"tab": @(ti), @"pane": @(index)}, @"incomplete": @(incomplete)};
                    }
                    NSString *sessionID = textValue(ids[index]);
                    if (sessionID.length == 0) continue;
                    id<FleetITermSession> session = [sessions objectWithID:sessionID];
                    uint32_t pid;
                    @try {
                        pid = rootPID(session);
                    } @catch (NSException *exception) {
                        if (!missingObject(exception) && !timedOut(exception)) @throw;
                        incomplete = YES;
                        continue;
                    }
                    if (pid == 0) continue;
                    NSString *name = index < names.count ? (textValue(names[index]) ?: @"") : @"";
                    [rows addObject:@{@"id": sessionID, @"tty": ttys[index], @"root_pid": @(pid),
                        @"window_id": windowID, @"window": windowName, @"window_named": @(named),
                        @"tab": tabTitle, @"tab_index": @(ti), @"pane_index": @(index), @"name": name}];
                }
            } @catch (NSException *exception) {
                if (!missingObject(exception) && !timedOut(exception)) @throw;
                incomplete = YES;
            }
        }
    }
    return @{@"panes": rows, @"incomplete": @(incomplete)};
}

static NSString *screenTail(NSString *text) {
    NSUInteger end = text.length;
    NSUInteger minimum = end > 8192 ? end - 8192 : 0;
    if (minimum > 0 && CFStringIsSurrogateLowCharacter([text characterAtIndex:minimum])) minimum++;
    NSUInteger start = minimum;
    NSUInteger lines = 0;
    for (NSUInteger index = end; index > minimum; index--) {
        if ([text characterAtIndex:index - 1] == '\n' && ++lines == 24) {
            start = index;
            break;
        }
    }
    return [text substringFromIndex:start];
}

static NSDictionary *observe(id<FleetITermApplication> app, NSArray *panes, NSTimeInterval deadline) {
    NSMutableArray *titles = [NSMutableArray arrayWithCapacity:panes.count];
    NSMutableArray *texts = [NSMutableArray arrayWithCapacity:panes.count];
    BOOL stalled = NO;
    BOOL missing = NO;
    for (NSDictionary *pane in panes) {
        if (now() >= deadline) break;
        id title = NSNull.null;
        id text = NSNull.null;
        @try {
            // Discovery refreshes positions periodically. Skip moved panes in this
            // sample instead of searching every window for each one that moved.
            id<FleetITermWindow> window = [[app windows] objectWithID:pane[@"window_id"]];
            id<FleetITermSession> session = targetInWindow(window, [pane[@"tab_index"] unsignedIntegerValue], pane)[@"session"];
            if (session) {
                title = textValue([session name]) ?: NSNull.null;
                text = screenTail(textValue([session contents])) ?: NSNull.null;
            } else {
                missing = YES;
            }
        } @catch (NSException *exception) {
            if (!missingObject(exception) && !timedOut(exception)) @throw;
            missing |= missingObject(exception);
            stalled |= timedOut(exception);
        }
        [titles addObject:title];
        [texts addObject:text];
    }
    NSString *focused = nil;
    @try {
        if (now() < deadline && [app frontmost]) focused = textValue([[[app currentWindow] currentSession] id]);
    } @catch (NSException *exception) {
        if (!missingObject(exception) && !timedOut(exception)) @throw;
    }
    return @{@"texts": texts, @"titles": titles, @"focused": focused ?: NSNull.null,
        @"stalled": @(stalled), @"missing": @(missing)};
}

// Returns the selected window's number (its CGWindowID), or 0 when the pane was not confirmed.
// For a notification click (`background`) the pane counts as selected once it is current in its
// own window: a window on another Space, or behind another iTerm window, stays behind until the
// app fronts it by number (WindowReveal). A panel click never changes Spaces, so it still
// requires the pane to be in iTerm's current window.
static NSInteger jump(SBApplication<FleetITermApplication> *app, NSDictionary *pane, NSTimeInterval deadline) {
    BOOL background = [pane[@"background"] boolValue];
    NSDictionary *target = resolve(app, pane, deadline);
    if (!target) return 0;
    id<FleetITermWindow> window = target[@"window"];
    [window select];
    [(id<FleetITermTab>)target[@"tab"] select];
    [(id<FleetITermSession>)target[@"session"] select];
    [app activate];
    NSTimeInterval confirmation = now() + 0.25;
    do {
        id<FleetITermWindow> checked = background ? window : [app currentWindow];
        if ([[[checked currentSession] id] isEqualToString:pane[@"id"]]) {
            return [window id];
        }
        [NSThread sleepForTimeInterval:0.01];
    } while (now() < confirmation);
    return 0;
}

static NSDictionary *request(const char *operation, id input) {
    NSArray<NSRunningApplication *> *running = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.googlecode.iterm2"];
    if (running.count != 1) return @{@"error": @"No unique running iTerm2 application"};

    // Each Rust worker uses its own PID-addressed bridge. A request cannot
    // automatically start iTerm or share a delegate with the other worker.
    SBApplication<FleetITermApplication> *app = (id)[[SBApplication alloc] initWithProcessIdentifier:running.firstObject.processIdentifier];
    if (!app) return @{@"error": @"iTerm2 Apple Events are unavailable"};
    __attribute__((objc_precise_lifetime)) FleetITermErrors *errors = [FleetITermErrors new];
    app.delegate = errors;
    app.timeout = 60;
    NSTimeInterval deadline = now() + 5;

    if (strcmp(operation, "list") == 0) return @{@"value": listPanes(app, input, deadline)};
    if (strcmp(operation, "observe") == 0) return @{@"value": observe(app, input, deadline)};
    if (strcmp(operation, "jump") == 0) {
        NSInteger window = jump(app, input, deadline);
        return window > 0 ? @{@"value": @(window)} : @{@"error": @"Selected pane could not be confirmed"};
    }
    return @{@"error": @"Invalid iTerm2 operation"};
}

// Rust owns the returned C string and frees it once the response is decoded.
char *fleet_iterm_call(const char *operation, const char *arguments) {
    @autoreleasepool {
        NSDictionary *response;
        @try {
            NSData *data = [NSData dataWithBytes:arguments length:strlen(arguments)];
            id input = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL];
            response = input ? request(operation, input) : @{@"error": @"Invalid iTerm2 request"};
        } @catch (NSException *exception) {
            NSInteger code = [exception.userInfo[@"code"] integerValue];
            NSString *message = @"iTerm2 could not complete the request";
            if (code == -1743 || code == -1744) message = @"iTerm2 Automation access is unavailable";
            if (code == -1712) message = @"iTerm2 did not respond in time";
            response = @{@"error": message};
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:response options:0 error:NULL];
        if (!json) return NULL;
        char *encoded = malloc(json.length + 1);
        if (encoded) {
            memcpy(encoded, json.bytes, json.length);
            encoded[json.length] = '\0';
        }
        return encoded;
    }
}
