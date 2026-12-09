# 发版

怎么把应用的一个版本发出去，给跑发版、验收构建的人看。不用读代码；每条命令都在仓库根目录
执行。

一次**发版**是 GitHub Releases 页面上的两个 DMG，一个给 Apple silicon（`arm64`），一个给
Intel（`x86_64`），加上已安装的副本会按各自架构读的更新源，也就是 **appcast**。一个**草稿**
Release 只有你看得见：它还没有 tag，Releases 页面显示的还是上一个版本，在你发布之前，谁都不会
被提示更新。

## 一次发版是怎么跑的

| 步骤 | 谁 | 做什么 | 检查什么 |
| --- | --- | --- | --- |
| 1 | 你或者你的 agent | 写 PR 标题，比如 `feat: …` 或 `fix: …` | 你懂这个标题，因为用户会把它当发版说明的一行读；它遵循 Conventional Commits（[CONTRIBUTING](../../.github/CONTRIBUTING.md)），它的类型决定是否发版（[版本号](#版本号)） |
| 2 | 你 | 合并 PR；它的标题变成 `main` 上的 commit | 五个必需的检查都是绿的 |
| 3 | 你 | Actions → **Release** → **Run workflow**，分支选 `main`，`version` 留空 | 或者在终端里：`gh workflow run release.yml` |
| 4 | CI | `prepare` 选版本号和说明并跑 lint 和测试；`build` 矩阵在两台 runner 上并行构建、签名、公证并打包两个架构；`publish` 收集两边，运行 `scripts/release/publish.sh <tag>` 写入 `SHA256SUMS`，并创建一个带两个 DMG、两个 appcast 和两个 dSYM zip 的草稿 | 这次运行是绿的，它的 summary 里有草稿的链接 |
| 5 | 你 | 从草稿的资产里下载两个 DMG 并验收 | 下面的检查单全部通过 |
| 6 | 你 | 点 **Publish release** | tag `vX.Y.Z` 出现，已安装的副本被提示更新 |

本地用 `make release` 把两个架构依次构建到 `dist/`，每个架构都跑 `scripts/release/build.sh <arch>`
和 `scripts/release/appcast.sh <arch>`；它不写 `SHA256SUMS`。

**被拒的草稿**——第 5 步发现了 bug，或者说明你不想这么发——用一个 `fix:` PR 再跑一次就
解决：新的运行会删掉草稿，用同一个版本号重新构建，再留下一个新草稿。草稿没有 tag，所以没有
任何东西挡着它。

如果自上一个版本以来只有 `refactor:`、`chore:`、`docs:`、`ci:` 这类 commit，运行会在 `prepare`
里失败，报 "nothing to release since vX.Y.Z"。这不是出了问题：这些 commit 什么都不发，等
`main` 上有了 `feat`、`fix`、`perf` 或 `revert` 再跑。

## 版本号

下一个版本号来自自上一个版本以来的 Conventional Commit 标题：

| 自上一个版本以来的 commit | 版本 |
| --- | --- |
| 有一个 `feat` | 次版本号：1.4.2 → 1.5.0 |
| 有一个 `fix`、`perf` 或 `revert` | 修订号：1.4.2 → 1.4.3 |
| 1.0 之前的破坏性变更 | 次版本号：0.4.2 → 0.5.0 |
| 只有 `refactor`、`docs`、`chore`、`ci`、`test` … | 什么都不发；运行就此停下 |
| 还没有，第一次发版 | `0.1.0` |

第 3 步的 `version` 输入接受你手写的 `X.Y.Z`，并覆盖那个数字：除非你要发一个特定版本，否则
留空；它必须比上一个高，而且不能是已经存在的 tag。

`CFBundleVersion` 是 `main` 上的 commit 数，Sparkle 比的就是它：它只增不减，所以已安装的
副本总能看见更新的构建。Dependabot 以 `fix(deps)` 提安全更新，它们随下一次发版出去。

Releases 页面就是 changelog：每个 Release 的说明就是它那一节，没有 `CHANGELOG.md` 要编辑。
说明里的标题归在 Breaking Changes、Features、Bug Fixes、Performance、Reverts 和 Refactoring
下面。`refactor` 自己什么都不发，但它的标题会留到下一次发版的说明里，所以草稿会写清哪里的
代码重组过、该重试什么；其他类型不进说明。标题下面，每个 Release 的说明都会写清哪种 Mac 该
下载哪个 DMG。

## 首次发版之前

每个应用做一次。`make status` 会说还差什么：`todo releases` 那行列出缺的步骤，`ok releases`
表示第一次发版可以跑了。

1. **`make github-settings`** 创建 GitHub 环境 `release`，并把它限制到受保护的分支，所以只有
   从 `main` 起的 `build` job 能读到它的 secret；`prepare` 不使用这个环境。现在再跑一次，设置必需
   的检查：**Validate PR title**、**Lint, test, build**、**Lint scripts and workflows**、
   **Release build (arm64)** 和 **Release build (x86_64)**。
2. **`make sparkle-key`** 创建 Sparkle key——签每一次更新的 key，所以已安装的副本只接受来自
   这个应用的更新——放进你的登录钥匙串，并把它的公钥写进 `App/Configs/Info.plist` 的
   `SUPublicEDKey`。提交那个文件。
3. **把私钥那一半导出**到文件。`<bundle id>` 是 `App/Configs/Identity.xcconfig` 里的
   `BUNDLE_ID`；`make sparkle-key` 会带着它把这个命令打印出来：

   ```bash
   ./.build/artifacts/sparkle/Sparkle/bin/generate_keys --account <bundle id> -x sparkle-private-key
   ```

4. **离线备份那个文件**，放进密码管理器或 U 盘，再往下走。交给 GitHub 的那份不算备份：
   secret 写得进去，读不出来，也下载不了。
5. **把它存成 secret**：`release` 环境里的 `SPARKLE_ED_PRIVATE_KEY`，然后删掉文件；key 还在
   你的登录钥匙串和离线备份里：

   ```bash
   gh secret set SPARKLE_ED_PRIVATE_KEY --env release < sparkle-private-key
   rm sparkle-private-key
   ```

6. **换新 Mac 时**恢复备份；千万不要在那上面新建 key，因为新 key 对 Sparkle 来说是另一个
   应用，已安装的副本会拒绝每一次更新。`App/Configs/Info.plist` 里已经有一个这台 Mac 没有
   的 key 时，`make sparkle-key` 会拒绝执行，并指向 `RESTORE`：

   ```bash
   make sparkle-key RESTORE=<file>
   ```

### Ad-hoc 还是 Developer ID

Ad-hoc 构建免费，也是默认路径（`App/Configs/Identity.xcconfig` 中 `TEAM_ID` 为空）：

- `scripts/release/build.sh` 使用 `-` 签名，跳过 Apple 公证/装订（notarize/staple）以及
  `spctl --assess`。
- `Contents/Helpers/` 下的全部可执行文件（`mihomo`、`core-supervisor`、`network-helper` 及其他
  辅助程序）均保持启用 `--options runtime`（不加载任何第三方框架）；而 `Sparkle.framework` 与
  `Mew.app` 使用不带 `--options runtime` 的 ad-hoc `-` 签名，避免在缺少 Team ID 时库验证拒绝
  加载 `Sparkle.framework`。
- 第一次启动时 macOS 会拦截应用，发版说明会指引用户在系统设置 → 隐私与安全性中点击
  **Open Anyway**；使用系统代理或 TUN 模式时，还需在系统设置 → 通用 → 登录项（macOS 14）或
  登录项与扩展（macOS 15+）中批准特权助手。更新之后，部分权限仍可能需要再次确认。

有 Apple Developer Program 会员的话，在 `App/Configs/Identity.xcconfig` 里设置 `TEAM_ID`，
并把以下五个 secret 存进 `release` 环境；构建矩阵会使用 Developer ID（`--options runtime
--timestamp`）逐层签名二进制、助手、框架与外层 `Mew.app`，使用 Developer ID（`--timestamp`）
签名 DMG，通过 `xcrun notarytool` + `xcrun stapler` 对 `Mew.app` 与 DMG 进行公证并装订票据，
最后用 `spctl --assess` 校验 Gatekeeper 放行结果。

| Secret | 装什么 |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | 你的 Developer ID Application 证书和它的私钥，base64 编码的 `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | 导出那个 `.p12` 时用的密码 |
| `NOTARY_API_KEY_P8_BASE64` | 你的 App Store Connect API key，base64 编码的 `.p8` |
| `NOTARY_API_KEY_ID` | 那个 key 的 ID |
| `NOTARY_API_ISSUER_ID` | 你的 App Store Connect issuer ID |

### 由内向外的签名顺序与校验

`scripts/release/build.sh <arch>` 严格按照**由内向外**的顺序签名，绝不对 `codesign` 传入
`--deep`（防止覆盖内层二进制各自独立的 entitlements）：

1. **内层运行时二进制：** `Contents/Helpers/mihomo` 与 `Contents/Helpers/core-supervisor`
   （保留 `App/Configs/Mihomo.entitlements`、显式 identifier 与 `--options runtime`）。
2. **特权助手可执行文件：** `Contents/Helpers/network-helper`（校验存在且可执行；无论 ad-hoc
   还是 Developer ID 构建均启用 `--options runtime`，Developer ID 下附加 `--timestamp`，与
   `App/Configs/NetworkHelper.xcconfig` 一致），随后签 `Contents/Helpers/` 下其余辅助程序。
3. **内嵌框架与嵌套包：** `Contents/Frameworks/Sparkle.framework`（先签 `XPCServices/*.xpc`、
   `Helpers/*`、`*.app`、`Autoupdate`，再签 framework 本体）、`*.dylib`、插件与登录项。
4. **外层应用包：** 最后签名 `Mew.app`（若应用存在非空 entitlements 则一并保留）。

签名完成后（以及挂载 DMG 后通过 `scripts/dev/smoke-test-app.sh`），脚本会校验：

- `Contents/Helpers/network-helper` 存在、可执行并通过 `codesign --verify --strict`
- `Contents/Library/LaunchDaemons/io.github.jojojotarou.mew.network-helper.plist` 存在并通过
  `plutil -lint`
- `Mew.app` 通过 `codesign --verify --deep --strict --verbose=2`（`--deep` 仅用于校验，绝不用于签名）

## 验收草稿

在草稿上做这些，而且要在发布之前：一发布就等于发给所有人了。

1. 在 Releases 页面上从草稿的资产里下载两个 DMG（运行的 summary 里有草稿的链接）。在 Apple
   silicon 上测 `arm64`，在 Rosetta 下测 `x86_64`。说明的末尾有一行下载提示，告诉用户 Apple
   silicon 选 `arm64`、Intel 选 `x86_64`：Apple silicon 上下载 Intel 的 DMG 会在 Rosetta 下跑，
   更慢，而且收到的是 Intel 的更新；`arm64` 在 Intel 上则启动不了。
2. 对每个应用，把它拷到一个干净的地方，`/Applications` 或者一个新文件夹，再启动它。ad-hoc
   构建第一次需要点 **Open Anyway**（系统设置 → 隐私与安全性）。
3. 检查拷贝后应用包的签名与助手文件完整性：
   `codesign --verify --deep --strict --verbose=2 /Applications/Mew.app`、
   `codesign --verify --strict /Applications/Mew.app/Contents/Helpers/network-helper` 以及
   `plutil -lint /Applications/Mew.app/Contents/Library/LaunchDaemons/io.github.jojojotarou.mew.network-helper.plist`。
4. 打开每个应用的 Settings：窗口打开，里面的 **Check for Updates…** 有回应。如测试系统代理或
   TUN 模式，请在系统设置 → 通用 → 登录项（macOS 14）或登录项与扩展（macOS 15+）中批准 Mew 的后台助手。
5. 逐条走一遍发版说明：每处改动都像它说的那样工作，Refactoring 那行碰过的地方也还是照旧
   能用。
6. 把每个应用都退出，再启动一次；没有东西被第二次询问。
7. 点 **Publish release**：它在构建时的那个 commit 上创建 tag `vX.Y.Z`，这个 Release 成为
   最新的一个。

然后按每种架构测更新本身：装上上一个版本，打开它，Settings 里的 **Check for
Updates…** 会提示新版本并原地安装。

## 出问题的时候

| 你看到什么 | 怎么办 |
| --- | --- |
| `build` job 报缺少某个 secret 或 key | 报错会点出缺的是什么；补上它（[首次发版之前](#首次发版之前)） |
| 运行在别的地方失败 | 修掉它点出的问题，然后 **Re-run failed jobs**：外部原因（网络、runner、公证服务）会恢复，重跑会替换草稿 |
| 任意一个 DMG 没过检查单 | 合并一个 `fix:` PR，再跑一次 workflow |
| 发出去的版本是坏的 | 把上一个 Release 标成 **Latest**，然后发一个 `fix:` |

把上一个 Release 标成 **Latest**（编辑那个 Release，然后 **Set as the latest
release**）会让 `releases/latest/download/appcast-arm64.xml` 和
`releases/latest/download/appcast-x86_64.xml` 供上两个 appcast，于是 Sparkle 在修复版出来之前
不再提示这个坏掉的更新。发出去的 tag 永远不动、也不删除：已安装的副本和链接都指着它。

## 给崩溃报告做符号化

每个 Release 按架构各带一个 dSYM zip，`<App>-X.Y.Z-arm64.dSYM.zip` 和
`<App>-X.Y.Z-x86_64.dSYM.zip`；运行还会把它们留成 `dsym-v<version>-arm64` 和
`dsym-v<version>-x86_64`，保留 90 天。崩溃来自哪个包就用哪个 dSYM；崩溃报告里是一堆地址，
dSYM 把地址还原成函数名：

```bash
atos -o <App>.app.dSYM/Contents/Resources/DWARF/<App> -l <load address> <address>
```

`<App>` 是应用的名字，即 `App/Configs/Identity.xcconfig` 里的 `APP_NAME`。开源仓库里这些 dSYM
可以公开；闭源应用的话，把它们从 `scripts/release/publish.sh <tag>` 上传的资产里去掉，改读 artifact。

## Beta 渠道

没接：beta 需要各自的 appcast 渠道，就像 [Sparkle 的
channels](https://sparkle-project.org/documentation/publishing/#channels) 里写的那样，而模板
只发稳定版的源。
