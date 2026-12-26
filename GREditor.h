#import <UIKit/UIKit.h>
static NSArray *GRCodes(NSString *text) {
    NSString *s = text.uppercaseString ?: @"";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?<![A-Z0-9])X[A-Z0-9]{15}(?![A-Z0-9])" options:0 error:nil];
    NSMutableOrderedSet *o = [NSMutableOrderedSet orderedSet];
    for (NSTextCheckingResult *m in [re matchesInString:s options:0 range:NSMakeRange(0, s.length)])
        [o addObject:[s substringWithRange:m.range]];
    return o.array;
}
static UIToolbar *GRDoneBar(UIResponder *field) {
    UIToolbar *t = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    t.items = @[[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
        [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone target:field action:@selector(resignFirstResponder)]];
    return t;
}
@interface GREditor : UIViewController
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) void (^onSave)(NSString *);
@property (nonatomic, copy) void (^onClose)(void);
@end
@implementation GREditor { UITextView *_tv; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _tv = [UITextView new];
    _tv.text = self.text;
    _tv.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular];
    _tv.autocorrectionType = UITextAutocorrectionTypeNo;
    _tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _tv.inputAccessoryView = GRDoneBar(_tv);
    _tv.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_tv];
    [NSLayoutConstraint activateConstraints:@[
        [_tv.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_tv.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [_tv.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [_tv.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8]]];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Отмена" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Сохранить" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
}
- (void)close {
    void (^done)(void) = self.onClose;
    [self dismissViewControllerAnimated:YES completion:done];
}
- (void)cancel { [self close]; }
- (void)save { if (self.onSave) self.onSave(_tv.text); [self close]; }
@end
