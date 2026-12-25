#import <UIKit/UIKit.h>
#include <glob.h>
@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)n target:(id)t;
@end
@interface GRRootListController : PSListController
@end
@implementation GRRootListController
- (NSArray *)specifiers {
    NSArray *s = [self valueForKey:@"_specifiers"];
    if (!s) {
        s = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setValue:s forKey:@"_specifiers"];
    }
    return s;
}
- (void)openLogs {
    NSString *dir = nil;
    glob_t g = {0};
    glob("/var/mobile/Library/Logs/GiftRedeem/giftredeem.log", 0, NULL, &g);
    glob("/var/mobile/Containers/Data/Application/*/Documents/giftredeem.log", GLOB_APPEND, NULL, &g);
    if (g.gl_pathc) dir = [@(g.gl_pathv[0]) stringByDeletingLastPathComponent];
    globfree(&g);
    if (!dir) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Лога пока нет"
            message:@"Открой App Store и активируй код" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    NSString *u = [@"filza://view" stringByAppendingString:
        [dir stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]];
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:u] options:@{} completionHandler:nil];
}
@end
