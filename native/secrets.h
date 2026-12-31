// Finds API keys, passwords and recovery codes in pasted text, and puts them between bars, as in
// ||value||. The editor hides what's between them. It's a guess, so it only ever runs on a paste.

// At least 4 characters, so that code such as a||b||c stays as it is. `without_secrets` in
// model.blood reads the same ones.
static NSString *const kSecret = @"\\|\\|(?=[^\\s|])([^\\n]{4,}?)(?<=[^\\s|])\\|\\|(?!\\|)";

// Keys that say what they are.
static NSString *const kKnownKey = @"(?<![A-Za-z0-9_-])(?:"
    "sk-[A-Za-z0-9_-]{20,}|[srp]k_(?:live|test)_[A-Za-z0-9]{16,}|whsec_[A-Za-z0-9+/=]{20,}|" // OpenAI, Anthropic, Stripe
    "gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|glpat-[A-Za-z0-9_-]{20,}|"
    "(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{35}|GOCSPX-[A-Za-z0-9_-]{20,}|" // AWS, Google
    "xox[abeprs]-[A-Za-z0-9-]{10,}|xapp-[A-Za-z0-9-]{20,}|npm_[A-Za-z0-9]{36}|pypi-[A-Za-z0-9_-]{40,}|hf_[A-Za-z0-9]{30,}|"
    "lin_api_[A-Za-z0-9]{30,}|ntn_[A-Za-z0-9]{40,}|SG\\.[A-Za-z0-9_-]{16,}\\.[A-Za-z0-9_-]{16,}|"
    "eyJ[A-Za-z0-9_-]{8,}\\.eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}|" // JSON web tokens
    "A3-[A-Z0-9]{6}(?:-[A-Z0-9]{5,6}){4,5}|AGE-SECRET-KEY-1[A-Z0-9]{50,}" // 1Password, age
    ")(?![A-Za-z0-9_])";
// name = value, where the name says it's a secret.
static NSString *const kNamedKey = @"(?i)(?<![\\w])[\\w.-]*(?:secret|token|password|passwd|passphrase|passcode|pwd|api[_ -]?key|access[_ -]?key|private[_ -]?key|"
    "recovery[_ -]?(?:key|code)|backup[_ -]?(?:key|code))[\\w.-]*[\"']?\\s*(?::=|[:=])\\s*[\"']?([^\\s\"'`|,;<>(){}\\[\\]]{6,})(?![\\w(\\[{])";
// A line of a .env file. Nothing else looks like one, so its value can be any words.
static NSString *const kEnvKey = @"^[ \\t]*(?:export )?[A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|PASSWD|PASS|PWD|KEY)[A-Z0-9_]*=[\"']?([^\\s\"'`|$<>(){}]{4,})[\"']?[ \\t]*$";
static NSString *const kAddressPassword = @"(?<=://)[^\\s:/@|]*:([^\\s@/|]{4,})@";

static BOOL has_any(NSString *text, NSString *pattern) {
    return [regex(pattern) rangeOfFirstMatchInString:text options:0 range:NSMakeRange(0, text.length)].location != NSNotFound;
}

// Whether letters and digits are mixed as if at random. Names and words change between capitals,
// small letters and digits much less often.
static BOOL looks_random(NSString *word) {
    NSUInteger changes = 0, digits = 0, small = 0, big = 0;
    int last = 0;
    for (NSUInteger i = 0; i < word.length; i++) {
        unichar c = [word characterAtIndex:i];
        int kind = c >= '0' && c <= '9' ? 1 : c >= 'a' && c <= 'z' ? 2 : c >= 'A' && c <= 'Z' ? 3 : 0;
        digits += kind == 1; small += kind == 2; big += kind == 3;
        if (kind != last && i > 0) changes++;
        last = kind;
    }
    return word.length >= 20 && digits >= 2 && small >= 2 && big >= 2 && changes * 100 >= word.length * 38;
}

static BOOL is_known_key(NSString *text) {
    NSRange found = [regex(kKnownKey) rangeOfFirstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return found.location == 0 && found.length == text.length;
}

// Certain enough to hide inside code, where || means something else.
static BOOL surely_secret(NSString *value) {
    return is_known_key(value) || (looks_random(value) && !has_any(value, @"[^A-Za-z0-9+/=_-]"));
}

// The lines of `text` that are one-time codes, if it's a list of them: five or more of one shape.
static NSIndexSet *code_lines(NSArray<NSString *> *lines, NSArray<NSValue *> *bodies) {
    NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
    NSMutableSet<NSString *> *starts = [NSMutableSet set];
    NSUInteger words = 0, digits = 0, length = 0;
    BOOL same = YES, said = NO;
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *body = [lines[i] substringWithRange:bodies[i].rangeValue];
        if (!body.length) continue;
        words++;
        if (has_any(body, @"(?i)\\b(?:recovery|backup|one-time|2fa|scratch)\\b.*\\bcodes?\\b")) { said = YES; words--; continue; }
        if (body.length < 8 || body.length > 40 || !has_any(body, @"\\A[A-Za-z0-9]{4,}(?:[- ][A-Za-z0-9]{4,})*\\z") || has_any(body, @"\\A(?:19|20)\\d{2}[- ]?\\d{2}")) continue;
        if (found.count && body.length != length) same = NO;
        length = body.length;
        if (has_any(body, @"\\d")) digits++;
        [starts addObject:[body substringToIndex:3]];
        [found addIndex:i];
    }
    BOOL list = found.count >= (said ? 2 : 5) && same && digits * 2 >= found.count && starts.count * 2 > found.count;
    return list && (said || found.count == words) ? found : [NSIndexSet indexSet];
}

// Where the secrets in one line are. In code, only what's certain.
static void find_secrets(NSString *line, BOOL code, NSMutableIndexSet *found) {
    NSRange all = NSMakeRange(0, line.length);
    NSMutableIndexSet *addresses = [NSMutableIndexSet indexSet];
    for (NSTextCheckingResult *m in [regex(@"[A-Za-z][A-Za-z0-9+.-]*://\\S+") matchesInString:line options:0 range:all]) [addresses addIndexesInRange:m.range];
    void (^each)(NSString *, NSUInteger, BOOL (^)(NSString *, NSRange)) = ^(NSString *pattern, NSUInteger group, BOOL (^fits)(NSString *, NSRange)) {
        for (NSTextCheckingResult *m in [regex(pattern) matchesInString:line options:0 range:all]) {
            NSRange range = [m rangeAtIndex:group];
            NSString *value = [line substringWithRange:range];
            if (!fits(value, range) || (code && !surely_secret(value))) continue;
            if (![found intersectsIndexesInRange:range]) [found addIndexesInRange:range];
        }
    };
    each(kKnownKey, 0, ^BOOL(NSString *value, NSRange range) { (void)value; (void)range; return YES; });
    each(kAddressPassword, 1, ^BOOL(NSString *value, NSRange range) { (void)value; (void)range; return YES; });
    each(kEnvKey, 1, ^BOOL(NSString *value, NSRange range) { (void)range; return !has_any(value, @"\\A(?:true|false|null|none|\\d{1,5})\\z") && ![value containsString:@"://"]; });
    // "password: required" is only words. A real one nearly always has a digit or a mix of cases.
    each(kNamedKey, 1, ^BOOL(NSString *value, NSRange range) {
        return ![addresses containsIndex:range.location] && has_any(value, @"[A-Za-z]") && (has_any(value, @"\\d") || has_any(value, @"[!#$%^&*+~?]."))
            && !has_any(value, @"\\A(?:19|20)\\d{2}-\\d{2}-\\d{2}|://|\\A[$%]");
    });
    each(@"(?<![\\w/.@:+=-])[A-Za-z0-9+/_-]{20,}={0,2}(?![\\w@/.])", 0, ^BOOL(NSString *value, NSRange range) {
        return ![addresses containsIndex:range.location] && looks_random(value);
    });
}

// A wallet's words: 12 to 24 short ones and nothing else.
static BOOL is_seed(NSString *text) {
    NSUInteger n = [text componentsSeparatedByString:@" "].count;
    return n >= 12 && n <= 24 && n % 3 == 0 && has_any(text, @"\\A[a-z]{3,8}(?: [a-z]{3,8})+\\z") && !has_any(text, @"\\b(?:the|and|for|with|but|are|was|not|from|have)\\b");
}

static NSString *barred(NSString *value) {
    NSString *all = [NSString stringWithFormat:@"||%@||", value];
    NSRange whole = [regex(kSecret) rangeOfFirstMatchInString:all options:0 range:NSMakeRange(0, all.length)];
    return whole.location == 0 && whole.length == all.length ? all : value;
}

// Pasted text with bars around its secrets. `every` is for a password manager's, which are all secret.
static NSString *hide_secrets(NSString *text, BOOL every, BOOL code) {
    NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    NSMutableArray<NSValue *> *bodies = [NSMutableArray array]; // Without spaces and list markers.
    for (NSString *line in lines) {
        NSRange body = [regex(@"^[ \\t]*(?:(?:[-*•]|\\d{1,2}[.)])[ \\t]+)?(?:\\[[ xX]\\][ \\t]+)?") rangeOfFirstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        NSUInteger from = NSMaxRange(body), to = line.length;
        while (to > from && [NSCharacterSet.whitespaceCharacterSet characterIsMember:[line characterAtIndex:to - 1]]) to--;
        [bodies addObject:[NSValue valueWithRange:NSMakeRange(from, to - from)]];
    }
    NSIndexSet *codes = every || code ? [NSIndexSet indexSet] : code_lines(lines, bodies);
    BOOL fenced = code, key = NO;
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange body = bodies[i].rangeValue;
        if (!code && [line hasPrefix:@"```"]) { fenced = !fenced; continue; }
        if (!body.length || (!every && has_any(line, kSecret))) continue;
        BOOL edge = has_any(line, @"-----(?:BEGIN|END) [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----");
        if (edge) key = [line containsString:@"BEGIN"];
        NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
        if (every || [codes containsIndex:i] || (key && !edge && !fenced) || (!fenced && is_seed([line substringWithRange:body]))) [found addIndexesInRange:body];
        else find_secrets(line, fenced, found);
        NSMutableString *out = [line mutableCopy];
        [found enumerateRangesWithOptions:NSEnumerationReverse usingBlock:^(NSRange range, BOOL *stop) {
            (void)stop;
            [out replaceCharactersInRange:range withString:barred([line substringWithRange:range])];
        }];
        lines[i] = out;
    }
    return [lines componentsJoinedByString:@"\n"];
}
