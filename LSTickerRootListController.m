#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <notify.h>
#import "LSTLogController.h"

#define LST_DOMAIN   @"io.minis.landticker"
#define LST_PREF_URL @"/var/mobile/Library/Preferences/io.minis.landticker.plist"
#define LST_LOG_PATH @"/var/mobile/Library/Logs/LSTicker.log"

#pragma mark - Preferences 私有类声明

@interface PSSpecifier : NSObject
@end

// 只声明用到的方法，不需要完整头文件
@interface PSListController : UIViewController {
    NSArray *_specifiers;
}
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)reloadSpecifiers;
- (void)reloadSpecifier:(PSSpecifier *)specifier;
@end

@interface LSTickerRootListController : PSListController
@end

#pragma mark - 实现

@implementation LSTickerRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// 改动立刻生效：通知插件重读配置，不需要注销
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    notify_post("io.minis.landticker/prefschanged");
}

- (void)showLog {
    LSTLogController *vc = [[LSTLogController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)clearLog {
    [[NSFileManager defaultManager] removeItemAtPath:LST_LOG_PATH error:NULL];
    notify_post("io.minis.landticker/prefschanged");

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"已清空"
                                            message:@"日志文件已删除。"
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)resetDefaults {
    [[NSFileManager defaultManager] removeItemAtPath:LST_PREF_URL error:NULL];
    CFPreferencesSetAppValue(CFSTR("Enabled"), NULL, (__bridge CFStringRef)LST_DOMAIN);
    notify_post("io.minis.landticker/prefschanged");
    [self reloadSpecifiers];

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"已还原"
                                            message:@"全部设置回到默认值。"
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
