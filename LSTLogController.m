#import "LSTLogController.h"

#define LST_LOG_PATH @"/var/mobile/Library/Logs/LSTicker.log"

@implementation LSTLogController {
    UITextView *_textView;
    UILabel    *_emptyLabel;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"运行日志";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.alwaysBounceVertical = YES;
    _textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    _textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [self.view addSubview:_textView];

    _emptyLabel = [[UILabel alloc] initWithFrame:self.view.bounds];
    _emptyLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.textColor = [UIColor secondaryLabelColor];
    _emptyLabel.font = [UIFont systemFontOfSize:15];
    _emptyLabel.text = @"还没有日志。\n\n装好插件并 respring 后，\n横屏收一条通知再回来看。";
    _emptyLabel.hidden = YES;
    [self.view addSubview:_emptyLabel];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"刷新"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(refresh)];

    [self refresh];
}

- (void)refresh {
    NSString *text = [NSString stringWithContentsOfFile:LST_LOG_PATH
                                               encoding:NSUTF8StringEncoding
                                                  error:NULL];
    if (text.length == 0) {
        _textView.hidden = YES;
        _emptyLabel.hidden = NO;
        return;
    }
    _emptyLabel.hidden = YES;
    _textView.hidden = NO;
    _textView.text = text;

    // 滚到底部看最新一条
    NSRange end = NSMakeRange(_textView.text.length, 0);
    [_textView scrollRangeToVisible:end];
}

@end
