// The native half of Ichor's window: the text editor, the menu bar item and the app menus.
// Blood owns the notes, the database and everything drawn around the editor. Commands go to Blood as
// hotkey events, and note text crosses as Markdown.
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);
extern uint64_t blood_ui_set_visible(uint64_t host, uint64_t visible);
extern uint64_t blood_ui_hide_to_app(uint64_t host, int32_t target_pid);
extern uint64_t blood_ui_set_ui_scale(uint64_t host, uint64_t scale_milli);
extern uint64_t blood_ui_register_hotkey(uint64_t host, uint64_t id, uint64_t key_code, uint64_t mods);
extern uint64_t blood_ui_unregister_hotkey(uint64_t host, uint64_t id);

// Keep in step with `Command` in host.blood.
enum { CommandToggle = 1, CommandShow, CommandHide, CommandEdited, CommandNew, CommandToday, CommandBrowse, CommandExport,
       CommandFocus, CommandSettings, CommandCaptured, CommandOlder, CommandNewer, CommandSearch, CommandTagged, CommandPriority,
       CommandClock, CommandGoals, CommandTagStarted, CommandTagTyped };

static const uint64_t kHotkeyEvent = 11; // UI_EV_HOTKEY
static const NSTimeInterval kSaveDelay = 0.3;
static const CGFloat kShadeOpacity = 0.7;
static NSString *const kListLine = @"^([ \\t]*)([☐☑•>]|\\d+\\.) ";
static NSString *const kHeading = @"^(#{1,6}) +";
// [words](address). The loose one also matches a link that's still being filled in.
static NSString *const kLink = @"\\[([^\\]\\n]+)\\]\\(((?:[a-zA-Z][a-zA-Z0-9+.\\-]*://|mailto:)[^\\s)]+)\\)";
static NSString *const kLooseLink = @"(?<!!)\\[([^\\]\\n]*)\\]\\(([^)\\n]*)\\)";
// A picture has a line to itself: ![](images/name.png), or ![|300](images/name.png) to make it 300
// points wide. The name has no slashes, so it can't lead out of the folder.
static NSString *const kPicture = @"^([ \\t]*)!\\[[^\\]\\n]*?(?:\\|(\\d{1,4}))?\\]\\(images/([A-Za-z0-9_-][A-Za-z0-9._-]*)\\)[ \\t]*$";
static NSString *const kDue = @"(?<![\\w@])@(\\d{4}-\\d{2}-\\d{2})(?![\\w-])";
// A tag such as "@raven". `tags_at` in search.blood reads the same ones.
static NSString *const kTag = @"(?<![^\\s(])@(\\p{L}[\\p{L}\\p{N}_-]*)";
// Words in double quotes, straight or curly. Inches, as in 5" by 7", don't open one.
static NSString *const kSpeech = @"(?<![\\w\"])(\")(?=[^\\s\"])([^\"\\n]*)(?<=\\S)(\")(?![\\w\"])|(“)(?=\\S)([^“”\\n]+)(?<=\\S)(”)";
// On a code block, including its ``` lines: which one it is, counted from 0.
static NSAttributedStringKey const kCodeBlock = @"IchorCode";
// On a picture's line: its `NotePicture`.
static NSAttributedStringKey const kPictured = @"IchorPicture";
static NSAttributedStringKey const kTagged = @"IchorTag";
static NSAttributedStringKey const kCheckbox = @"IchorCheckbox";
// On the first character of a secret that's out of sight, where its stars go.
static NSAttributedStringKey const kStars = @"IchorStars";
// What's hidden, on all of it.
static NSAttributedStringKey const kHiding = @"IchorHiding";
// Copied text as it is in the note, with the bars around its secrets.
static NSPasteboardType const kOwnText = @"io.github.rajinh.ichor.text";
// How password managers mark what they copy, and clipboard histories know to skip it.
static NSPasteboardType const kConcealed = @"org.nspasteboard.ConcealedType";
// On a quote's text: how far in its bar is.
static NSAttributedStringKey const kQuote = @"IchorQuote";

// Zoom, in percent. Blood's scale for a panel stops at 160.
static const NSInteger kZoomMin = 80, kZoomMax = 160, kZoomStep = 10;
static NSString *const kZoomSetting = @"Zoom";
static NSString *const kNoteSizeSetting = @"NoteSize";
static NSString *const kLastNoteSetting = @"LastNote";

static uint64_t g_host;
static NSInteger g_zoom = 100;

static CGFloat zoomed(CGFloat points) { return points * g_zoom / 100; }

// The editor's colors. Blood draws the header, footer and list with the ones in view.blood.
static const struct { uint32_t ink, faint, accent, back, code, codeBack, selection, edge, late, quote, tagBack, frame; } kLook = {
    0xe9dcc0, 0x94845f, 0xffb347, 0x14110b, 0xffd08a, 0x231d11, 0x5c4419, 0x332b1c, 0xff7a5c, 0xb09f78, 0x3d3016, 0x5a4d36
};
static NSFont *note_font(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedSystemFontOfSize:zoomed(size) weight:weight];
}

uint32_t ichor_notes_focused(void);
uint32_t ichor_notes_visible(void);
void ichor_notes_show(void);

static void post(int64_t command) { (void)blood_ui_post_event(g_host, kHotkeyEvent, 0, command, 0); }

static NSColor *rgb(uint32_t hex) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0
                                blue:(hex & 255) / 255.0 alpha:1.0];
}

static NSRegularExpression *regex(NSString *pattern) {
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSRegularExpression *found = cache[pattern];
    if (!found) {
        found = [NSRegularExpression regularExpressionWithPattern:pattern
                                                          options:NSRegularExpressionAnchorsMatchLines error:NULL];
        cache[pattern] = found;
    }
    return found;
}

static NSString *swap(NSString *text, NSString *pattern, NSString *replacement) {
    return [regex(pattern) stringByReplacingMatchesInString:text options:0
                                                      range:NSMakeRange(0, text.length) withTemplate:replacement];
}

// Hebrew, Arabic and other text that runs from right to left.
static NSString *const kRightToLeft = @"[\\p{Bidi_Class=R}\\p{Bidi_Class=AL}]";
static BOOL has_rtl(NSString *text) {
    static NSCharacterSet *letters;
    if (!letters) {
        NSMutableCharacterSet *set = [NSMutableCharacterSet new];
        [set addCharactersInRange:NSMakeRange(0x0590, 0x0900 - 0x0590)];
        [set addCharactersInRange:NSMakeRange(0x200F, 1)]; // The mark that makes a line run this way.
        [set addCharactersInRange:NSMakeRange(0xFB1D, 0xFE00 - 0xFB1D)];
        [set addCharactersInRange:NSMakeRange(0xFE70, 0xFEFF - 0xFE70)];
        [set addCharactersInRange:NSMakeRange(0x10800, 0x11000 - 0x10800)];
        [set addCharactersInRange:NSMakeRange(0x1E800, 0x1F000 - 0x1E800)];
        letters = set;
    }
    return [text rangeOfCharacterFromSet:letters].location != NSNotFound;
}

#include "secrets.h"

// Applies `change` to every line outside ``` fences, where list markers are just text.
static NSString *map_lines(NSString *text, NSString *(^change)(NSString *line)) {
    NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    BOOL fenced = NO;
    for (NSUInteger i = 0; i < lines.count; i++) {
        if ([lines[i] hasPrefix:@"```"]) fenced = !fenced;
        else if (!fenced) lines[i] = change(lines[i]);
    }
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *from_markdown(NSString *markdown) {
    NSString *text = [markdown stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    return map_lines(text, ^(NSString *line) {
        line = swap(line, @"^([ \\t]*)- \\[ \\](?: |$)", @"$1☐ ");
        line = swap(line, @"^([ \\t]*)- \\[[xX]\\](?: |$)", @"$1☑ ");
        return swap(line, @"^([ \\t]*)- ", @"$1• ");
    });
}

static NSString *to_markdown(NSString *text) {
    return map_lines(text, ^(NSString *line) {
        line = swap(line, @"^([ \\t]*)☐ ?", @"$1- [ ] ");
        line = swap(line, @"^([ \\t]*)☑ ?", @"$1- [x] ");
        return swap(line, @"^([ \\t]*)• ?", @"$1- ");
    });
}

#pragma mark - Code blocks

// `range` after an edit that left `edited`, a change of `delta` in length, stretched to take it in.
static NSRange grown(NSRange range, NSRange edited, NSInteger delta) {
    if (range.location == NSNotFound) return edited;
    NSUInteger end = NSMaxRange(range), old = (NSUInteger)((NSInteger)NSMaxRange(edited) - delta);
    if (end > old) end = (NSUInteger)((NSInteger)end + delta);
    NSUInteger start = MIN(range.location, edited.location);
    return NSMakeRange(start, MAX(end, NSMaxRange(edited)) - start);
}

// `range` after the same edit: shifted if it comes later, and stretched only if they meet.
static NSRange moved(NSRange range, NSRange edited, NSInteger delta) {
    NSUInteger old = (NSUInteger)((NSInteger)NSMaxRange(edited) - delta);
    if (NSMaxRange(range) < edited.location) return range;
    if (range.location > old) return NSMakeRange((NSUInteger)((NSInteger)range.location + delta), range.length);
    return grown(range, edited, delta);
}

// Each block from its opening ``` to the end of its closing one, or of the text if it's still open.
// The same lines count as in `map_lines`.
static NSArray<NSValue *> *code_blocks(NSString *text) {
    NSMutableArray<NSValue *> *blocks = [NSMutableArray array];
    NSUInteger start = NSNotFound, from = 0;
    while (from < text.length) {
        NSRange marks = [text rangeOfString:@"```" options:NSLiteralSearch range:NSMakeRange(from, text.length - from)];
        if (marks.location == NSNotFound) break;
        NSUInteger line = 0, next = 0, end = 0;
        [text getLineStart:&line end:&next contentsEnd:&end forRange:marks];
        from = next;
        if (marks.location != line) continue;
        if (start == NSNotFound) { start = line; continue; }
        [blocks addObject:[NSValue valueWithRange:NSMakeRange(start, end - start)]];
        start = NSNotFound;
    }
    if (start != NSNotFound) [blocks addObject:[NSValue valueWithRange:NSMakeRange(start, text.length - start)]];
    return blocks;
}

// Whether the blocks are the ones from before a change, apart from having moved or grown with it.
// What's before the change is as far from the start as it was, and what's after it from the end.
static BOOL same_blocks(NSArray<NSValue *> *old, NSUInteger oldLength, NSArray<NSValue *> *new, NSUInteger length, NSRange changed) {
    if (old.count != new.count) return NO;
    for (NSUInteger i = 0; i < new.count; i++) {
        NSRange a = old[i].rangeValue, b = new[i].rangeValue;
        BOOL start = a.location == b.location, end = oldLength - NSMaxRange(a) == length - NSMaxRange(b);
        if (NSMaxRange(b) < changed.location ? !start || a.length != b.length
            : b.location > NSMaxRange(changed) ? !end || a.length != b.length : !start || !end) return NO;
    }
    return YES;
}

// The lines between a block's ``` lines, without the last newline. Not found if there are none.
static NSRange code_body(NSString *text, NSRange block) {
    NSUInteger from = NSMaxRange([text lineRangeForRange:NSMakeRange(block.location, 0)]), end = NSMaxRange(block);
    if (from > end || (from == end && (end == 0 || [text characterAtIndex:end - 1] != '\n'))) return NSMakeRange(NSNotFound, 0);
    NSUInteger last = [text lineRangeForRange:NSMakeRange(end, 0)].location;
    if ([[text substringWithRange:NSMakeRange(last, end - last)] hasPrefix:@"```"]) {
        if (last <= from) return NSMakeRange(NSNotFound, 0);
        end = last - 1;
    }
    return NSMakeRange(from, end - from);
}

// Comments, strings, numbers and keywords, in groups 1 to 4. Close enough for most languages.
static NSRegularExpression *code_words(NSString *language) {
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    if (cache[language]) return cache[language];
    NSString *comment = @"/\\*[\\s\\S]*?(?:\\*/|\\z)|(?<![:\\w])//.*$";
    if ([@[@"py", @"python", @"sh", @"bash", @"zsh", @"shell", @"rb", @"ruby", @"yaml", @"yml", @"toml", @"make", @"dockerfile"] containsObject:language])
        comment = @"(?<![\\w$&])#.*$";
    else if ([@[@"sql", @"lua"] containsObject:language]) comment = @"--.*$|/\\*[\\s\\S]*?(?:\\*/|\\z)";
    NSString *words = @"abstract|and|as|assert|async|await|bool|break|case|catch|class|const|continue|def|default|defer|del|do|done|elif|else|end|enum"
        "|esac|except|export|extends|extern|extension|fails|false|False|fi|final|finally|fn|for|from|func|function|global|guard|if|impl|implements"
        "|import|in|instanceof|int|interface|is|lambda|let|loop|match|mod|module|move|mut|namespace|needs|new|nil|None|not|null|or|override|package"
        "|pass|priv|private|protected|provide|pub|public|raise|readonly|return|self|static|str|struct|super|switch|then|this|throw|throws|trait"
        "|true|True|try|type|typeof|undefined|unsafe|use|using|var|void|where|while|with|yield";
    if ([language isEqual:@"sql"]) words = @"(?i:select|from|where|and|or|not|null|insert|into|values|update|set|delete|create|table|index|drop|alter"
        "|add|join|left|right|inner|outer|on|as|group|order|by|having|limit|offset|union|all|distinct|case|when|then|else|end|in|is|like|between|exists"
        "|primary|key|foreign|references|unique|default|begin|commit|rollback|desc|asc)";
    NSString *pattern = [NSString stringWithFormat:@"(%@)|(\"(?:[^\"\\\\\\n]|\\\\.)*\"|(?<!\\w)'(?:[^'\\\\\\n]|\\\\.)*'|`[^`]*`)|(?<![\\w.])(\\d[\\w.]*)|(?<![\\w.$-])(%@)(?![\\w-])", comment, words];
    return cache[language] = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines error:NULL];
}

#pragma mark - Links

// The address in `text` if that's all there is.
static NSString *lone_link(NSString *text) {
    NSString *link = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([link hasPrefix:@"www."]) link = [@"https://" stringByAppendingString:link];
    NSRange whole = [regex(@"\\A(?:[a-zA-Z][a-zA-Z0-9+.\\-]*://|mailto:)\\S+\\z") rangeOfFirstMatchInString:link options:0 range:NSMakeRange(0, link.length)];
    if (whole.location == NSNotFound) return nil;
    // Parentheses would end the Markdown link early.
    link = [link stringByReplacingOccurrencesOfString:@"(" withString:@"%28"];
    return [link stringByReplacingOccurrencesOfString:@")" withString:@"%29"];
}

// "ABC-123" for a Jira or Linear address, "app#45" for a GitHub or GitLab one.
static NSString *ticket_name(NSString *link) {
    NSRange all = NSMakeRange(0, link.length);
    NSTextCheckingResult *m = [regex(@"[/=]([A-Z][A-Z0-9_]+-\\d+)(?=$|[/?#&])") firstMatchInString:link options:0 range:all];
    if (m) return [link substringWithRange:[m rangeAtIndex:1]];
    m = [regex(@"/([^/]+)/(?:-/)?(?:issues|pull|merge_requests)/(\\d+)(?=$|[/?#])") firstMatchInString:link options:0 range:all];
    return m ? [NSString stringWithFormat:@"%@#%@", [link substringWithRange:[m rangeAtIndex:1]], [link substringWithRange:[m rangeAtIndex:2]]] : nil;
}

// Words for a link: the ticket, the page's name if the address spells it out, or the site.
static NSString *link_name(NSString *link) {
    NSString *ticket = ticket_name(link);
    if (ticket) return ticket;
    NSURLComponents *parts = [NSURLComponents componentsWithString:link];
    NSString *page = swap(parts.path.lastPathComponent ?: @"", @"(?:-?[0-9a-f]{32}|\\.[a-z]{2,5})$", @"");
    page = [swap(page, @"[-_\\[\\]]+", @" ") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([page containsString:@" "] && page.length <= 60) return page;
    NSString *site = swap(parts.host ?: @"", @"^www\\.", @"");
    return site.length ? site : @"link";
}

#pragma mark - Due dates

static NSCalendar *calendar(void) {
    static NSCalendar *found;
    if (!found) {
        found = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        found.firstWeekday = NSCalendar.currentCalendar.firstWeekday;
    }
    return found;
}
static NSDate *day_after(NSDate *day, NSInteger days) {
    return [calendar() dateByAddingUnit:NSCalendarUnitDay value:days toDate:day options:0];
}
static NSDate *start_of_today(void) { return [calendar() startOfDayForDate:NSDate.date]; }
static NSString *iso(NSDate *day) {
    NSDateComponents *c = [calendar() components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay fromDate:day];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
}
static NSDate *make_day(NSInteger year, NSInteger month, NSInteger day) {
    NSDateComponents *c = [[NSDateComponents alloc] init];
    c.year = year; c.month = month; c.day = day;
    return [c isValidDateInCalendar:calendar()] ? [calendar() dateFromComponents:c] : nil;
}
static NSArray<NSString *> *month_names(void) {
    return @[@"january", @"february", @"march", @"april", @"may", @"june", @"july", @"august", @"september", @"october", @"november", @"december"];
}
static NSArray<NSString *> *day_names(void) {
    return @[@"sunday", @"monday", @"tuesday", @"wednesday", @"thursday", @"friday", @"saturday"];
}

// Reads what's typed after "@", such as "fri", "tomorrow", "+3", "2w", "jan 5", "15" or a full
// date. `complete` is set when it's enough for the space bar to accept.
static NSDate *read_day(NSString *typed, NSDate *today, BOOL *complete) {
    NSString *text = [typed.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSRange all = NSMakeRange(0, text.length);
    NSString *(^part)(NSTextCheckingResult *, NSUInteger) = ^(NSTextCheckingResult *m, NSUInteger i) {
        NSRange range = [m rangeAtIndex:i];
        return range.location == NSNotFound ? @"" : [text substringWithRange:range];
    };
    *complete = NO;
    if (text.length == 0) return today;

    NSTextCheckingResult *m = [regex(@"\\A(\\d{4})-(\\d{2})-(\\d{2})\\z") firstMatchInString:text options:0 range:all];
    if (m) {
        *complete = YES;
        return make_day(part(m, 1).integerValue, part(m, 2).integerValue, part(m, 3).integerValue);
    }
    m = [regex(@"\\A(?:\\+(\\d{1,3})d?|(\\d{1,3})d|\\+?(\\d{1,2})w)\\z") firstMatchInString:text options:0 range:all];
    if (m) {
        *complete = YES;
        return day_after(today, part(m, 1).integerValue + part(m, 2).integerValue + 7 * part(m, 3).integerValue);
    }
    NSDateComponents *now = [calendar() components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitWeekday fromDate:today];
    m = [regex(@"\\A\\d{1,2}\\z") firstMatchInString:text options:0 range:all];
    if (m) { // The next month that has that day.
        *complete = YES;
        for (NSInteger i = 0; i < 3; i++) {
            NSInteger month = now.month - 1 + i;
            NSDate *day = make_day(now.year + month / 12, month % 12 + 1, text.integerValue);
            if (day && [day compare:today] != NSOrderedAscending) return day;
        }
        return nil;
    }
    *complete = text.length >= 3 && ![text isEqual:@"tom"]; // Tom might be a person.
    if ([@"today" hasPrefix:text]) return today;
    if ([@"tomorrow" hasPrefix:text] || [text isEqual:@"tmr"] || [text isEqual:@"tmrw"]) return day_after(today, 1);
    for (NSInteger i = 0; i < 7; i++) {
        if (![day_names()[(NSUInteger)i] hasPrefix:text]) continue;
        NSInteger ahead = (i + 1 - now.weekday + 7) % 7;
        return day_after(today, ahead ?: 7);
    }
    m = [regex(@"\\A([a-z]+)\\s*(\\d{0,2})\\z") firstMatchInString:text options:0 range:all];
    if (!m) return nil;
    for (NSInteger i = 0; i < 12; i++) {
        if (![month_names()[(NSUInteger)i] hasPrefix:part(m, 1)]) continue;
        BOOL numbered = part(m, 2).length > 0;
        *complete = numbered;
        if (!numbered && i + 1 == now.month) return today;
        for (NSInteger year = now.year; year <= now.year + 8; year++) {
            NSDate *day = make_day(year, i + 1, numbered ? part(m, 2).integerValue : 1);
            if (day && [day compare:today] != NSOrderedAscending) return day;
        }
        return nil;
    }
    return nil;
}

// A month drawn in text, like the rest of the window, with tags below it when there's room. The
// editor keeps the keyboard.
@interface DuePicker : NSView
@property (nonatomic) NSDate *day;
@property (nonatomic, copy) NSArray<NSString *> *tags;
@property (nonatomic, copy) void (^pickTag)(NSString *tag);
@property (nonatomic, copy) void (^pick)(NSDate *day);
@end

static const NSInteger kPickerColumns = 25;
static const CGFloat kPickerRow = 19, kPickerFont = 12;
static const NSUInteger kCalendarTags = 3, kMostSuggestions = 6;

static CGFloat calendar_height(NSUInteger tags) { return kPickerRow * (tags ? 9.5 + (CGFloat)tags : 9); }

// `text`, or as much of it as fits in `columns`.
static NSString *cut(NSString *text, NSUInteger columns) {
    if (text.length <= columns) return text;
    NSUInteger end = [text rangeOfComposedCharacterSequenceAtIndex:columns - 1].location;
    return [[text substringToIndex:end] stringByAppendingString:@"…"];
}

@implementation DuePicker {
    CGFloat _scale;
}
- (BOOL)isFlipped { return YES; }
- (NSFont *)font:(NSFontWeight)weight { return [NSFont monospacedSystemFontOfSize:kPickerFont * _scale weight:weight]; }
- (CGFloat)cell { return [@"0" sizeWithAttributes:@{ NSFontAttributeName: [self font:NSFontWeightRegular] }].width; }

// Sizes it for the zoom, or smaller if the window is short.
- (NSSize)fitInHeight:(CGFloat)height {
    CGFloat rows = calendar_height(self.tags.count);
    _scale = MIN((CGFloat)g_zoom / 100, height / rows);
    return NSMakeSize(ceil([self cell] * kPickerColumns), ceil(rows * _scale));
}
- (void)setDay:(NSDate *)day {
    _day = day;
    self.needsDisplay = YES;
}
- (void)setTags:(NSArray<NSString *> *)tags {
    _tags = [tags copy];
    self.needsDisplay = YES;
}
- (NSRect)boxForTag:(NSUInteger)i {
    CGFloat row = kPickerRow * _scale;
    // Clear of the words on the line above.
    return NSMakeRect([self cell], row * (8.8 + (CGFloat)i), NSWidth(self.bounds) - 2 * [self cell], row);
}

// The day in the top left corner.
- (NSDate *)firstShown {
    NSDateComponents *c = [calendar() components:NSCalendarUnitYear | NSCalendarUnitMonth fromDate:self.day];
    NSDate *first = make_day(c.year, c.month, 1);
    NSInteger weekday = [calendar() component:NSCalendarUnitWeekday fromDate:first];
    return day_after(first, -((weekday - (NSInteger)calendar().firstWeekday + 7) % 7));
}
- (NSRect)boxFor:(NSInteger)i {
    CGFloat cell = [self cell], row = kPickerRow * _scale;
    return NSMakeRect(cell * (2 + 3 * (i % 7)), row * (2 + i / 7), cell * 3, row);
}

- (void)write:(NSString *)text in:(NSRect)box color:(uint32_t)color bold:(BOOL)bold {
    NSDictionary *style = @{ NSFontAttributeName: [self font:bold ? NSFontWeightBold : NSFontWeightRegular], NSForegroundColorAttributeName: rgb(color) };
    NSSize size = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint(NSMidX(box) - size.width / 2, NSMidY(box) - size.height / 2) withAttributes:style];
}
// Text that interrupts the frame.
- (void)write:(NSString *)text onFrameAt:(CGFloat)y color:(uint32_t)color {
    CGFloat width = [self cell] * (text.length + 2), row = kPickerRow * _scale;
    NSRect box = NSMakeRect(NSMidX(self.bounds) - width / 2, y - row / 2, width, row);
    [rgb(kLook.back) setFill];
    NSRectFill(box);
    [self write:text in:box color:color bold:NO];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    CGFloat row = kPickerRow * _scale;
    [rgb(kLook.back) setFill];
    NSRectFill(self.bounds);
    [rgb(kLook.faint) setStroke];
    NSRect frame = NSInsetRect(self.bounds, floor([self cell] / 2) + 0.5, floor(row / 2) + 0.5);
    [NSBezierPath strokeRect:frame];
    if (self.tags.count) {
        CGFloat y = floor(row * 8.5) + 0.5;
        [NSBezierPath strokeLineFromPoint:NSMakePoint(NSMinX(frame), y) toPoint:NSMakePoint(NSMaxX(frame), y)];
        for (NSUInteger i = 0; i < self.tags.count; i++) {
            NSDictionary *style = @{ NSFontAttributeName: [self font:NSFontWeightRegular], NSForegroundColorAttributeName: rgb(kLook.ink) };
            NSString *name = cut([@"@" stringByAppendingString:self.tags[i]], (NSUInteger)kPickerColumns - 4);
            NSRect box = NSOffsetRect([self boxForTag:i], [self cell], 0);
            [name drawAtPoint:NSMakePoint(NSMinX(box), NSMidY(box) - [name sizeWithAttributes:style].height / 2) withAttributes:style];
        }
    }

    NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitWeekday;
    NSDateComponents *shown = [calendar() components:units fromDate:self.day];
    NSString *month = month_names()[(NSUInteger)shown.month - 1], *weekday = day_names()[(NSUInteger)shown.weekday - 1];
    [self write:[NSString stringWithFormat:@"%@ %ld", month, (long)shown.year] onFrameAt:NSMinY(frame) color:kLook.accent];
    [self write:[NSString stringWithFormat:@"%@, %@ %ld", [weekday substringToIndex:3], [month substringToIndex:3], (long)shown.day]
        onFrameAt:floor(row * 8.5) + 0.5 color:kLook.faint];

    NSDate *first = [self firstShown], *today = start_of_today();
    for (NSInteger i = 0; i < 7; i++) {
        NSUInteger name = (NSUInteger)((NSInteger)calendar().firstWeekday - 1 + i) % 7;
        [self write:[day_names()[name] substringToIndex:2] in:NSOffsetRect([self boxFor:i], 0, -row) color:kLook.faint bold:NO];
    }
    for (NSInteger i = 0; i < 42; i++) {
        NSDate *day = day_after(first, i);
        NSRect box = [self boxFor:i];
        // The sixth week shares the last line of the frame's space, so leave it out when it's all next month.
        NSDateComponents *c = [calendar() components:units fromDate:day];
        if (i >= 35 && c.month != shown.month) break;
        BOOL picked = [day isEqual:self.day];
        if (picked) {
            [rgb(kLook.accent) setFill];
            NSRectFill(NSInsetRect(box, 0, 1));
        }
        uint32_t color = picked ? kLook.back : [day isEqual:today] ? kLook.accent : c.month == shown.month ? kLook.ink : kLook.faint;
        [self write:[NSString stringWithFormat:@"%ld", (long)c.day] in:box color:color bold:picked || [day isEqual:today]];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSInteger i = 0; i < 42; i++)
        if (NSPointInRect(point, [self boxFor:i])) { self.pick(day_after([self firstShown], i)); return; }
    for (NSUInteger i = 0; i < self.tags.count; i++)
        if (NSPointInRect(point, [self boxForTag:i])) { self.pickTag(self.tags[i]); return; }
}
@end

// What a word after "@" could become: tags that match, and the day it means if it's one.
@interface SuggestionList : NSView
@property (nonatomic, copy) NSArray<NSString *> *tags;
@property (nonatomic) NSDate *day;
// The day comes first once it's typed in full, and otherwise last.
@property (nonatomic) BOOL dayFirst;
@property (nonatomic) NSUInteger picked;
@property (nonatomic, copy) void (^pick)(void);
@end

@implementation SuggestionList {
    CGFloat _scale;
    NSUInteger _rows, _columns;
}
- (BOOL)isFlipped { return YES; }
- (NSUInteger)count { return MIN(self.tags.count + (self.day ? 1 : 0), kMostSuggestions); }
// The tag in a row, or nil for the day.
- (NSString *)tagIn:(NSUInteger)row {
    if (!self.day) return self.tags[row];
    if (self.dayFirst) return row == 0 ? nil : self.tags[row - 1];
    return row + 1 == [self count] ? nil : self.tags[row];
}
- (NSString *)wordsIn:(NSUInteger)row {
    NSString *tag = [self tagIn:row];
    if (tag) return [@"@" stringByAppendingString:tag];
    NSDateComponents *c = [calendar() components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitWeekday fromDate:self.day];
    return [NSString stringWithFormat:@"%@, %@ %ld %ld", [day_names()[(NSUInteger)c.weekday - 1] substringToIndex:3],
            [month_names()[(NSUInteger)c.month - 1] substringToIndex:3], (long)c.day, (long)c.year];
}
- (NSDictionary *)styleIn:(uint32_t)color {
    static NSParagraphStyle *across;
    if (!across) {
        NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
        style.baseWritingDirection = NSWritingDirectionLeftToRight; // Keeps the ">" in front of Hebrew or Arabic.
        across = style;
    }
    return @{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:kPickerFont * _scale weight:NSFontWeightRegular], NSForegroundColorAttributeName: rgb(color),
              NSParagraphStyleAttributeName: across };
}
- (CGFloat)cell { return [@"0" sizeWithAttributes:[self styleIn:kLook.ink]].width; }

// Shows as many rows as fit, and at least one.
- (NSSize)fitIn:(NSSize)room {
    _scale = (CGFloat)g_zoom / 100;
    CGFloat row = kPickerRow * _scale;
    _rows = MIN([self count], (NSUInteger)MAX(1, floor(room.height / row) - 1));
    _columns = 12;
    for (NSUInteger i = 0; i < [self count]; i++) _columns = MAX(_columns, [self wordsIn:i].length);
    _columns = MIN(_columns, (NSUInteger)MAX(4, floor(room.width / [self cell]) - 5));
    self.needsDisplay = YES;
    return NSMakeSize(ceil([self cell] * (CGFloat)(_columns + 5)), ceil(row * (CGFloat)(_rows + 1)));
}
- (NSUInteger)firstRow { return self.picked >= _rows ? self.picked + 1 - _rows : 0; }
- (NSRect)boxFor:(NSUInteger)i {
    CGFloat row = kPickerRow * _scale;
    return NSMakeRect([self cell], row * ((CGFloat)i + 0.5), NSWidth(self.bounds) - 2 * [self cell], row);
}
- (void)setPicked:(NSUInteger)picked {
    _picked = picked;
    self.needsDisplay = YES;
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [rgb(kLook.back) setFill];
    NSRectFill(self.bounds);
    [rgb(kLook.faint) setStroke];
    [NSBezierPath strokeRect:NSInsetRect(self.bounds, floor([self cell] / 2) + 0.5, floor(kPickerRow * _scale / 4) + 0.5)];
    for (NSUInteger i = 0; i < _rows; i++) {
        NSUInteger at = [self firstRow] + i;
        if (at >= [self count]) break;
        NSRect box = [self boxFor:i];
        BOOL on = at == self.picked;
        if (on) {
            [rgb(kLook.accent) setFill];
            NSRectFill(box);
        }
        NSDictionary *style = [self styleIn:on ? kLook.back : [self tagIn:at] ? kLook.ink : kLook.accent];
        NSString *words = [NSString stringWithFormat:@"%@ %@", on ? @">" : @" ", cut([self wordsIn:at], _columns)];
        [words drawAtPoint:NSMakePoint(NSMinX(box) + [self cell] / 2, NSMidY(box) - [words sizeWithAttributes:style].height / 2) withAttributes:style];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSUInteger first = [self firstRow];
    for (NSUInteger i = 0; i < _rows; i++)
        if (NSPointInRect(point, [self boxFor:i])) { self.picked = first + i; self.pick(); return; }
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityListRole; }
- (NSString *)accessibilityLabel { return @"Suggestions"; }
- (id)accessibilityValue { return self.picked < [self count] ? [self wordsIn:self.picked] : @""; }
@end

static void search_tag(NSString *tag);

#pragma mark - Pictures

static NSString *g_folder;
static const CGFloat kPictureHeight = 360, kPictureGap = 4, kPictureLeast = 40;

static NSString *picture_path(NSString *name) { return [[g_folder stringByAppendingPathComponent:@"images"] stringByAppendingPathComponent:name]; }

@interface NotePicture : NSObject
@property (nonatomic) NSString *name;
// At 100%, in points.
@property (nonatomic) NSSize size;
// The width it was given, or 0.
@property (nonatomic) CGFloat width;
// The room its indent takes up.
@property (nonatomic) CGFloat indent;
// It belongs to text that runs from right to left, so it's on the right.
@property (nonatomic) BOOL mirrored;
@end
@implementation NotePicture
@end

// How big a picture is, read from the start of its file. Zero if it's missing or damaged.
static NSSize picture_size(NSString *name) {
    static NSMutableDictionary<NSString *, NSValue *> *known;
    if (!known) known = [NSMutableDictionary dictionary];
    NSString *path = picture_path(name);
    if (known[path]) return known[path].sizeValue;
    CGImageSourceRef source = g_folder ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL) : NULL;
    if (!source) return NSZeroSize;
    NSDictionary *facts = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    NSSize size = NSMakeSize([facts[(id)kCGImagePropertyPixelWidth] doubleValue], [facts[(id)kCGImagePropertyPixelHeight] doubleValue]);
    if (size.width < 1 || size.height < 1) return NSZeroSize;
    if ([facts[(id)kCGImagePropertyOrientation] intValue] >= 5) size = NSMakeSize(size.height, size.width); // On its side.
    // Screenshots from a Retina display have twice the pixels.
    CGFloat dense = MAX(1, MIN(2, [facts[(id)kCGImagePropertyDPIWidth] doubleValue] / 72));
    size = NSMakeSize(size.width / dense, size.height / dense);
    known[path] = [NSValue valueWithSize:size];
    return size;
}

// The picture for drawing `side` pixels along its longer side. If that isn't ready, this gives
// another size or nothing, and calls `ready` once it is.
static NSImage *picture_image(NSString *name, CGFloat side, void (^ready)(void)) {
    static NSCache<NSString *, NSImage *> *cache;
    static NSMutableSet<NSString *> *loading;
    if (!cache) { cache = [NSCache new]; cache.totalCostLimit = 96 << 20; loading = [NSMutableSet set]; }
    NSInteger step = MAX(1, MIN(8, (NSInteger)ceil(side / 512)));
    NSString *path = picture_path(name);
    NSString *(^key)(NSInteger) = ^(NSInteger n) { return [NSString stringWithFormat:@"%ld %@", (long)n, path]; };
    NSString *wanted = key(step);
    NSImage *image = [cache objectForKey:wanted];
    if (image) return image;
    if (![loading containsObject:wanted]) {
        [loading addObject:wanted];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            CGImageRef pixels = NULL;
            CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
            if (source) {
                NSDictionary *how = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                                       (id)kCGImageSourceShouldCacheImmediately: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(step * 512) };
                pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)how);
                CFRelease(source);
            }
            NSImage *made = pixels ? [[NSImage alloc] initWithCGImage:pixels size:NSZeroSize] : nil;
            NSUInteger cost = pixels ? CGImageGetBytesPerRow(pixels) * CGImageGetHeight(pixels) : 0;
            CGImageRelease(pixels);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!made) return; // It stays in `loading`, so a damaged file isn't tried again.
                [loading removeObject:wanted];
                [cache setObject:made forKey:wanted cost:cost];
                ready();
            });
        });
    }
    for (NSInteger n = 8; n > 0; n--) if ((image = [cache objectForKey:key(n)])) return image;
    return nil;
}

// Saves a picture, named after its contents so that pasting one twice keeps one file. Returns
// its name, or nil if it isn't a picture or can't be saved.
static NSString *save_picture(NSData *data) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    NSString *ending = type ? @{ @"public.png": @"png", @"public.jpeg": @"jpg", @"com.compuserve.gif": @"gif", @"org.webmproject.webp": @"webp", @"public.heic": @"heic" }[type] : nil;
    CFRelease(source);
    if (!ending) {
        data = [[NSBitmapImageRep imageRepWithData:data] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        ending = @"png";
    }
    if (!data || !g_folder) return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *name = [NSMutableString string];
    for (int i = 0; i < 8; i++) [name appendFormat:@"%02x", hash[i]];
    [name appendFormat:@".%@", ending];
    NSString *path = picture_path(name);
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) return name;
    BOOL saved = [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL]
        && [data writeToFile:path options:NSDataWritingAtomic error:NULL];
    return saved ? name : nil;
}

static NSArray<NSURL *> *picture_files(NSPasteboard *board) {
    return [board readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES,
        NSPasteboardURLReadingContentsConformToTypesKey: @[UTTypeImage.identifier] }];
}
// Copied words can bring a picture of themselves along, so words come first. Copying a file or a
// picture on the web gives its name or address as words, and then the picture is what's wanted.
static BOOL has_picture(NSPasteboard *board) {
    if (picture_files(board).count) return YES;
    if (![board availableTypeFromArray:@[NSPasteboardTypePNG, NSPasteboardTypeTIFF]]) return NO;
    NSString *words = [board stringForType:NSPasteboardTypeString];
    return words.length == 0 || lone_link(words) != nil;
}

#pragma mark - Editor

// Draws the checkbox characters as "[ ]" and "[x]". The text underneath stays plain.
@interface NotesLayoutManager : NSLayoutManager
// The picture under the pointer.
@property (nonatomic) NotePicture *held;
@end

@implementation NotesLayoutManager
// A code block is one framed panel, under the selection and the words.
- (void)drawBackgroundForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin {
    NSRange chars = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    [self.textStorage enumerateAttribute:kCodeBlock inRange:chars options:0
                              usingBlock:^(NSNumber *start, NSRange range, BOOL *stop) {
        (void)stop;
        if (!start) return;
        NSRange block;
        (void)[self.textStorage attribute:kCodeBlock atIndex:range.location longestEffectiveRange:&block
                                  inRange:NSMakeRange(0, self.textStorage.length)];
        NSRange all = [self glyphRangeForCharacterRange:block actualCharacterRange:NULL];
        NSRect line = [self lineFragmentRectForGlyphAtIndex:all.location effectiveRange:NULL];
        CGFloat top = NSMinY([self lineFragmentUsedRectForGlyphAtIndex:all.location effectiveRange:NULL]);
        // The bottom edge is in the space that `styleBlock` leaves, except at the end of the note,
        // where there's none to draw in.
        NSFont *last = [self.textStorage attribute:NSFontAttributeName atIndex:NSMaxRange(block) - 1 effectiveRange:NULL];
        CGFloat bottom = NSMinY([self lineFragmentUsedRectForGlyphAtIndex:NSMaxRange(all) - 1 effectiveRange:NULL])
            + [self defaultLineHeightForFont:last] + zoomed(4);
        if (NSMaxRange(block) == self.textStorage.length)
            bottom = MIN(bottom, NSMaxY([self lineFragmentRectForGlyphAtIndex:NSMaxRange(all) - 1 effectiveRange:NULL]));
        CGFloat inset = self.textContainers.firstObject.lineFragmentPadding;
        NSRect panel = NSMakeRect(round(origin.x + NSMinX(line) + inset), round(origin.y + top), round(NSWidth(line) - 2 * inset), round(bottom - top));
        [rgb(kLook.codeBack) setFill];
        NSRectFill(panel);
        [rgb(kLook.frame) setFill];
        NSFrameRectWithWidth(panel, 1);
    }];
    [super drawBackgroundForGlyphRange:glyphs atPoint:origin];
}

// A picture's size on screen.
- (NSSize)sizeOf:(NotePicture *)picture {
    NSTextContainer *container = self.textContainers.firstObject;
    CGFloat room = MAX(zoomed(40), container.size.width - 2 * container.lineFragmentPadding - picture.indent);
    CGFloat scale = MIN(picture.width > 0 ? zoomed(MAX(kPictureLeast, picture.width)) / picture.size.width
        : MIN(zoomed(1), zoomed(kPictureHeight) / picture.size.height), room / picture.size.width);
    return NSMakeSize(MAX(1, round(picture.size.width * scale)), MAX(1, round(picture.size.height * scale)));
}

- (void)drawPicture:(NotePicture *)picture at:(NSPoint)corner {
    NSRect box = { corner, [self sizeOf:picture] };
    NSTextView *view = self.firstTextView;
    __weak NSTextView *weak = view;
    CGFloat dense = view.window.backingScaleFactor ?: 1;
    NSImage *image = picture_image(picture.name, MAX(NSWidth(box), NSHeight(box)) * dense, ^{ weak.needsDisplay = YES; });
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [image drawInRect:box fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    [rgb(kLook.frame) setStroke];
    [NSBezierPath strokeRect:NSInsetRect(box, 0.5, 0.5)];
    if (picture != self.held) return;
    // A grip on the edge that resizes it.
    CGFloat tall = MIN(zoomed(36), NSHeight(box) / 2);
    NSRect grip = NSMakeRect(picture.mirrored ? NSMinX(box) : NSMaxX(box) - zoomed(4), round(NSMidY(box) - tall / 2), zoomed(4), tall);
    [rgb(kLook.back) setFill];
    NSRectFill(NSInsetRect(grip, -1, -1));
    [rgb(kLook.accent) setFill];
    NSRectFill(grip);
}

// Where the picture on a line is, in the text's own coordinates.
- (NSRect)boxOf:(NotePicture *)picture at:(NSUInteger)character {
    NSRect line = [self lineFragmentRectForGlyphAtIndex:[self glyphIndexForCharacterAtIndex:character] effectiveRange:NULL];
    NSTextContainer *container = self.textContainers.firstObject;
    NSSize size = [self sizeOf:picture];
    CGFloat edge = container.lineFragmentPadding + picture.indent;
    return (NSRect){ NSMakePoint(round(picture.mirrored ? container.size.width - edge - size.width : edge), round(NSMinY(line))), size };
}

// Where the checkbox at `character` is drawn.
- (NSRect)checkboxAt:(NSUInteger)character {
    NSTextContainer *container = self.textContainers.firstObject;
    NSUInteger glyph = [self glyphIndexForCharacterAtIndex:character];
    NSRect area = [self boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:container];
    NSParagraphStyle *style = [self.textStorage attribute:NSParagraphStyleAttributeName atIndex:character effectiveRange:NULL];
    if (style.baseWritingDirection == NSWritingDirectionNatural) return area;
    // Next to right-to-left text, the area can be off by the box's kerning.
    NSRect line = [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
    CGFloat cell = [@" " sizeWithAttributes:@{ NSFontAttributeName: note_font(13, NSFontWeightRegular) }].width;
    CGFloat in = container.lineFragmentPadding + (character - [self.textStorage.string lineRangeForRange:NSMakeRange(character, 0)].location) * cell;
    area.size.width = 3 * cell;
    area.origin.x = [self mirrors:character] ? NSMaxX(line) - in - NSWidth(area) : NSMinX(line) + in;
    return area;
}

// Whether the line that `character` is on runs from right to left.
- (BOOL)mirrors:(NSUInteger)character {
    NSParagraphStyle *style = [self.textStorage attribute:NSParagraphStyleAttributeName atIndex:character effectiveRange:NULL];
    return style.baseWritingDirection == NSWritingDirectionRightToLeft;
}

- (void)drawGlyphsForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin {
    [super drawGlyphsForGlyphRange:glyphs atPoint:origin];
    NSRange chars = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    [self.textStorage enumerateAttribute:kPictured inRange:chars options:0
                              usingBlock:^(NotePicture *picture, NSRange range, BOOL *stop) {
        (void)stop;
        if (!picture) return;
        NSPoint corner = [self boxOf:picture at:range.location].origin;
        [self drawPicture:picture at:NSMakePoint(round(origin.x + corner.x), round(origin.y + corner.y))];
    }];
    [self.textStorage enumerateAttribute:kCheckbox inRange:chars options:0
                              usingBlock:^(NSNumber *checked, NSRange range, BOOL *stop) {
        (void)stop;
        if (!checked) return;
        NSRange box = [self glyphRangeForCharacterRange:range actualCharacterRange:NULL];
        NSRect line = [self lineFragmentRectForGlyphAtIndex:box.location effectiveRange:NULL];
        NSFont *font = note_font(13, NSFontWeightRegular);
        // On the same baseline as the words.
        CGFloat baseline = origin.y + NSMinY(line) + [self locationForGlyphAtIndex:box.location].y;
        NSDictionary *style = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: rgb(checked.boolValue ? kLook.accent : kLook.faint) };
        NSString *words = checked.boolValue ? @"[x]" : @"[ ]";
        [words drawAtPoint:NSMakePoint(origin.x + NSMinX([self checkboxAt:range.location]), baseline - font.ascender) withAttributes:style];
    }];
    [self.textStorage enumerateAttribute:kStars inRange:chars options:0
                              usingBlock:^(NSString *stars, NSRange range, BOOL *stop) {
        (void)stop;
        if (!stars) return;
        NSUInteger glyph = [self glyphIndexForCharacterAtIndex:range.location];
        NSRect line = [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
        NSPoint at = [self locationForGlyphAtIndex:glyph];
        NSFont *font = note_font(13, NSFontWeightRegular);
        [stars drawAtPoint:NSMakePoint(origin.x + NSMinX(line) + at.x, origin.y + NSMinY(line) + at.y - font.ascender)
           withAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: rgb(kLook.code) }];
    }];
    // Line fragments touch, so a quote's bar runs on from line to line.
    [self.textStorage enumerateAttribute:kQuote inRange:chars options:0
                              usingBlock:^(NSNumber *inset, NSRange range, BOOL *stop) {
        (void)stop;
        if (!inset) return;
        BOOL mirrored = [self mirrors:range.location];
        NSRange quote = NSIntersectionRange([self glyphRangeForCharacterRange:range actualCharacterRange:NULL], glyphs);
        [self enumerateLineFragmentsForGlyphRange:quote usingBlock:^(NSRect line, NSRect used, NSTextContainer *container, NSRange all, BOOL *done) {
            (void)used; (void)all; (void)done;
            CGFloat in = container.lineFragmentPadding + inset.doubleValue;
            CGFloat x = origin.x + (mirrored ? NSMaxX(line) - in - round(zoomed(2)) : NSMinX(line) + in);
            [rgb(kLook.accent) setFill];
            CGFloat top = floor(origin.y + NSMinY(line)), bottom = ceil(origin.y + NSMaxY(line));
            // Redrawing one line can clip mid-pixel, which would leave a faint gap.
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext.shouldAntialias = NO;
            NSRectFill(NSMakeRect(round(x), top, round(zoomed(2)), bottom - top));
            [NSGraphicsContext restoreGraphicsState];
        }];
    }];
}
@end

@interface NotesTextView : NSTextView <NSTextStorageDelegate>
// The text that changed since it was last styled, or not found.
@property (nonatomic) NSRange changed;
// The code blocks, and whether they're out of date.
@property (nonatomic) NSArray<NSValue *> *blocks;
@property (nonatomic) BOOL blocksChanged;
// The blocks and the length of the text when it was last styled.
@property (nonatomic) NSArray<NSValue *> *styledBlocks;
@property (nonatomic) NSUInteger styledLength;
// The day the due dates were last colored for.
@property (nonatomic) NSString *styledDay;
// The lines the caret or selection is on.
@property (nonatomic) NSRange revealed;
// The link the caret is inside, which shows its address.
@property (nonatomic) NSRange openedLink;
// The secret that's been clicked to show it. It hides again when the caret leaves.
@property (nonatomic) NSRange openedSecret;
// Where the "@" is while a due date is being picked, or NSNotFound.
@property (nonatomic) NSUInteger dueStart;
@property (nonatomic) NSString *dueTyped;
@property (nonatomic) BOOL dueMoved;
// There may be text that runs from right to left. Other notes skip the work it takes.
@property (nonatomic) BOOL mixed;
// There may be pictures, which have to fit the window.
@property (nonatomic) BOOL pictured;
@property (nonatomic) DuePicker *picker;
// Command-D asks for a day, so it doesn't suggest tags.
@property (nonatomic) BOOL dueOnly;
@property (nonatomic) SuggestionList *list;
// Blood's suggestions, and what was typed when it made them.
@property (nonatomic, copy) NSArray<NSString *> *tags;
@property (nonatomic) NSString *tagsFor;
// Return or Tab came before the suggestions did: its key code, or 0.
@property (nonatomic) unsigned short acceptNext;
- (void)closePicker;
@end

@implementation NotesTextView

- (NSDictionary *)baseAttributes {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineSpacing = zoomed(3);
    paragraph.paragraphSpacing = zoomed(3);
    return @{ NSFontAttributeName: note_font(13, NSFontWeightRegular), NSForegroundColorAttributeName: rgb(kLook.ink),
              NSParagraphStyleAttributeName: paragraph };
}

// Keeps track of what changed, so that typing in a long note only styles the lines around it.
- (void)textStorage:(NSTextStorage *)storage didProcessEditing:(NSTextStorageEditActions)actions range:(NSRange)range changeInLength:(NSInteger)delta {
    (void)storage;
    if (!(actions & NSTextStorageEditedCharacters)) return;
    self.changed = grown(self.changed, range, delta);
    if (!self.mixed && has_rtl([storage.string substringWithRange:range])) self.mixed = YES;
    // Text that moved keeps its styles, but the lines the caret was on have moved with it.
    self.revealed = moved(self.revealed, range, delta);
    self.blocksChanged = YES;
}

- (NSArray<NSValue *> *)codeBlocks {
    if (self.blocksChanged || !self.blocks) {
        self.blocks = code_blocks(self.string);
        self.blocksChanged = NO;
    }
    return self.blocks;
}

// Whole lines, and the whole of any code block they touch.
- (NSRange)linesAround:(NSRange)range {
    NSUInteger length = self.string.length;
    range.location = MIN(range.location, length);
    range.length = MIN(range.length, length - range.location);
    range = [self.string lineRangeForRange:range];
    // Lines without letters go the way of the ones above them.
    for (int i = 0; self.mixed && i < 100 && NSMaxRange(range) < length; i++) {
        NSRange next = [self.string lineRangeForRange:NSMakeRange(NSMaxRange(range), 0)];
        if ([self directionOf:next] != NSWritingDirectionNatural) break;
        range = NSUnionRange(range, next);
    }
    for (NSValue *block in self.codeBlocks) {
        NSRange lines = [self.string lineRangeForRange:block.rangeValue];
        if (NSMaxRange(block.rangeValue) >= range.location && (lines.location < NSMaxRange(range) || lines.location == range.location)) range = NSUnionRange(range, lines);
    }
    return range;
}

// Styles everything.
- (void)restyle {
    if (self.hasMarkedText) return;
    self.styledDay = iso(start_of_today());
    [self styleLines:NSMakeRange(0, self.string.length)];
    [self styled];
}

- (void)styled {
    self.changed = NSMakeRange(NSNotFound, 0);
    self.styledBlocks = self.codeBlocks;
    self.styledLength = self.string.length;
}

// Styles the lines that changed, and those the caret left and came to.
- (void)restyleChanges {
    if (self.hasMarkedText) return;
    NSRange changed = self.changed;
    if (![self.styledDay isEqual:iso(start_of_today())]) { [self restyle]; return; }
    if (changed.location != NSNotFound) {
        // A new or missing ``` can turn anything below it into code, or back.
        if (!same_blocks(self.styledBlocks, self.styledLength, self.codeBlocks, self.string.length, changed)) { [self restyle]; return; }
        // The next line too, in case it's now the first.
        changed.length++;
    }
    NSRange left = [self linesAround:self.revealed], here = [self linesAround:self.selectedRange];
    if (changed.location != NSNotFound) here = NSUnionRange(here, [self linesAround:changed]);
    if (NSMaxRange(left) >= here.location && NSMaxRange(here) >= left.location) here = NSUnionRange(here, left);
    else [self styleLines:left];
    [self styleLines:here];
    [self styled];
}

// `all` has to be what `linesAround:` gives.
- (void)styleLines:(NSRange)all {
    NSTextStorage *storage = self.textStorage;
    NSString *text = storage.string;
    NSDictionary *base = [self baseAttributes];
    NSColor *faint = rgb(kLook.faint);
    void (^each)(NSString *, void (^)(NSTextCheckingResult *)) = ^(NSString *pattern, void (^apply)(NSTextCheckingResult *)) {
        [regex(pattern) enumerateMatchesInString:text options:0 range:all
                                      usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
            (void)flags; (void)stop;
            apply(m);
        }];
    };
    void (^trait)(NSRange, NSFontTraitMask) = ^(NSRange range, NSFontTraitMask mask) {
        [storage applyFontTraits:mask range:range];
    };

    // The text stays, too small to see.
    void (^hide)(NSRange) = ^(NSRange range) {
        [storage addAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:0.01], NSForegroundColorAttributeName: NSColor.clearColor } range:range];
    };

    [storage beginEditing];
    [storage setAttributes:base range:all];
    // The caret's lines show their # marks. Other headings hide them.
    self.revealed = [text lineRangeForRange:self.selectedRange]; // Shared by both halves of `restyleChanges`.
    each(@"^(#{1,6} +)(.*)$", ^(NSTextCheckingResult *m) {
        static const CGFloat sizes[] = { 22, 18, 15.5, 13, 13, 13 };
        NSRange marks = [m rangeAtIndex:1];
        NSUInteger level = [[text substringWithRange:marks] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length;
        [storage addAttributes:@{ NSFontAttributeName: note_font(sizes[level - 1], NSFontWeightBold),
                                  NSForegroundColorAttributeName: rgb(kLook.accent) } range:m.range];
        if (m.range.location > 0) {
            NSMutableParagraphStyle *apart = [base[NSParagraphStyleAttributeName] mutableCopy];
            apart.paragraphSpacingBefore = zoomed(8);
            [storage addAttribute:NSParagraphStyleAttributeName value:apart range:[text lineRangeForRange:m.range]];
        }
        BOOL shown = [m rangeAtIndex:2].length == 0 || [self reveals:m.range.location];
        [storage addAttribute:NSForegroundColorAttributeName value:shown ? faint : NSColor.clearColor range:marks];
        if (!shown) hide(marks);
    });
    // A checkbox is three characters wide and stands in for one. Menlo has both boxes, so
    // their width is known. Other fixed-width fonts borrow them from somewhere else.
    NSFont *boxFont = [NSFont fontWithName:@"Menlo" size:zoomed(13)] ?: base[NSFontAttributeName];
    CGFloat (^gap)(NSString *) = ^(NSString *box) {
        return [@"[ ]" sizeWithAttributes:@{ NSFontAttributeName: base[NSFontAttributeName] }].width
            - [box sizeWithAttributes:@{ NSFontAttributeName: boxFont }].width;
    };
    each(kListLine, ^(NSTextCheckingResult *m) {
        // Wrapped lines hang under the words rather than under the marker.
        NSRange marker = [m rangeAtIndex:2];
        unichar c = [text characterAtIndex:marker.location];
        NSRange line = [text lineRangeForRange:m.range];
        if (c == '>') {
            // Quieter than the text around it, with a bar in place of the mark.
            [storage addAttributes:@{ NSForegroundColorAttributeName: rgb(kLook.quote),
                                      kQuote: @([storage attributedSubstringFromRange:[m rangeAtIndex:1]].size.width) } range:line];
            [storage addAttribute:NSForegroundColorAttributeName value:NSColor.clearColor range:marker];
        } else if (c == L'☐' || c == L'☑') {
            [storage addAttributes:@{ kCheckbox: @(c == L'☑'), NSForegroundColorAttributeName: NSColor.clearColor, NSFontAttributeName: boxFont,
                                      NSKernAttributeName: @(gap([text substringWithRange:marker])) } range:marker];
            if (c == L'☑') {
                NSRange words = NSMakeRange(NSMaxRange(m.range), NSMaxRange(line) - NSMaxRange(m.range));
                [storage addAttributes:@{ NSForegroundColorAttributeName: faint,
                                          NSStrikethroughStyleAttributeName: @(NSUnderlineStyleSingle) } range:words];
            }
        } else {
            [storage addAttribute:NSForegroundColorAttributeName value:rgb(kLook.accent) range:marker];
        }
        NSMutableParagraphStyle *hang = [base[NSParagraphStyleAttributeName] mutableCopy];
        hang.headIndent = [storage attributedSubstringFromRange:m.range].size.width;
        [storage addAttribute:NSParagraphStyleAttributeName value:hang range:line];
    });
    each(kSpeech, ^(NSTextCheckingResult *m) {
        NSUInteger first = [m rangeAtIndex:1].location == NSNotFound ? 4 : 1;
        NSUInteger at = m.range.location;
        trait([m rangeAtIndex:first + 1], NSItalicFontMask);
        // Headings and done items keep their own color.
        if ([storage attribute:NSStrikethroughStyleAttributeName atIndex:at effectiveRange:NULL]
            || [[storage attribute:NSForegroundColorAttributeName atIndex:at effectiveRange:NULL] isEqual:rgb(kLook.accent)]) return;
        [storage addAttribute:NSForegroundColorAttributeName value:rgb(kLook.code) range:[m rangeAtIndex:first + 1]];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:first]];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:first + 2]];
    });
    each(@"(\\*\\*)(?=\\S)(.+?)(?<=\\S)(\\*\\*)", ^(NSTextCheckingResult *m) {
        trait([m rangeAtIndex:2], NSBoldFontMask);
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:1]];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:3]];
    });
    each(@"(?<![\\*\\w])(\\*)(?=[^\\s\\*])([^\\*\\n]+?)(?<=[^\\s\\*])(\\*)(?![\\*\\w])", ^(NSTextCheckingResult *m) {
        trait([m rangeAtIndex:2], NSItalicFontMask);
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:1]];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:3]];
    });
    NSString *today = iso(start_of_today());
    each(kDue, ^(NSTextCheckingResult *m) {
        if ([storage attribute:NSStrikethroughStyleAttributeName atIndex:m.range.location effectiveRange:NULL]) return;
        NSComparisonResult order = [[text substringWithRange:[m rangeAtIndex:1]] compare:today];
        uint32_t color = order == NSOrderedAscending ? kLook.late : order == NSOrderedSame ? kLook.accent : kLook.code;
        [storage addAttribute:NSForegroundColorAttributeName value:rgb(color) range:m.range];
        if (order == NSOrderedSame) trait(m.range, NSBoldFontMask);
    });
    NSDictionary *code = @{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:zoomed(12.5) weight:NSFontWeightRegular],
                            NSForegroundColorAttributeName: rgb(kLook.code), NSBackgroundColorAttributeName: rgb(kLook.codeBack) };
    each(@"(`)[^`\\n]+(`)", ^(NSTextCheckingResult *m) {
        [storage addAttributes:code range:m.range];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:1]];
        [storage addAttribute:NSForegroundColorAttributeName value:faint range:[m rangeAtIndex:2]];
    });
    NSArray<NSValue *> *blocks = self.codeBlocks;
    for (NSUInteger i = 0; i < blocks.count; i++)
        if (blocks[i].rangeValue.location >= all.location && NSMaxRange(blocks[i].rangeValue) <= NSMaxRange(all)) [self styleBlock:blocks[i].rangeValue number:i base:base];
    BOOL (^blocked)(NSTextCheckingResult *) = ^BOOL(NSTextCheckingResult *m) {
        return [storage attribute:kCodeBlock atIndex:m.range.location effectiveRange:NULL] != nil;
    };
    static NSDataDetector *links;
    if (!links) links = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:NULL];
    // A line at a time, because the detector reads the lines around it too. Every address has a dot or a colon.
    [text enumerateSubstringsInRange:all options:NSStringEnumerationByLines usingBlock:^(NSString *line, NSRange range, NSRange enclosing, BOOL *done) {
        (void)enclosing; (void)done;
        if (![line containsString:@"."] && ![line containsString:@":"]) return;
        if ([storage attribute:kCodeBlock atIndex:range.location effectiveRange:NULL]) return;
        for (NSTextCheckingResult *m in [links matchesInString:line options:0 range:NSMakeRange(0, line.length)])
            [storage addAttribute:NSLinkAttributeName value:m.URL range:NSMakeRange(range.location + m.range.location, m.range.length)];
    }];
    self.openedLink = [self linkAround:self.selectedRange];
    each(kLink, ^(NSTextCheckingResult *m) {
        if (blocked(m) || [storage attribute:NSBackgroundColorAttributeName atIndex:m.range.location effectiveRange:NULL]) return; // Code.
        NSRange words = [m rangeAtIndex:1];
        NSRange before = NSMakeRange(m.range.location, 1), after = NSMakeRange(NSMaxRange(words), NSMaxRange(m.range) - NSMaxRange(words));
        [storage removeAttribute:NSLinkAttributeName range:m.range];
        NSURL *url = [NSURL URLWithString:[text substringWithRange:[m rangeAtIndex:2]]];
        if (url) [storage addAttribute:NSLinkAttributeName value:url range:words];
        if (NSEqualRanges(m.range, self.openedLink)) {
            [storage addAttribute:NSForegroundColorAttributeName value:faint range:before];
            [storage addAttribute:NSForegroundColorAttributeName value:faint range:after];
        } else {
            hide(before);
            hide(after);
        }
    });
    each(kTag, ^(NSTextCheckingResult *m) {
        if (blocked(m) || [storage attribute:NSBackgroundColorAttributeName atIndex:m.range.location effectiveRange:NULL]) return; // Code.
        BOOL done = [storage attribute:NSStrikethroughStyleAttributeName atIndex:m.range.location effectiveRange:NULL] != nil;
        [storage addAttribute:kTagged value:[text substringWithRange:m.range] range:m.range];
        [storage addAttribute:NSBackgroundColorAttributeName value:rgb(kLook.tagBack) range:m.range];
        if (!done) [storage addAttribute:NSForegroundColorAttributeName value:rgb(kLook.accent) range:m.range];
    });
    each(kPicture, ^(NSTextCheckingResult *m) {
        if (blocked(m)) return;
        NSString *name = [text substringWithRange:[m rangeAtIndex:3]];
        NSSize size = picture_size(name);
        BOOL shown = NSEqualSizes(size, NSZeroSize) || [self reveals:m.range.location];
        NotePicture *picture = [NotePicture new];
        picture.name = name;
        picture.size = size;
        if ([m rangeAtIndex:2].location != NSNotFound) picture.width = [text substringWithRange:[m rangeAtIndex:2]].doubleValue;
        picture.indent = [m rangeAtIndex:1].length ? [[text substringWithRange:[m rangeAtIndex:1]] sizeWithAttributes:@{ NSFontAttributeName: base[NSFontAttributeName] }].width : 0;
        [storage removeAttribute:NSLinkAttributeName range:m.range];
        [storage addAttributes:@{ NSFontAttributeName: base[NSFontAttributeName], NSForegroundColorAttributeName: faint } range:m.range];
        if (!shown) hide(m.range);
        if (NSEqualSizes(size, NSZeroSize)) return;
        [storage addAttribute:kPictured value:picture range:m.range];
        [self fitPicture:picture on:[text lineRangeForRange:m.range] shown:shown];
        self.pictured = YES;
    });
    for (NSTextCheckingResult *m in [self secretsIn:all]) {
        NSRange value = [m rangeAtIndex:1];
        NSDictionary *look = @{ NSFontAttributeName: base[NSFontAttributeName], NSForegroundColorAttributeName: rgb(kLook.code), NSBackgroundColorAttributeName: rgb(kLook.tagBack) };
        for (NSAttributedStringKey key in @[NSLinkAttributeName, kTagged, NSStrikethroughStyleAttributeName, NSKernAttributeName]) [storage removeAttribute:key range:m.range];
        [storage addAttributes:look range:m.range];
        NSRange bars[] = { NSMakeRange(m.range.location, 2), NSMakeRange(NSMaxRange(value), 2) };
        if (m.range.location == self.openedSecret.location) {
            for (int i = 0; i < 2; i++) [storage addAttribute:NSForegroundColorAttributeName value:faint range:bars[i]];
            continue;
        }
        // The ends are enough to tell keys apart. A short one would give too much away.
        NSRange middle = value;
        if (value.length >= 12) {
            NSUInteger from = NSMaxRange([text rangeOfComposedCharacterSequencesForRange:NSMakeRange(value.location, 2)]);
            NSUInteger to = [text rangeOfComposedCharacterSequenceAtIndex:NSMaxRange(value) - 3].location;
            middle = NSMakeRange(from, to - from);
        }
        hide(bars[0]);
        hide(bars[1]);
        hide(middle);
        NSString *stars = @"******";
        [storage addAttributes:@{ kStars: stars, NSKernAttributeName: @([stars sizeWithAttributes:@{ NSFontAttributeName: base[NSFontAttributeName] }].width) }
                         range:[text rangeOfComposedCharacterSequenceAtIndex:middle.location]];
        [storage addAttribute:kHiding value:@(m.range.location) range:m.range];
    }
    if (self.mixed) [self directLines:all];
    [storage endEditing];
    self.typingAttributes = base;
    if (self.mixed) [self directTyping];
}

// Which way a line's first letter runs, or natural if it has none. A picture's address doesn't count.
- (NSWritingDirection)directionOf:(NSRange)line {
    if ([regex(kPicture) firstMatchInString:self.string options:0 range:line]) return NSWritingDirectionNatural;
    NSRange letter = [regex([NSString stringWithFormat:@"%@|\\p{Bidi_Class=L}", kRightToLeft]) rangeOfFirstMatchInString:self.string options:0 range:line];
    if (letter.location == NSNotFound) return NSWritingDirectionNatural;
    return has_rtl([self.string substringWithRange:letter]) ? NSWritingDirectionRightToLeft : NSWritingDirectionLeftToRight;
}

// The direction of the text above `at`, for lines without letters. Code doesn't count.
- (NSWritingDirection)directionAbove:(NSUInteger)at {
    NSWritingDirection way = NSWritingDirectionNatural;
    for (int i = 0; i < 100 && at > 0 && way == NSWritingDirectionNatural; i++) {
        NSRange line = [self.string lineRangeForRange:NSMakeRange(at - 1, 0)];
        if (![self.textStorage attribute:kCodeBlock atIndex:line.location effectiveRange:NULL]) way = [self directionOf:line];
        at = line.location;
    }
    return way;
}

// Sets each line's direction, and keeps dates and code readable inside text that runs the other way.
- (void)directLines:(NSRange)all {
    NSTextStorage *storage = self.textStorage;
    NSString *text = storage.string;
    NSWritingDirection above = [self directionAbove:all.location];
    for (NSUInteger at = all.location; at < NSMaxRange(all);) {
        NSRange line = [text lineRangeForRange:NSMakeRange(at, 0)];
        at = NSMaxRange(line);
        BOOL code = [storage attribute:kCodeBlock atIndex:line.location effectiveRange:NULL] != nil;
        NSWritingDirection way = code ? NSWritingDirectionLeftToRight : [self directionOf:line];
        if (way == NSWritingDirectionNatural) way = above;
        else if (!code) above = way;
        BOOL mirrored = way == NSWritingDirectionRightToLeft;
        NSMutableParagraphStyle *style = [[storage attribute:NSParagraphStyleAttributeName atIndex:line.location effectiveRange:NULL] mutableCopy];
        style.baseWritingDirection = mirrored ? NSWritingDirectionRightToLeft : NSWritingDirectionLeftToRight;
        style.alignment = mirrored ? NSTextAlignmentRight : NSTextAlignmentLeft;
        [storage addAttribute:NSParagraphStyleAttributeName value:style range:line];
        NotePicture *picture = [storage attribute:kPictured atIndex:line.location effectiveRange:NULL];
        picture.mirrored = mirrored;
        void (^embed)(NSString *, NSArray *) = ^(NSString *pattern, NSArray *directions) {
            for (NSTextCheckingResult *m in [regex(pattern) matchesInString:text options:0 range:line])
                [storage addAttribute:NSWritingDirectionAttributeName value:directions range:m.range];
        };
        NSNumber *across = @(NSWritingDirectionLeftToRight | NSWritingDirectionEmbedding);
        if (!code) {
            embed(kDue, @[across]);
            embed(kSecret, @[@(NSWritingDirectionLeftToRight | NSWritingDirectionOverride)]);
            embed(@"`[^`\\n]+`", @[across]);
        } else if (has_rtl([text substringWithRange:line])) { // Only the words run the other way, not the marks between them.
            NSNumber *forced = @(NSWritingDirectionLeftToRight | NSWritingDirectionOverride);
            embed(@"[^\\n]+", @[forced]);
            embed([NSString stringWithFormat:@"%@+(?: +%@+)*", kRightToLeft, kRightToLeft], @[forced, @(NSWritingDirectionRightToLeft | NSWritingDirectionEmbedding)]);
        }
    }
}

// The way new text at the caret would run.
- (void)directTyping {
    NSRange line = [self.string lineRangeForRange:NSMakeRange(self.selectedRange.location, 0)];
    NSWritingDirection way = [self directionOf:line];
    if (way == NSWritingDirectionNatural) way = [self directionAbove:line.location];
    if (way != NSWritingDirectionRightToLeft) return;
    NSMutableDictionary *typing = [self.typingAttributes mutableCopy];
    NSMutableParagraphStyle *style = [typing[NSParagraphStyleAttributeName] mutableCopy];
    style.baseWritingDirection = NSWritingDirectionRightToLeft;
    style.alignment = NSTextAlignmentRight;
    typing[NSParagraphStyleAttributeName] = style;
    self.typingAttributes = typing;
}

// Makes the line as tall as its picture. The Markdown goes below it while the caret's there.
- (void)fitPicture:(NotePicture *)picture on:(NSRange)line shown:(BOOL)shown {
    NSMutableParagraphStyle *tall = [[self baseAttributes][NSParagraphStyleAttributeName] mutableCopy];
    CGFloat height = [(NotesLayoutManager *)self.layoutManager sizeOf:picture].height + zoomed(kPictureGap);
    if (shown) height += [self.layoutManager defaultLineHeightForFont:note_font(13, NSFontWeightRegular)];
    tall.minimumLineHeight = tall.maximumLineHeight = height;
    tall.lineBreakMode = NSLineBreakByClipping;
    if (picture.mirrored) {
        tall.baseWritingDirection = NSWritingDirectionRightToLeft;
        tall.alignment = NSTextAlignmentRight;
    }
    [self.textStorage addAttribute:NSParagraphStyleAttributeName value:tall range:line];
}

- (void)setFrameSize:(NSSize)size {
    BOOL wider = size.width != NSWidth(self.frame);
    [super setFrameSize:size];
    if (!wider || !self.pictured || self.textStorage.editedMask != 0) return;
    NSTextStorage *storage = self.textStorage;
    [storage beginEditing];
    [storage enumerateAttribute:kPictured inRange:NSMakeRange(0, storage.length) options:0 usingBlock:^(NotePicture *picture, NSRange range, BOOL *stop) {
        (void)stop;
        if (picture) [self fitPicture:picture on:[self.string lineRangeForRange:range] shown:[self reveals:[self.string lineRangeForRange:range].location]];
    }];
    [storage endEditing];
}

// The picture on the line at `location`.
- (NSTextCheckingResult *)pictureAt:(NSUInteger)location {
    if ([self codeAt:location].location != NSNotFound) return nil;
    return [regex(kPicture) firstMatchInString:self.string options:0 range:[self lineAt:location marker:NULL]];
}

// Puts each picture on a line of its own, and the caret on the line after. Under a list item,
// they're indented to belong to it.
- (void)insertPictures:(NSArray<NSString *> *)names {
    NSRange range = self.selectedRange;
    NSTextCheckingResult *m = nil;
    NSRange line = [self lineAt:range.location marker:&m];
    NSString *before = [self.string substringWithRange:NSMakeRange(line.location, range.location - line.location)];
    BOOL empty = [before stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0;
    NSString *indent = m && !empty ? [[self.string substringWithRange:[m rangeAtIndex:1]] stringByAppendingString:@"    "]
        : [before substringWithRange:[regex(@"^[ \\t]*") rangeOfFirstMatchInString:before options:0 range:NSMakeRange(0, before.length)]];
    if (empty) range = NSMakeRange(line.location, NSMaxRange(range) - line.location);
    NSMutableString *text = [NSMutableString string];
    for (NSString *name in names) [text appendFormat:@"%@%@![](images/%@)", empty && !text.length ? @"" : @"\n", indent, name];
    NSUInteger end = NSMaxRange(range), caret = range.location + text.length + 1;
    if (end >= self.string.length || [self.string characterAtIndex:end] != '\n') [text appendString:@"\n"];
    [self breakUndoCoalescing];
    [self replace:range with:text];
    self.selectedRange = NSMakeRange(caret, 0);
    [self scrollRangeToVisible:self.selectedRange];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(paste:) && has_picture(NSPasteboard.generalPasteboard)) return YES;
    return [super validateUserInterfaceItem:item];
}

- (void)pastePictures:(NSPasteboard *)board {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSArray<NSURL *> *files = picture_files(board);
    NSString *type = [board availableTypeFromArray:@[NSPasteboardTypePNG, NSPasteboardTypeTIFF]];
    for (NSURL *file in files) {
        NSData *data = [NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:NULL];
        NSString *name = data ? save_picture(data) : nil;
        if (name) [names addObject:name];
    }
    if (!files.count && type) {
        NSData *data = [board dataForType:type];
        NSString *name = data ? save_picture(data) : nil;
        if (name) [names addObject:name];
    }
    if (names.count < MAX(1u, files.count)) NSBeep();
    if (names.count) [self insertPictures:names];
}

// A panel with room around the code. The ``` lines are its top and bottom edge, and show their marks
// only while the caret is in the block. They keep their height, so nothing moves.
- (void)styleBlock:(NSRange)block number:(NSUInteger)number base:(NSDictionary *)base {
    NSTextStorage *storage = self.textStorage;
    NSString *text = storage.string;
    NSColor *faint = rgb(kLook.faint);
    NSRange whole = [text lineRangeForRange:block], body = code_body(text, block);
    NSRange selection = self.selectedRange;
    BOOL open = (NSMaxRange(selection) > block.location || selection.location == block.location) && selection.location <= NSMaxRange(block);
    NSFont *font = note_font(12.5, NSFontWeightRegular), *small = note_font(10, NSFontWeightRegular);
    CGFloat cell = [@"0" sizeWithAttributes:@{ NSFontAttributeName: font }].width, pad = zoomed(10);

    NSMutableParagraphStyle *style = [base[NSParagraphStyleAttributeName] mutableCopy];
    style.firstLineHeadIndent = style.headIndent = pad;
    style.tailIndent = -pad;
    style.tabStops = @[];
    style.defaultTabInterval = 4 * cell;
    style.paragraphSpacing = 0;
    [storage setAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: rgb(kLook.ink),
                              NSParagraphStyleAttributeName: style, kCodeBlock: @(number) } range:whole];

    NSRange first = [text lineRangeForRange:NSMakeRange(block.location, 0)];
    NSUInteger end = 0;
    [text getLineStart:NULL end:NULL contentsEnd:&end forRange:first];
    NSRange label = NSMakeRange(first.location + 3, end - first.location - 3);
    NSMutableParagraphStyle *edge = [style mutableCopy];
    edge.paragraphSpacingBefore = zoomed(4);
    edge.minimumLineHeight = zoomed(18); // The extra goes above the words.
    [storage addAttributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: faint, NSParagraphStyleAttributeName: edge } range:first];
    if (!open) {
        NSDictionary *gone = @{ NSForegroundColorAttributeName: NSColor.clearColor };
        [storage addAttributes:gone range:NSMakeRange(first.location, 3)];
        // Moves the language to the edge.
        if (label.length) [storage addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:0.01] range:NSMakeRange(first.location, 3)];
    }
    NSRange last = [text lineRangeForRange:NSMakeRange(NSMaxRange(block), 0)];
    if (last.location > first.location && [[text substringWithRange:last] hasPrefix:@"```"]) {
        edge = [style mutableCopy];
        edge.paragraphSpacing = zoomed(9);
        [storage addAttributes:@{ NSFontAttributeName: small, NSForegroundColorAttributeName: open ? faint : NSColor.clearColor,
                                  NSParagraphStyleAttributeName: edge } range:last];
    }
    if (body.location == NSNotFound) return;

    // Lines that wrap go in a little further than they started.
    [text enumerateSubstringsInRange:body options:NSStringEnumerationByLines | NSStringEnumerationSubstringNotRequired
                          usingBlock:^(NSString *none, NSRange line, NSRange enclosing, BOOL *stop) {
        (void)none; (void)stop;
        CGFloat columns = 0;
        for (NSUInteger i = line.location; i < NSMaxRange(line); i++) {
            unichar c = [text characterAtIndex:i];
            if (c == '\t') columns = (floor(columns / 4) + 1) * 4; else if (c == ' ') columns++; else break;
        }
        NSMutableParagraphStyle *hang = [style mutableCopy];
        hang.headIndent = MIN(pad + (columns + 2) * cell, pad + 24 * cell);
        [storage addAttribute:NSParagraphStyleAttributeName value:hang range:enclosing];
    }];

    NSString *language = [[text substringWithRange:label] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    if ([@[@"text", @"txt", @"plain", @"md", @"markdown"] containsObject:language]) return;
    // With no language, words such as "with" are only keywords if the rest looks like code.
    if (!language.length && [regex(@"[{};=<>]|\\w\\(") rangeOfFirstMatchInString:text options:0 range:body].location == NSNotFound) return;
    [code_words(language) enumerateMatchesInString:text options:0 range:body usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        (void)flags; (void)stop;
        if ([m rangeAtIndex:1].location != NSNotFound) {
            [storage addAttribute:NSForegroundColorAttributeName value:faint range:m.range];
            [storage applyFontTraits:NSItalicFontMask range:m.range];
        } else [storage addAttribute:NSForegroundColorAttributeName value:rgb([m rangeAtIndex:4].location != NSNotFound ? kLook.accent : kLook.code) range:m.range];
    }];
}

// The code around a place in the text, or not found. The ``` lines don't count.
- (NSRange)codeAt:(NSUInteger)location {
    for (NSValue *block in self.codeBlocks) {
        NSRange body = code_body(self.string, block.rangeValue);
        if (body.location != NSNotFound && location >= body.location && location <= NSMaxRange(body)) return body;
    }
    return NSMakeRange(NSNotFound, 0);
}
- (BOOL)inCode { return [self codeAt:self.selectedRange.location].location != NSNotFound; }

// How far the code is indented by each step: its smallest indent, or 4.
- (NSString *)indentIn:(NSRange)body {
    __block NSUInteger least = 0;
    [regex(@"^( {2,8})(?=\\S)") enumerateMatchesInString:self.string options:0 range:body usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        (void)flags; (void)stop;
        if (!least || m.range.length < least) least = m.range.length;
    }];
    return [@"" stringByPaddingToLength:least ?: 4 withString:@" " startingAtIndex:0];
}

// Tab and Shift-Tab in code. Several selected lines move together.
- (void)indentCode:(NSRange)body back:(BOOL)back {
    NSString *step = [self indentIn:body];
    NSRange range = self.selectedRange;
    if (!back && ![[self.string substringWithRange:range] containsString:@"\n"]) { [self insertText:step replacementRange:range]; return; }
    range = NSIntersectionRange([self.string lineRangeForRange:range], body);
    NSString *old = [self.string substringWithRange:range];
    NSString *new = back ? swap(old, [NSString stringWithFormat:@"^(?: {1,%lu}|\\t)", (unsigned long)step.length], @"") : swap(old, @"^(?=.)", step);
    if ([new isEqual:old]) return;
    NSUInteger caret = self.selectedRange.location;
    BOOL several = self.selectedRange.length > 0;
    [self replace:range with:new];
    NSUInteger moved = caret > range.location + (old.length - MIN(old.length, new.length)) ? caret - (old.length - MIN(old.length, new.length)) : range.location;
    self.selectedRange = several ? NSMakeRange(range.location, new.length) : NSMakeRange(moved, 0);
}

// The third ` of a line's first three. An opening one gets its closing line at once, so the rest
// of the note doesn't turn into code. A closing one steps over the line that's already there.
- (void)finishFence {
    NSUInteger caret = self.selectedRange.location;
    NSRange line = [self lineAt:caret marker:NULL];
    if (caret != NSMaxRange(line) || ![[self.string substringWithRange:line] isEqual:@"```"]) return;
    NSRegularExpression *fence = regex(@"^```.*$");
    NSUInteger before = [fence numberOfMatchesInString:self.string options:0 range:NSMakeRange(0, line.location)];
    NSUInteger after = [fence numberOfMatchesInString:self.string options:0 range:NSMakeRange(caret, self.string.length - caret)];
    if (before % 2 == 0) {
        if (after % 2) return;
        [self replace:NSMakeRange(caret, 0) with:@"\n```"];
        self.selectedRange = NSMakeRange(caret, 0);
    } else if (caret < self.string.length) {
        NSRange next = [self lineAt:caret + 1 marker:NULL];
        if (![[self.string substringWithRange:next] isEqual:@"```"]) return;
        [self replace:NSMakeRange(line.location, next.location - line.location) with:@""];
        self.selectedRange = NSMakeRange(line.location + 3, 0);
    }
}

- (BOOL)reveals:(NSUInteger)line {
    return line == self.revealed.location || NSLocationInRange(line, self.revealed);
}

#pragma mark - Secrets

// In code, || usually means "or", so only what's certainly a key counts there.
- (NSArray<NSTextCheckingResult *> *)secretsIn:(NSRange)range {
    NSArray<NSTextCheckingResult *> *all = [regex(kSecret) matchesInString:self.string options:0 range:range];
    if (!all.count) return all;
    return [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSTextCheckingResult *m, NSDictionary *bindings) {
        (void)bindings;
        return [self codeAt:m.range.location].location == NSNotFound || surely_secret([self.string substringWithRange:[m rangeAtIndex:1]]);
    }]];
}

// The secret with `at` between its bars, or touching them if `touching`.
- (NSRange)secretAt:(NSUInteger)at touching:(BOOL)touching {
    for (NSTextCheckingResult *m in [self secretsIn:[self lineAt:at marker:NULL]])
        if (touching ? at >= m.range.location && at <= NSMaxRange(m.range) : at > m.range.location && at < NSMaxRange(m.range)) return m.range;
    return NSMakeRange(NSNotFound, 0);
}

// The caret steps over what's hidden, and a selection takes in all of it or none.
- (NSUInteger)step:(NSUInteger)to from:(NSUInteger)from {
    NSRange secret = [self secretAt:to touching:NO];
    if (secret.location == NSNotFound || secret.location == self.openedSecret.location) return to;
    return to >= from && from < NSMaxRange(secret) ? NSMaxRange(secret) : secret.location;
}

- (void)showSecret:(NSRange)secret {
    self.openedSecret = secret;
    self.selectedRange = NSMakeRange(NSMaxRange(secret) - 2, 0);
    [self restyleChanges];
}

- (void)hideSecret {
    NSRange secret = self.openedSecret;
    if (secret.location == NSNotFound) return;
    self.openedSecret = NSMakeRange(NSNotFound, 0);
    secret = [self secretAt:MIN(self.selectedRange.location, self.string.length) touching:NO];
    if (secret.location != NSNotFound) self.selectedRange = NSMakeRange(NSMaxRange(secret), 0);
    [self restyleChanges];
}

// Where the hidden secret under the pointer is.
- (NSRange)secretUnder:(NSEvent *)event {
    NSRange none = NSMakeRange(NSNotFound, 0);
    if (self.string.length == 0) return none;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    point.x -= self.textContainerOrigin.x;
    point.y -= self.textContainerOrigin.y;
    NSUInteger at = [self.layoutManager characterIndexForGlyphAtIndex:[self.layoutManager glyphIndexForPoint:point inTextContainer:self.textContainer]];
    if (at >= self.string.length) return none;
    for (NSTextCheckingResult *m in [self secretsIn:[self lineAt:at marker:NULL]]) {
        if (m.range.location == self.openedSecret.location) continue;
        __block BOOL inside = NO;
        NSRange glyphs = [self.layoutManager glyphRangeForCharacterRange:m.range actualCharacterRange:NULL];
        [self.layoutManager enumerateEnclosingRectsForGlyphRange:glyphs withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:self.textContainer
                                                      usingBlock:^(NSRect box, BOOL *stop) { if (NSPointInRect(point, box)) inside = *stop = YES; }];
        if (inside) return m.range;
    }
    return none;
}

// Puts bars around the selection, or the word at the caret, or takes them off.
- (void)toggleSecret:(id)sender {
    (void)sender;
    NSRange range = self.selectedRange;
    NSRange there = [self secretAt:range.location touching:YES];
    if (there.location != NSNotFound && NSMaxRange(range) <= NSMaxRange(there)) {
        self.openedSecret = NSMakeRange(NSNotFound, 0);
        NSString *value = [self.string substringWithRange:NSMakeRange(there.location + 2, there.length - 4)];
        [self replace:there with:value];
        self.selectedRange = NSMakeRange(there.location, value.length);
        return;
    }
    if (range.length == 0) { // Up to the spaces on either side.
        NSRange line = [self lineAt:range.location marker:NULL];
        NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
        while (range.location > line.location && ![space characterIsMember:[self.string characterAtIndex:range.location - 1]]) { range.location--; range.length++; }
        while (NSMaxRange(range) < NSMaxRange(line) && ![space characterIsMember:[self.string characterAtIndex:NSMaxRange(range)]]) range.length++;
    }
    NSString *text = [self.string substringWithRange:range], *hidden = barred(text);
    if ([hidden isEqual:text] || [text containsString:@"\n"] || ([self inCode] && !surely_secret(text))) { NSBeep(); return; }
    [self replace:range with:hidden];
    self.selectedRange = NSMakeRange(range.location + hidden.length, 0);
}

// Deleting next to a hidden secret takes all of it. Part of it would leave the rest in plain sight.
- (BOOL)deleteSecret:(BOOL)back {
    NSRange caret = self.selectedRange;
    if (caret.length) return NO;
    NSRange secret = [self secretAt:caret.location touching:YES];
    if (secret.location == NSNotFound || secret.location == self.openedSecret.location || caret.location != (back ? NSMaxRange(secret) : secret.location)) return NO;
    [self breakUndoCoalescing];
    [self replace:secret with:@""];
    return YES;
}
- (void)deleteForward:(id)sender { if (![self deleteSecret:NO]) [super deleteForward:sender]; }
// Selecting first keeps these from stopping halfway through one.
- (void)erase:(SEL)select or:(void (^)(void))usual {
    if (self.selectedRange.length || ![self secretsIn:[self.string lineRangeForRange:self.selectedRange]].count) { usual(); return; }
    [NSApp sendAction:select to:self from:self];
    if (self.selectedRange.length) [super deleteBackward:self];
}
- (void)deleteWordBackward:(id)sender { [self erase:@selector(moveWordLeftAndModifySelection:) or:^{ [super deleteWordBackward:sender]; }]; }
- (void)deleteWordForward:(id)sender { [self erase:@selector(moveWordRightAndModifySelection:) or:^{ [super deleteWordForward:sender]; }]; }
- (void)deleteToBeginningOfLine:(id)sender { [self erase:@selector(moveToBeginningOfLineAndModifySelection:) or:^{ [super deleteToBeginningOfLine:sender]; }]; }
- (void)deleteToEndOfLine:(id)sender { [self erase:@selector(moveToEndOfLineAndModifySelection:) or:^{ [super deleteToEndOfLine:sender]; }]; }

#pragma mark - Caret and keys

// Moving to another line shows and hides heading marks. Waits for a drag to finish, so text
// doesn't shift under the pointer.
- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)selecting {
    if (self.textStorage.editedMask == 0 && ranges.count == 1 && NSMaxRange(ranges[0].rangeValue) <= self.string.length) {
        NSRange to = ranges[0].rangeValue, from = self.selectedRange;
        NSUInteger start = [self step:to.location from:from.location];
        NSUInteger end = to.length ? [self step:NSMaxRange(to) from:NSMaxRange(from)] : start;
        if (start != to.location || end != NSMaxRange(to)) ranges = @[[NSValue valueWithRange:NSMakeRange(start, MAX(end, start) - start)]];
    }
    [super setSelectedRanges:ranges affinity:affinity stillSelecting:selecting];
    if (selecting || self.textStorage.editedMask != 0) return;
    if (self.openedSecret.location != NSNotFound) {
        NSRange secret = [self secretAt:self.selectedRange.location touching:NO];
        if (secret.location == self.openedSecret.location && NSMaxRange(self.selectedRange) <= NSMaxRange(secret)) self.openedSecret = secret;
        else [self hideSecret];
    }
    if (!NSEqualRanges([self.string lineRangeForRange:self.selectedRange], self.revealed)
        || !NSEqualRanges([self linkAround:self.selectedRange], self.openedLink)) [self restyleChanges];
    [self updatePicker];
}

// The link on the line at `location` that matches `pattern` and holds or touches it.
- (NSTextCheckingResult *)link:(NSString *)pattern at:(NSUInteger)location {
    for (NSTextCheckingResult *m in [regex(pattern) matchesInString:self.string options:0 range:[self lineAt:location marker:NULL]])
        if (location >= m.range.location && location <= NSMaxRange(m.range)) return m;
    return nil;
}

// The link with the caret inside it. Right before or after doesn't count, so it closes when you leave.
- (NSRange)linkAround:(NSRange)selection {
    NSUInteger at = selection.location;
    for (NSTextCheckingResult *m in [regex(kLooseLink) matchesInString:self.string options:0 range:[self lineAt:at marker:NULL]])
        if (NSMaxRange(selection) > m.range.location && at < NSMaxRange(m.range)
            && (selection.length > 0 || at > m.range.location)) return m.range;
    return NSMakeRange(NSNotFound, 0);
}

// The caret is a block. AppKit clears only the thin one, so ask for the rest.
- (NSFont *)caretFont {
    NSUInteger at = self.selectedRange.location;
    NSFont *font = at < self.string.length && [self.string characterAtIndex:at] != '\n'
        ? [self.textStorage attribute:NSFontAttributeName atIndex:at effectiveRange:NULL] : nil;
    return font.pointSize > 1 ? font : note_font(13, NSFontWeightRegular);
}
- (BOOL)mirroredAtCaret {
    NSUInteger at = self.selectedRange.location;
    if (at >= self.string.length || [self.string characterAtIndex:at] == '\n') {
        NSParagraphStyle *style = at > 0 && at == self.string.length && [self.string characterAtIndex:at - 1] == '\n' ? self.typingAttributes[NSParagraphStyleAttributeName]
            : self.string.length ? [self.textStorage attribute:NSParagraphStyleAttributeName atIndex:MIN(at, self.string.length - 1) effectiveRange:NULL] : nil;
        return style.baseWritingDirection == NSWritingDirectionRightToLeft;
    }
    unsigned char level = 0;
    NSUInteger glyph = [self.layoutManager glyphIndexForCharacterAtIndex:at];
    (void)[self.layoutManager getGlyphsInRange:NSMakeRange(glyph, 1) glyphs:NULL properties:NULL characterIndexes:NULL bidiLevels:&level];
    return level % 2 == 1;
}
- (void)drawInsertionPointInRect:(NSRect)rect color:(NSColor *)color turnedOn:(BOOL)on {
    rect.size.width = [@"0" sizeWithAttributes:@{ NSFontAttributeName: [self caretFont] }].width;
    if (self.pictured && [self pictureAt:self.selectedRange.location]) { // Beside the Markdown, not the picture.
        CGFloat height = MIN(NSHeight(rect), [self.layoutManager defaultLineHeightForFont:[self caretFont]]);
        rect = NSMakeRect(NSMinX(rect), NSMaxY(rect) - height, NSWidth(rect), height);
    }
    if (self.mixed) {
        // Between two directions there are two places for the caret, and AppKit gives each half the height.
        if (NSHeight(rect) < 0.7 * [self.layoutManager defaultLineHeightForFont:[self caretFont]]) rect.size.width = MAX(2, zoomed(2));
        else if ([self mirroredAtCaret]) rect.origin.x -= NSWidth(rect); // Over the next letter, which is to the left.
    }
    if (on) {
        [[color colorWithAlphaComponent:0.6] setFill];
        NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
    } else [self setNeedsDisplayInRect:rect avoidAdditionalLayout:YES];
}
- (void)setNeedsDisplayInRect:(NSRect)rect avoidAdditionalLayout:(BOOL)avoid {
    if (NSWidth(rect) < 4) {
        rect.size.width += zoomed(22);
        if (self.mixed) { rect.origin.x -= zoomed(22); rect.size.width += zoomed(22); }
    }
    [super setNeedsDisplayInRect:rect avoidAdditionalLayout:avoid];
}

- (void)didChangeText {
    [super didChangeText];
    [self restyleChanges];
    [self updatePicker];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(postEdited) object:nil];
    [self performSelector:@selector(postEdited) withObject:nil afterDelay:kSaveDelay
                  inModes:@[NSRunLoopCommonModes]];
}

- (void)postEdited { post(CommandEdited); }

- (void)replace:(NSRange)range with:(NSString *)text {
    if (![self shouldChangeTextInRange:range replacementString:text]) return;
    [self.textStorage replaceCharactersInRange:range withString:text];
    [self didChangeText];
}

// The caret's line without its newline, and its list marker if it has one.
- (NSRange)lineAt:(NSUInteger)location marker:(NSTextCheckingResult **)marker {
    NSUInteger start = 0, end = 0;
    [self.string getLineStart:&start end:NULL contentsEnd:&end forRange:NSMakeRange(location, 0)];
    NSRange line = NSMakeRange(start, end - start);
    if (marker) *marker = [regex(kListLine) firstMatchInString:self.string options:0 range:line];
    return line;
}

- (void)insertNewline:(id)sender {
    NSTextCheckingResult *m = nil;
    NSRange caret = self.selectedRange;
    NSRange line = [self lineAt:caret.location marker:&m];
    NSRange link = [self linkAround:caret];
    if (link.location != NSNotFound) { // Return finishes a link rather than splitting it.
        self.selectedRange = NSMakeRange(NSMaxRange(link), 0);
        return;
    }
    NSRange code = [self codeAt:caret.location];
    if (code.location != NSNotFound) { // Keeps the indent, and goes further in after a bracket.
        NSString *before = [self.string substringWithRange:NSMakeRange(line.location, caret.location - line.location)];
        NSString *indent = [before substringWithRange:[regex(@"^[ \\t]*") rangeOfFirstMatchInString:before options:0 range:NSMakeRange(0, before.length)]];
        BOOL further = [regex(@"[\\{\\(\\[][ \\t]*$") numberOfMatchesInString:before options:0 range:NSMakeRange(0, before.length)] > 0;
        [super insertText:[NSString stringWithFormat:@"\n%@%@", indent, further ? [self indentIn:code] : @""] replacementRange:caret];
        return;
    }
    if (!m || caret.location < NSMaxRange(m.range)) { [super insertNewline:sender]; return; }
    if (caret.length == 0 && NSMaxRange(m.range) == NSMaxRange(line)) { // Return on an empty item ends the list.
        [self replace:line with:@""];
        return;
    }
    NSString *indent = [self.string substringWithRange:[m rangeAtIndex:1]];
    NSString *marker = [self.string substringWithRange:[m rangeAtIndex:2]];
    if ([marker isEqual:@"☑"]) marker = @"☐";
    else if ([marker hasSuffix:@"."]) marker = [NSString stringWithFormat:@"%ld.", (long)marker.integerValue + 1];
    [self insertText:[NSString stringWithFormat:@"\n%@%@ ", indent, marker] replacementRange:caret];
}

- (void)insertLineBreak:(id)sender { [super insertNewline:sender]; }

- (void)deleteBackward:(id)sender {
    if ([self deleteSecret:YES]) return;
    NSTextCheckingResult *m = nil;
    NSRange caret = self.selectedRange;
    (void)[self lineAt:caret.location marker:&m];
    if (m && caret.length == 0 && caret.location == NSMaxRange(m.range) && ![self inCode]) {
        [self replace:NSMakeRange([m rangeAtIndex:2].location, NSMaxRange(m.range) - [m rangeAtIndex:2].location) with:@""];
        return;
    }
    // Takes a picture out in one go, from the end of its line or from the text below it.
    NSRange line = [self lineAt:caret.location marker:NULL];
    NSTextCheckingResult *here = caret.length == 0 ? [self pictureAt:caret.location] : nil;
    if (here && caret.location == NSMaxRange(line)) { [self replace:line with:@""]; return; }
    if (!here && caret.length == 0 && line.length > 0 && line.location > 0 && caret.location == line.location && [self pictureAt:line.location - 1]) {
        NSRange above = [self lineAt:line.location - 1 marker:NULL];
        [self replace:NSMakeRange(above.location, above.length + 1) with:@""];
        return;
    }
    [super deleteBackward:sender];
}

- (void)insertText:(id)value replacementRange:(NSRange)range {
    [super insertText:value replacementRange:range];
    NSString *typed = [value isKindOfClass:NSAttributedString.class] ? [value string] : value;
    if ([typed isEqual:@"`"] && !self.hasMarkedText) { [self finishFence]; return; }
    NSRange code = [self codeAt:self.selectedRange.location];
    if (code.location != NSNotFound) {
        if (self.hasMarkedText || typed.length != 1 || ![@"})]" containsString:typed]) return;
        // A closing bracket at the start of a line goes back out.
        NSUInteger at = self.selectedRange.location - 1;
        NSRange start = [self lineAt:at marker:NULL];
        NSString *indent = [self.string substringWithRange:NSMakeRange(start.location, at - start.location)];
        NSUInteger step = [self indentIn:code].length;
        if (indent.length >= step && ![indent stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" "]].length)
            [self replace:NSMakeRange(at - step, step) with:@""];
        return;
    }
    if ([typed isEqual:@"@"] && !self.hasMarkedText) {
        NSUInteger at = self.selectedRange.location - 1;
        if (at == 0 || [@" \t\n(" containsString:[self.string substringWithRange:NSMakeRange(at - 1, 1)]]) [self pickFrom:at dueOnly:NO];
    }
    if (![typed isEqual:@" "] || self.hasMarkedText) return;
    // "[] ", "[ ] " and "- " turn into list markers as they're typed.
    NSUInteger caret = self.selectedRange.location;
    NSRange line = [self lineAt:caret marker:NULL];
    NSString *before = [self.string substringWithRange:NSMakeRange(line.location, caret - line.location)];
    NSString *after = swap(before, @"^([ \\t]*)(?:[•\\-\\*] )?\\[ ?\\] $", @"$1☐ ");
    after = swap(after, @"^([ \\t]*)(?:[•\\-\\*] )?\\[[xX]\\] $", @"$1☑ ");
    after = swap(after, @"^([ \\t]*)[\\-\\*] $", @"$1• ");
    if (![after isEqual:before]) [self replace:NSMakeRange(line.location, before.length) with:after];
}

- (void)insertTab:(id)sender {
    NSTextCheckingResult *m = nil;
    NSRange code = [self codeAt:self.selectedRange.location];
    if (code.location != NSNotFound) { [self indentCode:code back:NO]; return; }
    NSRange opened = [self linkAround:self.selectedRange];
    if (opened.location != NSNotFound) { // From the words to the address, then out.
        m = [self link:kLooseLink at:opened.location + 1];
        NSRange address = [m rangeAtIndex:2];
        self.selectedRange = self.selectedRange.location < address.location ? address : NSMakeRange(NSMaxRange(opened), 0);
        return;
    }
    NSRange line = [self lineAt:self.selectedRange.location marker:&m];
    if (m) [self replace:NSMakeRange(line.location, 0) with:@"    "];
    else [super insertTab:sender];
}

- (void)insertBacktab:(id)sender {
    (void)sender;
    NSRange code = [self codeAt:self.selectedRange.location];
    if (code.location != NSNotFound) { [self indentCode:code back:YES]; return; }
    NSRange line = [self lineAt:self.selectedRange.location marker:NULL];
    NSRange indent = [regex(@"^(?: {1,4}|\\t)") rangeOfFirstMatchInString:self.string options:0 range:line];
    if (indent.location != NSNotFound) [self replace:indent with:@""];
}

// Swaps the list or heading marker on the caret's line, keeping the caret on the same word.
- (void)setMarker:(NSString *)marker {
    if ([self inCode]) return;
    NSTextCheckingResult *m = nil;
    NSUInteger caret = self.selectedRange.location;
    NSRange line = [self lineAt:caret marker:&m];
    NSRange old = m ? NSMakeRange([m rangeAtIndex:2].location, NSMaxRange(m.range) - [m rangeAtIndex:2].location)
                    : [regex(kHeading) rangeOfFirstMatchInString:self.string options:0 range:line];
    if (old.location == NSNotFound) old = NSMakeRange(line.location, 0);
    // Headings start at the edge.
    if ([marker hasPrefix:@"#"]) old = NSMakeRange(line.location, NSMaxRange(old) - line.location);
    [self replace:old with:marker];
    NSUInteger moved = caret >= NSMaxRange(old) ? caret - old.length + marker.length : old.location + marker.length;
    self.selectedRange = NSMakeRange(moved, 0);
}

- (unichar)markerAtCaret {
    NSTextCheckingResult *m = nil;
    (void)[self lineAt:self.selectedRange.location marker:&m];
    return m ? [self.string characterAtIndex:[m rangeAtIndex:2].location] : 0;
}

- (void)toggleTask:(id)sender {
    (void)sender;
    unichar c = [self markerAtCaret];
    [self setMarker:c == L'☐' || c == L'☑' ? @"" : @"☐ "];
}

- (void)toggleDone:(id)sender {
    (void)sender;
    [self setMarker:[self markerAtCaret] == L'☐' ? @"☑ " : @"☐ "];
}

#pragma mark Moving items

// Each line's text, and how far in it is: an item's indent, or -1 for other text and -2 for code.
- (NSArray<NSString *> *)lines:(NSMutableArray<NSNumber *> *)depths {
    NSArray<NSString *> *lines = [self.string componentsSeparatedByString:@"\n"];
    NSArray<NSValue *> *blocks = self.codeBlocks;
    NSUInteger at = 0, block = 0;
    for (NSString *line in lines) {
        while (block < blocks.count && NSMaxRange(blocks[block].rangeValue) <= at) block++;
        NSInteger depth = -1;
        NSTextCheckingResult *m = [regex(kListLine) firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        if (block < blocks.count && blocks[block].rangeValue.location <= at) depth = -2;
        else if (m && [line characterAtIndex:[m rangeAtIndex:2].location] == '>') m = nil;
        else if (!m) m = [regex(kPicture) firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]; // Pictures move like items.
        if (depth != -2 && m) {
            depth = 0;
            for (NSUInteger i = 0; i < [m rangeAtIndex:1].length; i++) depth += [line characterAtIndex:i] == '\t' ? 4 : 1;
        }
        [depths addObject:@(depth)];
        at += line.length + 1;
    }
    return lines;
}

// The lines of the caret or selection, counted from 0. A selection that ends at the start of a
// line leaves that line out.
- (NSRange)pickedLines {
    NSRange picked = self.selectedRange;
    NSUInteger first = 0, last = 0, end = NSMaxRange(picked) - (picked.length > 0);
    for (NSUInteger i = 0; i < end; i++) {
        if ([self.string characterAtIndex:i] != '\n') continue;
        if (i < picked.location) first++;
        last++;
    }
    return NSMakeRange(first, last - first + 1);
}

// Whether every selected line is a checklist, bullet or numbered item.
- (BOOL)onItem {
    if (self.picker || self.list || self.hasMarkedText) return NO;
    NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
    (void)[self lines:depths];
    NSRange picked = [self pickedLines];
    for (NSUInteger i = picked.location; i < NSMaxRange(picked); i++) if (depths[i].integerValue < 0) return NO;
    return YES;
}

// Moves the item and everything indented under it past the next item at its level. At the end of
// its group, an indented item goes to the neighboring parent, and one at the edge steps over text.
- (void)moveItem:(BOOL)up {
    if (![self onItem]) return;
    NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
    NSArray<NSString *> *lines = [self lines:depths];
    NSInteger (^depth)(NSUInteger) = ^(NSUInteger i) { return i < depths.count ? depths[i].integerValue : (NSInteger)-1; };
    NSRange picked = [self pickedLines];
    NSUInteger first = picked.location, end = NSMaxRange(picked);
    NSInteger level = depth(first);
    for (NSUInteger i = first; i < end; i++) level = MIN(level, depth(i));
    while (depth(end) > level) end++;

    // The lines to change places with.
    NSUInteger from = up ? first : end, to = from;
    if (up) {
        if (!first) return;
        from--;
        if (depth(from) >= level) while (from > 0 && depth(from) > level && depth(from - 1) >= level) from--;
        else if (depth(from) >= 0) { if (!from || depth(from - 1) < 0) return; } // Its parent, which needs an item above.
        else if (level > 0) return;
        else while (depth(from) == -2 && from > 0 && depth(from - 1) == -2) from--;
        if (!from && depth(0) < 0) return; // The first line is the note's title.
    } else {
        if (end >= lines.count) return;
        to++;
        if (depth(from) >= 0) { if (depth(from) == level) while (depth(to) > level) to++; }
        else if (level > 0) return;
        else while (depth(from) == -2 && depth(to) == -2) to++;
    }

    NSRange mine = NSMakeRange(first, end - first), other = NSMakeRange(from, to - from);
    NSRange all = NSUnionRange(mine, other);
    NSMutableArray<NSString *> *swapped = [[lines subarrayWithRange:up ? mine : other] mutableCopy];
    [swapped addObjectsFromArray:[lines subarrayWithRange:up ? other : mine]];

    // Numbers stay in order: the first numbered line keeps the first number, and so on.
    NSString *numbered = @"^[ \\t]*(\\d+)\\. ";
    NSString *(^number)(NSString *) = ^NSString *(NSString *line) {
        NSTextCheckingResult *m = [regex(numbered) firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        return m ? [line substringWithRange:[m rangeAtIndex:1]] : nil;
    };
    NSMutableArray<NSString *> *numbers = [NSMutableArray array];
    for (NSUInteger i = all.location; i < NSMaxRange(all); i++) if (depth(i) == level && number(lines[i])) [numbers addObject:number(lines[i])];
    NSUInteger next = 0;
    for (NSUInteger i = 0; i < swapped.count; i++) {
        NSUInteger was = up ? (i < mine.length ? first + i : from + i - mine.length) : (i < other.length ? from + i : first + i - other.length);
        if (depth(was) != level || !number(swapped[i])) continue;
        NSRange digits = [swapped[i] rangeOfString:number(swapped[i])];
        swapped[i] = [swapped[i] stringByReplacingCharactersInRange:digits withString:numbers[next++]];
    }

    // The caret keeps its place in the words, measured from the end of its line.
    NSUInteger (^start)(NSArray<NSString *> *, NSUInteger) = ^(NSArray<NSString *> *of, NSUInteger line) {
        NSUInteger at = 0;
        for (NSUInteger i = 0; i < line; i++) at += of[i].length + 1;
        return at;
    };
    NSUInteger begin = start(lines, all.location), shift = up ? 0 : other.length;
    NSRange selected = self.selectedRange;
    NSUInteger ends[2] = { selected.location, NSMaxRange(selected) };
    for (int e = 0; e < 2; e++) {
        NSUInteger line = first, at = start(lines, first);
        while (line + 1 < end && ends[e] > at + lines[line].length) at += lines[line++].length + 1;
        NSUInteger after = at + lines[line].length - MIN(ends[e], at + lines[line].length);
        NSUInteger now = shift + line - first;
        ends[e] = begin + start(swapped, now) + swapped[now].length - MIN(after, swapped[now].length);
    }

    NSUInteger length = start(lines, NSMaxRange(all)) - begin - 1;
    [self breakUndoCoalescing];
    [self replace:NSMakeRange(begin, length) with:[swapped componentsJoinedByString:@"\n"]];
    self.selectedRange = NSMakeRange(ends[0], ends[1] - ends[0]);
    [self scrollRangeToVisible:self.selectedRange];
}
- (void)moveItemUp:(id)sender { (void)sender; [self moveItem:YES]; }
- (void)moveItemDown:(id)sender { (void)sender; [self moveItem:NO]; }

- (void)toggleQuote:(id)sender {
    (void)sender;
    [self setMarker:[self markerAtCaret] == '>' ? @"" : @"> "];
}

- (void)toggleHeading:(NSMenuItem *)sender {
    NSRange line = [self lineAt:self.selectedRange.location marker:NULL];
    NSTextCheckingResult *m = [regex(kHeading) firstMatchInString:self.string options:0 range:line];
    BOOL same = m && [m rangeAtIndex:1].length == (NSUInteger)sender.tag;
    NSString *marks = [@"" stringByPaddingToLength:(NSUInteger)sender.tag withString:@"#" startingAtIndex:0];
    [self setMarker:same ? @"" : [marks stringByAppendingString:@" "]];
}

- (void)wrapSelection:(NSString *)mark {
    if ([self inCode]) return;
    NSRange range = self.selectedRange;
    NSString *text = [self.string substringWithRange:range];
    NSUInteger n = mark.length;
    BOOL wrapped = text.length > 2 * n && [text hasPrefix:mark] && [text hasSuffix:mark];
    NSString *result = wrapped ? [text substringWithRange:NSMakeRange(n, text.length - 2 * n)]
                               : [NSString stringWithFormat:@"%@%@%@", mark, text, mark];
    [self replace:range with:result];
    self.selectedRange = range.length ? NSMakeRange(range.location, result.length) : NSMakeRange(range.location + n, 0);
}
- (void)toggleBold:(id)sender { (void)sender; [self wrapSelection:@"**"]; }
- (void)toggleItalic:(id)sender { (void)sender; [self wrapSelection:@"*"]; }

// Adds a link using the address on the clipboard, if there's one. On a link, picks out its words
// to change, and Tab goes on to the address.
- (void)addLink:(id)sender {
    (void)sender;
    if ([self inCode]) return;
    NSRange range = self.selectedRange;
    NSTextCheckingResult *there = [self link:kLooseLink at:range.location];
    if (there) { self.selectedRange = [there rangeAtIndex:1]; return; }
    NSString *words = [self.string substringWithRange:range];
    if ([words containsString:@"\n"]) { NSBeep(); return; }
    NSString *address = lone_link([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @"");
    NSString *own = lone_link(words);
    if (own) { address = own; words = @""; }
    [self insertLink:address words:words over:range];
}

- (void)insertLink:(NSString *)address words:(NSString *)words over:(NSRange)range {
    words = swap(words, @"[\\[\\]]", @"");
    if (address && words.length == 0) words = link_name(address);
    NSString *link = [NSString stringWithFormat:@"[%@](%@)", words, address ?: @""];
    [self replace:range with:link];
    // After the link, or at the part that's missing.
    NSUInteger caret = address ? link.length : words.length ? words.length + 3 : 1;
    self.selectedRange = NSMakeRange(range.location + caret, 0);
}

- (NSURL *)linkForCaret {
    NSUInteger caret = self.selectedRange.location;
    NSTextCheckingResult *picture = [self pictureAt:caret];
    if (picture) return [NSURL fileURLWithPath:picture_path([self.string substringWithRange:[picture rangeAtIndex:3]])];
    NSTextCheckingResult *m = [self link:kLink at:caret];
    if (m) return [NSURL URLWithString:[self.string substringWithRange:[m rangeAtIndex:2]]];
    __block NSURL *found = nil;
    [self.textStorage enumerateAttribute:NSLinkAttributeName inRange:[self lineAt:caret marker:NULL] options:0
                              usingBlock:^(NSURL *url, NSRange range, BOOL *stop) {
        if (!url) return;
        BOOL here = caret >= range.location && caret <= NSMaxRange(range);
        if (here || !found) found = url;
        *stop = here;
    }];
    return found;
}
// Opens the link at the caret, or the first one on its line.
- (void)openLink:(id)sender {
    (void)sender;
    // Or searches for the tag at the caret.
    NSUInteger caret = self.selectedRange.location;
    for (NSTextCheckingResult *m in [regex(kTag) matchesInString:self.string options:0 range:[self lineAt:caret marker:NULL]])
        if (caret >= m.range.location && caret <= NSMaxRange(m.range)) { search_tag([self.string substringWithRange:m.range]); return; }
    NSURL *url = [self linkForCaret];
    if (!url || ![NSWorkspace.sharedWorkspace openURL:url]) NSBeep();
}

// Starts picking a due date, or changes the one at the caret.
- (void)addDue:(id)sender {
    (void)sender;
    if ([self inCode]) return;
    NSUInteger caret = self.selectedRange.location;
    for (NSTextCheckingResult *m in [regex(kDue) matchesInString:self.string options:0 range:[self lineAt:caret marker:NULL]]) {
        if (caret < m.range.location || caret > NSMaxRange(m.range)) continue;
        self.selectedRange = NSMakeRange(NSMaxRange(m.range), 0);
        [self pickFrom:m.range.location dueOnly:YES];
        return;
    }
    self.selectedRange = NSMakeRange(NSMaxRange(self.selectedRange), 0);
    caret = self.selectedRange.location;
    // Or a typed "@friday" that was left as it is.
    NSRange line = [self lineAt:caret marker:NULL], before = NSMakeRange(line.location, caret - line.location);
    NSTextCheckingResult *typed = [regex(@"(?<![\\w@])@(\\w+)$") firstMatchInString:self.string options:0 range:before];
    BOOL complete;
    if (typed && read_day([self.string substringWithRange:[typed rangeAtIndex:1]], start_of_today(), &complete)) {
        [self pickFrom:typed.range.location dueOnly:YES];
        return;
    }
    BOOL apart = caret == 0 || [@" \t\n(" containsString:[self.string substringWithRange:NSMakeRange(caret - 1, 1)]];
    [self insertText:apart ? @"@" : @" @" replacementRange:self.selectedRange];
    [self pickFrom:self.selectedRange.location - 1 dueOnly:YES];
}

- (void)pickFrom:(NSUInteger)at dueOnly:(BOOL)dueOnly {
    [self closePicker];
    self.dueStart = at;
    self.dueOnly = dueOnly;
    self.tagsFor = @""; // On their way, for a bare "@".
    self.inlinePredictionType = NSTextInputTraitTypeNo; // Its guesses would take the picker's keys.
    [self updatePicker];
    if (!dueOnly) post(CommandTagStarted);
}

- (void)closePicker {
    self.dueStart = NSNotFound;
    self.inlinePredictionType = NSTextInputTraitTypeDefault;
    self.dueTyped = nil;
    self.dueMoved = NO;
    self.tags = nil;
    self.tagsFor = nil;
    self.acceptNext = 0;
    [self hidePicker];
    [self hideList];
}
- (void)hidePicker { [self.picker removeFromSuperview]; self.picker = nil; }
- (void)hideList { [self.list removeFromSuperview]; self.list = nil; }

// Follows what's typed after the "@". Letters bring up a list of tags and days, and anything else
// that's a date moves the calendar. It hides when nothing matches.
- (void)updatePicker {
    if (self.dueStart == NSNotFound) return;
    NSRange caret = self.selectedRange;
    NSString *text = self.string;
    NSUInteger from = self.dueStart + 1;
    if (caret.length > 0 || caret.location < from || caret.location > text.length || caret.location - from > 40
        || [text characterAtIndex:self.dueStart] != '@') { [self closePicker]; return; }
    NSString *typed = [text substringWithRange:NSMakeRange(from, caret.location - from)];
    if ([typed containsString:@"\n"] || [typed hasPrefix:@" "]) { [self closePicker]; return; }
    if ([typed isEqual:self.dueTyped]) return;
    self.dueTyped = typed;
    self.dueMoved = NO;
    self.acceptNext = 0;
    BOOL listed = !self.dueOnly && typed.length > 0 && [NSCharacterSet.letterCharacterSet characterIsMember:[typed characterAtIndex:0]];
    if (listed) {
        [self hidePicker];
        // The last suggestions stay up until the next ones come, a moment later.
        if ([self typesTag]) post(CommandTagTyped); else self.tags = nil;
        [self showList];
        return;
    }
    [self hideList];
    if (typed.length > 0) self.tags = nil;
    else if (!self.dueOnly && self.tagsFor.length > 0) { // Back to a bare "@".
        self.tags = nil;
        self.tagsFor = @"";
        post(CommandTagTyped);
    }
    BOOL complete;
    NSDate *day = read_day(typed, start_of_today(), &complete);
    if (!day) { [self hidePicker]; return; }
    if (!self.picker) {
        self.picker = [[DuePicker alloc] init];
        __weak NotesTextView *editor = self;
        self.picker.pick = ^(NSDate *picked) { [editor acceptDay:picked then:@""]; };
        self.picker.pickTag = ^(NSString *tag) { [editor acceptTag:tag]; };
        [self.enclosingScrollView.superview addSubview:self.picker];
    }
    self.picker.day = day;
    [self placePicker];
}

// Whether what's typed could be a tag so far, rather than a day such as "jan 5".
- (BOOL)typesTag {
    return self.dueTyped && [regex(@"\\A\\p{L}[\\p{L}\\p{N}_-]*\\z") numberOfMatchesInString:self.dueTyped options:0 range:NSMakeRange(0, self.dueTyped.length)] > 0;
}

- (void)showList {
    BOOL complete;
    NSDate *day = read_day(self.dueTyped, start_of_today(), &complete);
    if (!day && !self.tags.count) { [self hideList]; return; }
    if (!self.list) {
        self.list = [[SuggestionList alloc] init];
        __weak NotesTextView *editor = self;
        self.list.pick = ^{ [editor acceptPicked]; };
        [self.enclosingScrollView.superview addSubview:self.list];
    }
    NSArray<NSString *> *tags = self.tags ?: @[];
    // Leave the day a row.
    if (day && tags.count >= kMostSuggestions) tags = [tags subarrayWithRange:NSMakeRange(0, kMostSuggestions - 1)];
    self.list.day = day;
    self.list.dayFirst = day && complete;
    self.list.tags = tags;
    self.list.picked = 0;
    [self placeList];
}

// Blood's answer. It's for an earlier word if more has been typed since.
- (void)suggest:(NSArray<NSString *> *)tags forWord:(NSString *)typed {
    if (self.dueStart == NSNotFound || self.dueOnly || ![typed isEqual:self.dueTyped]) return;
    if ([self.tags isEqual:tags] && [self.tagsFor isEqual:typed]) return;
    self.tags = tags;
    self.tagsFor = typed;
    if (typed.length == 0) { if (self.picker) [self placePicker]; return; }
    if (![self typesTag]) return;
    [self showList];
    unsigned short code = self.acceptNext;
    self.acceptNext = 0;
    if (!code) return;
    if (self.list && ![self typedAll]) { [self acceptPicked]; return; }
    [self closePicker];
    if (code != 48) [self insertNewline:nil];
}

// Whether the picked row is the tag exactly as it's typed, which leaves nothing to insert.
- (BOOL)typedAll { return [[self.list tagIn:self.list.picked] isEqual:self.dueTyped]; }

- (void)acceptPicked {
    NSString *tag = [self.list tagIn:self.list.picked];
    if (tag) [self acceptTag:tag]; else [self acceptDay:self.list.day then:@""];
}

// The "@", in the coordinates of the view that the popups are in.
- (NSRect)markIn:(NSView *)root {
    NSRange glyph = [self.layoutManager glyphRangeForCharacterRange:NSMakeRange(self.dueStart, 1) actualCharacterRange:NULL];
    NSRect mark = [self.layoutManager boundingRectForGlyphRange:glyph inTextContainer:self.textContainer];
    return [self convertRect:NSOffsetRect(mark, self.textContainerOrigin.x, self.textContainerOrigin.y) toView:root];
}

// Under the "@", or over it when that side has more room.
- (void)placeList {
    NSView *root = self.list.superview;
    NSRect mark = [self markIn:root];
    CGFloat under = NSMinY(mark) - 6, over = NSHeight(root.bounds) - NSMaxY(mark) - 6, width = NSWidth(root.bounds) - 8;
    NSSize all = [self.list fitIn:NSMakeSize(width, CGFLOAT_MAX)];
    BOOL below = all.height <= under || under >= over;
    NSSize size = [self.list fitIn:NSMakeSize(width, below ? under : over)];
    CGFloat x = MAX(4, MIN(NSMinX(mark), NSWidth(root.bounds) - size.width - 4));
    CGFloat y = below ? NSMinY(mark) - size.height - 2 : NSMaxY(mark) + 2;
    self.list.frame = NSMakeRect(round(x), round(y), size.width, size.height);
}

// Under the "@", or over it when there's no room.
- (void)placePicker {
    NSView *root = self.picker.superview;
    NSRect mark = [self markIn:root];
    // As many tags as fit on the side where the calendar goes, without covering the "@".
    self.picker.tags = @[];
    CGFloat under = NSMinY(mark) - 6, over = NSHeight(root.bounds) - NSMaxY(mark) - 6;
    CGFloat side = [self.picker fitInHeight:NSHeight(root.bounds) - 8].height <= under ? under : over;
    NSUInteger tags = MIN(kCalendarTags, self.tags.count);
    while (tags > 0 && zoomed(calendar_height(tags)) > side) tags--;
    if (tags) self.picker.tags = [self.tags subarrayWithRange:NSMakeRange(0, tags)];
    NSSize size = [self.picker fitInHeight:NSHeight(root.bounds) - 8];
    CGFloat x = MAX(4, MIN(NSMinX(mark), NSWidth(root.bounds) - size.width - 4));
    CGFloat y = NSMinY(mark) - size.height - 2;
    if (y < 4) y = NSMaxY(mark) + 2;
    y = MAX(4, MIN(y, NSHeight(root.bounds) - size.height - 4));
    self.picker.frame = NSMakeRect(round(x), round(y), size.width, size.height);
}

- (void)acceptDay:(NSDate *)day then:(NSString *)after { [self accept:[NSString stringWithFormat:@"@%@%@", iso(day), after]]; }
- (void)acceptTag:(NSString *)tag { [self accept:[@"@" stringByAppendingString:tag]]; }

- (void)accept:(NSString *)words {
    NSRange range = NSMakeRange(self.dueStart, self.selectedRange.location - self.dueStart);
    [self closePicker];
    [self replace:range with:words];
    self.selectedRange = NSMakeRange(range.location + words.length, 0);
}

// Whether the list of tags and days used the key.
- (BOOL)listTakes:(NSEvent *)event waiting:(BOOL)waiting {
    SuggestionList *list = self.list;
    BOOL onDay = list.day && ![list tagIn:list.picked];
    switch (event.keyCode) {
        case 53: [self closePicker]; return YES; // Escape
        case 36: case 76: case 48: // Return, Enter, Tab
            if (list.dayFirst && list.picked == 0) { [self acceptPicked]; return YES; }
            if (waiting) { self.acceptNext = event.keyCode; return YES; }
            if (![self typedAll]) { [self acceptPicked]; return YES; }
            [self closePicker];
            return event.keyCode == 48;
        case 49: // Space only takes a day that's typed in full. Otherwise it ends a new tag.
            if (!onDay || !list.dayFirst) return NO;
            [self acceptDay:list.day then:@" "];
            return YES;
        case 125:
            if (list && list.picked + 1 < [list count]) list.picked++;
            return list != nil;
        case 126:
            if (list && list.picked > 0) list.picked--;
            return list != nil;
        case 123: case 124: case 115: case 119: [self closePicker]; return NO; // The caret leaves the word.
        default: return NO;
    }
}

// Whether the picker used the key.
- (BOOL)pickerTakes:(NSEvent *)event {
    BOOL waiting = self.dueStart != NSNotFound && !self.dueOnly && [self typesTag] && ![self.tagsFor isEqual:self.dueTyped];
    if ((!self.picker && !self.list && !waiting) || self.hasMarkedText) return NO;
    NSEventModifierFlags held = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (held) return NO;
    if (self.list || waiting) return [self listTakes:event waiting:waiting];
    BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0, complete;
    NSInteger days = 0, months = 0;
    switch (event.keyCode) {
        case 53: [self closePicker]; return YES; // Escape
        case 36: case 76: case 48: [self acceptDay:self.picker.day then:@""]; return YES; // Return, Enter, Tab
        case 49: // Space
            (void)read_day(self.dueTyped, start_of_today(), &complete);
            if (!complete && !self.dueMoved) return NO;
            [self acceptDay:self.picker.day then:@" "];
            return YES;
        case 123: if (shift) months = -1; else days = -1; break;
        case 124: if (shift) months = 1; else days = 1; break;
        case 125: days = 7; break;
        case 126: days = -7; break;
        case 116: months = -1; break; // Page Up
        case 121: months = 1; break;
        default: return NO;
    }
    NSDate *day = months ? [calendar() dateByAddingUnit:NSCalendarUnitMonth value:months toDate:self.picker.day options:0]
                         : day_after(self.picker.day, days);
    self.picker.day = day;
    self.dueMoved = YES;
    return YES;
}

// Words stay as they're typed: no corrections, no capitals at the start of a sentence, and no
// replacements from System Settings, such as "omw".
- (BOOL)isAutomaticSpellingCorrectionEnabled { return NO; }
- (BOOL)isAutomaticTextReplacementEnabled { return NO; }

- (BOOL)resignFirstResponder {
    [self closePicker];
    [self hideSecret];
    return [super resignFirstResponder];
}

- (NSUInteger)checkboxAt:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    point.x -= self.textContainerOrigin.x;
    point.y -= self.textContainerOrigin.y;
    if (self.string.length == 0) return NSNotFound;
    NSUInteger at = [self.layoutManager characterIndexForGlyphAtIndex:[self.layoutManager glyphIndexForPoint:point inTextContainer:self.textContainer]];
    if (at >= self.string.length) return NSNotFound;
    NSTextCheckingResult *m = [regex(kListLine) firstMatchInString:self.string options:0 range:[self.string lineRangeForRange:NSMakeRange(at, 0)]];
    if (!m) return NSNotFound;
    at = [m rangeAtIndex:2].location;
    if (![self.textStorage attribute:kCheckbox atIndex:at effectiveRange:NULL]) return NSNotFound;
    return NSPointInRect(point, [(NotesLayoutManager *)self.layoutManager checkboxAt:at]) ? at : NSNotFound;
}

// The tag under the pointer.
- (NSString *)tagAt:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    point.x -= self.textContainerOrigin.x;
    point.y -= self.textContainerOrigin.y;
    if (self.string.length == 0) return nil;
    NSUInteger glyph = [self.layoutManager glyphIndexForPoint:point inTextContainer:self.textContainer];
    if (!NSPointInRect(point, [self.layoutManager boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:self.textContainer])) return nil;
    NSUInteger at = [self.layoutManager characterIndexForGlyphAtIndex:glyph];
    return at < self.string.length ? [self.textStorage attribute:kTagged atIndex:at effectiveRange:NULL] : nil;
}

// Where the picture under the pointer starts in the text, or not found. `edge` says whether the
// pointer is on its right edge.
- (NSUInteger)pictureUnder:(NSEvent *)event edge:(BOOL *)edge {
    *edge = NO;
    if (!self.pictured || self.string.length == 0) return NSNotFound;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    point.x -= self.textContainerOrigin.x;
    point.y -= self.textContainerOrigin.y;
    NotesLayoutManager *layout = (NotesLayoutManager *)self.layoutManager;
    NSUInteger at = [layout characterIndexForGlyphAtIndex:[layout glyphIndexForPoint:point inTextContainer:self.textContainer]];
    if (at >= self.string.length) return NSNotFound;
    at = [self lineAt:at marker:NULL].location;
    NotePicture *picture = at < self.string.length ? [self.textStorage attribute:kPictured atIndex:at effectiveRange:NULL] : nil;
    if (!picture) return NSNotFound;
    NSRect box = [layout boxOf:picture at:at];
    *edge = fabs(point.x - (picture.mirrored ? NSMinX(box) : NSMaxX(box))) <= 8 && point.y >= NSMinY(box) && point.y <= NSMaxY(box);
    return *edge || NSPointInRect(point, box) ? at : NSNotFound;
}

- (void)holdPicture:(NotePicture *)picture {
    NotesLayoutManager *layout = (NotesLayoutManager *)self.layoutManager;
    if (layout.held == picture) return;
    layout.held = picture;
    self.needsDisplay = YES;
}

// Writes the width into the Markdown. 0 takes it out, which gives the picture its usual size.
- (void)setWidth:(NSInteger)width ofPictureAt:(NSUInteger)location {
    NSTextCheckingResult *m = [self pictureAt:location];
    if (!m) return;
    NSRange old = [m rangeAtIndex:2], caret = self.selectedRange;
    NSString *new = width > 0 ? [NSString stringWithFormat:@"|%ld", (long)width] : @"";
    if (old.location != NSNotFound) old = NSMakeRange(old.location - 1, old.length + 1);
    else old = NSMakeRange([self.string rangeOfString:@"](images/" options:0 range:m.range].location, 0);
    if ([[self.string substringWithRange:old] isEqual:new]) return;
    [self breakUndoCoalescing];
    [self replace:old with:new];
    if (caret.location >= NSMaxRange(old)) caret.location += new.length - old.length;
    else if (NSMaxRange(caret) > old.location) caret = NSMakeRange(old.location, 0);
    self.selectedRange = caret;
}

// Follows the pointer until the button's released. The text only changes then, so it's one undo.
- (void)resizePictureAt:(NSUInteger)at from:(NSEvent *)event {
    if (event.clickCount == 2) { [self setWidth:0 ofPictureAt:at]; return; }
    NotesLayoutManager *layout = (NotesLayoutManager *)self.layoutManager;
    NotePicture *picture = [self.textStorage attribute:kPictured atIndex:at effectiveRange:NULL];
    NSRange line = [self.string lineRangeForRange:NSMakeRange(at, 0)];
    CGFloat start = event.locationInWindow.x, wide = [layout sizeOf:picture].width;
    BOOL moved = NO;
    [self holdPicture:picture];
    while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]).type == NSEventTypeLeftMouseDragged) {
        CGFloat to = picture.mirrored ? start - event.locationInWindow.x : event.locationInWindow.x - start;
        if (!moved && fabs(to) < 3) continue;
        moved = YES;
        picture.width = MAX(kPictureLeast, MIN(9999, round((wide + to) * 100 / g_zoom)));
        // No wider than what fits, or dragging back would do nothing at first.
        picture.width = MAX(kPictureLeast, round([layout sizeOf:picture].width * 100 / g_zoom));
        [self fitPicture:picture on:line shown:[self reveals:line.location]];
        self.needsDisplay = YES;
        [NSCursor.resizeLeftRightCursor set];
    }
    if (moved) [self setWidth:(NSInteger)picture.width ofPictureAt:at];
}

- (void)mouseDown:(NSEvent *)event {
    [self closePicker];
    BOOL edge;
    NSUInteger pictured = [self pictureUnder:event edge:&edge];
    if (edge) { [self resizePictureAt:pictured from:event]; return; }
    NSUInteger at = [self checkboxAt:event];
    NSString *tag = [self tagAt:event];
    if (tag) { search_tag(tag); return; }
    NSRange secret = [self secretUnder:event];
    if (secret.location != NSNotFound && event.clickCount == 1 && !(event.modifierFlags & NSEventModifierFlagShift)) { [self clickSecret:secret from:event]; return; }
    if (at == NSNotFound) { [super mouseDown:event]; return; }
    NSRange caret = self.selectedRange;
    [self replace:NSMakeRange(at, 1) with:[self.string characterAtIndex:at] == L'☐' ? @"☑" : @"☐"];
    self.selectedRange = caret;
}

// A click shows it. A drag from it selects, as from any other text.
- (void)clickSecret:(NSRange)secret from:(NSEvent *)down {
    NSPoint start = down.locationInWindow;
    NSEvent *event;
    while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]).type == NSEventTypeLeftMouseDragged) {
        NSPoint now = event.locationInWindow;
        if (fabs(now.x - start.x) < 3 && fabs(now.y - start.y) < 3) continue;
        [super mouseDown:down];
        return;
    }
    [self showSecret:secret];
}

- (void)mouseMoved:(NSEvent *)event {
    [super mouseMoved:event];
    BOOL edge;
    NSUInteger at = [self pictureUnder:event edge:&edge];
    [self holdPicture:at == NSNotFound ? nil : [self.textStorage attribute:kPictured atIndex:at effectiveRange:NULL]];
    if (edge) { [NSCursor.resizeLeftRightCursor set]; return; }
    if ([self checkboxAt:event] != NSNotFound || [self tagAt:event] || [self secretUnder:event].location != NSNotFound) [NSCursor.pointingHandCursor set];
}

- (void)keyDown:(NSEvent *)event {
    if ([self pickerTakes:event]) return;
    if (event.keyCode == 53 && !self.hasMarkedText) post(ichor_notes_focused() ? CommandFocus : CommandHide); // Escape
    else [super keyDown:event];
}

// The clipboard carries Markdown, so checklists paste cleanly into other apps.
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board type:(NSPasteboardType)type {
    if (![type isEqual:NSPasteboardTypeString]) return [super writeSelectionToPasteboard:board type:type];
    NSString *text = to_markdown([self.string substringWithRange:self.selectedRange]);
    // Dragging within a note has to keep the bars.
    if (![self secretsIn:self.selectedRange].count || [board.name isEqual:NSPasteboardNameDrag]) return [board setString:text forType:type];
    [self copySecrets:text plain:[self plain:self.selectedRange] to:board];
    return YES;
}

// The text in `range` as Markdown, without the bars around its secrets.
- (NSString *)plain:(NSRange)range {
    NSMutableString *text = [[self.string substringWithRange:range] mutableCopy];
    for (NSTextCheckingResult *m in [self secretsIn:range].reverseObjectEnumerator)
        [text replaceCharactersInRange:NSMakeRange(m.range.location - range.location, m.range.length) withString:[self.string substringWithRange:[m rangeAtIndex:1]]];
    return to_markdown(text);
}

// Other apps get the real values. Clipboard histories are asked not to keep them.
- (void)copySecrets:(NSString *)text plain:(NSString *)plain to:(NSPasteboard *)board {
    [board addTypes:@[NSPasteboardTypeString, kOwnText, kConcealed] owner:nil];
    [board setString:plain forType:NSPasteboardTypeString];
    [board setString:text forType:kOwnText];
    [board setString:@"" forType:kConcealed];
}

// Copies a secret without showing it.
- (void)copySecret:(NSMenuItem *)item {
    NSRange range = [item.representedObject rangeValue];
    if (NSMaxRange(range) > self.string.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [self copySecrets:[self.string substringWithRange:range] plain:[self plain:range] to:NSPasteboard.generalPasteboard];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSRange secret = [self secretUnder:event];
    if (secret.location == NSNotFound) return [super menuForEvent:event];
    NSMenu *menu = [NSMenu new];
    NSMenuItem *item = [menu addItemWithTitle:@"Copy Hidden Text" action:@selector(copySecret:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = [NSValue valueWithRange:secret];
    return menu;
}

// What's on the clipboard as it should go into the note, with its secrets hidden.
- (NSString *)incoming:(NSPasteboard *)board {
    NSString *own = [board stringForType:kOwnText];
    if (own) return own;
    NSString *text = [[board stringForType:NSPasteboardTypeString] stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    if (!text || [self secretAt:self.selectedRange.location touching:NO].location != NSNotFound) return text; // Already between bars.
    NSString *hidden = hide_secrets(text, [board availableTypeFromArray:@[kConcealed]] != nil, [self inCode]);
    // Four bars in a row wouldn't read as two secrets.
    NSUInteger at = self.selectedRange.location;
    BOOL after = at > 0 && [self.string characterAtIndex:at - 1] == '|' && [hidden hasPrefix:@"||"];
    return after ? [@" " stringByAppendingString:hidden] : hidden;
}

- (void)paste:(id)sender {
    (void)sender;
    if (![self inCode] && has_picture(NSPasteboard.generalPasteboard)) { [self pastePictures:NSPasteboard.generalPasteboard]; return; }
    NSString *text = [self incoming:NSPasteboard.generalPasteboard];
    if (!text) { NSBeep(); return; }
    NSRange range = self.selectedRange;
    if ([self inCode]) { [super insertText:text replacementRange:range]; return; }
    NSString *words = [self.string substringWithRange:range], *address = lone_link(text);
    // An address goes behind selected words, and a ticket's shows as its number.
    BOOL free = [self linkAround:range].location == NSNotFound;
    if (address && free && ![words containsString:@"\n"] && !lone_link(words) && (words.length || ticket_name(address)))
        [self insertLink:address words:words over:range];
    else [self insertText:from_markdown(text) replacementRange:range];
}
@end

#pragma mark - Window

// The empty part of the header moves the window.
@interface NotesDragStrip : NSView
@end

@implementation NotesDragStrip
- (void)mouseDown:(NSEvent *)event { [self.window performWindowDragWithEvent:event]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
@end

static NSString *string_from(const uint8_t *bytes, size_t length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding] ?: @"";
}

@interface NotesController : NSObject
@property (nonatomic) NSWindow *window;
@property (nonatomic) NSScrollView *scroll;
@property (nonatomic) NotesTextView *editor;
@property (nonatomic) NSStatusItem *status;
@property (nonatomic) NSView *strip;
@property (nonatomic) NSTimer *minute;
// The menu items for each command in `kActions`, and the command for each set of keys.
@property (nonatomic) NSMutableArray<NSMutableArray<NSMenuItem *> *> *commands;
@property (nonatomic) NSMutableDictionary<NSString *, NSNumber *> *keys;
@property (nonatomic) BOOL recording;
@property (nonatomic) NSString *captured;
// The header and footer heights and the width of the header's buttons, at 100%.
@property (nonatomic) CGFloat top, bottom, buttons;
@property (nonatomic) NSSize smallest;
// Focus mode: a dark window over each display, and where the notes window goes back to.
@property (nonatomic) NSArray<NSWindow *> *shades;
@property (nonatomic) NSRect frameBeforeFocus;
@property (nonatomic) NSWindowLevel levelBeforeFocus;
@property (nonatomic) BOOL hiddenBeforeFocus;
@end

// Clicking the dark area ends focus mode.
@interface NotesShade : NSView
@end
@implementation NotesShade
- (void)mouseDown:(NSEvent *)event { (void)event; post(CommandFocus); }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
@end

static NotesController *g_notes;

// Blood reads the tag with `ichor_notes_captured`.
static void search_tag(NSString *tag) {
    g_notes.captured = tag;
    post(CommandTagged);
}

// The commands with keys, in the order of `default_bindings` in keys.blood.
static const struct { NSString *title, *action; NSInteger tag; BOOL separated; uint32_t everywhere; } kActions[] = {
    { @"Show or Hide Notes", @"toggleNotes:", 0, NO, CommandToggle },
    { @"Focus Mode", @"toggleFocus:", 0, NO, CommandFocus },
    { @"New Note", @"newNote:", 0, YES, 0 },
    { @"Today", @"openToday:", 0, NO, 0 },
    { @"List Notes", @"browseNotes:", 0, NO, 0 },
    { @"Search All Notes", @"searchNotes:", 0, NO, 0 },
    { @"Find in Note", @"performTextFinderAction:", NSTextFinderActionShowFindInterface, NO, 0 },
    { @"Priority View", @"showPriorities:", 0, NO, 0 },
    { @"Older Note", @"olderNote:", 0, NO, 0 },
    { @"Newer Note", @"newerNote:", 0, NO, 0 },
    { @"Settings…", @"openSettings:", 0, NO, 0 },
    { @"Mark as Done or Not Done", @"toggleDone:", 0, YES, 0 },
    { @"Move Item Up", @"moveItemUp:", 0, NO, 0 },
    { @"Move Item Down", @"moveItemDown:", 0, NO, 0 },
    { @"Checklist Item", @"toggleTask:", 0, NO, 0 },
    { @"Due Date", @"addDue:", 0, NO, 0 },
    { @"Add or Edit Link", @"addLink:", 0, NO, 0 },
    { @"Open Link", @"openLink:", 0, NO, 0 },
    { @"Heading 1", @"toggleHeading:", 1, YES, 0 },
    { @"Heading 2", @"toggleHeading:", 2, NO, 0 },
    { @"Heading 3", @"toggleHeading:", 3, NO, 0 },
    { @"Quote", @"toggleQuote:", 0, NO, 0 },
    { @"Bold", @"toggleBold:", 0, NO, 0 },
    { @"Italic", @"toggleItalic:", 0, NO, 0 },
    { @"Hide or Unhide Text", @"toggleSecret:", 0, NO, 0 },
    { @"Zoom In", @"zoomIn:", 0, YES, 0 },
    { @"Zoom Out", @"zoomOut:", 0, NO, 0 },
    { @"Actual Size", @"actualSize:", 0, NO, 0 },
    { @"Goals", @"showGoals:", 0, YES, 0 },
};
static const NSUInteger kActionCount = sizeof kActions / sizeof kActions[0];

// The app icon's drop for the menu bar, which colors it. Each bit is a pixel.
static NSImage *drop_icon(void) {
    static const uint16_t rows[16] = { 0x0000, 0x0180, 0x0180, 0x03c0, 0x03c0, 0x07e0, 0x07e0, 0x0ff0,
                                       0x1ff8, 0x1bf8, 0x1bf8, 0x19f8, 0x1ff8, 0x0ff0, 0x07e0, 0x03c0 };
    NSImage *image = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:YES drawingHandler:^BOOL(NSRect box) {
        (void)box;
        [NSColor.blackColor setFill];
        for (int y = 0; y < 16; y++)
            for (int x = 0; x < 16; x++)
                if (rows[y] >> (15 - x) & 1) NSRectFill(NSMakeRect(x, y, 1, 1));
        return YES;
    }];
    image.template = YES;
    image.accessibilityDescription = @"Ichor";
    return image;
}

@implementation NotesController
- (void)toggleNotes:(id)sender { (void)sender; post(CommandToggle); }
- (void)hideNotes:(id)sender { (void)sender; post(CommandHide); }
- (void)newNote:(id)sender { (void)sender; post(CommandNew); }
- (void)openToday:(id)sender { (void)sender; post(CommandToday); }
- (void)browseNotes:(id)sender { (void)sender; post(CommandBrowse); }
- (void)exportNotes:(id)sender { (void)sender; post(CommandExport); }
- (void)toggleFocus:(id)sender { (void)sender; post(CommandFocus); }
- (void)openSettings:(id)sender { (void)sender; post(CommandSettings); }
- (void)searchNotes:(id)sender { (void)sender; post(CommandSearch); }
- (void)showPriorities:(id)sender { (void)sender; post(CommandPriority); }
- (void)showGoals:(id)sender { (void)sender; post(CommandGoals); }
- (void)olderNote:(id)sender { (void)sender; post(CommandOlder); }
- (void)newerNote:(id)sender { (void)sender; post(CommandNewer); }
- (void)zoomIn:(id)sender { (void)sender; [self changeZoom:g_zoom + kZoomStep]; }
- (void)zoomOut:(id)sender { (void)sender; [self changeZoom:g_zoom - kZoomStep]; }
- (void)actualSize:(id)sender { (void)sender; [self changeZoom:100]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(zoomIn:)) return g_zoom < kZoomMax;
    if (item.action == @selector(zoomOut:)) return g_zoom > kZoomMin;
    if (item.action == @selector(actualSize:)) return g_zoom != 100;
    if (item.action == @selector(toggleFocus:)) item.state = self.shades ? NSControlStateValueOn : NSControlStateValueOff;
    return YES;
}

- (void)applyLook {
    NotesTextView *editor = self.editor;
    [self roundCorners];
    [self layOut];
    editor.insertionPointColor = rgb(kLook.accent);
    editor.linkTextAttributes = @{ NSForegroundColorAttributeName: rgb(kLook.accent), NSCursorAttributeName: NSCursor.pointingHandCursor,
                                   NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle) };
    editor.selectedTextAttributes = @{ NSBackgroundColorAttributeName: rgb(kLook.selection) };
    [editor restyle];
    self.window.viewsNeedDisplay = YES;
}

- (void)changeZoom:(NSInteger)percent {
    percent = MIN(MAX(percent, kZoomMin), kZoomMax);
    if (percent == g_zoom) return;
    [self applyZoom:percent];
    [NSUserDefaults.standardUserDefaults setInteger:percent forKey:kZoomSetting];
}

// Scales the note and everything around it. The window stays the same size.
- (void)applyZoom:(NSInteger)percent {
    NotesTextView *editor = self.editor;
    NSLayoutManager *layout = editor.layoutManager;
    NSClipView *clip = self.scroll.contentView;
    // The first line on screen stays there.
    NSUInteger first = NSNotFound;
    CGFloat past = 0;
    if (NSMinY(clip.bounds) > 0 && layout.numberOfGlyphs > 0) {
        NSPoint corner = NSMakePoint(0, NSMinY(clip.bounds) - editor.textContainerOrigin.y);
        first = [layout glyphIndexForPoint:corner inTextContainer:editor.textContainer];
        past = (corner.y - NSMinY([layout lineFragmentRectForGlyphAtIndex:first effectiveRange:NULL])) * percent / g_zoom;
    }

    g_zoom = percent;
    NSRect frame = self.window.frame;
    // Blood resizes a panel to fit its scaled content and squares its corners, so undo both.
    (void)blood_ui_set_ui_scale(g_host, (uint64_t)percent * 10);
    self.window.contentMinSize = self.smallest;
    [self.window setFrame:frame display:NO];
    [self roundCorners];

    [self layOut];
    [editor closePicker];
    [editor restyle];
    if (first != NSNotFound) {
        [layout ensureLayoutForTextContainer:editor.textContainer];
        NSRect line = [layout lineFragmentRectForGlyphAtIndex:first effectiveRange:NULL];
        [editor scrollPoint:NSMakePoint(0, NSMinY(line) + past + editor.textContainerOrigin.y)];
    }
    self.window.viewsNeedDisplay = YES;
}

// Fits the editor and the drag strip between the parts Blood draws.
- (void)layOut {
    NSSize size = self.window.contentView.bounds.size;
    CGFloat top = zoomed(self.top), bottom = zoomed(self.bottom);
    CGFloat side = zoomed(12); // Inside the frame.
    CGFloat buttons = zoomed(self.buttons);
    self.scroll.frame = NSMakeRect(side, bottom, MAX(0, size.width - 2 * side), MAX(0, size.height - top - bottom));
    self.strip.frame = NSMakeRect(0, size.height - top, MAX(0, size.width - buttons), top);
    self.editor.textContainerInset = NSMakeSize(zoomed(9), zoomed(6));
}

// The display being worked on: the notes window's if it has the keyboard, or else the one with the
// frontmost app's top window. NSScreen.mainScreen alone misses a panel moved to another display.
- (NSScreen *)screenInUse {
    if (self.window.isKeyWindow && self.window.screen) return self.window.screen;
    pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
    for (NSDictionary *info in windows) { // Front to back.
        CGRect box;
        if ([info[(id)kCGWindowOwnerPID] intValue] != front || [info[(id)kCGWindowLayer] intValue] != 0) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(id)kCGWindowBounds], &box)) continue;
        // Window bounds count down from the top of the first display. Screens count up.
        NSPoint middle = NSMakePoint(CGRectGetMidX(box), top - CGRectGetMidY(box));
        for (NSScreen *screen in NSScreen.screens) if (NSPointInRect(middle, screen.frame)) return screen;
    }
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

// Whether a window is as tall or as wide as its display, as a window manager would leave it.
static BOOL fills(NSSize size, NSSize display) {
    return size.height >= display.height * 0.9 || size.width >= display.width * 0.9;
}

// The size for focus mode: what the person last dragged the window to. Tiling doesn't count, or
// the note would cover the display from top to bottom.
static NSSize focus_size(NSSize display, NSString *saved) {
    NSSize size = NSSizeFromString(saved ?: @"");
    if (size.width < 1 || size.height < 1)
        size = NSMakeSize(400 * g_zoom / 100.0, 480 * g_zoom / 100.0);
    return NSMakeSize(MIN(size.width, display.width), MIN(size.height, display.height));
}

// Only dragging an edge ends a live resize. Window managers set the size directly.
- (void)resizedByHand:(NSNotification *)note {
    (void)note;
    NSSize size = self.window.frame.size;
    NSScreen *screen = self.window.screen;
    if (screen && !fills(size, screen.visibleFrame.size))
        [NSUserDefaults.standardUserDefaults setObject:NSStringFromSize(size) forKey:kNoteSizeSetting];
}

// Moves the clock on, at the start of each minute and when the Mac wakes. A hidden window waits.
- (void)tick { if (ichor_notes_visible()) post(CommandClock); }
- (void)startClock {
    NSDate *next = [NSCalendar.currentCalendar nextDateAfterDate:NSDate.date matchingUnit:NSCalendarUnitSecond value:0 options:NSCalendarMatchNextTime];
    self.minute = [[NSTimer alloc] initWithFireDate:next interval:60 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    self.minute.tolerance = 0.5;
    [NSRunLoop.mainRunLoop addTimer:self.minute forMode:NSRunLoopCommonModes];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(tick) name:NSWorkspaceDidWakeNotification object:nil];
}

- (void)startFocus {
    if (self.shades) return;
    NSWindow *window = self.window;
    NSScreen *screen = [self screenInUse];
    if (!screen) return;
    self.hiddenBeforeFocus = !ichor_notes_visible();
    self.frameBeforeFocus = window.frame;
    self.levelBeforeFocus = window.level;
    // The centered position is temporary, so it isn't remembered for the next launch.
    window.frameAutosaveName = @"";

    NSMutableArray<NSWindow *> *shades = [NSMutableArray array];
    for (NSScreen *each in NSScreen.screens) {
        NSPanel *shade = [[NSPanel alloc] initWithContentRect:each.frame
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        shade.releasedWhenClosed = NO;
        shade.hidesOnDeactivate = NO;
        shade.opaque = NO;
        shade.hasShadow = NO;
        shade.backgroundColor = [NSColor colorWithWhite:0 alpha:kShadeOpacity];
        shade.contentView = [[NotesShade alloc] init];
        shade.animationBehavior = NSWindowAnimationBehaviorNone;
        shade.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary
            | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
        // Above the Dock and the menu bar.
        shade.level = NSStatusWindowLevel + 1;
        [shade setFrame:each.frame display:NO];
        shade.alphaValue = 0;
        [shade orderFrontRegardless];
        [shades addObject:shade];
    }
    self.shades = shades;

    NSRect area = screen.frame, frame = window.frame;
    NSSize current = window.screen ? window.screen.visibleFrame.size : screen.visibleFrame.size;
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:kNoteSizeSetting];
    // A tiled window is judged by the display it's on, which may not be the one in use.
    if (!saved && !fills(frame.size, current)) saved = NSStringFromSize(frame.size);
    frame.size = focus_size(screen.visibleFrame.size, saved);
    frame.size.width = MAX(NSWidth(frame), window.minSize.width);
    frame.size.height = MAX(NSHeight(frame), window.minSize.height);
    frame.origin = NSMakePoint(round(NSMidX(area) - NSWidth(frame) / 2), round(NSMidY(area) - NSHeight(frame) / 2));
    window.level = NSStatusWindowLevel + 2;
    [window setFrame:frame display:YES];
    ichor_notes_show();

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : 0.18;
        for (NSWindow *shade in shades) shade.animator.alphaValue = 1;
    }];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(lostKeyboard:) name:NSWindowDidResignKeyNotification object:window];
    [center addObserver:self selector:@selector(displaysChanged:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
}

// Takes the shades down. The caller hides the window first if it shouldn't stay up.
- (void)clearFocus {
    if (!self.shades) return;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    [center removeObserver:self name:NSApplicationDidChangeScreenParametersNotification object:nil];
    for (NSWindow *shade in self.shades) [shade orderOut:nil];
    self.shades = nil;
    self.window.level = self.levelBeforeFocus;
    self.window.frameAutosaveName = @"Notes";
    [self.window setFrame:self.frameBeforeFocus display:YES];
    BOOL reachable = NO;
    for (NSScreen *screen in NSScreen.screens) reachable |= NSIntersectsRect(screen.visibleFrame, self.frameBeforeFocus);
    if (!reachable) [self.window center];
}

// Someone switched to another app, for example with Command-Tab. Get out of the way without
// taking the keyboard back.
- (void)leaveFocus {
    if (!self.shades) return;
    if (self.hiddenBeforeFocus) (void)blood_ui_set_visible(g_host, 0);
    [self clearFocus];
    post(CommandEdited); // Redraws the footer.
}
- (void)lostKeyboard:(NSNotification *)note {
    (void)note;
    // Ichor's own windows can borrow the keyboard, so look again once it has settled.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
        if (!NSApp.keyWindow) [self leaveFocus];
    });
}
- (void)displaysChanged:(NSNotification *)note { (void)note; [self leaveFocus]; }
- (void)reopened:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    (void)event; (void)reply;
    post(CommandShow);
}

- (NSMenuItem *)item:(NSString *)title action:(SEL)action key:(NSString *)key {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    item.target = self;
    return item;
}

// "cmd+shift+k" for a key press, in the form `bind` stores.
static NSString *key_name(NSString *key, uint32_t mods) { return [NSString stringWithFormat:@"%u %@", mods, key]; }
static uint32_t mods_of(NSEvent *event) {
    NSEventModifierFlags f = event.modifierFlags;
    return (f & NSEventModifierFlagCommand ? 1 : 0) | (f & NSEventModifierFlagShift ? 2 : 0)
        | (f & NSEventModifierFlagOption ? 4 : 0) | (f & NSEventModifierFlagControl ? 8 : 0);
}
static NSString *key_of(NSEvent *event) {
    switch (event.keyCode) {
        case 36: case 76: return @"return";
        case 49: return @"space";
        case 123: return @"left";
        case 124: return @"right";
        case 125: return @"down";
        case 126: return @"up";
    }
    // As if with Command, which gives Latin letters on every keyboard layout.
    NSString *key = [event charactersByApplyingModifiers:NSEventModifierFlagCommand].lowercaseString ?: @"";
    return [key isEqual:@"+"] ? @"=" : key; // The number pad's plus.
}

// Runs the command for a key press, or records the keys for settings.
- (NSEvent *)pressed:(NSEvent *)event {
    if (event.window != self.window) return event;
    uint32_t mods = mods_of(event);
    NSString *key = key_of(event);
    if (self.recording) {
        self.recording = NO;
        BOOL cancel = event.keyCode == 53;
        self.captured = cancel ? @"" : [NSString stringWithFormat:@"%@%@%@%@%@", mods & 8 ? @"ctrl+" : @"", mods & 4 ? @"opt+" : @"",
                                        mods & 2 ? @"shift+" : @"", mods & 1 ? @"cmd+" : @"", key];
        post(CommandCaptured);
        return nil;
    }
    if (!(mods & (1 | 4 | 8))) return event;
    NSNumber *slot = self.keys[key_name(key, mods)];
    // Command-plus is Command-equals with Shift.
    if (!slot && [key isEqual:@"="] && (mods & 2)) slot = self.keys[key_name(key, mods & ~2u)];
    if (!slot) return event;
    NSMenuItem *item = self.commands[slot.unsignedIntegerValue].firstObject;
    // Outside a list, Option-arrows move the caret by paragraph as they do everywhere else.
    // It goes straight to the editor, because the menu would take it.
    if ((item.action == @selector(moveItemUp:) || item.action == @selector(moveItemDown:))
        && self.window.firstResponder == self.editor && ![self.editor onItem]) { [self.editor keyDown:event]; return nil; }
    BOOL done = item.target ? [NSApp sendAction:item.action to:item.target from:item]
                            : [self.window.firstResponder tryToPerform:item.action with:item];
    return done ? nil : event;
}

- (BOOL)bind:(NSUInteger)slot key:(NSString *)key mods:(uint32_t)mods code:(uint32_t)code {
    if (slot >= self.commands.count) return NO;
    unichar c = [key isEqual:@"return"] ? '\r' : [key isEqual:@"space"] ? ' ' : [key isEqual:@"left"] ? NSLeftArrowFunctionKey
        : [key isEqual:@"right"] ? NSRightArrowFunctionKey : [key isEqual:@"down"] ? NSDownArrowFunctionKey
        : [key isEqual:@"up"] ? NSUpArrowFunctionKey : [key characterAtIndex:0];
    for (NSMenuItem *item in self.commands[slot]) {
        item.keyEquivalent = [NSString stringWithCharacters:&c length:1];
        item.keyEquivalentModifierMask = (mods & 1 ? NSEventModifierFlagCommand : 0) | (mods & 2 ? NSEventModifierFlagShift : 0)
            | (mods & 4 ? NSEventModifierFlagOption : 0) | (mods & 8 ? NSEventModifierFlagControl : 0);
    }
    // Commands that work in every app belong to macOS, which reports them as hotkey events.
    if (kActions[slot].everywhere) return blood_ui_register_hotkey(g_host, kActions[slot].everywhere, code, mods) != 0;
    self.keys[key_name(key, mods)] = @(slot);
    return YES;
}

- (void)unbindAll {
    self.recording = NO;
    [self.keys removeAllObjects];
    for (NSUInteger i = 0; i < self.commands.count; i++) {
        for (NSMenuItem *item in self.commands[i]) item.keyEquivalent = @"";
        if (kActions[i].everywhere) (void)blood_ui_unregister_hotkey(g_host, kActions[i].everywhere);
    }
}

- (void)buildMenus {
    NSMenu *bar = NSApp.mainMenu;
    for (NSMenuItem *top in bar.itemArray) {
        for (NSMenuItem *item in top.submenu.itemArray) {
            // Ichor hides its panel where a document app would close or hide.
            if (item.action == @selector(performClose:) || item.action == @selector(hide:)) {
                item.target = self;
                item.action = @selector(hideNotes:);
            }
        }
    }
    NSMenu *notes = [[NSMenu alloc] initWithTitle:@"Notes"];
    self.commands = [NSMutableArray array];
    for (NSUInteger i = 0; i < kActionCount; i++) {
        if (kActions[i].separated) [notes addItem:NSMenuItem.separatorItem];
        // With no target, it goes to the editor when that has the keyboard.
        NSMenuItem *item = [notes addItemWithTitle:kActions[i].title action:NSSelectorFromString(kActions[i].action) keyEquivalent:@""];
        if ([self respondsToSelector:item.action]) item.target = self;
        item.tag = kActions[i].tag;
        [self.commands addObject:[NSMutableArray arrayWithObject:item]];
    }
    NSMenuItem *top = [[NSMenuItem alloc] init];
    top.submenu = notes;
    [bar insertItem:top atIndex:MIN(2, bar.numberOfItems)];
}

- (void)buildStatusItem {
    self.status = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    self.status.button.image = drop_icon();
    NSMenu *menu = [[NSMenu alloc] init];
    for (NSNumber *slot in @[@0, @1, @5, @7, @25, @10]) {
        NSMenuItem *command = self.commands[slot.unsignedIntegerValue].firstObject;
        NSMenuItem *item = [self item:command.title action:command.action key:@""];
        [self.commands[slot.unsignedIntegerValue] addObject:item];
        [menu addItem:item];
        if (slot.unsignedIntegerValue == 1) [menu addItem:NSMenuItem.separatorItem];
    }
    [menu addItem:[self item:@"Export Notes" action:@selector(exportNotes:) key:@""]];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit Ichor" action:@selector(terminate:) keyEquivalent:@"q"];
    self.status.menu = menu;
}

- (void)roundCorners {
    CALayer *layer = self.window.contentView.layer;
    layer.cornerRadius = 0;
    layer.cornerCurve = kCACornerCurveContinuous;
    layer.masksToBounds = YES;
    layer.borderWidth = 1;
    layer.borderColor = rgb(kLook.edge).CGColor;
    [self.window invalidateShadow];
}

- (void)buildEditor {
    NSView *root = self.window.contentView;
    NSRect area = root.bounds;
    NSTextStorage *storage = [[NSTextStorage alloc] init];
    NotesLayoutManager *layout = [[NotesLayoutManager alloc] init];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(NSWidth(area), CGFLOAT_MAX)];
    container.widthTracksTextView = YES;
    [storage addLayoutManager:layout];
    [layout addTextContainer:container];

    NotesTextView *editor = [[NotesTextView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(area), NSHeight(area)) textContainer:container];
    editor.minSize = NSMakeSize(0, 0);
    editor.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    editor.verticallyResizable = YES;
    editor.autoresizingMask = NSViewWidthSizable;
    editor.drawsBackground = NO;
    editor.richText = NO;
    editor.allowsUndo = YES;
    editor.usesFindBar = YES;
    editor.continuousSpellCheckingEnabled = NO;
    editor.grammarCheckingEnabled = NO;
    editor.automaticDashSubstitutionEnabled = NO;
    editor.automaticQuoteSubstitutionEnabled = NO;
    editor.accessibilityLabel = @"Note";
    editor.dueStart = NSNotFound;
    editor.openedSecret = NSMakeRange(NSNotFound, 0);
    editor.changed = NSMakeRange(NSNotFound, 0);
    storage.delegate = editor;

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:area];
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.documentView = editor;
    [root addSubview:scroll];
    self.scroll = scroll;
    self.editor = editor;
}
@end

static uint32_t attach(NSWindow *window, uint64_t host, CGFloat top, CGFloat bottom, CGFloat buttons) {
    g_host = host;
    g_notes = [[NotesController alloc] init];
    g_notes.window = window;
    g_notes.top = top;
    g_notes.bottom = bottom;
    g_notes.buttons = buttons;
    g_notes.smallest = window.contentMinSize;
    [g_notes buildEditor];
    g_notes.strip = [[NotesDragStrip alloc] init];
    g_notes.strip.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [window.contentView addSubview:g_notes.strip];
    [g_notes applyLook];
    return 1;
}

// Remembers the window's size and position between launches. Setting the autosave name restores
// them, but shifted if the window was last on a different display from the one it opens on. This
// puts it back exactly, unless that display is gone.
static void remember_frame(NSWindow *window) {
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"NSWindow Frame Notes"];
    window.frameAutosaveName = @"Notes";
    double x, y, w, h;
    if (!saved || sscanf(saved.UTF8String, "%lf %lf %lf %lf", &x, &y, &w, &h) != 4) return;
    NSRect frame = NSMakeRect(x, y, MAX(w, window.minSize.width), MAX(h, window.minSize.height));
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(NSMakePoint(NSMidX(frame), NSMidY(frame)), screen.frame)) [window setFrame:frame display:NO];
}

// Sees every key press before it's sent anywhere. Blood hands its own fields their keys without
// AppKit's sendEvent:, so an NSEvent monitor would miss them on the list and settings screens.
static void watch_keys(void) {
    static BOOL watching;
    if (watching) return;
    watching = YES;
    SEL name = @selector(nextEventMatchingMask:untilDate:inMode:dequeue:);
    Method method = class_getInstanceMethod(NSApplication.class, name);
    typedef NSEvent *(*Next)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL);
    Next next = (Next)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSEvent *(id app, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL dequeue) {
        // An autocorrection bubble waits for keys in a loop of its own, inside this call. Taking a
        // key from it would leave it open and everything else stuck. It passes on what it doesn't use.
        static NSUInteger depth;
        depth++;
        NSEvent *event = next(app, name, mask, until, mode, dequeue);
        depth--;
        return event && dequeue && depth == 0 && event.type == NSEventTypeKeyDown ? [g_notes pressed:event] : event;
    }));
}

// Window managers such as Raycast move the main window of the app in front, and may skip any that
// isn't a standard window. Blood's panel says it's a dialog that can't be the main window.
static void allow_tiling(NSWindow *window) {
    Class panel = window.class;
    class_replaceMethod(panel, @selector(canBecomeMainWindow), imp_implementationWithBlock(^BOOL(id self) {
        (void)self;
        return YES;
    }), "c@:");
    class_replaceMethod(panel, @selector(accessibilitySubrole), imp_implementationWithBlock(^NSString *(id self) {
        (void)self;
        return NSAccessibilityStandardWindowSubrole;
    }), "@@:");
}

uint32_t ichor_notes_attach(uint64_t host, float top, float bottom, float buttons) {

    @autoreleasepool {
        NSWindow *window = nil;
        for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:NSPanel.class]) window = w;
        if (!window) return 0;
        (void)attach(window, host, top, bottom, buttons);
        window.styleMask |= NSWindowStyleMaskResizable;
        allow_tiling(window);
        [NSNotificationCenter.defaultCenter addObserver:g_notes selector:@selector(resizedByHand:)
                                                   name:NSWindowDidEndLiveResizeNotification object:window];
        NSInteger zoom = [NSUserDefaults.standardUserDefaults integerForKey:kZoomSetting];
        if (zoom >= kZoomMin && zoom <= kZoomMax && zoom != 100) [g_notes applyZoom:zoom];
        remember_frame(window);
        [g_notes buildMenus];
        [g_notes buildStatusItem];
        [g_notes startClock];
        g_notes.keys = [NSMutableDictionary dictionary];
        watch_keys();
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_notes andSelector:@selector(reopened:reply:)
                                                       forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
        return 1;
    }
}

void ichor_notes_detach(void) {
    if (!g_notes) return;
    [g_notes.minute invalidate];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:g_notes];
    [g_notes clearFocus];
    [NSObject cancelPreviousPerformRequestsWithTarget:g_notes.editor];
    [NSStatusBar.systemStatusBar removeStatusItem:g_notes.status];
    [NSNotificationCenter.defaultCenter removeObserver:g_notes];
    g_notes = nil;
}

// Clears the whole area. Otherwise parts of a longer note can stay behind a shorter one.
static void redraw_editor(void) {
    g_notes.scroll.needsDisplay = YES;
    g_notes.scroll.contentView.needsDisplay = YES;
    g_notes.editor.needsDisplay = YES;
}

void ichor_notes_set_text(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        NotesTextView *editor = g_notes.editor;
        [NSObject cancelPreviousPerformRequestsWithTarget:editor];
        [editor closePicker];
        [editor.undoManager removeAllActions];
        editor.mixed = editor.pictured = NO;
        editor.openedSecret = NSMakeRange(NSNotFound, 0);
        editor.string = from_markdown(string_from(bytes, length));
        [editor restyleChanges];
        editor.selectedRange = NSMakeRange(editor.string.length, 0);
        [editor scrollRangeToVisible:editor.selectedRange];
        redraw_editor();
    }
}

// Puts the caret at the end of a line, counted from 0, and flashes the line.
void ichor_notes_go_to(uint64_t number) {
    @autoreleasepool {
        NotesTextView *editor = g_notes.editor;
        NSUInteger at = 0;
        for (uint64_t i = 0; i < number; i++) {
            NSUInteger next = NSMaxRange([editor.string lineRangeForRange:NSMakeRange(at, 0)]);
            if (next == at) break;
            at = next;
        }
        NSTextCheckingResult *m = nil;
        NSRange line = [editor lineAt:at marker:&m];
        NSUInteger from = m ? NSMaxRange(m.range) : line.location;
        editor.selectedRange = NSMakeRange(NSMaxRange(line), 0);
        [editor scrollRangeToVisible:line];
        redraw_editor();
        if (NSMaxRange(line) > from) [editor showFindIndicatorForRange:NSMakeRange(from, NSMaxRange(line) - from)];
    }
}

// Returns the note's length in bytes. It's written only when it fits.
uint64_t ichor_notes_text(uint8_t *out, size_t capacity) {
    @autoreleasepool {
        NSData *text = [to_markdown(g_notes.editor.string ?: @"") dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
        if (text.length > 0 && text.length <= capacity) memcpy(out, text.bytes, text.length);
        return text.length;
    }
}

void ichor_notes_show_editor(uint32_t visible) {
    g_notes.scroll.hidden = visible == 0;
    if (!visible) return;
    [g_notes.window makeFirstResponder:g_notes.editor];
    redraw_editor();
}

uint32_t ichor_notes_visible(void) { return g_notes.window.isVisible && !NSApp.hidden; }

void ichor_notes_show(void) {
    @autoreleasepool {
        if (NSApp.hidden) [NSApp unhideWithoutActivation];
        (void)blood_ui_set_visible(g_host, 1);
        if (!g_notes.scroll.hidden) [g_notes.window makeFirstResponder:g_notes.editor];
        [g_notes.editor restyleChanges]; // The day may have changed, and due dates with it.
        [g_notes.window invalidateShadow];
    }
}

// Also hands the keyboard back to the app the person was in.
void ichor_notes_hide(void) {
    @autoreleasepool {
        [g_notes.editor hideSecret];
        (void)blood_ui_hide_to_app(g_host, 0);
        [g_notes clearFocus];
    }
}

void ichor_notes_unbind_all(void) { @autoreleasepool { [g_notes unbindAll]; } }

uint32_t ichor_notes_bind(uint32_t slot, const uint8_t *key, size_t length, uint32_t mods, uint32_t code) {
    @autoreleasepool { return [g_notes bind:slot key:string_from(key, length) mods:mods code:code]; }
}

// The next key press goes to `ichor_notes_captured`. Unbinding lets it be any keys at all.
void ichor_notes_record(void) {
    @autoreleasepool {
        [g_notes unbindAll];
        g_notes.recording = YES;
    }
}

static uint64_t copy_out(NSString *string, uint8_t *out, size_t capacity) {
    NSData *text = [string ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
    if (text.length > 0 && text.length <= capacity) memcpy(out, text.bytes, text.length);
    return text.length;
}
void ichor_notes_remember(const uint8_t *name, size_t length) {
    @autoreleasepool { [NSUserDefaults.standardUserDefaults setObject:string_from(name, length) forKey:kLastNoteSetting]; }
}
uint64_t ichor_notes_remembered(uint8_t *out, size_t capacity) {
    @autoreleasepool { return copy_out([NSUserDefaults.standardUserDefaults stringForKey:kLastNoteSetting], out, capacity); }
}
// The app's version, such as "0.2.0", from its Info.plist.
uint64_t ichor_notes_version(uint8_t *out, size_t capacity) {
    @autoreleasepool { return copy_out([NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], out, capacity); }
}
uint64_t ichor_notes_captured(uint8_t *out, size_t capacity) {
    @autoreleasepool { return copy_out(g_notes.captured, out, capacity); }
}

// Writes the date that `typed` means after "@", as in 2027-01-05.
uint64_t ichor_notes_read_day(const uint8_t *typed, size_t length, uint8_t *out, size_t capacity) {
    @autoreleasepool {
        NSString *text = string_from(typed, length);
        BOOL complete;
        NSDate *day = text.length ? read_day(text, start_of_today(), &complete) : nil;
        if (!day || capacity < 10) return 0;
        memcpy(out, iso(day).UTF8String, 10);
        return 10;
    }
}

uint64_t ichor_notes_tag_typed(uint8_t *out, size_t capacity) {
    @autoreleasepool {
        NSData *text = [g_notes.editor.dueTyped ?: @"" dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
        if (text.length > 0 && text.length <= capacity) memcpy(out, text.bytes, text.length);
        return text.length;
    }
}

void ichor_notes_suggest(const uint8_t *typed, size_t typed_length, const uint8_t *tags, size_t tags_length) {
    @autoreleasepool {
        NSArray<NSString *> *names = tags_length ? [string_from(tags, tags_length) componentsSeparatedByString:@"\n"] : @[];
        [g_notes.editor suggest:names forWord:string_from(typed, typed_length)];
    }
}

uint32_t ichor_notes_focused(void) { return g_notes.shades != nil; }

void ichor_notes_start_focus(void) { @autoreleasepool { [g_notes startFocus]; } }

// Puts the window back where it was, or away if it wasn't showing.
void ichor_notes_end_focus(void) {
    if (g_notes.hiddenBeforeFocus) ichor_notes_hide();
    else @autoreleasepool { [g_notes clearFocus]; }
}

// Puts the note in the Trash as a Markdown file.
uint32_t ichor_notes_trash(const uint8_t *name, size_t name_len, const uint8_t *text, size_t text_len) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *folder = [files.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]) return 0;
        NSURL *file = [folder URLByAppendingPathComponent:string_from(name, name_len)];
        BOOL moved = [[NSData dataWithBytes:text length:text_len] writeToURL:file atomically:YES]
            && [files trashItemAtURL:file resultingItemURL:NULL error:NULL];
        [files removeItemAtURL:folder error:NULL];
        return moved;
    }
}

// Where the notes are. Pictures go in its "images" folder.
void ichor_notes_set_folder(const uint8_t *path, size_t length) { @autoreleasepool { g_folder = string_from(path, length); } }

uint32_t ichor_notes_trash_file(const uint8_t *path, size_t length) {
    @autoreleasepool { return [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:string_from(path, length)] resultingItemURL:NULL error:NULL]; }
}

// Opens a folder in Finder, or a file in its usual app.
void ichor_notes_reveal(const uint8_t *path, size_t length) {
    @autoreleasepool {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:string_from(path, length)]];
    }
}

// Runs before there's a window, when the notes can't be opened.
void ichor_notes_alert(const uint8_t *title, size_t title_len, const uint8_t *detail, size_t detail_len) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleCritical;
        alert.messageText = string_from(title, title_len);
        alert.informativeText = string_from(detail, detail_len);
        [alert addButtonWithTitle:@"Quit"];
        [NSApp activateIgnoringOtherApps:YES];
        [alert runModal];
    }
}
