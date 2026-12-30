# UniXNU 系统虚拟键盘 · sheng

为运行 UniXNU macOS 的 **小米平板 6S Pro 12.4（sheng）** 提供触屏键盘和键盘盖插拔监测。拆下键盘盖后，轻点输入框就能调出键盘。接回键盘盖，屏幕键盘自动收起。已有自己的输入面板，也可以只用这里的 Swift 状态库。

[English](docs/English.md) · [状态 API](docs/Status.md) · [构建与回退](docs/Integration.md) · [验证记录](docs/Verification.md)

| 深色键面 | 浅色键面 |
| :---: | :---: |
| ![V36 深色虚拟键盘，顶部有细线把手](docs/dark.png) | ![V36 浅色虚拟键盘，顶部有细线把手](docs/light.png) |

**适配范围**　模块 1.0.0，基于 V36，面板版本 36.1。完整系统集成针对 macOS 27.3（26C5035r）。这是供 UniXNU 开发者接入自己系统构建的源码仓库，不含固件、启动镜像或一键安装包。独立模块已通过主机测试，尚未在平板上完成整机启动和触屏验收。

## 键盘如何使用

- **焦点跟随**　拆盖后点入编辑框展开，确认失焦后收起。用 × 隐藏后，再点同一个输入框也可唤回。
- **手动保持**　点右下角键盘按钮可保持展开，切换应用或点击空白处仍会显示。按 × 恢复自动收放。接回键盘盖、锁屏或睡眠会结束保持。
- **多指输入**　按住 Shift 的同时用另一根手指输入字母，也可以点按修饰键切换锁定。面板保留系统当前输入法。
- **移动与缩放**　拖动顶部细线移动键盘，拖动上沿两端等比缩放。双击中间切换配色，双击两端复位大小。长按或右击上沿可调整大小和候选窗层级。

在第三方应用中自动跟随焦点，需要在系统设置中允许「UniXNU 平板键盘」使用辅助功能。刚授权后如果仍无响应，可从右下角按钮的菜单选择「重新检测焦点权限」。未授权时可以手动展开。部分自绘控件可能无法提供有效的编辑焦点。

## 从这里开始

```sh
git clone https://github.com/mackereldace/unixnu-sheng-virtukeyboard.git
cd unixnu-sheng-virtukeyboard
shasum -a 256 -c SHA256SUMS
```

### 只读状态库

已有键盘盖驱动时，在 macOS 13 或更高版本、Swift 5.9 或更高版本的开发环境中运行。状态库只依赖 Foundation 和 IOKit，不需要辅助功能权限，不读取输入内容。

```sh
swift test
swift run unixnu-keyboard-status --once
swift run unixnu-keyboard-status --watch
```

`--once` 输出一条 JSON 后退出。`--watch` 在设备变化时继续输出，按 Control-C 结束。以下是一条示例。

```json
{"cover":"detached","virtualKeyboardRegistered":true,"capsLock":false}
```

普通 Mac 没有 sheng 接口时，`cover` 返回 `unknown`。`virtualKeyboardRegistered` 表示虚拟 HID 是否已注册，不能据此判断屏幕键盘是否可见。Swift 项目可直接引用 [UniXNUKeyboardStatus](docs/Status.md)。

### 只增加键盘盖监测

若板级工程还没有 `kern.unixnu_keyboard_cover` 和对应的热插拔通知，先在模块目录预检。

```sh
python3 integrate.py check --mode cover --board ../UniXNU-sheng
```

该模式只涉及三个板级源文件。按[仅接入物理键盘盖](docs/Integration.md)完成应用与内核重建后，可以接入自己的面板，无需安装本项目的虚拟键盘或发键服务。

### 集成完整系统键盘

准备 Python 3.11+、Git、带 macOS 27 SDK 的 Xcode，以及已经能构建目标系统的 [UniXNU](https://github.com/UniXNU/UniXNU) 和 [UniXNU-sheng](https://github.com/UniXNU/UniXNU-sheng) 工程。[接入文档](docs/Integration.md)列出了已验证的上游提交。以下命令假设三个仓库在同一父目录。

先预检。`check` 在临时目录试应用补丁，保持目标源码不变。

```sh
python3 integrate.py check --core ../UniXNU --board ../UniXNU-sheng
```

确认变更范围后，使用一个尚不存在的备份目录。`apply` 会修改两个目标工程的源码。`verify` 核对接入结果，最后一条运行主机测试与测试载荷回读。

```sh
python3 integrate.py apply --core ../UniXNU --board ../UniXNU-sheng --backup ../keyboard-backup
python3 integrate.py verify --core ../UniXNU --board ../UniXNU-sheng
python3 tools/check.py --core ../UniXNU --board ../UniXNU-sheng
```

首次接入需要按[构建步骤](docs/Integration.md)重建内核和 payload。请将面板与 HID 服务配对构建。接入脚本不会连接设备、写入分区或替你更改启动配置。保留备份可撤销本次源码接入。

```sh
python3 integrate.py rollback --core ../UniXNU --board ../UniXNU-sheng --backup ../keyboard-backup
```

## 源码导航

| 位置 | 内容 |
| --- | --- |
| [Runtime/Status](Runtime/Status) · [Examples](Examples/KeyboardStatus) | 硬件状态、面板收放规则、命令行示例 |
| [Runtime](Runtime) | 78 键面板、触控、焦点监听、配对发键服务 |
| [Integration](Integration) | sheng 虚拟 HID 驱动、键盘盖与运行时构建补丁 |
| [Tests](Tests) · [Runtime/tests](Runtime/tests) | 状态库、模拟驱动、面板与焦点测试 |
| [tools](tools) | 主机回归测试、设备状态核对与源码打包 |

## 反馈与许可

[报告问题](https://github.com/mackereldace/unixnu-sheng-virtukeyboard/issues)时，请附设备型号、系统构建号、两个上游版本以及可复现的操作。设备上可运行 `/bin/sh tools/device-status.sh` 进行核对。请先去掉个人路径、设备标识和输入内容。

本项目为独立的 sheng 适配，保留上游的 [BSD-2-Clause-Patent 许可](LICENSE)与[来源说明](NOTICE)。
