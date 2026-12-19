# LidAwake（合盖守护）

LidAwake 是一个原生 macOS 菜单栏工具：接通电源时保持 Mac 合盖运行，切换到电池后恢复正常睡眠，同时替代系统电池图标显示电量、充放电状态和功率信息。

> [!IMPORTANT]
> LidAwake 会安装一个 root LaunchDaemon，并在接通电源时执行 `pmset disablesleep 1`。这是一项系统级设置，不只影响合盖睡眠。请先阅读“工作方式”和“卸载”部分。

## 功能

- 监听 IOKit 电源变化事件，插电时保持运行，拔电时恢复正常睡眠。
- 每 10 秒重新核对一次，修正漏掉的事件或外部状态漂移。
- 后台服务在系统启动时运行，不依赖用户登录或桌面会话。
- 菜单栏电池图标区分充电、接通电源但未充电、使用电池等状态。
- Mac Studio 等没有内置电池的机型显示电脑图标。接入 ADI-2 时，音量控件排在菜单最上方。再次打开正在运行的 LidAwake 可以调出菜单。
- 显示电量、预计充电/续航时间、整机负载、外部输入、电池净功率和适配器能力。
- 在支持的系统上直接读写 macOS 原生 80%–100% 充电上限。
- 用“插电时合盖保持运行”控制防休眠。台式机上这个开关叫“阻止 Mac 自动休眠”。关闭后，音量控制和电池显示仍可使用。
- 提供“电池下也保持运行”限时会话（30 分钟 / 1 小时 / 2 小时），到期、电量低于 20% 或手动停止后自动结束。
- 接入 RME ADI-2 DAC 时，菜单里显示当前输出（线路 / 耳机 / IEM）的 DAC 音量和滑块，并可开启“用音量键控制 ADI-2 DAC”，详见“ADI-2 DAC 音量”。
- 通过 Sparkle 提供应用内自动更新：默认每天在后台检查一次，发现新版本后自行下载、安装并重新启动应用，全程不弹窗、不需要点击（安装只在菜单未打开时进行）。只有在关闭自动安装或系统不允许自动安装时，才会退回到提示方式：菜单栏图标右上角显示一个红点，菜单项变成“有新版本 X.Y.Z…”，点击它打开更新对话框，看过之后红点消失。自动安装可以在菜单里的“自动安装更新”中开关；手动“检查更新…”仍然直接弹出对话框。

## ADI-2 DAC 音量

接入 RME ADI-2 DAC 后，点菜单栏图标即可使用 **减号、加号、静音和滑块**，无需键盘权限。LidAwake 通过 USB MIDI 调节 DAC 的硬件音量，音频流不经过应用。转动或按下设备旋钮也会在屏幕上显示音量。

### 用键盘调节

1. 在“系统设置” → “声音”中选择 ADI-2 DAC 作为输出设备。
2. 在 LidAwake 菜单里点“用音量键控制 ADI-2 DAC”。如果看到“音量键 · 设置输入监控…”，点击即可继续设置。
3. 点“打开输入监控…”，在“隐私与安全” → “输入监控”（Input Monitoring）中打开 LidAwake。系统没有弹窗也可以手动操作。列表里没有应用时，点“在访达中显示应用”定位当前副本，再用“＋”添加。若系统要求重启应用，按提示操作。
4. 首次连接或重新打开应用时，等屏幕下方出现“ADI-2 音量键已连接”和当前读数。菜单只在监听已启动、输出正确且已读到音量时显示勾选。无需重新勾选。
5. 按一下音量减小键，看屏幕下方的 ADI-2 输出名称和分贝数。按住 ⌥⇧ 可微调，静音键可切换静音。

“输入监控”允许应用读取输入设备的事件。LidAwake 仅订阅系统媒体事件，只处理音量加减和静音，不记录按键。macOS 可能同时提示系统音量不可调。请看屏幕下方的 ADI-2 硬件音量，菜单展开时也能看到。已有系统事件过滤权限的用户沿用原来的接管方式。新版不会要求你开放整机控制权限。想停用时，点已勾选的菜单项，或在设置窗口点“仅用菜单”。也可以在[系统设置中撤销输入监控权限](https://support.apple.com/zh-cn/guide/mac-help/mchl4cedafb6/mac)。

### 按键没有反应时

- **需切换声音输出**。点菜单项打开声音设置。使用内置扬声器或耳机等其他输出时，按键由系统处理。
- **检查 MIDI 连接**。检查 USB 和设备的 MIDI Control 设置，点“重新连接”。如果设备停止回复，过期音量会被清除，收到新读数后自动恢复。
- **未启动**。权限已开启但监听建立失败时，点“重新尝试”。必要时可在同一窗口重新打开 LidAwake。
- **未确认调节**。连接后第一次调节时，应用会核对 DAC 的回复。数值不同会显示设备实际读数。没有收到回复时会重新读取设置，必要时重连 MIDI，避免重复调节。
- **锁定**。DAC 的 Lock Volume 会禁止更改音量，请在设备上检查该设置。

### 音量曲线

音量键、滑块和音量提示条共用一条曲线，按键按等距刻度移动，音量对齐到 0.5 dB。默认从最低音量到 −25 dB 共 25 下，音量越高步进越小，按住 ⌥⇧ 走四分之一格。

在“ADI-2 音量曲线…”中拖动圆点改变曲线形状。上下拖动右端方块可设定最大音量（−60 dB 到 +6 dB 之间的整数），左右拖动可调整总按键次数。设备旋钮不受上限约束，超过上限时加号和音量增大键不会继续提高音量。

## 系统要求

- macOS 13 或更高版本。
- 从源码构建需要 Xcode 16.4 或兼容 Swift 6 的工具链。
- 合盖策略可在 Intel 和 Apple Silicon Mac 上构建运行。
- 原生充电上限仅在 Apple Silicon 和 macOS Tahoe 26.4 或更高版本显示。

充电上限通过运行时检测系统 `PowerUI` 客户端实现。它不是公开开发者 API，因此未来 macOS 更新可能使此区域暂时不可用；失败时应用会隐藏该控件，不会自行模拟断充。有关系统原生充电上限的行为，请参阅 [Apple 支持文档](https://support.apple.com/102338)。

## 工作方式

应用由两部分组成：

1. `LidAwakeHelper` 是 root LaunchDaemon。它在开机阶段监听电源事件并控制 `SleepDisabled`。
2. `LidAwake` 是登录后的菜单栏应用。它显示状态、保存开关设置，并在首次运行时注册系统登录项、安装后台服务。

策略如下：

| 状态 | `SleepDisabled` | 行为 |
| --- | ---: | --- |
| 接通电源且开关开启 | `1` | 保持运行 |
| 使用电池 | `0` | 正常睡眠 |
| 电池会话生效（到期/低于 20% 自动结束） | `1` | 保持运行 |
| 开关关闭 | `0` | 正常睡眠 |
| 无法判断电源 | `0` | 安全回退 |

睡眠被禁用期间合上盖子时，若没有外接显示器，菜单栏应用会立即让内建显示器进入睡眠（`pmset displaysleepnow`），避免合盖后屏幕持续点亮直到显示器睡眠计时器到期；退出菜单栏应用后此行为不再生效。

> [!WARNING]
> 电池供电时合盖运行会让机器散热受阻、温度升高，并快速消耗电量。因此“电池下也保持运行”只提供限时会话，不提供常开模式：会话到期、电量降到 20% 或手动停止后立即恢复正常睡眠，且低电量结束的会话不会因为重新充电而自动恢复。

配置保存在当前安装用户的 `~/Library/Application Support/LidAwake/config.json`。后台状态保存在 `/Library/Application Support/LidAwake/status.json`。一台 Mac 同时只应由一个用户管理这项系统级策略；后安装的用户会成为控制用户。

## 功率数据

- `电源`：标题显示适配器能力，例如 `电源 100W`；下方显示 SMC `PDTR` 实时 DC 输入。
- `电脑`：Apple SMC `PSTR`（System Total）整机功率传感器。
- `电池`：优先使用 SMC `PPBR` 电池电源轨的实时读数；无法读取时才回退到电池包电流或功率平衡估算。

同一份遥测快照中近似满足：

```text
电脑与电源功率直接读取 SMC 传感器，不由其他栏位计算。
```

电脑功率来自 SMC `PSTR`，电源输入来自 SMC `PDTR`，电池功率来自 SMC `PPBR`；这些传感器和菜单通常约每秒更新。由于 macOS 只向 `AppleSmartBattery` 暴露聚合缓存，`BatteryPower` 只作为回退，不作为实时主数据源。这些数值适合观察功率方向和量级，不应当作精密功率计。

充电时间使用 macOS 提供的估算，再按当前充电上限对剩余百分比做近似换算。电池充电并非严格线性，显示值仅供参考。

## 安装发布版

1. 解压发布包。
2. **先**把 `LidAwake.app` 移到 `/Applications`，再首次打开。
3. 按提示授权安装后台服务。

如果忘了移动就直接打开，应用会提示“请将 LidAwake 移到「应用程序」文件夹”，点“移动并重新打开”即可由它自己完成搬家（`/Applications` 不可写时会请求一次管理员授权），随后从新位置重新启动。

应用会为当前用户注册登录时启动；root 后台服务安装完成后会在系统启动阶段运行，不需要用户进入桌面。登录项和后台服务都按应用所在路径注册，因此发布版只支持 `/Applications/LidAwake.app` 这一个位置；应用在其他位置启动时会拒绝运行，并提供上面的自动移动。

应用内更新由 Sparkle 完成：更新下载安装后会自动重启应用。如果某次发布同时提升了后台服务版本，更新后的第一次启动会再请求一次管理员授权，用于重新安装 `LidAwakeHelper`；之后的启动不再提示。

## 从源码安装

```sh
git clone https://github.com/kafeifei/LidAwake.git
cd LidAwake
./Scripts/install-app.sh
```

脚本会构建应用，将其安装到 `/Applications/LidAwake.app` 并打开（`/Applications` 不可写时脚本会直接报错，请换用管理员账户运行一次，而不是用 `sudo` 安装）。应用通过 macOS `SMAppService` 注册登录时启动；如果用户曾在系统设置中禁止该登录项，菜单中会显示“允许登录时启动…”。首次运行还会请求一次管理员授权，用于把后台服务安装到：

- `/Library/PrivilegedHelperTools/com.kafeifei.LidAwake.helper`
- `/Library/LaunchDaemons/com.kafeifei.LidAwake.helper.plist`

安装完成后可检查：

```sh
pmset -g | grep SleepDisabled
cat '/Library/Application Support/LidAwake/status.json'
```

合盖行为仍应现场 A/B 验证：不连接外接显示器和输入设备，插电合盖确认任务继续运行；保持合盖并拔电，确认系统恢复睡眠。

## 卸载

不要只删除 `.app`，否则系统后台服务仍可能继续运行。推荐直接用菜单里的最后一项：

- 点击菜单栏图标 → **卸载 LidAwake…** → 确认，全过程不需要终端，只会请求一次管理员授权。

也可以在终端执行源码仓库中的脚本：

```sh
./Scripts/uninstall.sh
```

如果只保留了发布版应用，同一个脚本也在应用包里：

```sh
"/Applications/LidAwake.app/Contents/Resources/uninstall.sh"
```

卸载会先执行 `pmset disablesleep 0`，再移除 LaunchDaemon、系统登录项、旧版 LaunchAgent、配置、状态和应用本体。应用从任意目录运行时，包内卸载脚本都会验证 bundle identifier 后再删除对应的 `LidAwake.app`；当前用户无权删除应用本体时，会在同一次管理员授权里一并删除。

## 开发与验证

运行完整检查：

```sh
./Scripts/check.sh
```

它会执行警告即错误的单元测试、脚本和 plist 校验、Release 构建以及代码签名结构验证。GitHub Actions 使用同一入口。

## 正式发布包

普通源码构建使用 ad-hoc 签名，只适合在本机运行。公开分发 `.app` 需要 Developer ID、Hardened Runtime 和 Apple notarization。准备好证书和 `notarytool` 钥匙串配置后运行：

```sh
LIDAWAKE_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
LIDAWAKE_NOTARY_PROFILE='LidAwake-notary' \
./Scripts/release.sh
```

发布脚本会生成 arm64 + x86_64 Universal Binary，签名所有可执行文件，提交公证、装订 ticket、通过 Gatekeeper 检查，并在 `dist/` 生成 ZIP 和 SHA-256 文件（SHA-256 文件中记录的是 ZIP 的文件名，不含目录）。它还会调用 Sparkle 的 `generate_appcast`（EdDSA 私钥从登录钥匙串读取）生成 `dist/appcast.xml`；扫描的是只包含本次归档的临时目录，因此 `dist/` 中遗留的旧版本 ZIP 不会混进 appcast。该文件必须和 ZIP 一起上传到同一个 GitHub Release，因为应用的更新源地址指向最新 Release 的 `appcast.xml` 资源。Apple 的要求见 [Distributing software on macOS](https://developer.apple.com/macos/distribution/) 和 [Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

## 隐私与网络

LidAwake 唯一的网络访问是 Sparkle 的更新检查（ADI-2 DAC 控制只走本机 USB MIDI）：向 GitHub Releases 上托管的 appcast 拉取版本信息，默认每天一次，可以在 Sparkle 首次弹出的提示中选择不自动检查，也可以只用菜单中的“检查更新…”手动触发。除此之外没有遥测、分析或用户账号，所有状态都保存在本机。

## 许可证

项目使用 [MIT License](LICENSE)。电池图标部分改编自 MIT 许可的 [Stats](https://github.com/exelban/stats)，详情见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
