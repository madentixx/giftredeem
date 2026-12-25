#import <Foundation/Foundation.h>
static BOOL gLogOn;
static NSMutableArray *gErr;
static NSString *gLogPath;

static void grNote(NSString *msg, BOOL isError) {
    @synchronized(NSFileManager.class) {
        if (!gLogPath) {
            for (NSString *dir in @[@"/var/mobile/Library/Logs/GiftRedeem",
                    [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]]) {
                [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
                NSString *p = [dir stringByAppendingPathComponent:@"giftredeem.log"];
                FILE *t = fopen(p.fileSystemRepresentation, "a");
                if (t) { fclose(t); gLogPath = p; break; }
            }
            gErr = [NSMutableArray array];
        }
        NSDateFormatter *df = [NSDateFormatter new];
        df.dateFormat = @"MM-dd HH:mm:ss";
        NSString *line = [NSString stringWithFormat:@"%@ %@%@", [df stringFromDate:NSDate.date], isError ? @"! " : @"", msg];
        FILE *f = gLogPath ? fopen(gLogPath.fileSystemRepresentation, "a") : NULL;
        if (f) { fprintf(f, "%s\n", line.UTF8String); fclose(f); }
        if (isError) {
            [gErr addObject:[line substringFromIndex:6]];
            if (gErr.count > 6) [gErr removeObjectAtIndex:0];
        }
    }
}
static void grEvent(NSDictionary *o) {
    NSString *ev = o[@"ev"];
    if ([ev isEqualToString:@"result"]) {
        BOOL ok = [o[@"result"] isEqualToString:@"ok"];
        NSString *info = ok ? [NSString stringWithFormat:@"+%@ = %@", o[@"added"], o[@"total"]]
                            : [NSString stringWithFormat:@"%@ %@", o[@"msg"] ?: @"", o[@"key"] ?: @""];
        grNote([NSString stringWithFormat:@"[%@] …%@ %@ %@", o[@"src"], o[@"tail"], o[@"result"], info], !ok);
    } else if ([ev isEqualToString:@"breaker"]) {
        grNote([NSString stringWithFormat:@"очередь остановлена: %@", o[@"reason"]], YES);
    } else if ([ev isEqualToString:@"faceid"]) {
        grNote(@"ждёт Face ID", NO);
    }
}
static NSString *grPanel(void) {
    @synchronized(NSFileManager.class) {
        return [NSString stringWithFormat:@"\n— ошибки —\n%@\n%@",
            gErr.count ? [gErr componentsJoinedByString:@"\n"] : @"пока нет", gLogPath ?: @"файл лога не создан"];
    }
}
