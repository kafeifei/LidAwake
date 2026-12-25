# ADI-2 实体音量键

在“ADI-2 音量曲线”中勾选“使用键盘音量键”，用 Magic Keyboard 原来的静音、音量减和音量加键调节。lidawake 只在 ADI-2 是默认输出、有有效音量读数且选择了实体音量键时，临时借用 F18、F19 和 F20。按键通过系统快捷键送达，调音仍通过 USB MIDI 完成。音量曲线、静音和上限沿用面板的逻辑。

按下时先调一格。持续按住 350 毫秒后，每 100 毫秒调一格，静音键不重复。注册快捷键时同时处理按下和松开，松开就取消定时器。设备断开、输出切换、调节达到边界时也会停止。重复的按下通知不会叠加步进。

## 为什么用这条路径

在 macOS 27.3 和一把蓝牙 Magic Keyboard 上做了以下对照。

| 方案 | 结果 |
| --- | --- |
| 旧版主动事件过滤 | 原版 0.2.7 和早期 Nano 版都触发了键鼠使用提示。新版已删除该路径及相关权限申请。[Apple 说明](https://developer.apple.com/news/?id=oqng0zjk) |
| 只监听媒体键 | 系统也会接到同一次按键，仍会显示系统音量框。 |
| 系统设置中的 App 快捷键 | [只能绑定已有菜单命令](https://support.apple.com/en-us/guide/mac-help/mchlp2271/mac)，无法取代全局媒体键处理。 |
| 直接独占注册音量键码 | 三项注册均成功，但按实体音量减时回调为零，控制中心仍显示音量框。普通组合键可以使用相同的注册接口。 |
| 系统媒体命令和音量 | 当前 SDK 的 [MPRemoteCommandCenter](https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter) 缺少这些命令。实机 DAC 的主输出及左右声道均未提供可写的 Core Audio 音量或静音属性。 |
| 临时按键映射与系统快捷键 | 无键鼠权限的测试程序能写入、读回和清除三项映射。正式应用开启后，三个快捷键和两项微调注册均排他，应用的全局事件过滤器数量为零。 |

按键映射使用 [Apple TN2450](https://developer.apple.com/library/archive/technotes/tn2450/_index.html) 中的服务属性接口。[Apple 公开的键盘过滤代码](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDEventSystemPlugIns/IOHIDKeyboardFilter.mm#L1537-L1576) 先处理功能键，再查用户映射。[BetterDisplay 的 Limited Access](https://betterdisplay.pro/guide/interface-reference/settings/keyboard/native-keyboard-control/) 也组合了按键映射和快捷键注册。

## 使用范围和验证

- 仅支持单把可识别的 Magic Keyboard。已有自定义映射、快捷键被占用或无法建立恢复保护时，放弃启用。启用期间，其他键盘的 F18、F19、F20 也能调节 DAC。
- 切换输出、读数失效、显示器睡眠、切换用户或退出时移除映射。普通用户权限的清理进程在主进程意外退出时尝试还原。若两个进程同时被强制结束，映射会留在键盘上。下次启动时，如果键盘上恰好是 lidawake 的三项映射，且没有其他 lidawake 进程在运行，就先清除再重新写入。断开再连接键盘也可清除临时映射。
- 运行 `swift Scripts/check-installed-volume-keys.swift --mapped` 会检查当前进程和映射。该检查不按键，不改变音量。实物验收需要核对一次真实按键、DAC 回复和系统音量框。
- macOS 会区分正在访问和最近活动。本机停止全局过滤后，系统撤下了实时活动。测试期间，系统在进入屏保时自行清空最近记录。应用不改动系统的授权或历史。
