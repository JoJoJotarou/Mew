# 架构

代码为什么这样拆。要遵守的规则写在
[Sources/AGENTS.md](../../Sources/AGENTS.md) 和 [App/AGENTS.md](../../App/AGENTS.md) 里；
这一页给的是理由。

## 应用是怎么构建出来的

```mermaid
flowchart LR
    pkg["Package.swift、Sources/<br/>所有代码、string catalog"] --> xb
    shell["App/：Xcode 工程、<br/>@main、资源、AppIcon.icon"] --> xb
    cfg["App/Configs/<br/>xcconfig、Info.plist"] --> xb
    xb["xcodebuild<br/>编译、内嵌 Sparkle、签名"] --> app[".app"] --> smoke["scripts/dev/smoke-test-app.sh"]
    pkg --> st["swift test<br/>单元测试和渲染测试，几秒"]
```

| 为什么 | 因为 |
| --- | --- |
| 所有代码在一个 Swift 包里 | `swift test` 不用构建应用就能构建它，所以测试循环只要几秒；Xcode 以外的编辑器也看得懂 |
| 一个很薄的 Xcode 工程 | 只有 Xcode 会签名、内嵌框架、编译图标；设置放在 `App/Configs/*.xcconfig` 里，不在工程里 |
| `scripts/dev/build-debug-app.sh` | 加上版本号和 commit 数；debug 用机器原生架构的 `APPCAST_ARCH` 设 SUFeedURL，`scripts/release/build.sh <arch>` 用对应的 `APPCAST_ARCH` 构建一个架构，`scripts/release/appcast.sh <arch>` 写出它的更新源；`make release` 为两个架构都跑这两个脚本，产物放进 `dist/` |

## 分层

| 层 | 装什么 | 依赖谁 |
| --- | --- | --- |
| Feature | 用户干活的一块区域：各个画面和它们的 model | 领域 Core、Platform、DesignSystem |
| Domain Core | 进程外东西的协议、值类型、纯逻辑、mock | 别的 Core、kit |
| Domain Live | 一个 Core 的协议的真实实现 | 它自己的 Core、别的 Core、kit；永远不用别的 Live |
| Platform | 任何 Mac 应用都有的领域：更新、开机启动、通知 | 不依赖应用里的任何东西 |
| DesignSystem | 间距、圆角、字体、颜色、共享组件；不认识任何领域 | 不依赖应用里的任何东西 |
| Kit | 一个 C 或私有接口的封装，完全不认识这个应用 | 不依赖应用里的任何东西 |
| AppRoot | 根 model 和各个 scene | feature、Core |
| MainApp | 在 Xcode target 里：构建 Live 并交给 AppRoot | AppRoot、Live |

```mermaid
flowchart TB
    MainApp["MainApp（Xcode target）"] --> AppRoot
    MainApp --> Live["Domain Live、PlatformLive"]
    AppRoot --> Feature
    AppRoot --> Core["Domain Core、Platform"]
    Feature --> Core
    Feature --> DS["DesignSystem"]
    Live --> Core
    Live --> Kit
```

## 一条规则把它们串起来

live 实现只由 `MainApp` 构建，feature 看到的是协议。所以测试和 Preview 都跑在 mock 上，在别处
import 一个 Live target 会让 `make test` 失败。

## 这段代码放哪？

```mermaid
flowchart TD
    start["新代码"] --> see{"用户看得见吗？"}
    see -->|"看得见：应用的外观，<br/>不认识任何领域"| ds["DesignSystem"]
    see -->|"看得见：一个画面或它的部件"| feature["那个区域的 feature"]
    see -->|"看不见"| outside{"要碰到进程外面吗？<br/>系统、文件、网络、时钟"}
    outside -->|"要"| anyApp{"任何 Mac 应用都需要吗？"}
    anyApp -->|"需要：更新、通知"| platform["Platform"]
    anyApp -->|"不需要"| domain["它所属的领域"]
    platform --> split["协议和 mock 放 Core，<br/>实现放 Live"]
    domain --> split
    outside -->|"不要"| users{"谁用它？"}
    users -->|"一个 feature"| beside["那个 feature 里的普通类型"]
    users -->|"多个 feature，<br/>或者没有画面"| core["某个领域 Core 里的<br/>普通类型或 model"]
```

## Mew 的模块

Mew 把捆绑的代理内核 mihomo 当作独立进程来跑：它不动用户的订阅，在订阅之上再加自己的一层
设置，并通过一个 root helper 接管这台 Mac 的流量。下面每个 target 都在第一个需要它的里程碑
里才建出来，绝不提前建个空壳。

| 领域 | Core 装什么 | Live 装什么 |
| --- | --- | --- |
| `Mihomo` | 内核 API 的值类型；`MihomoClient` 和各个 stream 协议；`CoreSession`，面板和主窗口共享的实时状态；纯逻辑：节点排序、延迟色调、流量刻度、出口位置 | 内核控制器的 HTTP 和 WebSocket 客户端；出口探测 |
| `Profiles` | 订阅记录；Mew 自己的一层：端口、自定义路由、分应用规则、TUN 默认值；用 Yams 拼出运行时配置的 composer | 订阅下载（只走 HTTPS，有大小上限）；订阅的 store |
| `Runtime` | `CoreController`：启动、加载、读回、重载；接管逻辑：系统代理 journal、TUN 方案；当前问题列表 | 为用户跑的内核进程；helper 的客户端、它的注册和系统代理的回读 |
| `Helper` | 与 root helper 共享的 XPC 协议；参数检查；代码身份；文件布局 | 没有：root 那一侧是 `NetworkHelper` 可执行 target |

```mermaid
flowchart LR
    MainApp --> AppRoot
    MainApp --> MihomoLive & ProfilesLive & RuntimeLive & PlatformLive
    AppRoot --> MenuBarFeature & MainWindowFeature & SettingsFeature
    AppRoot & SettingsFeature --> KeyboardShortcuts
    MenuBarFeature & MainWindowFeature & SettingsFeature --> Runtime & Profiles & DesignSystem
    MenuBarFeature & MainWindowFeature --> Mihomo
    MenuBarFeature & SettingsFeature --> Platform
    Runtime --> Mihomo & Profiles
    Profiles --> Yams
    MihomoLive --> Mihomo
    ProfilesLive --> Profiles
    RuntimeLive --> Runtime & Mihomo & Helper
    PlatformLive --> Platform & Sparkle
    NetworkHelper --> Helper
```

| 为什么 | 因为 |
| --- | --- |
| 四个领域，按「什么一起变」来分 | 跟内核说话、订阅和配置、跑起来并接管、root 那一侧；一个画面或一个接口一个 target 会把接线乘上好几倍（见「暂不做」） |
| `CoreSession` 放在 `Mihomo`，不放在某个 feature 里 | 面板和主窗口显示的是同一份实时状态；`AppModel` 持有唯一的那个实例，由它负责落每一次更新，连接也只 diff 一次 |
| Yams 只出现在 `Profiles`，唯一带第三方包的 Core | 只有 composer 读 YAML，而它是纯逻辑，不构建应用就能测；root helper 从不解析 YAML，所以以 root 跑的那部分代码保持很小 |
| KeyboardShortcuts 只出现在 `SettingsFeature` 与 `AppRoot` | 全局快捷键没有领域逻辑：`SettingsFeature` 定义快捷键名与录制框，`AppRoot` 监听按键事件开关菜单栏面板 |
| `Helper` 没有 Live | 它的另一侧是 root helper，一个只依赖 `Helper` 的可执行 target |
| 内核控制器走本地 HTTP 加一个随机密钥 | 内核在 unix socket 控制器上会跳过密钥，而 `URLSession` 连不了 unix socket |
| 订阅放在主窗口，不放在设置里 | 它们是用户的内容，状态一直在变（用量、到期、更新失败）；设置放的是配一次就不再动的偏好 |

## 应用的外观

| 东西 | 放在哪 | 为什么 |
| --- | --- | --- |
| 应用自己定的间距、圆角、字体、颜色 | `DesignSystem` | 每个画面读到的是同一批值 |
| 共享组件（`StatusBadge`、`Sparkline`） | `DesignSystem`，不认识任何领域 | feature 把自己的类型映射到它们上面，所以领域一变它们不用重写 |
| 颜色 | 代码里：每个颜色一个 `NSColor(name:dynamicProvider:)` | `swift test` 拷贝 asset catalog 但不编译它，所以渲染图会画错 |
| 强调色 | 应用 asset catalog 里的 `AccentColor`，默认留空 | 只有用户的强调色是多色时系统才用它；`.tint` 会盖掉用户的选择 |
| 系统字体、间距、`Form` | 不做 token | 抄一份只会和 macOS 渐行渐远 |

## 暂不做

| 想法 | 为什么等 |
| --- | --- |
| 每个画面或接口一个 target | 每个都要多一个 Core、一个 Live 和它们在 `MainApp` 里的接线，内核 API 一改就要动其中好几个 |
| 依赖注入容器 | 组装就是 `MainApp` 里的一个函数 |
| 拆成多个 Swift 包 | 版本和资源要在它们之间对齐；等到某个包构建太慢时才值得 |
| 还没有小组件就先建小组件 target | 一个空的 target 要构建、要签名 |
| 给纯逻辑加协议 | 纯函数直接测 |
| 给每个系统值一个 token | macOS 控件本来就有自己的字体和间距 |
