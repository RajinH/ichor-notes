// Plays a scene inside the debug app and records its window. demo/make.py loads it with
// DYLD_INSERT_LIBRARIES. A scene is a text file with one command on each line.
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#include <dlfcn.h>

static NSString *g_folder;       // Where frames go.
static NSString *g_caption = @"";
static NSMutableArray *g_frames; // [seconds, file, caption]
static BOOL g_recording;

static NSWindow *panel(void) {
    for (NSWindow *w in NSApp.windows) if ([NSStringFromClass(w.class) isEqual:@"UiPanel"]) return w;
    return nil;
}

static void press(NSString *chars, unsigned short code, NSEventModifierFlags mods) {
    for (int up = 0; up < 2; up++)
        [NSApp postEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:panel().windowNumber context:nil characters:chars
            charactersIgnoringModifiers:chars isARepeat:NO keyCode:code] atStart:NO];
}

// "key d cmd shift"
static void key(NSArray<NSString *> *words) {
    static NSDictionary *codes;
    if (!codes) codes = @{ @"return": @[@"\r", @36], @"esc": @[@"\x1b", @53], @"tab": @[@"\t", @48], @"delete": @[@"\x7f", @51], @"space": @[@" ", @49],
        @"left": @[@"\uF702", @123], @"right": @[@"\uF703", @124], @"down": @[@"\uF701", @125], @"up": @[@"\uF700", @126],
        @"a": @[@"a", @0], @"d": @[@"d", @2], @"f": @[@"f", @3], @"g": @[@"g", @5], @"q": @[@"q", @12], @"t": @[@"t", @17], @"p": @[@"p", @35],
        @"k": @[@"k", @40], @"v": @[@"v", @9], @"n": @[@"n", @45], @"[": @[@"[", @33], @",": @[@",", @43] };
    NSEventModifierFlags mods = ([words containsObject:@"cmd"] ? NSEventModifierFlagCommand : 0) | ([words containsObject:@"shift"] ? NSEventModifierFlagShift : 0)
        | ([words containsObject:@"opt"] ? NSEventModifierFlagOption : 0);
    NSArray *known = codes[words[1]];
    if (known) press(known[0], [known[1] unsignedShortValue], mods);
    else fprintf(stderr, "driver.m doesn't know the key %s\n", words[1].UTF8String);
}

static NSData *shot(void) {
    CGImageRef (*grab)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    CGImageRef image = grab ? grab(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)panel().windowNumber, kCGWindowImageBoundsIgnoreFraming) : NULL;
    if (!image) return nil;
    NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CGImageRelease(image);
    return png;
}

// Keeps a frame whenever the window or the caption changes.
static void record(void) {
    NSDate *start = NSDate.date;
    NSData *last;
    NSString *said;
    while (g_recording) {
        @autoreleasepool {
            NSData *png = shot();
            NSString *caption = g_caption;
            if (png && !([png isEqual:last] && [caption isEqual:said])) {
                NSString *file = [NSString stringWithFormat:@"%04lu.png", (unsigned long)g_frames.count];
                [png writeToFile:[g_folder stringByAppendingPathComponent:file] atomically:NO];
                [g_frames addObject:@[@(-start.timeIntervalSinceNow), file, caption]];
                last = png;
                said = caption;
            }
        }
        [NSThread sleepForTimeInterval:0.06];
    }
    [g_frames addObject:@[@(-start.timeIntervalSinceNow), @"", @""]];
    [[NSJSONSerialization dataWithJSONObject:g_frames options:0 error:NULL] writeToFile:[g_folder stringByAppendingPathComponent:@"frames.json"] atomically:YES];
}

static void run(NSString *line) {
    NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
    NSString *rest = line.length > words[0].length ? [line substringFromIndex:words[0].length + 1] : @"";
    if ([words[0] isEqual:@"key"]) key(words);
    else if ([words[0] isEqual:@"say"]) g_caption = rest;
    else if ([words[0] isEqual:@"shot"]) [shot() writeToFile:[g_folder stringByAppendingPathComponent:rest] atomically:YES];
    else if ([words[0] isEqual:@"copy"]) { [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:rest forType:NSPasteboardTypeString]; }
    else if ([words[0] isEqual:@"picture"]) { // Next to the scene.
        NSString *file = [[NSProcessInfo.processInfo.environment[@"ICHOR_SCENE"] stringByDeletingLastPathComponent] stringByAppendingPathComponent:rest];
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setData:[NSData dataWithContentsOfFile:file] forType:NSPasteboardTypePNG];
    }
    else if ([words[0] isEqual:@"size"]) {
        NSRect screen = NSScreen.screens.firstObject.visibleFrame;
        NSSize size = NSMakeSize(words[1].doubleValue, words[2].doubleValue);
        [panel() setFrame:NSMakeRect(NSMidX(screen) - size.width / 2, NSMidY(screen) - size.height / 2, size.width, size.height) display:YES];
    } else fprintf(stderr, "driver.m doesn't know: %s\n", line.UTF8String);
}

__attribute__((constructor)) static void start(void) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *scene = env[@"ICHOR_SCENE"];
    g_folder = env[@"ICHOR_FRAMES"];
    if (!scene || !g_folder || ![NSProcessInfo.processInfo.processName isEqual:@"Ichor"]) return;
    g_frames = [NSMutableArray array];
    // A clipboard of its own, so it doesn't replace yours.
    method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)),
        imp_implementationWithBlock(^(id c) { (void)c; return [NSPasteboard pasteboardWithName:@"ichor-demo"]; }));
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [NSThread sleepForTimeInterval:1.2];
        dispatch_group_t recorder = dispatch_group_create();
        for (NSString *line in [[NSString stringWithContentsOfFile:scene encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"\n"]) {
            if (!line.length || [line hasPrefix:@"#"]) continue;
            if ([line hasPrefix:@"wait "]) { [NSThread sleepForTimeInterval:[line substringFromIndex:5].doubleValue]; continue; }
            if ([line isEqual:@"record"]) { g_recording = YES; dispatch_group_async(recorder, dispatch_get_global_queue(0, 0), ^{ record(); }); continue; }
            if ([line isEqual:@"stop"]) { g_recording = NO; dispatch_group_wait(recorder, DISPATCH_TIME_FOREVER); continue; }
            if ([line hasPrefix:@"drag "]) { // From x y, measured from the window's top left, and how far right.
                NSArray<NSString *> *n = [line componentsSeparatedByString:@" "];
                double x = n[1].doubleValue, y = n[2].doubleValue, by = n[3].doubleValue;
                for (int i = -1; i <= 26; i++) {
                    NSEventType type = i < 0 ? NSEventTypeMouseMoved : i == 0 ? NSEventTypeLeftMouseDown : i > 25 ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDragged;
                    dispatch_time_t now = DISPATCH_TIME_NOW;
                    dispatch_after(now, dispatch_get_global_queue(0, 0), ^{
                        NSWindow *w = panel();
                        NSPoint at = NSMakePoint(x + by * MAX(0, MIN(i, 25)) / 25, NSHeight(w.frame) - y);
                        [NSApp postEvent:[NSEvent mouseEventWithType:type location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                            windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1] atStart:NO];
                    });
                    [NSThread sleepForTimeInterval:i < 0 ? 0.5 : 0.05];
                }
                continue;
            }
            if ([line hasPrefix:@"type "]) {
                for (NSUInteger i = 5; i < line.length; i++) {
                    NSString *c = [line substringWithRange:NSMakeRange(i, 1)];
                    dispatch_sync(dispatch_get_main_queue(), ^{ press(c, 0xFF, 0); });
                    [NSThread sleepForTimeInterval:0.045];
                }
                continue;
            }
            dispatch_sync(dispatch_get_main_queue(), ^{ run(line); });
            [NSThread sleepForTimeInterval:0.2];
        }
        dispatch_sync(dispatch_get_main_queue(), ^{ key(@[@"key", @"q", @"cmd"]); });
    });
}
