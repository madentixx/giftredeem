#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <glob.h>
#include <spawn.h>
#import "../GREditor.h"

@interface PSSpecifier : NSObject
@end
@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)n target:(id)t;
- (void)setPreferenceValue:(id)v specifier:(PSSpecifier *)s;
- (id)readPreferenceValue:(PSSpecifier *)s;
@end
@interface GRRootListController : PSListController <UIDocumentPickerDelegate>
@end

#define GR_DOMAIN CFSTR("com.pavel.giftredeem")

// папка GiftRedeem в контейнере App Store (создаёт её твик)
static NSString *appDir(void) {
    glob_t g = {0};
    NSString *dir = nil;
    if (!glob("/var/mobile/Containers/Data/Application/*/Documents/GiftRedeem/queue.txt", 0, NULL, &g) && g.gl_pathc)
        dir = [@(g.gl_pathv[0]) stringByDeletingLastPathComponent];
    globfree(&g);
    return dir;
}

@implementation GRRootListController { BOOL _dirty; }
- (NSArray *)specifiers {
    NSArray *s = [self valueForKey:@"_specifiers"];
    if (!s) {
        s = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setValue:s forKey:@"_specifiers"];
    }
    return s;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Применить" style:UIBarButtonItemStyleDone target:self action:@selector(apply)];
    self.navigationItem.rightBarButtonItem.enabled = _dirty;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(editing:) name:UITextFieldTextDidBeginEditingNotification object:nil];
}
- (void)editing:(NSNotification *)n {
    UITextField *f = n.object;
    f.inputAccessoryView = GRDoneBar(f);
    [f reloadInputViews];
}
- (void)markDirty {
    _dirty = YES;
    self.navigationItem.rightBarButtonItem.enabled = YES;
}
- (void)setPreferenceValue:(id)v specifier:(PSSpecifier *)s {
    BOOL changed = ![[self readPreferenceValue:s] isEqual:v];
    [super setPreferenceValue:v specifier:s];
    if (changed) [self markDirty];
}
- (void)apply {
    [self.view endEditing:YES];
    CFPreferencesAppSynchronize(GR_DOMAIN);
    pid_t pid;
    char *argv[] = {"killall", "-9", "AppStore", NULL};
    if (posix_spawn(&pid, "/var/jb/usr/bin/killall", NULL, NULL, argv, NULL)) {
        [self alert:@"Не удалось перезапустить App Store"];
        return;
    }
    _dirty = NO;
    self.navigationItem.rightBarButtonItem.enabled = NO;
}
- (void)alert:(NSString *)text {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:text message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)edit:(NSString *)title text:(NSString *)text save:(void (^)(NSString *))save {
    GREditor *e = [GREditor new];
    e.title = title; e.text = text; e.onSave = save;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)editHosts {
    NSString *v = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("hosts"), GR_DOMAIN))
        ?: @"amp-api-edge.apps.apple.com,xp.apple.com";
    [self edit:@"Хосты: 1 строка = 1 хост" text:[v stringByReplacingOccurrencesOfString:@"," withString:@"\n"] save:^(NSString *t) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSString *line in [t componentsSeparatedByString:@"\n"]) {
            NSString *h = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (h.length) [a addObject:h.lowercaseString];
        }
        CFPreferencesSetAppValue(CFSTR("hosts"), (__bridge CFPropertyListRef)[a componentsJoinedByString:@","], GR_DOMAIN);
        CFPreferencesAppSynchronize(GR_DOMAIN);
        [self markDirty];
    }];
}
- (BOOL)send:(NSArray *)lines {
    NSString *dir = appDir();
    if (!dir) return NO;
    FILE *f = fopen([dir stringByAppendingPathComponent:@"cmds.txt"].fileSystemRepresentation, "a");
    if (!f) return NO;
    for (NSString *l in lines) fprintf(f, "%s\n", l.UTF8String);
    fclose(f);
    return YES;
}
- (void)editQueue {
    NSString *dir = appDir();
    if (!dir) { [self alert:@"App Store должен быть запущен"]; return; }
    NSArray *old = GRCodes([NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"queue.txt"] encoding:NSUTF8StringEncoding error:nil]);
    [self edit:[NSString stringWithFormat:@"Очередь: %lu", (unsigned long)old.count] text:[old componentsJoinedByString:@"\n"] save:^(NSString *t) {
        NSArray *now = GRCodes(t);
        NSMutableArray *cmds = [NSMutableArray array];
        for (NSString *c in old) if (![now containsObject:c]) [cmds addObject:[@"-" stringByAppendingString:c]];
        for (NSString *c in now) if (![old containsObject:c]) [cmds addObject:[@"+" stringByAppendingString:c]];
        if (cmds.count) [self send:cmds];
    }];
}
- (void)importTxt {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePlainText] asCopy:YES];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)p didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSMutableArray *cmds = [NSMutableArray array];
    for (NSString *c in GRCodes([NSString stringWithContentsOfURL:urls.firstObject encoding:NSUTF8StringEncoding error:nil]))
        [cmds addObject:[@"+" stringByAppendingString:c]];
    NSString *msg = [self send:cmds] ? [NSString stringWithFormat:@"Передано кодов: %lu", (unsigned long)cmds.count] : @"App Store должен быть запущен";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self alert:msg]; });
}
- (void)openLogs {
    NSString *dir = appDir();
    if (!dir) { [self alert:@"Лога пока нет: запустите App Store"]; return; }
    NSString *u = [NSString stringWithFormat:@"filza://view%@/", [dir stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]];
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:u] options:@{} completionHandler:nil];
}
@end
