// Editor tests that need no window on screen. Run with ./test-editor.sh.
#include "notes_host.m"
#include <stdio.h>

static int64_t g_last_command;
static int g_failures;

uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b) {
    (void)host; (void)kind; (void)mods; (void)b;
    g_last_command = a;
    return 1;
}
uint64_t blood_ui_set_visible(uint64_t host, uint64_t visible) { (void)host; (void)visible; return 1; }
uint64_t blood_ui_hide_to_app(uint64_t host, int32_t pid) { (void)host; (void)pid; return 1; }

uint64_t blood_ui_register_hotkey(uint64_t host, uint64_t id, uint64_t code, uint64_t mods) { (void)host; (void)id; (void)code; (void)mods; return 1; }
uint64_t blood_ui_unregister_hotkey(uint64_t host, uint64_t id) { (void)host; (void)id; return 1; }

static uint64_t g_scale;
uint64_t blood_ui_set_ui_scale(uint64_t host, uint64_t milli) {
    (void)host;
    g_scale = milli;
    // Blood resizes the panel too.
    [g_notes.window setContentSize:NSMakeSize(400.0 * milli / 1000, 480.0 * milli / 1000)];
    return 1;
}

static NotesTextView *load(NSString *markdown) {
    NSData *bytes = [markdown dataUsingEncoding:NSUTF8StringEncoding];
    ichor_notes_set_text(bytes.bytes, bytes.length);
    return g_notes.editor;
}

static void expect(const char *name, NSString *want) {
    uint8_t out[4096];
    uint64_t n = ichor_notes_text(out, sizeof out);
    NSString *got = string_from(out, (size_t)n);
    if ([got isEqual:want]) { printf("ok    %s\n", name); return; }
    g_failures++;
    printf("FAIL  %s\n  want: %s\n  got:  %s\n", name, want.debugDescription.UTF8String, got.debugDescription.UTF8String);
}

static void type(NotesTextView *editor, NSString *text) {
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *key = [text substringWithRange:NSMakeRange(i, 1)];
        if ([key isEqual:@"\n"]) [editor insertNewline:nil];
        else [editor insertText:key replacementRange:editor.selectedRange];
    }
}

static void check(const char *name, BOOL passed) {
    if (!passed) g_failures++;
    printf("%s %s\n", passed ? "ok   " : "FAIL ", name);
}

static NSData *test_picture(NSInteger width, NSInteger height, NSBitmapImageFileType type) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:3
        hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(rep.bitmapData, 0x80, (size_t)(rep.bytesPerRow * height));
    return [rep representationUsingType:type properties:@{}];
}

static void test_pictures(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSData *path = [folder dataUsingEncoding:NSUTF8StringEncoding];
    ichor_notes_set_folder(path.bytes, path.length);
    NSData *png = test_picture(200, 100, NSBitmapImageFileTypePNG);
    NSString *name = save_picture(png);
    check("a picture is saved as it is", [[NSData dataWithContentsOfFile:picture_path(name)] isEqual:png] && [name hasSuffix:@".png"] && name.length == 20);
    check("the same one is saved once", [save_picture(png) isEqual:name] && [files contentsOfDirectoryAtPath:[folder stringByAppendingPathComponent:@"images"] error:NULL].count == 1);
    check("a TIFF becomes a PNG", [save_picture(test_picture(20, 10, NSBitmapImageFileTypeTIFF)) hasSuffix:@".png"]);
    check("other data isn't a picture", !save_picture([@"hello" dataUsingEncoding:NSUTF8StringEncoding]) && !save_picture([NSData data]));

    NSString *mark = [NSString stringWithFormat:@"![](images/%@)", name];
    NotesTextView *editor = load(@"");
    [editor insertPictures:@[name]];
    expect("a picture in an empty note", [mark stringByAppendingString:@"\n"]);
    check("the caret goes to the next line", editor.selectedRange.location == editor.string.length);
    NotesLayoutManager *layout = (NotesLayoutManager *)editor.layoutManager;
    NotePicture *picture = [editor.textStorage attribute:kPictured atIndex:0 effectiveRange:NULL];
    CGFloat (^tall)(void) = ^{ return NSHeight([layout lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL]); };
    CGFloat closed = tall();
    check("its line makes room for it", NSEqualSizes(picture.size, NSMakeSize(200, 100)) && closed >= 100 && closed < 115);
    editor.selectedRange = NSMakeRange(0, 0);
    check("and shows the Markdown with the caret there", tall() > closed + 10);
    [editor insertText:@"x" replacementRange:NSMakeRange(0, 0)];
    check("a line with words isn't a picture", ![editor.textStorage attribute:kPictured atIndex:1 effectiveRange:NULL] && tall() < 40);

    editor = load(@"one two\nthree");
    editor.selectedRange = NSMakeRange(3, 1);
    [editor insertPictures:@[name, name]];
    expect("pictures split a line", [NSString stringWithFormat:@"one\n%@\n%@\ntwo\nthree", mark, mark]);
    [editor.undoManager undo];
    expect("undo takes them out", @"one two\nthree");
    editor = load(@"- [ ] a\n- [ ] b");
    editor.selectedRange = NSMakeRange(3, 0);
    [editor insertPictures:@[name]];
    expect("a picture belongs to its item", [NSString stringWithFormat:@"- [ ] a\n    %@\n- [ ] b", mark]);
    editor.selectedRange = NSMakeRange(0, 0);
    [editor moveItemDown:nil];
    expect("and moves with it", [NSString stringWithFormat:@"- [ ] b\n- [ ] a\n    %@", mark]);

    editor = load([mark stringByAppendingString:@"\nafter"]);
    editor.selectedRange = NSMakeRange(mark.length + 1, 0);
    [editor deleteBackward:nil];
    expect("Backspace below a picture removes it", @"after");
    editor = load([@"a\n" stringByAppendingString:mark]);
    [editor deleteBackward:nil];
    expect("so does Backspace at its end", @"a\n");
    load([NSString stringWithFormat:@"```\n%@\n```", mark]);
    check("not in code", ![g_notes.editor.textStorage attribute:kPictured atIndex:5 effectiveRange:NULL]);
    load(@"![](images/gone.png)\n![](images/../../secret.png)\n");
    check("missing files and other folders show as text", ![g_notes.editor.textStorage attribute:kPictured atIndex:0 effectiveRange:NULL]
        && ![g_notes.editor.textStorage attribute:kPictured atIndex:25 effectiveRange:NULL]);

    picture.size = NSMakeSize(4000, 1000);
    NSSize wide = [layout sizeOf:picture];
    check("a wide picture fits the window", wide.width <= editor.textContainer.size.width && fabs(wide.width / wide.height - 4) < 0.1);
    picture.size = NSMakeSize(100, 4000);
    check("a tall one stops at a limit", [layout sizeOf:picture].height == zoomed(kPictureHeight));

    editor = load([NSString stringWithFormat:@"%@\nafter", mark]);
    [editor setWidth:120 ofPictureAt:0];
    expect("resizing writes the width", [NSString stringWithFormat:@"![|120](images/%@)\nafter", name]);
    check("and keeps the caret in place", editor.selectedRange.location == editor.string.length);
    picture = [editor.textStorage attribute:kPictured atIndex:0 effectiveRange:NULL];
    check("the picture takes it", NSEqualSizes([layout sizeOf:picture], NSMakeSize(zoomed(120), zoomed(60))));
    [editor setWidth:300 ofPictureAt:0];
    expect("again", [NSString stringWithFormat:@"![|300](images/%@)\nafter", name]);
    [editor setWidth:0 ofPictureAt:0];
    expect("and back to the usual size", [mark stringByAppendingString:@"\nafter"]);
    editor = load([NSString stringWithFormat:@"![|300](images/%@)\nafter", name]);
    [editor setWidth:80 ofPictureAt:0];
    [editor.undoManager undo];
    expect("undo brings the width back", [NSString stringWithFormat:@"![|300](images/%@)\nafter", name]);
    editor = load([NSString stringWithFormat:@"![A|B|50](images/%@)", name]);
    picture = [editor.textStorage attribute:kPictured atIndex:0 effectiveRange:NULL];
    check("a width goes after a description", picture.width == 50);
    editor = load([NSString stringWithFormat:@"- a\n![|50](images/%@)", name]);
    [editor moveItemUp:nil];
    expect("one with a width moves too", [NSString stringWithFormat:@"![|50](images/%@)\n- a", name]);

    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    [board clearContents];
    [board setData:png forType:NSPasteboardTypePNG];
    check("a copied picture is one", has_picture(board));
    [board setString:@"https://a.co/x.png" forType:NSPasteboardTypeString];
    check("even with its address", has_picture(board));
    [board setString:@"Two cells" forType:NSPasteboardTypeString];
    check("words with a picture of them aren't", !has_picture(board));
    [board clearContents];
    [board writeObjects:@[[NSURL fileURLWithPath:picture_path(name)]]];
    check("a copied picture file is one", has_picture(board));
    editor = load(@"");
    [editor pastePictures:board];
    expect("and pastes", [mark stringByAppendingString:@"\n"]);
    [board clearContents];
    [board writeObjects:@[[NSURL fileURLWithPath:@"/etc/hosts"]]];
    check("other files aren't", !has_picture(board));
    [board releaseGlobally];
    [files removeItemAtPath:folder error:NULL];
}

static void move_item(const char *name, NSString *before, NSString *word, BOOL up, NSString *after) {
    NotesTextView *editor = load(before);
    editor.selectedRange = NSMakeRange([editor.string rangeOfString:word].location, 0);
    if (up) [editor moveItemUp:nil];
    else [editor moveItemDown:nil];
    expect(name, after);
    if (editor.selectedRange.location == [editor.string rangeOfString:word].location) return;
    g_failures++;
    printf("FAIL  %s: the caret left its word\n", name);
}

static void test_moving(void) {
    move_item("an item moves up", @"- [ ] a\n- [x] b", @"b", YES, @"- [x] b\n- [ ] a");
    move_item("an item moves down", @"- [ ] a\n- [x] b\n- [ ] c", @"a", NO, @"- [x] b\n- [ ] a\n- [ ] c");
    move_item("what's under it comes along", @"- [ ] a\n    - [x] b\n        - c\n- [ ] d", @"a", NO, @"- [ ] d\n- [ ] a\n    - [x] b\n        - c");
    move_item("it goes past all of the item above", @"- [ ] a\n    - [x] b\n        - c\n- [ ] d", @"d", YES, @"- [ ] d\n- [ ] a\n    - [x] b\n        - c");
    move_item("indented items change places", @"- a\n    - b\n        - c\n    - d\n- e", @"d", YES, @"- a\n    - d\n    - b\n        - c\n- e");
    move_item("a first child goes to the parent above", @"- a\n    - b\n- c\n    - d", @"d", YES, @"- a\n    - b\n    - d\n- c");
    move_item("a last child goes to the parent below", @"- a\n    - b\n    - d\n- c", @"d", NO, @"- a\n    - b\n- c\n    - d");
    move_item("a first child stays under the only parent", @"# T\n- a\n    - b", @"b", YES, @"# T\n- a\n    - b");
    move_item("a last child stays in its list", @"- a\n    - b\n\nText", @"b", NO, @"- a\n    - b\n\nText");
    move_item("an item can go to another section", @"- one\n## Later\n- b", @"one", NO, @"## Later\n- one\n- b");
    move_item("an item stays below the title", @"# Title\n- a", @"a", YES, @"# Title\n- a");
    move_item("the first line stays", @"- a\n- b", @"a", YES, @"- a\n- b");
    move_item("the last line stays", @"- a\n- b", @"b", NO, @"- a\n- b");
    move_item("code is stepped over whole", @"- a\n```\n- x\n\ny\n```\nb", @"a", NO, @"```\n- x\n\ny\n```\n- a\nb");
    move_item("code is stepped over whole, going up", @"T\n```\n- x\n```\n- a", @"a", YES, @"T\n- a\n```\n- x\n```");
    move_item("numbers stay in order", @"9. a\n10. b", @"b", YES, @"9. b\n10. a");
    move_item("a trailing line stays last", @"- a\n- b\n", @"a", NO, @"- b\n- a\n");

    NotesTextView *editor = load(@"- a\n- b\n- c\n- d");
    editor.selectedRange = NSMakeRange(6, 5); // From "b" to the "c".
    NSString *picked = [editor.string substringWithRange:editor.selectedRange];
    [editor moveItemUp:nil];
    expect("selected items move together", @"- b\n- c\n- a\n- d");
    check("and stay selected", [[editor.string substringWithRange:editor.selectedRange] isEqual:picked]);
    [editor.undoManager undo];
    if (editor.undoManager) expect("undo puts them back", @"- a\n- b\n- c\n- d");
    for (NSString *text in @[@"Text", @"> Quote", @"", @"```\n- x\n```"]) {
        editor = load(text);
        editor.selectedRange = NSMakeRange(MIN(text.length, 5u), 0);
        check("other lines keep the usual Option-arrows", ![editor onItem]);
    }
}


static NSParagraphStyle *line_style(NotesTextView *editor, NSString *word) {
    return [editor.textStorage attribute:NSParagraphStyleAttributeName atIndex:[editor.string rangeOfString:word].location effectiveRange:NULL];
}
static BOOL runs_left(NotesTextView *editor, NSString *word) {
    NSParagraphStyle *style = line_style(editor, word);
    return style.baseWritingDirection == NSWritingDirectionRightToLeft && style.alignment == NSTextAlignmentRight;
}
// The words of a line in the order they're drawn, from left to right.
static BOOL drawn_in_order(NotesTextView *editor, NSArray<NSString *> *words) {
    CGFloat last = -1;
    for (NSString *word in words) {
        NSRange glyphs = [editor.layoutManager glyphRangeForCharacterRange:[editor.string rangeOfString:word] actualCharacterRange:NULL];
        CGFloat x = NSMinX([editor.layoutManager boundingRectForGlyphRange:glyphs inTextContainer:editor.textContainer]);
        if (x <= last) return NO;
        last = x;
    }
    return YES;
}

static void test_directions(void) {
    NotesTextView *editor = load(@"- [ ] milk @2027-01-02\n\ntext");
    check("other notes are left alone", !editor.mixed && line_style(editor, @"milk").baseWritingDirection != NSWritingDirectionRightToLeft);

    editor = load(@"# שלום\n- [ ] חלב\n- [ ] \n![](images/0123456789abcdef.png)\nEnglish שלום\n- [ ] two");
    check("Hebrew lines start on the right", runs_left(editor, @"שלום") && runs_left(editor, @"חלב"));
    check("lines without letters follow the one above", runs_left(editor, @"![]"));
    check("the first letter decides", !runs_left(editor, @"English") && !runs_left(editor, @"two"));
    editor = load(@"- [ ] 12: مهمة");
    check("Arabic after a number starts on the right", runs_left(editor, @"12"));

    editor = load(@"ab\n\n---");
    [editor insertText:@"ש" replacementRange:NSMakeRange(0, 0)];
    check("typing Hebrew first turns the line and what follows it", runs_left(editor, @"ab") && runs_left(editor, @"---"));
    [editor insertText:@"" replacementRange:NSMakeRange(0, 1)];
    check("and deleting it turns them back", !runs_left(editor, @"ab") && !runs_left(editor, @"---"));
    editor = load(@"שלום");
    editor.selectedRange = NSMakeRange(4, 0);
    type(editor, @"\n");
    check("a new line starts on the same side", ((NSParagraphStyle *)editor.typingAttributes[NSParagraphStyleAttributeName]).baseWritingDirection == NSWritingDirectionRightToLeft);

    check("a date after Arabic isn't turned around", drawn_in_order(load(@"خبز @2027-03-14"), @[@"@", @"2027", @"03", @"14", @"خبز"]));
    check("nor is code", drawn_in_order(load(@"שלום `code()`"), @[@"code", @"(", @")", @"שלום"]));
    editor = load(@"שלום\n```js\nf(\"חלב\"); // הערה\n```\n\nx");
    check("a code block runs from the left", !runs_left(editor, @"f(") && drawn_in_order(editor, @[@"f(", @"חלב", @";", @"//", @"הערה"]));
    check("and doesn't change what's below it", ((NSParagraphStyle *)[editor.textStorage attribute:NSParagraphStyleAttributeName atIndex:editor.string.length - 2 effectiveRange:NULL]).baseWritingDirection == NSWritingDirectionRightToLeft);

    // Clicks land on a checkbox wherever it's drawn: all of it, and nothing past it.
    for (NSString *text in @[@"- [ ] milk", @"    - [ ] milk", @"- [ ] חלב", @"- [ ] שלום\n    - [ ] חלב", @"- [ ] שלום\n    - [ ] abc שלום"]) {
        editor = load(text);
        NSUInteger at = [editor.string rangeOfString:@"☐" options:NSBackwardsSearch].location;
        NSRect box = [(NotesLayoutManager *)editor.layoutManager checkboxAt:at];
        BOOL right = NSWidth(box) > 15;
        for (CGFloat x = 0; x < NSWidth(editor.bounds); x++) {
            NSPoint point = [editor convertPoint:NSMakePoint(x + editor.textContainerOrigin.x, NSMidY(box) + editor.textContainerOrigin.y) toView:nil];
            NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
            if (([editor checkboxAt:click] == at) != (x >= NSMinX(box) && x < NSMaxX(box))) right = NO;
        }
        check([@"clicking the checkbox of " stringByAppendingString:[editor.string substringFromIndex:at]].UTF8String, right);
    }
    load(@"plain");
    check("the next note starts over", !editor.mixed);
}

static void hides(NSString *text, NSString *want) {
    NSString *got = hide_secrets(text, NO, NO);
    if ([got isEqual:want]) { printf("ok    hides %s\n", [want componentsSeparatedByString:@"\n"][0].UTF8String); return; }
    g_failures++;
    printf("FAIL  hiding secrets\n  want: %s\n  got:  %s\n", want.debugDescription.UTF8String, got.debugDescription.UTF8String);
}
static void leaves(NSString *text) { hides(text, text); }

// All made up. The keys are put together here so that scanners don't take them for real ones.
static void test_finding_secrets(void) {
    NSString *mixed = @"q7Rk2ZpX9vLm4TbW8sNc3HdY";
    for (NSString *start in @[@"sk-", @"sk-ant-api03-", @"sk-proj-", @"sk_live_", @"rk_test_", @"whsec_", @"glpat-", @"GOCSPX-", @"xoxb-"]) {
        NSString *key = [start stringByAppendingString:mixed];
        hides(key, [NSString stringWithFormat:@"||%@||", key]);
    }
    for (NSString *start in @[@"ghp_", @"github_pat_", @"npm_", @"hf_"]) {
        NSString *key = [start stringByAppendingString:[mixed stringByAppendingString:@"aB3dE5fG7hJ9"]];
        hides(key, [NSString stringWithFormat:@"||%@||", key]);
    }
    NSString *aws = @"AK" "IAQ7RK2ZPX9VLM4TBW";
    hides([NSString stringWithFormat:@"- [ ] rotate %@ today", aws], [NSString stringWithFormat:@"- [ ] rotate ||%@|| today", aws]);
    NSString *jwt = @"ey" "JhbGciOiJIUzI1NiJ9.ey" "JzdWIiOiIxMjM0In0.c2lnbmF0dXJl";
    hides(jwt, [NSString stringWithFormat:@"||%@||", jwt]);
    hides([@"AWS: " stringByAppendingString:@"wJalrXUt7FEMIK7MDENG/bPxRfi3CYzK9q2w"], @"AWS: ||wJalrXUt7FEMIK7MDENG/bPxRfi3CYzK9q2w||");
    hides(@"DB_PASSWORD=supersecret\nexport API_KEY=\"abc123def\"\nPORT=8080\nDEBUG_TOKEN=true", @"DB_PASSWORD=||supersecret||\nexport API_KEY=\"||abc123def||\"\nPORT=8080\nDEBUG_TOKEN=true");
    hides(@"wifi password: hunter22!", @"wifi password: ||hunter22!||");
    hides(@"\"client_secret\": \"a1b2c3d4e5\",", @"\"client_secret\": \"||a1b2c3d4e5||\",");
    hides(@"postgres://sam:hunter22@db.example.com/app", @"postgres://sam:||hunter22||@db.example.com/app");
    hides(@"a1b2c-3d4e5\nf6g7h-8i9j0\nk1l2m-3n4o5\np6q7r-8s9t0\nu1v2w-3x4y5", @"||a1b2c-3d4e5||\n||f6g7h-8i9j0||\n||k1l2m-3n4o5||\n||p6q7r-8s9t0||\n||u1v2w-3x4y5||");
    hides(@"Backup codes\n1. 1234 5678\n2. 8765 4321", @"Backup codes\n1. ||1234 5678||\n2. ||8765 4321||");
    hides(@"abandon ability able about above absent absorb abstract absurd abuse access accident",
          @"||abandon ability able about above absent absorb abstract absurd abuse access accident||");
    hides(@"-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBg\n-----END PRIVATE KEY-----\nafter", @"-----BEGIN PRIVATE KEY-----\n||MIIEvQIBADANBg||\n-----END PRIVATE KEY-----\nafter");
    hides(@"```\nTOKEN=supersecret\nif (a ||done|| b)\n```", @"```\nTOKEN=supersecret\nif (a ||done|| b)\n```");
    NSString *known = [@"sk" "-" stringByAppendingString:mixed];
    hides([NSString stringWithFormat:@"```\nkey = \"%@\"\n```", known], [NSString stringWithFormat:@"```\nkey = \"||%@||\"\n```", known]);
    check("a password manager's text is all hidden", [hide_secrets(@"correct horse", YES, NO) isEqual:@"||correct horse||"]);

    for (NSString *text in @[
        @"password: required", @"the token is refreshed every hour", @"reset password: see the wiki", @"secret: tell nobody",
        @"token = getToken()", @"const apiKey = process.env.API_KEY", @"password: string;", @"tokens: 2026-12-31",
        @"3f786850e387550fdab836ed7e6dc881de23001b", @"commit 9fceb02d0ae598e95dc970b74767f19372d61af8", @"550e8400-e29b-41d4-a716-446655440000",
        @"https://docs.google.com/document/d/1q7Rk2ZpX9vLm4TbW8sNc3HdYaB3dE5fG7hJ9/edit", @"https://youtu.be/dQw4w9WgXcQ?t=42", @"https://example.com/reset?token=abc123def",
        @"NSPasteboardTypeFileURLPromise", @"applicationDidFinishLaunching2Times", @"/Users/sam/Library/Application2Support/Ichor3", @"IMG_20261231_Screenshot_2027.png",
        @"buy milk\ncall sam\npay rent\nfix lamp\nbook gym", @"2026-12-31\n2027-01-01\n2027-01-02\n2027-01-03\n2027-01-04",
        @"PROJ-1234\nPROJ-1235\nPROJ-1236\nPROJ-1237\nPROJ-1238", @"we should buy milk and eggs then call sam about the party tomorrow", @"a||b||c", @"+44 20 7946 0958" ]) leaves(text);
}

static NSString *copied(NotesTextView *editor, NSPasteboard *board) {
    [board clearContents];
    [board declareTypes:@[NSPasteboardTypeString] owner:nil];
    [editor writeSelectionToPasteboard:board type:NSPasteboardTypeString];
    return [board stringForType:NSPasteboardTypeString];
}

static void test_hiding(void) {
    NSString *note = @"key ||abcdefghijklmnop|| end";
    NotesTextView *editor = load(note);
    BOOL (^out)(NSString *) = ^BOOL(NSString *word) {
        return [[editor.textStorage attribute:NSFontAttributeName atIndex:[editor.string rangeOfString:word].location effectiveRange:NULL] pointSize] < 1;
    };
    check("a secret shows only its ends", out(@"||") && !out(@"ab") && out(@"cdef") && out(@"lm") && !out(@"nop") && !out(@"end"));
    CGFloat wide = NSWidth([editor.layoutManager usedRectForTextContainer:editor.textContainer]);
    load(@"key ||abcdefghijklmnopqrstuvwxyznop|| end");
    check("its length doesn't show", fabs(wide - NSWidth([editor.layoutManager usedRectForTextContainer:editor.textContainer])) < 1);
    load(@"pin ||1234||");
    check("a short one shows nothing", out(@"1234"));
    load(@"```\nif (a ||done|| b)\n```\n");
    check("|| in code is left alone", !out(@"done"));

    load(note);
    NSUInteger from = 4, to = 24;
    editor.selectedRange = NSMakeRange(from, 0);
    [editor moveRight:nil];
    check("the caret steps over it", editor.selectedRange.location == to);
    [editor moveLeft:nil];
    check("and back", editor.selectedRange.location == from);
    editor.selectedRange = NSMakeRange(2, 0);
    editor.selectedRange = NSMakeRange(2, 6);
    check("a selection takes in all of it", NSMaxRange(editor.selectedRange) == to);
    editor.selectedRange = NSMakeRange(to, 0);
    [editor deleteBackward:nil];
    expect("Backspace takes all of it", @"key  end");
    load(note);
    editor.selectedRange = NSMakeRange(from, 0);
    [editor deleteForward:nil];
    expect("so does Forward Delete", @"key  end");
    load(note);
    editor.selectedRange = NSMakeRange(to, 0);
    [editor deleteWordBackward:nil];
    expect("and Option-Backspace", @"key  end");
    load(note);
    editor.selectedRange = NSMakeRange(to, 0);
    type(editor, @"x");
    check("typing right after it doesn't show it", out(@"cdef"));

    load(note);
    [editor showSecret:NSMakeRange(from, to - from)];
    check("opening it shows it", !out(@"cdef") && !out(@"||"));
    type(editor, @"qr");
    expect("and it can be changed", @"key ||abcdefghijklmnopqr|| end");
    check("while it stays open", !out(@"cdef"));
    editor.selectedRange = NSMakeRange(0, 0);
    check("leaving hides it", out(@"cdef") && editor.openedSecret.location == NSNotFound);
    [editor showSecret:NSMakeRange(from, to + 2 - from)];
    [editor hideSecret];
    check("so does closing the window", out(@"cdef") && editor.selectedRange.location == to + 2);
    [editor showSecret:NSMakeRange(from, to + 2 - from)];
    load(note);
    check("and opening another note", out(@"cdef"));

    NSRect box = [editor.layoutManager boundingRectForGlyphRange:NSMakeRange(from, to - from) inTextContainer:editor.textContainer];
    NSRange (^under)(CGFloat) = ^(CGFloat x) {
        NSPoint point = [editor convertPoint:NSMakePoint(x + editor.textContainerOrigin.x, NSMidY(box) + editor.textContainerOrigin.y) toView:nil];
        return [editor secretUnder:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1]];
    };
    BOOL all = YES;
    for (CGFloat x = NSMinX(box) + 1; x < NSMaxX(box) - 1; x++) all = all && under(x).location == from;
    check("a click anywhere on it finds it", all && NSWidth(box) > 60);
    check("and not beside it", under(NSMinX(box) - 3).location == NSNotFound && under(NSMaxX(box) + 3).location == NSNotFound);

    NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
    [editor selectAll:nil];
    check("copying gives the real value", [copied(editor, board) isEqual:@"key abcdefghijklmnop end"]);
    check("and asks clipboard histories to skip it", [board availableTypeFromArray:@[kConcealed]] != nil);
    check("pasting it back keeps it hidden", [[editor incoming:board] isEqual:note]);
    load(@"plain");
    [editor selectAll:nil];
    (void)copied(editor, board);
    check("other text copies as usual", [board availableTypeFromArray:@[kConcealed]] == nil);
    [board declareTypes:@[NSPasteboardTypeString, kConcealed] owner:nil];
    [board setString:@"correct horse" forType:NSPasteboardTypeString];
    [board setString:@"" forType:kConcealed];
    check("a password manager's text comes in hidden", [[editor incoming:board] isEqual:@"||correct horse||"]);
    [board releaseGlobally];

    load(@"code hunter22 ok");
    editor.selectedRange = NSMakeRange(7, 0);
    [editor toggleSecret:nil];
    expect("Hide Text hides the word at the caret", @"code ||hunter22|| ok");
    [editor toggleSecret:nil];
    expect("and again takes the bars off", @"code hunter22 ok");
}

// Without a window, AppKit doesn't type what the editor leaves to it, so this does.
static void press(NotesTextView *editor, unsigned short code, NSEventModifierFlags mods) {
    BOOL types = (code == 49 || code == 36) && (editor.list || editor.picker);
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:0 windowNumber:0
                                       context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:code];
    if (!types) { [editor keyDown:event]; return; }
    if (![editor pickerTakes:event]) type(editor, code == 49 ? @" " : @"\n");
}

static void test_dates(void) {
    NSDate *today = make_day(2026, 12, 30); // A Wednesday.
    NSDictionary *want = @{ @"": @"2026-12-30", @"tod": @"2026-12-30", @"tom": @"2026-12-31", @"tomorrow": @"2026-12-31", @"fri": @"2027-01-01",
        @"wed": @"2027-01-06", @"+3": @"2027-01-02", @"3d": @"2027-01-02", @"2w": @"2027-01-13", @"jan 5": @"2027-01-05", @"jan5": @"2027-01-05",
        @"January 5": @"2027-01-05", @"dec 30": @"2026-12-30", @"dec 1": @"2027-12-01", @"dec": @"2026-12-30", @"feb": @"2027-02-01",
        @"feb 29": @"2028-02-29", @"15": @"2027-01-15", @"31": @"2026-12-31", @"2027-03-04": @"2027-03-04", @"may": @"2027-05-01" };
    for (NSString *typed in want) {
        BOOL complete;
        NSDate *day = read_day(typed, today, &complete);
        if ([want[typed] isEqual:day ? iso(day) : @"none"]) continue;
        g_failures++;
        printf("FAIL  @%s gives %s, not %s\n", typed.UTF8String, day ? iso(day).UTF8String : "none", [want[typed] UTF8String]);
    }
    for (NSString *typed in @[@"sam", @"feb 30", @"2027-13-01", @"32", @"hello", @"fri lunch", @"99999d"]) {
        BOOL complete;
        if (read_day(typed, today, &complete)) { g_failures++; printf("FAIL  @%s shouldn't be a date\n", typed.UTF8String); }
    }
    printf("ok    reading dates\n");
}

static void test_picker(void) {
    NSString *day = iso(day_after(start_of_today(), 8)), *tomorrow = iso(day_after(start_of_today(), 1));
    NotesTextView *editor = load(@"");
    type(editor, @"Pay rent @");
    check("@ opens the picker", editor.picker != nil && [editor.picker.day isEqual:start_of_today()]);
    press(editor, 125, 0); press(editor, 124, 0); press(editor, 36, 0);
    expect("arrows and Return pick a day", [@"Pay rent @" stringByAppendingString:day]);
    check("picking closes it", editor.picker == nil);
    type(load(@""), @"@tomorrow");
    press(editor, 49, 0);
    expect("Space accepts a typed day", [NSString stringWithFormat:@"@%@ ", tomorrow]);
    type(load(@""), @"ask @sam");
    check("a name isn't a date", editor.picker == nil);
    type(load(@""), @"me@");
    check("an address isn't a date", editor.picker == nil);
    type(load(@""), @"@");
    press(editor, 53, 0);
    expect("Escape leaves the @", @"@");
    check("Escape closes it", editor.picker == nil);
    load(@"- [ ] Rent @2027-01-02 now").selectedRange = NSMakeRange(10, 0);
    [editor addDue:nil];
    check("Command-D opens the date at the caret", [iso(editor.picker.day) isEqual:@"2027-01-02"]);
    press(editor, 124, 0); press(editor, 36, 0);
    expect("and changes it", @"- [ ] Rent @2027-01-03 now");
    [editor closePicker];
    load(@"Rent");
    [editor addDue:nil];
    press(editor, 48, 0);
    expect("Command-D adds a date", [@"Rent @" stringByAppendingString:iso(start_of_today())]);
}

static void test_picker_words(void) {
    NotesTextView *editor = load(@"Rent @tomorrow");
    editor.selectedRange = NSMakeRange(14, 0);
    [editor addDue:nil];
    press(editor, 36, 0);
    expect("Command-D reads a typed day", [@"Rent @" stringByAppendingString:iso(day_after(start_of_today(), 1))]);
}

static void test_tags(void) {
    NSString *(^tag)(NotesTextView *, NSUInteger) = ^(NotesTextView *view, NSUInteger at) {
        return (NSString *)[view.textStorage attribute:kTagged atIndex:at effectiveRange:NULL];
    };
    NotesTextView *editor = load(@"Ask @raven me@work.com @2027-01-02 (@Zoë) `@code`");
    check("a tag is marked", [tag(editor, 5) isEqual:@"@raven"] && !tag(editor, 2) && !tag(editor, 10));
    check("addresses, dates and code aren't tags", !tag(editor, 14) && !tag(editor, 24) && !tag(editor, 44));
    check("a tag can be in parentheses", [tag(editor, 37) isEqual:@"@Zoë"]);
    editor.selectedRange = NSMakeRange(0, 0);
    g_last_command = 0;
    editor.selectedRange = NSMakeRange(10, 0);
    [editor openLink:nil];
    check("Command-O on a tag searches for it", g_last_command == CommandTagged && [g_notes.captured isEqual:@"@raven"]);
    load(@"# Plan\n- [ ] One\n\nLast");
    ichor_notes_go_to(1);
    check("a result opens at its line", NSEqualRanges(g_notes.editor.selectedRange, NSMakeRange(12, 0)));
    ichor_notes_go_to(3);
    check("or the last line", g_notes.editor.selectedRange.location == g_notes.editor.string.length);
    ichor_notes_go_to(9);
    check("or as far as there is", g_notes.editor.selectedRange.location == g_notes.editor.string.length);
}

static void test_speech(void) {
    BOOL (^italic)(NSUInteger) = ^BOOL(NSUInteger at) {
        NSFont *font = [g_notes.editor.textStorage attribute:NSFontAttributeName atIndex:at effectiveRange:NULL];
        return ([NSFontManager.sharedFontManager traitsOfFont:font] & NSItalicFontMask) != 0;
    };
    NSColor *(^ink)(NSUInteger) = ^(NSUInteger at) {
        return (NSColor *)[g_notes.editor.textStorage attribute:NSForegroundColorAttributeName atIndex:at effectiveRange:NULL];
    };
    load(@"Say \"hi all\" now");
    check("words in quotes are styled", italic(5) && italic(10) && [ink(5) isEqual:rgb(kLook.code)] && [ink(4) isEqual:rgb(kLook.faint)] && [ink(11) isEqual:rgb(kLook.faint)]);
    check("words around quotes are plain", !italic(0) && !italic(4) && !italic(13));
    expect("quotes are saved as typed", @"Say \"hi all\" now");
    load(@"Say “hi” now");
    check("curly quotes are styled", italic(5) && !italic(9));
    load(@"5\" by 7\" card");
    check("inches aren't quotes", !italic(4) && !italic(8));
    load(@"An \"open one\nand \" more");
    check("quotes end on their own line", !italic(5) && !italic(14));
    load(@"`a \"b\" c`");
    check("quotes in code are code", !italic(4) && [ink(4) isEqual:rgb(kLook.code)]);
    load(@"- [x] a \"b\" c");
    check("a done item stays quiet", italic(5) && [ink(5) isEqual:rgb(kLook.faint)]);
}

static void test_code(void) {
    NSColor *(^ink)(NSUInteger) = ^(NSUInteger at) {
        return (NSColor *)[g_notes.editor.textStorage attribute:NSForegroundColorAttributeName atIndex:at effectiveRange:NULL];
    };
    BOOL (^block)(NSUInteger) = ^BOOL(NSUInteger at) { return [g_notes.editor.textStorage attribute:kCodeBlock atIndex:at effectiveRange:NULL] != nil; };

    NSString *note = @"Hi\n```js\nconst a = `x` // go\n- [ ] @me \"q\" 12\n```\nBye @me";
    NotesTextView *editor = load(note);
    expect("code is saved as typed", note);
    NSUInteger (^at)(NSString *) = ^(NSString *word) { return [editor.string rangeOfString:word].location; };
    check("a block runs from fence to fence, even with a ` in it", !block(0) && block(at(@"```js")) && block(at(@"12")) && !block(at(@"Bye")));
    check("code is colored", [ink(at(@"const")) isEqual:rgb(kLook.accent)] && [ink(at(@"a =")) isEqual:rgb(kLook.ink)]
        && [ink(at(@"x`")) isEqual:rgb(kLook.code)] && [ink(at(@"// go")) isEqual:rgb(kLook.faint)] && [ink(at(@"12")) isEqual:rgb(kLook.code)]);
    check("tags in code are text", ![editor.textStorage attribute:kTagged atIndex:at(@"@me") effectiveRange:NULL]
        && [editor.textStorage attribute:kTagged atIndex:editor.string.length - 1 effectiveRange:NULL]);
    check("the marks hide outside the block", [ink(at(@"```js")) isEqual:NSColor.clearColor]);
    CGFloat (^height)(void) = ^{ [editor.layoutManager ensureLayoutForTextContainer:editor.textContainer];
        return NSHeight([editor.layoutManager usedRectForTextContainer:editor.textContainer]); };
    CGFloat closed = height();
    editor.selectedRange = NSMakeRange(at(@"const"), 0);
    check("and show inside it", [ink(at(@"```js")) isEqual:rgb(kLook.faint)]);
    check("without moving anything", fabs(height() - closed) < 0.5);
    check("words stay as typed", !editor.continuousSpellCheckingEnabled && !editor.automaticSpellingCorrectionEnabled && !editor.automaticTextReplacementEnabled);
    editor.selectedRange = NSMakeRange(at(@"const"), 0);
    [editor toggleTask:nil]; [editor toggleBold:nil]; [editor addDue:nil];
    expect("list, bold and date keys leave code alone", note);

    type(load(@"- [ ] Task below\n"), @"```");
    expect("typing ``` closes the block", @"- [ ] Task below\n```\n```");
    editor = load(@"\n- [ ] Below");
    editor.selectedRange = NSMakeRange(0, 0);
    type(editor, @"```js\nif (a) {\nb\n}\nc\n```\nDone");
    expect("typing a whole block", @"```js\nif (a) {\n    b\n}\nc\n```\nDone\n- [ ] Below");
    type(load(@"Use "), @"`a` now");
    expect("inline code is left alone", @"Use `a` now");

    load(@"```\nmeet with Sam\n```\n```\nlet a = 1\n```");
    check("plain words aren't keywords", [ink(9) isEqual:rgb(kLook.ink)] && [ink(26) isEqual:rgb(kLook.accent)]);

    editor = load(@"```\na\n  b\nc\n```");
    editor.selectedRange = NSMakeRange(4, 0);
    [editor insertTab:nil];
    expect("Tab indents by the code's own step", @"```\n  a\n  b\nc\n```");
    editor.selectedRange = NSMakeRange(4, 9);
    [editor insertTab:nil];
    expect("Tab moves several lines", @"```\n    a\n    b\n  c\n```");
    [editor insertBacktab:nil]; [editor insertBacktab:nil];
    expect("Shift-Tab moves them back", @"```\na\nb\nc\n```");
    [editor.undoManager undo];

    editor = load(@"```\n1. x\n```");
    editor.selectedRange = NSMakeRange(8, 0);
    type(editor, @"\n- y");
    expect("lists don't continue in code", @"```\n1. x\n- y\n```");
    editor = load(@"```\n```\nEnd");
    editor.selectedRange = NSMakeRange(7, 0);
    type(editor, @"\n- [] a");
    expect("the line after a block is a note again", @"```\n```\n- [ ] a\nEnd");
    for (NSString *odd in @[@"```", @"```\n", @"```\nx", @"```\n\n```", @"```a```\nb", @"```\n```\n```\n```", @"````\n"]) {
        editor = load(odd);
        for (NSUInteger i = 0; i <= editor.string.length; i++) { editor.selectedRange = NSMakeRange(i, 0); (void)[editor codeAt:i]; }
        expect("odd blocks survive", odd);
    }
}

// Typing styles only the lines around it. Whatever is done to a note, that has to look the same as
// styling all of it.
static void test_partial_styling(void) {
    NSArray<NSString *> *bits = @[@"a", @" ", @"\n", @"```", @"```js\n", @"\n```\n", @"# Big\n", @"**b**", @"*", @"\"q\"", @"@raven ", @"@2027-01-02", @"[x](https://a.co)",
        @"https://b.co/c", @"`", @"☐ Do\n", @"☑ Done\n", @"> q\n", @"• li\n", @"1. n\n", @"const x = 1 // y\n", @"\n\n", @"www.c.co\n", @"é🎉"];
    NotesTextView *editor = load(@"# T\n- [ ] One\n```\nlet a = 1\n```\nEnd");
    NSTextStorage *storage = editor.textStorage;
    srandom(11);
    for (int i = 0; i < 6000; i++) @autoreleasepool {
        NSUInteger length = editor.string.length, at = (NSUInteger)random() % (length + 1);
        long act = random() % 10;
        NSRange range = [editor.string rangeOfComposedCharacterSequencesForRange:NSMakeRange(at, MIN((NSUInteger)random() % 12, length - at))];
        if (act < 5) [editor replace:NSMakeRange(range.location, 0) with:bits[(NSUInteger)random() % bits.count]];
        else if (act < 7) [editor replace:range with:@""];
        else if (act < 8) [editor replace:range with:bits[(NSUInteger)random() % bits.count]];
        else if (act < 9) editor.selectedRange = NSMakeRange(range.location, 0);
        else editor.selectedRange = range;
        if (length > 400) load(i % 2 ? @"```\nx\n```\n# A\n- [ ] B" : @"");
        NSAttributedString *partial = [storage copy];
        [editor restyle];
        if ([partial isEqualToAttributedString:storage]) continue;
        g_failures++;
        NSUInteger bad = 0;
        while (bad < storage.length && [[partial attributesAtIndex:bad effectiveRange:NULL] isEqual:[storage attributesAtIndex:bad effectiveRange:NULL]]) bad++;
        printf("FAIL  step %d (act %ld) differs at %lu, caret %s, in %s\n%s\n%s\n", i, act, bad, NSStringFromRange(editor.selectedRange).UTF8String, storage.string.debugDescription.UTF8String,
            [partial attributesAtIndex:bad effectiveRange:NULL].description.UTF8String, [storage attributesAtIndex:bad effectiveRange:NULL].description.UTF8String);
        return;
    }
    printf("ok    styling a part matches styling it all\n");
}

static void test_links(void) {
    NSDictionary *names = @{ @"https://acme.atlassian.net/browse/WEB-42?x=1": @"WEB-42", @"https://linear.app/acme/issue/ENG-7/fix-the-thing": @"ENG-7",
        @"https://github.com/acme/app/pull/45/files": @"app#45", @"https://gitlab.com/a/b/-/issues/3": @"b#3",
        @"https://www.notion.so/acme/Launch-Plan-0123456789abcdef0123456789abcdef": @"Launch Plan",
        @"https://docs.google.com/document/d/1AbC/edit": @"docs.google.com", @"https://example.com": @"example.com" };
    for (NSString *link in names) {
        NSString *got = link_name(link);
        if (![got isEqual:names[link]]) { g_failures++; printf("FAIL  %s is named %s\n", link.UTF8String, got.UTF8String); }
    }
    NSURL *(^hidden)(NotesTextView *, NSUInteger) = ^(NotesTextView *view, NSUInteger at) {
        return [[view.textStorage attribute:NSFontAttributeName atIndex:at effectiveRange:NULL] pointSize] < 1 ? [NSURL URLWithString:@"x:"] : nil;
    };
    NotesTextView *editor = load(@"See [WEB-42](https://a.co/WEB-42) now");
    check("a link shows only its words", hidden(editor, 4) && !hidden(editor, 5) && hidden(editor, 11) && hidden(editor, 31) && !hidden(editor, 33));
    check("the words are the link", [[editor.textStorage attribute:NSLinkAttributeName atIndex:6 effectiveRange:NULL] isEqual:[NSURL URLWithString:@"https://a.co/WEB-42"]]);
    check("Command-O finds it from anywhere on the line", [[editor linkForCaret].absoluteString isEqual:@"https://a.co/WEB-42"]);
    editor.selectedRange = NSMakeRange(7, 0);
    check("the caret opens it up", !hidden(editor, 4) && !hidden(editor, 20));
    [editor addLink:nil];
    check("Command-K picks out the words", NSEqualRanges(editor.selectedRange, NSMakeRange(5, 6)));
    type(editor, @"Bug");
    [editor insertTab:nil];
    check("Tab goes to the address", [[editor.string substringWithRange:editor.selectedRange] isEqual:@"https://a.co/WEB-42"]);
    [editor insertNewline:nil];
    type(editor, @"!");
    expect("Return leaves the link", @"See [Bug](https://a.co/WEB-42)! now");

    [editor insertLink:@"https://a.co" words:@"" over:NSMakeRange(editor.string.length, 0)];
    expect("a link gets a name", @"See [Bug](https://a.co/WEB-42)! now[a.co](https://a.co)");
    load(@"plan");
    [editor insertLink:nil words:@"plan" over:NSMakeRange(0, 4)];
    type(editor, @"https://b.co");
    expect("a link without an address waits for one", @"[plan](https://b.co)");
    check("only a whole address counts", !lone_link(@"see https://a.co") && !lone_link(@"plain") && [lone_link(@" https://a.co/x_(y) ") isEqual:@"https://a.co/x_%28y%29"]);
}

@interface TestPanel : NSPanel
@end
@implementation TestPanel
- (BOOL)canBecomeMainWindow { return NO; }
@end

static void test_tiling(void) {
    TestPanel *panel = [[TestPanel alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    allow_tiling(panel);
    check("window managers see a standard main window", panel.canBecomeMainWindow
        && [panel.accessibilitySubrole isEqual:NSAccessibilityStandardWindowSubrole]);
}

// Stands in for Blood's answer.
static void suggest(NSString *typed, NSString *tags) {
    NSData *a = [typed dataUsingEncoding:NSUTF8StringEncoding], *b = [tags dataUsingEncoding:NSUTF8StringEncoding];
    ichor_notes_suggest(a.bytes, a.length, b.bytes, b.length);
}

static void test_suggestions(void) {
    NSString *friday = iso(read_day(@"fri", start_of_today(), &(BOOL){ NO }));
    NotesTextView *editor = load(@"");
    g_last_command = 0;
    type(editor, @"Ask @");
    check("@ asks for tags", g_last_command == CommandTagStarted);
    suggest(@"", @"raven\ngym\nlaunch\nzoe");
    check("the calendar lists a few", editor.picker.tags.count == 3 && !editor.list);
    press(editor, 125, 0);
    check("and keeps the arrow keys", [editor.picker.day isEqual:day_after(start_of_today(), 7)] && editor.picker.tags.count == 3);
    editor.picker.pickTag(@"gym");
    expect("clicking one adds it", @"Ask @gym");
    check("and closes the calendar", !editor.picker && !editor.list);

    type(load(@""), @"@r");
    uint8_t out[8];
    check("Blood can read what's typed", ichor_notes_tag_typed(out, sizeof out) == 1 && out[0] == 'r');
    check("letters swap the calendar for a list", !editor.picker && g_last_command == CommandTagTyped);
    suggest(@"", @"wrong");
    check("an old answer is ignored", !editor.list);
    suggest(@"r", @"raven\nrent\ncareer");
    check("the best tag comes first", [[editor.list wordsIn:0] isEqual:@"@raven"] && editor.list.picked == 0);
    press(editor, 126, 0); press(editor, 125, 0); press(editor, 125, 0); press(editor, 125, 0); press(editor, 126, 0);
    check("up and down stop at the ends", editor.list.picked == 1);
    press(editor, 36, 0);
    expect("Return adds the picked one", @"@rent");

    type(load(@""), @"@Rav");
    suggest(@"Rav", @"raven");
    press(editor, 48, 0);
    expect("Tab does too, as it's spelled elsewhere", @"@raven");

    type(load(@""), @"@ra");
    suggest(@"ra", @"raven");
    press(editor, 49, 0);
    expect("Space never finishes a tag", @"@ra ");
    type(editor, @"b");
    check("and ends it", !editor.list && !editor.picker);
    type(load(@""), @"@ra");
    suggest(@"ra", @"raven");
    press(editor, 53, 0);
    expect("Escape keeps what's typed", @"@ra");
    check("and closes the list", !editor.list);
    type(load(@""), @"@raven");
    suggest(@"raven", @"raven\nravender");
    press(editor, 36, 0);
    check("Return after a whole tag starts a new line", !editor.list && [editor.string hasPrefix:@"@raven"] && editor.string.length > 6);

    type(load(@""), @"@fri");
    suggest(@"fri", @"friends\nfridge");
    check("a whole day comes before tags", ![editor.list tagIn:0] && [[editor.list tagIn:1] isEqual:@"friends"]);
    press(editor, 36, 0);
    expect("and Return picks it", [@"@" stringByAppendingString:friday]);
    type(load(@""), @"@fri");
    press(editor, 49, 0);
    expect("Space too, even before the tags come", [NSString stringWithFormat:@"@%@ ", friday]);
    type(load(@""), @"@fri");
    suggest(@"fri", @"friends");
    press(editor, 125, 0); press(editor, 49, 0);
    expect("but not once a tag is picked", @"@fri ");
    type(load(@""), @"@t");
    suggest(@"t", @"a1\na2\na3\na4\na5\na6");
    check("part of a day comes after tags", [editor.list count] == 6 && ![editor.list tagIn:5] && [[editor.list tagIn:0] isEqual:@"a1"]);
    type(load(@""), @"@jan 5");
    check("a day with a space is still a day", editor.list.dayFirst && [iso(editor.list.day) hasSuffix:@"-01-05"]);
    type(load(@""), @"@2w");
    check("digits keep the calendar", editor.picker && !editor.list);

    // Return can come before the answer.
    type(load(@""), @"@ra");
    press(editor, 36, 0);
    expect("an early Return waits", @"@ra");
    suggest(@"ra", @"raven");
    expect("for the best tag", @"@raven");
    type(load(@""), @"@new");
    press(editor, 36, 0);
    suggest(@"new", @"");
    expect("or starts a new line when there's none", @"@new\n");
    type(load(@""), @"@r");
    suggest(@"r", @"raven");
    [editor deleteBackward:nil];
    check("deleting back to the @ brings the calendar back", editor.picker && !editor.list && !editor.picker.tags.count);
    suggest(@"", @"raven");
    check("with its tags", editor.picker.tags.count == 1);

    [load(@"Rent ") addDue:nil];
    suggest(@"", @"raven");
    check("Command-D only asks for a day", editor.picker && editor.picker.tags.count == 0);
    [editor closePicker];

    // Near the bottom it opens upward, and it never leaves the window.
    NSString *names = @"a1\na2\na3\na4\na5\nthis-is-a-very-long-tag-name-that-never-ends-at-all";
    for (int lines = 0; lines < 24; lines++) {
        type(load([@"" stringByPaddingToLength:(NSUInteger)lines withString:@"\n" startingAtIndex:0]), @"Some words @a");
        suggest(@"a", names);
        NSRect mark = [editor markIn:editor.list.superview];
        if (!NSContainsRect(editor.list.superview.bounds, editor.list.frame) || NSIntersectsRect(NSInsetRect(mark, 0, 1), editor.list.frame)) {
            check("the list fits beside the @", NO);
            break;
        }
    }
    [editor closePicker];
}

static void test_goal_dates(void) {
    uint8_t out[10];
    const char *good = "2027-03-15";
    if (ichor_notes_read_day((const uint8_t *)good, 10, out, 10) != 10 || memcmp(out, good, 10)) { g_failures++; printf("FAIL  a goal's date\n"); }
    for (NSString *bad in @[@"", @"soonish", @"feb 31"]) {
        if (ichor_notes_read_day((const uint8_t *)bad.UTF8String, bad.length, out, 10)) { g_failures++; printf("FAIL  \"%s\" isn't a date\n", bad.UTF8String); }
    }
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 400, 480) styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:YES];
        panel.contentView.wantsLayer = YES;
        attach(panel, 1, 46, 34, 95);

        NSString *note = @"# Plan\n- [ ] One\n    - [x] Two\n- Bullet\n1. First\n\n```\n- [ ] code\n```\nCafé 🎉 – done";
        load(note);
        expect("markdown round trip", note);
        load(@"- [ ]\n- [X] Loud\r\n- [ ]nope");
        expect("loose checkboxes are tidied", @"- [ ] \n- [x] Loud\n- [ ]nope");

        type(load(@""), @"[] Milk\nEggs\n\nBye");
        expect("typing a checklist", @"- [ ] Milk\n- [ ] Eggs\nBye");
        type(load(@""), @"- [ ] a");
        expect("typing a Markdown checkbox", @"- [ ] a");
        type(load(@""), @"- a\nb");
        expect("typing bullets", @"- a\n- b");
        type(load(@"9. a"), @"\nb");
        expect("numbered lists count up", @"9. a\n10. b");
        type(load(@"- [x] a"), @"\nb");
        expect("the item after a done one starts open", @"- [x] a\n- [ ] b");

        test_goal_dates();
        test_moving();
        test_pictures();
        test_directions();
        test_finding_secrets();
        test_hiding();
        NotesTextView *editor = load(@"- [ ] ab");
        editor.selectedRange = NSMakeRange(3, 0);
        type(editor, @"\n");
        expect("Return splits an item", @"- [ ] a\n- [ ] b");

        editor = load(@"- [ ] a");
        editor.selectedRange = NSMakeRange(2, 0);
        [editor deleteBackward:nil];
        expect("Backspace removes the whole marker", @"a");

        editor = load(@"Call Sam");
        [editor toggleTask:nil];
        expect("Command-L makes a task", @"- [ ] Call Sam");
        [editor toggleDone:nil];
        expect("Command-Return checks it", @"- [x] Call Sam");
        [editor toggleTask:nil];
        expect("Command-L removes the checkbox", @"Call Sam");
        if (editor.selectedRange.location != editor.string.length) { g_failures++; printf("FAIL  caret stays at the end\n"); }

        editor = load(@"- [ ] a");
        [editor insertTab:nil];
        expect("Tab indents an item", @"    - [ ] a");
        [editor insertBacktab:nil];
        expect("Shift-Tab brings it back", @"- [ ] a");

        editor = load(@"make bold");
        editor.selectedRange = NSMakeRange(5, 4);
        [editor toggleBold:nil];
        expect("bold", @"make **bold**");
        [editor toggleBold:nil];
        expect("bold again", @"make bold");

        editor = load(@"- [ ] a\n- [x] b");
        [editor selectAll:nil];
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        [board declareTypes:@[NSPasteboardTypeString] owner:nil];
        [editor writeSelectionToPasteboard:board type:NSPasteboardTypeString];
        NSString *copied = [board stringForType:NSPasteboardTypeString];
        if (![copied isEqual:@"- [ ] a\n- [x] b"]) { g_failures++; printf("FAIL  copy as Markdown: %s\n", copied.UTF8String); }
        [board releaseGlobally];

        load([@"" stringByPaddingToLength:5000 withString:@"x" startingAtIndex:0]);
        uint8_t small[8] = { 7 };
        if (ichor_notes_text(small, sizeof small) != 5000 || small[0] != 7) { g_failures++; printf("FAIL  short buffer\n"); }

        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        editor = load(@"- [ ] a\nb");
        for (int i = 0; i < 20; i++) [g_notes zoomIn:nil];
        NSFont *font = [editor.textStorage attribute:NSFontAttributeName atIndex:editor.string.length - 1 effectiveRange:NULL];
        BOOL big = g_zoom == 160 && g_scale == 1600 && fabs(font.pointSize - 20.8) < 0.01 && [defaults integerForKey:kZoomSetting] == 160
            && NSEqualSizes(panel.contentView.bounds.size, NSMakeSize(400, 480)) && fabs(NSMinY(g_notes.scroll.frame) - 54.4) < 0.01;
        for (int i = 0; i < 20; i++) [g_notes zoomOut:nil];
        BOOL tiny = g_zoom == 80;
        [g_notes actualSize:nil];
        [defaults removeObjectForKey:kZoomSetting];
        if (big && tiny && g_zoom == 100 && g_scale == 1000) printf("ok    zoom\n");
        else { g_failures++; printf("FAIL  zoom\n"); }
        expect("zoom leaves the text alone", @"- [ ] a\nb");

        editor = load(@"# Plan\n- [ ] One\n- [x] Two\n- Bullet");
        NSFont *mono = [editor.textStorage attribute:NSFontAttributeName atIndex:editor.string.length - 1 effectiveRange:NULL];
        CGFloat cell = [@"0" sizeWithAttributes:@{ NSFontAttributeName: mono }].width;
        // Words line up with "[ ] " in front of them.
        NSUInteger one = [editor.layoutManager glyphIndexForCharacterAtIndex:[editor.string rangeOfString:@"One"].location];
        NSUInteger two = [editor.layoutManager glyphIndexForCharacterAtIndex:[editor.string rangeOfString:@"Two"].location];
        CGFloat indent = [editor.layoutManager locationForGlyphAtIndex:one].x - editor.textContainer.lineFragmentPadding;
        CGFloat done = [editor.layoutManager locationForGlyphAtIndex:two].x - editor.textContainer.lineFragmentPadding;
        BOOL grid = mono.fixedPitch && fabs(indent - 4 * cell) < 0.5 && fabs(done - indent) < 0.5;
        if (grid) printf("ok    character grid\n");
        else { g_failures++; printf("FAIL  character grid: indent %f, cell %f\n", indent, cell); }

        // The caret starts at the end, so the heading's marks are hidden until it moves there.
        CGFloat (^size)(NSUInteger) = ^(NSUInteger at) {
            return ((NSFont *)[editor.textStorage attribute:NSFontAttributeName atIndex:at effectiveRange:NULL]).pointSize;
        };
        BOOL hidden = size(0) < 1 && size(2) == 22;
        editor.selectedRange = NSMakeRange(4, 0);
        BOOL shown = size(0) == 22 && size(2) == 22;
        editor.selectedRange = NSMakeRange(editor.string.length, 0);
        if (hidden && shown && size(0) < 1) printf("ok    heading marks show on the caret's line\n");
        else { g_failures++; printf("FAIL  heading marks show on the caret's line\n"); }
        expect("styling leaves the text alone", @"# Plan\n- [ ] One\n- [x] Two\n- Bullet");

        NSMenuItem *level = [[NSMenuItem alloc] init];
        editor = load(@"Plan");
        level.tag = 2;
        [editor toggleHeading:level];
        expect("Command-2 makes a heading", @"## Plan");
        level.tag = 1;
        [editor toggleHeading:level];
        expect("Command-1 changes its level", @"# Plan");
        [editor toggleHeading:level];
        expect("Command-1 again makes it plain", @"Plan");
        type(load(@"# Plan"), @"\nnext");
        expect("Return after a heading starts plain text", @"# Plan\nnext");
        editor = load(@"    - [ ] Plan");
        [editor toggleHeading:level];
        expect("a task can become a heading", @"# Plan");
        [editor toggleTask:nil];
        expect("a heading can become a task", @"- [ ] Plan");

        type(load(@"# Plan\n"), @"> Why\nand how");
        expect("Return continues a quote", @"# Plan\n> Why\n> and how");
        check("a quote has a bar", [editor.textStorage attribute:kQuote atIndex:9 effectiveRange:NULL] != nil
              && [editor.textStorage attribute:kQuote atIndex:2 effectiveRange:NULL] == nil);
        type(editor, @"\n\nafter");
        expect("Return on an empty quote ends it", @"# Plan\n> Why\n> and how\nafter");
        check("the text after a quote is plain", [editor.textStorage attribute:kQuote atIndex:editor.string.length - 1 effectiveRange:NULL] == nil);
        [editor toggleQuote:nil];
        [editor toggleQuote:nil];
        expect("Command-4 turns a quote on and off", @"# Plan\n> Why\n> and how\nafter");
        editor = load(@"> Why");
        editor.selectedRange = NSMakeRange(2, 0);
        [editor deleteBackward:nil];
        expect("Delete at the start of a quote makes it plain", @"Why");

        type(load(@""), @"x");
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        if (g_last_command != CommandEdited) { g_failures++; printf("FAIL  typing reports an edit\n"); }

        test_dates();
        test_picker();
        test_picker_words();
        test_suggestions();
        test_links();
        test_tags();
        test_speech();
        test_code();
        test_partial_styling();
        test_tiling();
        NSSize display = NSMakeSize(1000, 900);
        check("a tiled window fills its display", fills(NSMakeSize(500, 900), display) && fills(NSMakeSize(1000, 450), display)
            && !fills(NSMakeSize(500, 450), display));
        check("focus mode uses the size last dragged to", NSEqualSizes(focus_size(display, @"{386, 391}"), NSMakeSize(386, 391)));
        check("focus mode has a size to start with", NSEqualSizes(focus_size(display, nil), NSMakeSize(4 * g_zoom, 4.8 * g_zoom)));
        check("focus mode fits the display", NSEqualSizes(focus_size(display, @"{386, 2000}"), NSMakeSize(386, 900)));

        printf(g_failures ? "%d failed\n" : "all passed\n", g_failures);
        return g_failures ? 1 : 0;
    }
}
