# UniXNUKeyboardStatus

这是一个只读 Swift Package。状态库只导入 Foundation 和 IOKit，可独立使用，不依赖键盘面板、AX、XPC 发键服务或第三方库。Swift 工具版本从 5.9 起，状态库最低声明 macOS 13。完整系统面板另需 macOS 27 SDK。

## 直接读取

在模块目录执行。`--once` 读一次退出。`--watch` 输出第一条快照，并在设备注册或移除引起状态变更时按行输出 JSON，按 Control-C 结束。若系统拒绝订阅，先给出当前快照，再以状态码 2 退出。

```sh
swift test
swift run unixnu-keyboard-status --once
swift run unixnu-keyboard-status --watch
```

```json
{"cover":"detached","virtualKeyboardRegistered":true,"capsLock":false}
```

以上为格式示例。普通 Mac 上预期的 `cover` 为 `unknown`。

| 字段 | 含义 |
| --- | --- |
| `cover` | `attached` 表示检测到键盘盖，`detached` 表示确认脱离，`unknown` 表示接口缺失、值无效或无法确认。合上盖子或反折与物理拆离分开处理 |
| `virtualKeyboardRegistered` | IOKit 中是否存在 `ShengVirtualKeyboard`。成功查询且无匹配为 `false`，查询失败为 `null`。面板隐藏后仍可为 `true` |
| `capsLock` | 采样时虚拟 HID 的 Caps Lock 灯状态。设备缺失或无法读取返回 `null`，只在设备事件或主动刷新时更新 |

## 作为依赖

在使用方的 `Package.swift` 中添加仓库依赖，并在对应的 target 中引用 `UniXNUKeyboardStatus` 产品。下面展示两个列表各自需要添加的条目。

```swift
// Package.dependencies
.package(url: "https://github.com/mackereldace/unixnu-sheng-virtukeyboard.git", branch: "main")

// Target.dependencies
.product(name: "UniXNUKeyboardStatus", package: "unixnu-sheng-virtukeyboard")
```

本地开发时，若两个工程在同一父目录，可以将上面的仓库依赖替换为下面这行。

```swift
.package(path: "../unixnu-sheng-virtukeyboard")
```

如果使用压缩包并保留 `UniXNU-TabletKeyboard` 这个目录名，请同时将本地依赖路径与 `.product` 的 `package` 参数改成对应名称。要固定某次构建，可将远程依赖的 `branch` 换成 `revision` 并填写完整提交号。

在应用里保留监听实例。回调在主线程执行。`start()` 自动给出初始状态，重复调用不会重复订阅。同步读取可直接使用 `KeyboardStatus.current()`。`stop()` 释放通知端口、迭代器和未执行的复查。

```swift
import UniXNUKeyboardStatus

@MainActor final class TabletState {
    let monitor = KeyboardStatusMonitor()
    private(set) var policy = CoverPolicy()

    func start() {
        monitor.onChange = { [weak self] status in
            guard let self else { return }
            self.policy.setAttached(status.cover.isAttached, autoFocus: true)
            print(status.cover.rawValue, self.policy.display.rawValue)
        }
        if !monitor.start() { print("IOKit 通知不可用，保留显式刷新") }
    }

    func wake() { monitor.refresh() }
    func stop() { monitor.stop() }
}
```

`CoverPolicy` 是进程内的收放规则。`display` 的结果是 `hidden`、`handle` 或 `keyboard`。应用自行传入 `setFocus(.editing, identity: id)`、`setFocus(.inactive, identity: 0)` 和 `setActive(_:)` 等事件。`open()` 启用手动保持，`close()` 结束手动保持。这个值描述当前使用方要显示什么，不会读取其他进程的窗口、文本或输入焦点。

## 如何判定

驱动的 `kern.unixnu_keyboard_cover` 是 32 位只读状态。监测器订阅 `ShengKeyboardCover` 和 `ShengVirtualKeyboard` 的发布、终止事件，排空通知迭代器后重新枚举，避免快速重新吸附时使用旧设备的标识。接口为 0 且已确认物理服务消失才报告拆盖。接口为 1 或接口为 0 且物理服务仍在时，视为在位。标志和服务不一致时，先等 35 毫秒复查，必要时再等 120 毫秒。没有常驻定时轮询。

参见 Apple 的 [IOServiceAddMatchingNotification](https://developer.apple.com/documentation/iokit/1514362-ioserviceaddmatchingnotification) 和 [IOServiceGetMatchingServices](https://developer.apple.com/documentation/iokit/1514494-ioservicegetmatchingservices)。LED 接口 `kern.unixnu_vhid_leds` 的最低位对应 Caps Lock。需要主动刷新时用 `monitor.refresh()` 或 `KeyboardStatus.readCapsLock()`。
