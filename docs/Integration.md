# 接入 UniXNU 构建

## 适配范围

已有的 UniXNU 主仓和 UniXNU-sheng 设备仓应能构建 `macos-27.3-26C5035r`，使用 `keyboard=1`、原有 HID 输入链路和 macOS GPU addon。脚本按源码上下文判断能否应用，版本号相同仍需预检。脚本不会拉取上游依赖。参考的本地上游快照如下。

| 仓库 | 预检和隔离测试基线 |
| --- | --- |
| [UniXNU](https://github.com/UniXNU/UniXNU) | `ef97191f9624513d043f72de91f778d8e3f4f3d3` |
| [UniXNU-sheng](https://github.com/UniXNU/UniXNU-sheng) | `82b9ecf61bb4509fd69581cc8e160cc4a2e81272` |

在全新的模块目录执行 [README](../README.md) 中的 `check`、`apply`、`verify`。全量模式接入结果分为三部分。

1. `UniXNU/scripts/tablet-keyboard` 放置 Swift 面板、状态库、焦点监听、配对服务、构建脚本和测试。`scripts/build-boot-runtime.py` 将面板和服务纳入现有 addon 与签名清单。`scripts/unixnu/runtime.py` 让使用现成 addon 的构建也能触发这一阶段。
2. `UniXNU-sheng/package` 接入物理键盘盖发布与移除、只读状态、虚拟键盘驱动及其接口。`scripts/build-gop-legacy-display-27.py` 把驱动加入目标编译、绑定和依赖指纹。固件由原工程准备。
3. `board.toml` 的 `["os_overrides"."macos-27.3-26C5035r"."payload"."runtime"]` 中只增加 `"tablet_keyboard" = true`。如果已经显式关闭该选项、键盘盖或虚拟 HID，预检会提示冲突。接入工具不自行改变这些已有选择。

安装脚本是主机端的源码整合工具。它不会向运行中的 macOS 安装 LaunchAgent 或 LaunchDaemon。遇到已改过的面板文件时，只有和模块完全一致或与受支持的 V36 源码哈希一致才会接入。其他本地改动需要开发者先合并。补丁位于 [Integration/patches](../Integration/patches)。

## 仅接入物理键盘盖

如果已有 `kern.unixnu_keyboard_cover` 与 `ShengKeyboardCover` 热插拔通知，可以直接使用 [Swift 库](Status.md)。缺少该接口的受支持板级仓可先补齐驱动侧。

```sh
python3 integrate.py check --mode cover --board ../UniXNU-sheng
python3 integrate.py apply --mode cover --board ../UniXNU-sheng --backup ../cover-backup
python3 integrate.py verify --mode cover --board ../UniXNU-sheng
```

这只修改 `KeyboardCover.cpp`、`KeyboardProbe.cpp` 和 `BootDiagExport.c`。接收者通过自己的用户态程序链接 Swift 库，内核变更需要重建。此模式不会生成屏幕键盘或加入发键服务。后续升级到完整模式时请为完整接入使用另一个备份目录。

## 构建边界

仅检查 Swift 配对产物时，可以在模块目录执行以下命令。输出目录应为空或不存在。它会编译目标机用的 arm64e 文件，主机无需加载它们。

```sh
python3 Runtime/build.py ./out/pair --pagesize 16384
```

结果含 `bin/UniXNUKeyboardAgent.app`、`bin/unixnu-keyboardd`、两个启动 plist 和 `report.json`。报告记录两个签名标识和 6 个运行时文件的 SHA-256。每次修改面板都要同步重建服务，避免服务仍绑定旧面板签名。不要把这两个文件单独拖入系统或拿其他构建的服务混用。

首次接入驱动要重建内核，不能只重打 payload。下例适用于已有可用的 sheng 配置、匹配的原始镜像、工具链及原 Data 绑定的工程。保留自己项目原本使用的本地参数。

```sh
cd ../UniXNU
./unixnu status --device ../UniXNU-sheng --os macos-27 --json
./unixnu build kernel payload --device ../UniXNU-sheng --os macos-27
```

首次搭建环境按所选版本自带的 `docs/zh/building.md` 和板级仓 README 准备依赖。继续用自己的流程检查、打包和部署。仅用户态变化且已有同一套驱动时，可按项目流程单独重建 `payload`。构建输出的 `runtime/tablet-keyboard.json` 用于核对配对结果。模块不分发设备镜像，也不改变现有启动封装或 Data 初始化选项。

## 权限与设备核对

只读监测不使用辅助功能权限。面板登录后由 Aqua 会话启动。普通应用的跨进程焦点跟随需要用户主动授权。重新构建可能导致系统重新询问。可修改的应用也可以接入 [TextFocus.swift](../Runtime/TextFocus.swift) 主动上报焦点事件。面板不查询文本值。系统发键服务核对面板的配对签名、当前控制台用户和键盘盖状态，按有限键位和修饰键发送报告。

目标设备启动后可在其终端执行以下命令。脚本仅打印有限的状态，未写入结果文件。缺少接口或读取权限时会显示 `unknown` 或 `unavailable`。

```sh
/bin/sh tools/device-status.sh
```

完整版本预期 `panel_build=36.1`，两个任务为 `running`。虚拟 HID 可在面板隐藏时保持注册。先吸附再拆盖，各读一次状态。测试按住 Shift 连点两个字母、切换 Caps Lock、手动展开后点击空白、自动展开后失焦、两端缩放、候选窗层级和锁屏恢复。自适应把手的反色效果要在真实屏幕上检查。

## 回退源码

每个备份记录此次写入前的原文件和写入后摘要。正常回退前会先检查全部相关文件。检测到新编辑时不覆盖。只清理由工具新建且仍为空的目录。备份包含本地源码，建议自行保管，不要连同模块一起分享。

```sh
python3 integrate.py rollback --core ../UniXNU --board ../UniXNU-sheng --backup ../keyboard-backup
```

单独用过 `--mode cover` 时，回退也传相同模式和对应的 `--backup ../cover-backup`。先接入盖子再升级完整模块的情况，按完整模块、盖子的顺序回退。回退只影响源码，已生成的系统产物和运行中的设备保持原样。

## 移植到其他板卡

可复用状态库和面板。需自行对接物理键盘盖的服务类、插拔事件和只读状态，并复核虚拟 HID、LED 与板级构建接口。当前安装器仅测试所列配置，尚未验证其他设备或系统构建。
