# LSTicker 0.4.0 — 横屏通知弹幕（重建版）

原 `LSTicker.dylib` beta10 只有二进制、无源码，本工程是按反汇编重建的等价实现，
修掉了几处会导致漏通知/闪屏的问题，并加了「点击弹幕 → TrollOpen 分屏」。

## 架构：为什么必须 arm64e

RootHide（roothide）以及 arm64e 设备上的 iOS 15+ 进程都是 arm64e ABI，
`dlopen` 会直接拒绝 arm64 切片：

```
mach-o file, but is an incompatible architecture (have 'arm64', need 'arm64e')
```

Alpine 的 lld 19 不支持输出 arm64e（`-fixup_chains` 只认 x86_64 / arm64），
所以构建时做了两步：

1. 用 `arm64` target 编译 —— 生成不含 PAC 指令的纯 arm64 代码
2. ldid 签名前把 Mach-O header 的 cpusubtype 改成 `0x80000002`（arm64e）

之所以可行：dyld 加载时按 `LC_DYLD_CHAINED_FIXUPS` 里的 `ptr_format` 解析指针，
不按 cputype 解析；代码里没有 `pacibsp` / `braaz`，也就不依赖指针签名。

实现见 `/usr/local/bin/arm64e-patch` + `/usr/local/bin/ldid`（包装器，签名前自动补 header）。

如果真机上仍然崩溃，说明 dyld 对 arm64e 还有额外校验，那就只能在 macOS 上用
标准 Theos（`ARCHS = arm64 arm64e`）出正式切片。

## 构建

```sh
export THEOS=~/theos
make package THEOS=$THEOS THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
```

- 目标：iOS 15.0 – 17.x，SpringBoard
- 架构：`arm64`（arm64e 设备可直接加载）
- 安装路径：`/var/jb/Library/MobileSubstrate/DynamicLibraries/`

## 设置面板

安装后在「设置」里出现「横屏通知弹幕」入口。结构和 TrollOpen 一致：

```
/var/jb/Library/PreferenceLoader/Preferences/io.minis.landticker.plist   ← 入口卡片
/var/jb/Library/PreferenceBundles/LSTickerPrefs.bundle/
    ├── Info.plist          NSPrincipalClass = LSTickerRootListController
    ├── LSTickerPrefs       编译产物（Preferences.framework）
    ├── Root.plist          面板布局
    └── icon.png
```

面板包含：总开关、速度 / 字号 / 不透明度 / 纵向位置 / 同屏条数、
横屏限制、图标、点击分屏、横幅压制、严格匹配、分屏后端、
查看运行日志、清空日志、还原默认值。

改完**立即生效**（`notify_post("io.minis.landticker/prefschanged")`），不用注销。

### 手动配置

`/var/mobile/Library/Preferences/io.minis.landticker.plist`

```sh
P=/var/mobile/Library/Preferences/io.minis.landticker.plist
defaults write $P Speed         -float 220   # 弹幕速度 px/s
defaults write $P MinDuration   -float 3.0   # 最短飞行秒数
defaults write $P MaxDuration   -float 5.0   # 最长飞行秒数
defaults write $P YOffset       -float 56    # 首条弹幕 y
defaults write $P FontSize      -float 13    # 字号
defaults write $P PillAlpha     -float 0.55  # 胶囊底色透明度
defaults write $P MaxCount      -int 4       # 同屏最多几条
defaults write $P OnlyLandscape -bool true   # 只在横屏接管
defaults write $P ShowIcon      -bool true   # 显示 app 图标
defaults write $P SuppressBanner -bool false # 直接压掉横幅(零闪烁，激进)
defaults write $P TapToSplit    -bool true   # 点击弹幕→分屏
defaults write $P SplitBackend  -int 0       # 0=auto 1=只走TrollOpen 2=只直接打开

notifyutil -p io.minis.landticker/prefschanged
```

## 与 TrollOpen 的对接（重要）

`TrollOpen_1.5.2-9_splitcam` 是**越狱版**：`TrollOpenJB.dylib` 直接注入
`com.apple.springboard`。所以它**没有** TrollStore 独立 app 版那套
`TrollOpenRequestSplitLayout` + `/var/mobile/TrollOpen/*.plist` 的跨进程 IPC。

逆向到的真实入口：

| 项 | 值 |
|---|---|
| 机制 | SpringBoard **进程内** `NSNotificationCenter` |
| 通知名 | `TOJBOpenInSplit`（`__cfstring` 里的字符串常量，非类名） |
| 相关偏好 | `notificationJumpSplitEnabled`、`spotlightSplitEnabled`、`springboardSplitEnabled` |
| 拦截点 | `SBMainWorkspace _handleOpenApplicationRequest:...origin:`，识别 `SBSLaunchOriginBulletinDestinationBanner` |

因为同处 SpringBoard 进程，本插件直接 post 同一条通知即可，不需要任何跨进程通道。

**前提**：TrollOpen 设置里「跳转分屏」总开关（`notificationJumpSplitEnabled`）必须打开，
否则它的处理器会直接返回。

**未确定项**：`userInfo` 的键名没能从二进制里 100% 确认（控制流混淆 + 栈上拼 block）。
当前实现同时塞了 `bundleID` / `bundleIdentifier` / `targetBundleID` /
`targetBundleIdentifier` / `applicationBundleIdentifier` / `appBundleIdentifier` /
`sourceBundleID` / `splitId`，多余键会被忽略。

若实测点了没反应，把 `SplitBackend` 设成 `2`，退回「直接打开通知来源 App」。

## 与原版的行为差异

- hook 时机：原版 `dispatch_after(8s)` 死等；现在每 250ms 重试，最多 30s
- 准入判断：原版 `strstr(类名,"banner")` 命中一切带 banner 的对象；现在基于 destination 类判定
- 主线程：原版非主线程直接丢弃；现在 `dispatch_async` 回主队列
- 横幅移除：原版延迟 55ms；现在 `didPresent` 内同步移除
- 去重：同一通知 key 2 秒内只弹一条
- 车道：最多 `MaxCount` 条错开 y，满了丢弃而不是重叠
- 复用单个 overlay window
- 触摸穿透：overlay 只吃卡片区域点击，其余下传，不会挡游戏操作

## 已知限制

- 未在真机验证
- iOS 18 未适配
- 没有 PreferenceLoader 面板，目前只能改 plist
