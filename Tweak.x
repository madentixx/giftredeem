#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <unistd.h>
#import "GRLog.h"
#import "GREditor.h"

@interface AMSURLSession : NSObject
- (id)dataTaskPromiseWithRequest:(NSURLRequest *)r;
@end
@interface NSObject (GRAMS)
- (id)resultWithTimeout:(double)t error:(NSError **)e;
- (id)response;
- (id)object;
+ (id)deviceGUID;
@end

static NSDictionary *gPrefs;
static NSMutableDictionary *gT, *gDone, *gStat;   // шаблоны, журнал, счётчики
static NSMutableArray *gQ, *gClients;
static NSString *gGuid, *gBuyHost, *gBreaker, *gCur, *gTpl, *gBalance = @"—", *gState = @"ожидание";
static volatile BOOL gMine, gPaused, gFaceID;
static BOOL gFinder;
static int gFails;
static NSString *gCount = @"—";
static NSDate *gStart;

static id pref(NSString *k, id def) { return gPrefs[k] ?: def; }
static NSArray *hosts(void) {
    NSString *s = [pref(@"hosts", @"amp-api-edge.apps.apple.com,xp.apple.com") stringByReplacingOccurrencesOfString:@" " withString:@""];
    return [s componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",\n"]];
}
static NSString *hashOf(NSString *s) {
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(s.UTF8String, (CC_LONG)strlen(s.UTF8String), h);
    NSMutableString *o = [NSMutableString string];
    for (int i = 0; i < 8; i++) [o appendFormat:@"%02x", h[i]];
    return o;
}
static void persist(void) {   // вызывать под @synchronized(gQ)
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:gQ forKey:@"GRQueue"];
    [d setObject:gDone forKey:@"GRDone"];
    [d setObject:gBalance forKey:@"GRBalance"];
    [d setObject:gCount forKey:@"GRCount"];
    [[[gQ valueForKey:@"code"] componentsJoinedByString:@"\n"] writeToFile:[grDir() stringByAppendingPathComponent:@"queue.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - сервер
static void tx(int fd, NSDictionary *o) {
    NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:o options:0 error:nil] mutableCopy];
    [d appendBytes:"\n" length:1];
    @synchronized(gClients) {
        const char *p = d.bytes; size_t left = d.length;
        while (left) { ssize_t n = send(fd, p, left, 0); if (n <= 0) break; p += n; left -= n; }
    }
}
static void broadcast(NSDictionary *o) {
    grEvent(o);
    @synchronized(gClients) { for (NSNumber *fd in gClients) tx(fd.intValue, o); }
}
static NSDictionary *statusDict(void) {
    @synchronized(gQ) {
        return @{@"ev": @"status", @"queue": @(gQ.count), @"paused": @(gPaused), @"breaker": gBreaker ?: (id)NSNull.null,
                 @"tpl": gTpl ?: (id)NSNull.null, @"stat": [gStat copy], @"balance": gBalance, @"state": gState};
    }
}
static void enqueue(NSString *raw, NSString *jid, NSString *src, int fd) {
    NSString *code = [[[raw uppercaseString] componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@" -\r\n\t"]] componentsJoinedByString:@""];
    if ([code rangeOfString:@"^[A-Z0-9]{16}$" options:NSRegularExpressionSearch].location == NSNotFound) {
        if (fd >= 0) tx(fd, @{@"ev": @"result", @"id": jid ?: @"", @"result": @"invalid_format"});
        if (fd < 0) grNote([NSString stringWithFormat:@"[%@] неверный формат кода (%lu симв.)", src, (unsigned long)code.length], YES);
        return;
    }
    NSString *ck = hashOf(code);
    @synchronized(gQ) {
        if (gDone[ck] && ![gDone[ck][@"result"] isEqualToString:@"unknown"]) {
            NSMutableDictionary *r = [gDone[ck] mutableCopy];
            r[@"id"] = jid ?: ck; r[@"cached"] = @YES;
            if (fd < 0) grNote([NSString stringWithFormat:@"[%@] …%@ уже обработан: %@", src, [code substringFromIndex:12], r[@"result"]], YES);
            if (fd >= 0) tx(fd, r);
            return;
        }
        BOOL dup = [gCur isEqualToString:ck];
        for (NSDictionary *j in gQ) if ([j[@"code"] isEqualToString:code]) dup = YES;
        if (!dup) {
            [gQ addObject:@{@"code": code, @"id": jid ?: ck, @"src": src}];
            gStat[@"accepted"] = @([gStat[@"accepted"] intValue] + 1);
            grNote([NSString stringWithFormat:@"[%@] …%@ принят", src, [code substringFromIndex:12]], NO);
            persist();
        }
        if (fd >= 0) tx(fd, @{@"ev": @"queued", @"id": jid ?: ck, @"pos": @(gQ.count), @"dup": @(dup)});
    }
}
static void resumeQueue(void) { gPaused = NO; gBreaker = nil; gFails = 0; gState = @"ожидание"; }
static void client(int fd) {
    NSMutableData *buf = [NSMutableData data];
    BOOL authed = NO;
    NSString *token = pref(@"token", @"");
    char tmp[2048]; ssize_t n;
    while ((n = recv(fd, tmp, sizeof tmp, 0)) > 0 && buf.length < 65536) {
        [buf appendBytes:tmp length:n];
        const char *nl;
        while ((nl = memchr(buf.bytes, '\n', buf.length))) {
            NSUInteger len = nl - (const char *)buf.bytes;
            NSDictionary *m = [NSJSONSerialization JSONObjectWithData:[buf subdataWithRange:NSMakeRange(0, len)] options:0 error:nil];
            [buf replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:NULL length:0];
            if (![m isKindOfClass:NSDictionary.class]) continue;
            NSString *op = [m[@"op"] description];
            if (!authed) {
                if (!token.length || ![op isEqualToString:@"hello"] || ![[m[@"token"] description] isEqualToString:token]) {
                    tx(fd, @{@"ev": @"error", @"msg": @"auth"}); goto out;
                }
                authed = YES;
                @synchronized(gClients) { [gClients addObject:@(fd)]; }
                tx(fd, @{@"ev": @"hello", @"v": @1, @"tpl": gTpl ?: (id)NSNull.null});
            } else if ([op isEqualToString:@"redeem"]) {
                enqueue([m[@"code"] description], [m[@"id"] description], @"ssh", fd);
            } else if ([op isEqualToString:@"ping"]) {
                tx(fd, @{@"ev": @"pong"});
            } else {
                if ([op isEqualToString:@"pause"]) gPaused = YES;
                if ([op isEqualToString:@"resume"]) resumeQueue();
                tx(fd, statusDict());
            }
        }
    }
out:
    @synchronized(gClients) { [gClients removeObject:@(fd)]; }
    close(fd);
}
static void serve(int port) {
    int s = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    struct sockaddr_in a = {0};
    a.sin_len = sizeof a; a.sin_family = AF_INET; a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 4)) { gState = @"порт занят"; grNote(@"порт занят, SSH-режим не работает", YES); close(s); return; }
    while (1) {
        int fd = accept(s, NULL, NULL);
        if (fd < 0) { sleep(1); continue; }
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { client(fd); } }];
    }
}

#pragma mark - шаблоны и запрос
static NSString *pickHost(NSSet *skip) {
    @synchronized(gT) {
        for (NSString *h in hosts()) if (gT[h] && ![skip containsObject:h]) return h;
        if (gFinder) for (NSString *h in gT) if (![skip containsObject:h]) return h;
    }
    return nil;
}
// nil = повторить позже; иначе итог от Apple
static NSDictionary *redeem(NSString *code) {
    NSMutableSet *skip = [NSMutableSet set];
    NSString *host;
    while ((host = pickHost(skip))) {
        NSDictionary *t;
        @synchronized(gT) { t = gT[host]; }
        NSString *guid = gGuid ?: [[NSClassFromString(@"AMSDevice") deviceGUID] description];
        if (!guid) return nil;
        NSMutableURLRequest *req = [t[@"req"] mutableCopy];
        NSString *bh = gBuyHost;
        if (!bh) {
            NSString *ck = [req valueForHTTPHeaderField:@"Cookie"] ?: @"";
            NSRange r = [ck rangeOfString:@"itspod=[0-9]+" options:NSRegularExpressionSearch];
            bh = r.length ? [NSString stringWithFormat:@"p%@-buy.itunes.apple.com", [[ck substringWithRange:r] substringFromIndex:7]] : @"buy.itunes.apple.com";
        }
        req.URL = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/commerce/redeemCodeSrv?guid=%@", bh, guid]];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:nil forHTTPHeaderField:@"X-Apple-TID-Signature"];
        [req setValue:nil forHTTPHeaderField:@"X-Apple-TID-Challenge"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"code": code, @"response-content-type": @"application/json",
            @"guid": guid, @"isSplitAccount": @YES, @"cameraRecognizedCode": @NO} options:0 error:nil];
        NSError *err = nil; id res = nil;
        gMine = YES;
        @try { res = [[(AMSURLSession *)t[@"s"] dataTaskPromiseWithRequest:req] resultWithTimeout:120 error:&err]; }
        @catch (NSException *e) { gMine = NO; grNote([NSString stringWithFormat:@"исключение: %@", e.reason], YES); [skip addObject:host]; continue; }
        gMine = NO;
        if (!res) { grNote([NSString stringWithFormat:@"сеть/таймаут: %@", err.localizedDescription ?: @"нет ответа"], YES); gState = @"таймаут/ошибка сети"; return @{@"retry": @"timeout"}; }
        NSInteger http = [[res response] isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)[res response] statusCode] : 0;
        if (http == 401 || http == 403) { [skip addObject:host]; @synchronized(gT) { [gT removeObjectForKey:host]; } continue; }
        if (http == 429) return @{@"retry": @"rate_limited"};
        gTpl = host;
        if (![[res object] isKindOfClass:NSDictionary.class]) {
            NSDictionary *h = http ? [(NSHTTPURLResponse *)[res response] allHeaderFields] : nil;
            NSInteger wait = [h[@"Retry-After"] integerValue];
            grNote([NSString stringWithFormat:@"пустой ответ http=%ld retry-after=%ld %@", (long)http, (long)wait, err.localizedDescription ?: @""], NO);
            if (wait > 0) return @{@"retry": @"rate_limited", @"after": @(wait)};
            return @{@"retry": @"empty"};
        }
        NSDictionary *o = [[res object] isKindOfClass:NSDictionary.class] ? [res object] : @{};
        NSString *key = [o[@"errorMessageKey"] description] ?: @"";
        if ([[o[@"status"] description] isEqualToString:@"0"]) {
            if (o[@"redeemCount"]) gCount = [o[@"redeemCount"] description];
            id total = o[@"totalCredit"][@"moneyRaw"] ?: @0;
            gBalance = [o[@"totalCredit"][@"money"] description] ?: [total description];
            return @{@"result": @"ok", @"added": o[@"redeemedCredit"][@"moneyRaw"] ?: @0, @"total": total};
        }
        NSString *kind = [key containsString:@"AlreadyRedeemed"] ? @"used" : [key containsString:@"NoSuch"] ? @"invalid" : @"unknown";
        if ([kind isEqualToString:@"unknown"]) {
            NSString *raw = [o description];
            raw = [raw stringByReplacingOccurrencesOfString:@"[A-Z0-9]{10,}|[\\w.+-]+@[\\w.-]+" withString:@"<X>"
                options:NSRegularExpressionSearch range:NSMakeRange(0, raw.length)];
            grNote([NSString stringWithFormat:@"unknown: %@", [raw substringToIndex:MIN(raw.length, (NSUInteger)1500)]], NO);
        }
        return @{@"result": kind, @"key": key, @"msg": [o[@"userPresentableErrorMessage"] description] ?: @""};
    }
    return nil;
}
static void stopQueue(NSString *why) { gBreaker = why; gState = @"СТОП"; broadcast(@{@"ev": @"breaker", @"reason": why}); }
// команды из Настроек: строки +КОД / -КОД
static void runCommands(void) {
    NSString *p = [grDir() stringByAppendingPathComponent:@"cmds.txt"], *w = [p stringByAppendingString:@".work"];
    if (rename(p.fileSystemRepresentation, w.fileSystemRepresentation)) return;
    NSString *text = [NSString stringWithContentsOfFile:w encoding:NSUTF8StringEncoding error:nil];
    unlink(w.fileSystemRepresentation);
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length < 17) continue;
        NSString *code = [line substringFromIndex:1];
        if ([line hasPrefix:@"+"]) { enqueue(code, nil, @"txt", -1); continue; }
        @synchronized(gQ) {
            for (NSDictionary *j in [gQ copy]) if ([j[@"code"] isEqualToString:code]) [gQ removeObject:j];
            persist();
        }
    }
}
static void worker(void) {
    NSMutableSet *ambiguous = [NSMutableSet set];
    int emptyTries = 0, waits = 0;
    while (1) @autoreleasepool {
        usleep(200000);
        runCommands();
        NSDictionary *job;
        @synchronized(gQ) { job = (gPaused || gBreaker) ? nil : gQ.firstObject; }
        if (!job) continue;
        if (!pickHost(nil)) { gState = @"ожидание шаблона"; continue; }
        NSString *ck = hashOf(job[@"code"]);
        gCur = ck; gFaceID = NO; gState = @"активация";
        BOOL dry = [pref(@"dry", @NO) boolValue];
        NSDictionary *r = dry ? @{@"result": @"ok", @"added": @0, @"total": @0, @"dry": @YES} : redeem(job[@"code"]);
        gCur = nil;
        if (!r) { gState = @"ожидание шаблона"; continue; }
        if (r[@"retry"]) {                 // код остаётся в очереди
            if (r[@"after"] && [r[@"after"] intValue] <= 600 && ++waits <= 5) {
                grNote([NSString stringWithFormat:@"лимит Apple, ожидание %@ с", r[@"after"]], NO);
                NSDate *until = [NSDate dateWithTimeIntervalSinceNow:[r[@"after"] doubleValue] + 0.3];
                while (until.timeIntervalSinceNow > 0 && !gPaused) {
                    @synchronized(gQ) { gState = [NSString stringWithFormat:@"лимит Apple, ожидание %d с", (int)ceil(until.timeIntervalSinceNow)]; }
                    runCommands();
                    usleep(200000);
                }
                continue;
            }
            BOOL empty = [r[@"retry"] isEqualToString:@"empty"];
            if (empty || [r[@"retry"] isEqualToString:@"timeout"]) [ambiguous addObject:ck];
            if (empty && ++emptyTries <= 2) { sleep(15); continue; }
            emptyTries = 0; waits = 0;
            stopQueue(r[@"retry"]); continue;
        }
        emptyTries = 0; waits = 0;
        NSString *kind = r[@"result"], *stop = nil;
        NSMutableDictionary *ev = [r mutableCopy];
        [ev addEntriesFromDictionary:@{@"ev": @"result", @"id": job[@"id"], @"src": job[@"src"], @"tpl": gTpl ?: @"",
            @"tail": [job[@"code"] substringFromIndex:12], @"faceid": @(gFaceID)}];
        if ([kind isEqualToString:@"used"] && [ambiguous containsObject:ck]) ev[@"maybe_ours"] = @YES;
        @synchronized(gQ) {
            [gQ removeObject:job];
            NSString *col = [kind isEqualToString:@"ok"] ? @"ok" : @"fail";
            gStat[col] = @([gStat[col] intValue] + 1);
            if (!dry && ![kind isEqualToString:@"unknown"]) gDone[ck] = ev;
            persist();
        }
        if ([kind isEqualToString:@"ok"]) gFails = 0;
        else if ([kind isEqualToString:@"unknown"]) stop = @"unknown";
        else if (!ev[@"maybe_ours"] && ++gFails >= (int)lround([pref(@"maxFails", @2) doubleValue])) stop = @"failures";
        gState = [kind isEqualToString:@"ok"] ? @"ok" : kind;
        broadcast(ev);
        if (stop) stopQueue(stop);
        sleep((unsigned)MAX(0, lround([pref(@"gap", @1) doubleValue])));
    }
}

#pragma mark - оверлей
@interface GRWindow : UIWindow @end
@implementation GRWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return (v == self || v == self.rootViewController.view) ? nil : v;
}
@end
@interface GRController : UIViewController <UIDocumentPickerDelegate>
@end
@implementation GRController { UIStackView *_box, *_bar; UILabel *_label; }
- (UIButton *)button:(NSString *)title action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _label = [UILabel new];
    _label.numberOfLines = 0; _label.textColor = UIColor.whiteColor;
    _label.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    _bar = [[UIStackView alloc] initWithArrangedSubviews:@[[self button:@"Ввод" action:@selector(manual)],
        [self button:@".txt" action:@selector(pickFile)], [self button:@"⏯" action:@selector(toggle)], [self button:@"Поиск API" action:@selector(finder)], [self button:@"Лог" action:@selector(toggleLog)]]];
    _bar.distribution = UIStackViewDistributionFillEqually; _bar.hidden = YES;
    _box = [[UIStackView alloc] initWithArrangedSubviews:@[_label, _bar]];
    _box.axis = UILayoutConstraintAxisVertical;
    _box.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75]; _box.layer.cornerRadius = 8;
    _box.layoutMargins = UIEdgeInsetsMake(6, 8, 6, 8); _box.layoutMarginsRelativeArrangement = YES;
    _box.frame = CGRectMake(8, 50, 230, 90);
    [_box addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(expand)]];
    [_box addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [self.view addSubview:_box];
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { [self refresh]; }];
}
- (void)refresh {
    int up = (int)-gStart.timeIntervalSinceNow;
    NSString *tpl = pickHost(nil);
    NSDate *ts;
    @synchronized(gT) { ts = tpl ? gT[tpl][@"ts"] : nil; }
    @synchronized(gQ) {
        _label.text = [NSString stringWithFormat:@"%02d:%02d:%02d  %@\n%@ %ds\nбаланс %@\nвсего активаций %@\nпринято %d  ok %d  fail %d  очередь %lu\nпоиск %@",
            up / 3600, up / 60 % 60, up % 60, gState, tpl ?: @"нет шаблона", ts ? (int)-ts.timeIntervalSinceNow : 0, gBalance, gCount,
            [gStat[@"accepted"] intValue], [gStat[@"ok"] intValue], [gStat[@"fail"] intValue], (unsigned long)gQ.count, gFinder ? @"вкл" : @"выкл"];
    }
    if (gLogOn) _label.text = [_label.text stringByAppendingString:grPanel()];
    CGRect f = _box.frame;
    f.size.width = gLogOn ? 300 : 230;
    f.size.height = [_label sizeThatFits:CGSizeMake(f.size.width - 16, 1000)].height + 12 + (_bar.hidden ? 0 : 35);
    _box.frame = f;
}
- (void)expand { _bar.hidden = !_bar.hidden; [self refresh]; }
- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint d = [g translationInView:self.view];
    _box.center = CGPointMake(_box.center.x + d.x, _box.center.y + d.y);
    [g setTranslation:CGPointZero inView:self.view];
}
- (void)toggleLog {
    gLogOn = !gLogOn;
    [NSUserDefaults.standardUserDefaults setBool:gLogOn forKey:@"GRLogOn"];
    [self refresh];
}
- (void)toggle { if (gPaused || gBreaker) resumeQueue(); else { gPaused = YES; gState = @"пауза"; } }
- (void)finder { gFinder = !gFinder; [self refresh]; }
- (void)manual {
    UIWindow *mine = self.view.window, *app = nil;
    for (UIWindow *x in mine.windowScene.windows) if (x != mine && x.isKeyWindow) app = x;
    GREditor *e = [GREditor new];
    e.title = @"Вставка кодов...";
    e.onSave = ^(NSString *t) {
        NSArray *codes = GRCodes(t);
        for (NSString *c in codes) enqueue(c, nil, @"manual", -1);
        if (!codes.count) grNote(@"Ручной ввод: коды не найдены", YES);
    };
    e.onClose = ^{ [app makeKeyWindow]; };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [mine makeKeyWindow];
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)pickFile {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePlainText] asCopy:YES];
    p.delegate = self;
    [self.view.window makeKeyWindow];
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)p didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSString *s = [NSString stringWithContentsOfURL:urls.firstObject encoding:NSUTF8StringEncoding error:nil] ?: @"";
    for (NSString *c in GRCodes(s)) enqueue(c, nil, @"txt", -1);
}
@end
static GRWindow *gWindow;

#pragma mark - хуки
%group GR
%hook AMSURLSession
- (id)dataTaskWithRequest:(NSURLRequest *)r signpostID:(unsigned long long)sp completionHandler:(id)h {
    NSString *host = r.URL.host;
    if (!gMine && [host hasSuffix:@"apple.com"]) {
        NSString *url = r.URL.absoluteString;
        NSRange g = [url rangeOfString:@"guid=[^&]+" options:NSRegularExpressionSearch];
        if (g.length) gGuid = [[url substringWithRange:g] substringFromIndex:5];
        if ([host hasSuffix:@"buy.itunes.apple.com"]) gBuyHost = host;
        if ([r valueForHTTPHeaderField:@"X-Apple-I-MD"] && [r valueForHTTPHeaderField:@"Cookie"] && (gFinder || [hosts() containsObject:host])) {
            @synchronized(gT) { gT[host] = @{@"s": self, @"req": [r mutableCopy], @"ts": NSDate.date}; }
            if (!gTpl) gTpl = host;
        }
    }
    return %orig;
}
%end
%hook AMSBiometricsSignatureTask
- (id)performSignature { gFaceID = YES; gState = @"ждёт Face ID"; broadcast(@{@"ev": @"faceid"}); return %orig; }
%end
%end

%ctor {
    NSString *f = @"Library/Preferences/com.pavel.giftredeem.plist";
    gPrefs = [NSDictionary dictionaryWithContentsOfFile:[@"/var/mobile/" stringByAppendingString:f]]
          ?: [NSDictionary dictionaryWithContentsOfFile:[@"/var/jb/var/mobile/" stringByAppendingString:f]] ?: @{};
    if (![pref(@"enabled", @YES) boolValue]) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    gT = [NSMutableDictionary dictionary];
    gQ = [[d arrayForKey:@"GRQueue"] mutableCopy] ?: [NSMutableArray array];
    gDone = [[d dictionaryForKey:@"GRDone"] mutableCopy] ?: [NSMutableDictionary dictionary];
    gStat = [NSMutableDictionary dictionary];
    gClients = [NSMutableArray array];
    gStart = NSDate.date;
    gLogOn = [d boolForKey:@"GRLogOn"];
    grNote(@"твик запущен", NO);
    gFinder = [pref(@"finder", @YES) boolValue];
    gBalance = [d stringForKey:@"GRBalance"] ?: @"—";
    gCount = [d stringForKey:@"GRCount"] ?: @"—";
    persist();
    %init(GR);
    int port = [pref(@"port", @"8765") intValue];
    [NSThread detachNewThreadWithBlock:^{ serve(port); }];
    [NSThread detachNewThreadWithBlock:^{ worker(); }];
    if (![pref(@"overlay", @YES) boolValue]) return;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        if (gWindow) return;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if (![s isKindOfClass:UIWindowScene.class]) continue;
            gWindow = [[GRWindow alloc] initWithWindowScene:(UIWindowScene *)s];
            gWindow.windowLevel = UIWindowLevelAlert + 1;
            gWindow.rootViewController = [GRController new];
            gWindow.hidden = NO;
            break;
        }
    }];
}
