# islet

[English](README.md) | [简体中文](README.zh-CN.md) | [网站](https://tbusos.github.io/islet/)

islet 是原生 macOS App，用来操作另一台 Mac 上的 Claude Code 会话。会话一直在那台 Mac 上跑，下文叫它「主机」。islet 显示会话实时的终端画面，你可以直接往里打字。哪个会话在等你，islet 就提醒你。合上笔记本再打开，会话还在。

现在是早期版本（0.6）。从 [Releases](https://github.com/TbusOS/islet/releases) 页面下载（要 Apple 芯片的 Mac、macOS 26）。可以先看里面的演示会话，也可以直接连自己的 Mac。也能[从源码编译](#从源码编译)。

islet 是独立项目，与 Anthropic 没有关联。它没有得到 Anthropic 的认可或赞助。Claude 和 Claude Code 是 Anthropic, PBC 的商标。

## 长什么样

窗口左边是侧栏，每个会话一张卡片，写着名字、工作目录、模型和状态（在干活、等你批准、做完、停了）。右边是会话真实的终端画面，用 [Ghostty](https://ghostty.org) 的终端引擎画出来，下面是输入框。右边可以分屏，同时看几个会话。

![islet 风格：左边是会话，右边是一个等你批准的会话](screenshots/zh-main-islet.png)

islet 有两种风格。上图是 **islet** 风格，深色玻璃窗口。**macOS 原生**风格用系统的外观，跟着浅色、深色变：

| macOS 原生 · 浅色 | macOS 原生 · 深色 |
|---|---|
| ![macOS 原生风格，浅色](screenshots/zh-main-native-light.png) | ![macOS 原生风格，深色](screenshots/zh-main-native-dark.png) |

在「设置 → 外观」里选风格、浅色或深色、界面字号（小到特大）、终端字号和语言：

![设置的外观页](screenshots/zh-settings-appearance.png)

截图都是内置的演示。没有主机也想先看看：打开 islet，选「先看演示」，窗口里会出现几个编出来的会话。

### 可以一起玩的小人

还没添加主机时，首页是一个小人的地盘。可以戳它、拖它、扔它，点一下它会耍个小把戏，
还可以给它起名字。

![首页：空窗口中间站着小人](screenshots/zh-home.png)

点「和它玩」会打开 Mac 的摄像头，它会学你：歪头、转头、眨眼、看哪边、张嘴、伸舌头、挥手，还有
五根手指的手势。第一次见到的手势它要想一下，学会以后马上就能做出来。想玩多久都行。
不点这个按钮，摄像头不会打开。画面只在你的 Mac 上分析，用的是苹果的
Vision 和 App 自带的三个小模型，不保存，也不发到任何地方。镜头前一分钟没人、离开这一页、或者锁屏时，摄像头会自动关掉。

**教它认你的手：** 它比 13 个手势，你一个一个照着做，大约 40 秒，它就记住你的手长什么样。
然后它自己考自己，只在原来认不准的手势上用学到的东西。它只记手指关节的数字，存在你的 Mac 上，
不存画面。点「忘掉学过的手势」就删掉。

**石头剪刀布：** 点按钮，或者举着拳头等它问你，继续举着就开始。它数「石头、剪刀、布」，
你在第三个字出手。小人在看到你的手之前就已经想好出什么，不会作弊；但它会记住你的习惯，
越来越难赢。再握拳是下一局，挥挥手就不玩了。右键点小人也能开始，不开摄像头也能玩。
把手掌举到镜头前是**击掌**，
把手伸过来是**握手**：它的手会伸出窗口来碰你的手。

![和小人玩石头剪刀布](screenshots/zh-game.png)

## 功能

- **操作另一台 Mac 上的会话**：接上正在跑的 Claude Code 会话。可以看真实画面、打字、批准或拒绝请求。新开会话（⌘N）时可以选目录、模型、effort 和权限模式，也可以接着以前的对话聊。会话可以改名、结束、归档。
- **该你出手时提醒你**：发通知，Dock 图标上显示在等你的会话数。一共五种事件：等你、做完、停了或出错、和主机断开超过 1 分钟、额度到 80% 和 95%。每种事件的横幅和声音分别可以开关。
- **分屏**：向右分（⌘D）、向下分（⇧⌘D），在几格之间切换，也可以把一格放大。
- **命令面板（⌘K）**：跳到某个会话，或者执行某个操作。⌃Tab 回到上一个用过的会话，⌘1 到 ⌘9 跳到对应的卡片。
- **输入不会丢**：每个会话的草稿单独保存。会话正忙或断开时打的字先放进暂存托盘，之后再发。按 ↑ 翻出以前发过的提示词。
- **键盘直通（⇧⌘A）**：所有按键原样发给终端，用于全屏程序和菜单。
- **文件双向传**：图片和文件可以粘贴、拖进来、从文件选择，也可以截图，然后发给会话。它们先传到主机，消息里带上路径，每个最大 8 MB。在画面上按住 ⌘ 点一个路径，或者在 ⌘K 里输入路径，可以从主机取回文件，预览后存到本机。
- **两台 Mac 之间的剪贴板**：把终端里的文字或最后一条回复（⌥⌘C）复制到本机剪贴板。把本机剪贴板推到主机（⇧⌘C），或者把主机的拉回来（⇧⌘V）。自动同步可选，默认关闭；macOS 标为机密或临时的内容一律不同步。
- **用量一眼看到**：Claude Code 报出来的模型、上下文用量、套餐额度，按会话和按主机显示。
- **两种连接方式**：走 SSH，或者经 Tailscale 直连主机上的一个小服务（见下文）。

界面有英文和简体中文两种语言，默认跟随系统。要改的话，打开「设置 → 外观 → 语言」。macOS 自带的菜单项要重开 islet 后才切换。

## 系统要求

**运行 islet 的 Mac**

- macOS 26 或更新（`Package.swift` 里的 `platforms`）。
- 编译需要完整的 Xcode App，带 macOS 26 或更新的 SDK。开发时用的是 Xcode 27.3。只装命令行工具不够。

**主机（会话跑在上面的那台 Mac）**

- macOS。herdr-core 也能跑在 Linux 上，islet 的检查也接受 Linux 主机。但只在 macOS 主机上测过。剪贴板功能要求主机是 macOS。直连方式下，`islet-hostd` 需要 macOS 26 或更新。
- 装好并登录了的 Claude Code。
- [herdr-core](https://github.com/herdrdev/herdr-core)（命令叫 `hc`），负责让终端会话一直跑着。在主机上这样装：

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ```

  islet 默认在 `~/.local/bin/hc` 找它，添加主机时可以改路径。上传文件和剪贴板需要 herdr-core 的 `put_chunks` 和 `machine.exec`。herdr-core 版本太旧时，islet 会提示你跑 `hc update`。

## 连接主机

还没有主机时，islet 让你选 SSH、Tailscale 直连或演示。两种连接方式最后都做同一组检查。查的是：连不连得上主机，herdr-core 在不在，Claude Code 装没装、登没登录。哪一项不过，islet 会告诉你怎么修。

### 走 SSH

1. 在主机上打开「远程登录」（系统设置 → 通用 → 共享）。
2. 在 islet 里选 SSH，填主机的地址、端口和用户名。可以选填一台跳板机。
3. 登录有两种办法。一种是选一个私钥文件。另一种是用一次密码。这时 islet 生成自己的 Ed25519 密钥。公钥会加进主机的 `~/.ssh/authorized_keys`。以后都用这把密钥登录，密码不保存。
4. 第一次连接时，islet 显示主机密钥的指纹，等你确认。以后指纹变了，islet 会停下来再问你。

islet 用自己的 SSH 客户端（SwiftNIO SSH），不读 `~/.ssh/config`。

### 经 Tailscale 直连

两台 Mac 在同一个 [Tailscale](https://tailscale.com) 网络里时可以用这种方式。islet 不带 Tailscale，两台 Mac 都要自己装。

1. 在主机上运行：

   ```sh
   curl -fsSL https://raw.githubusercontent.com/TbusOS/islet/main/scripts/install-hostd.sh | sh
   ```

   [这个脚本](scripts/install-hostd.sh)从本仓库的 Releases 下载 `islet-hostd`，M 芯片和 Intel 用同一个文件。它核对 SHA-256，把程序放到 `~/.local/bin`，马上启动，以后每次登录也自动启动。不需要 `sudo`。最后它打出主机的 Tailscale 地址、端口（47811）和一个 6 位配对码。
2. 在 islet 里选 Tailscale 直连，填地址和端口，再输入配对码。地址可以是 100 开头的地址，也可以是 MagicDNS 名字。

配对码只能用一次，10 分钟内有效，最多输错 5 次。配对成功后 islet 拿到一个长期令牌，以后每次连接都先出示令牌。

- **升级**：再运行一次同一条命令。已配对的设备不用重新配对，正在跑的会话不会中断。
- **换端口**：`… | sh -s -- --port 5000`。以后升级会保留这个端口。
- **Tailscale 关了或换了地址**：服务每 5 秒查一次。地址没了就停止监听，有了再开始。
- **主机重启后**：要有人登录主机的桌面，服务才会启动。如果有人在「系统设置 → 通用 → 登录项与扩展」里关掉了 `islet-hostd`，它就不会启动。
- **卸载**：`~/.local/bin/islet-hostd uninstall`。加上 `--purge` 会连已配对的设备和日志一起删。

`~/.local/bin/islet-hostd` 的命令：

| 命令 | 做什么 |
|---|---|
| `status` | 说明服务在不在跑、听在哪个地址、日志在哪 |
| `pair` | 打出一个新的配对码（旧的作废） |
| `devices` | 列出已配对的设备 |
| `revoke <设备号>` / `revoke all` | 吊销设备，它连着的连接马上断开 |
| `install` / `uninstall` | 打开（或重启）后台服务 / 卸载 |
| `up` | 只在当前终端里跑，什么都不装 |
| `serve --listen <地址:端口>` | 只跑服务，配合你自己写的 launchd 配置使用 |
| `check-listen <地址>` | 只检查这个地址允不允许监听，不真的绑定 |
| `version` | 打出版本号 |

## 从源码编译

```sh
git clone https://github.com/TbusOS/islet.git
cd islet
./scripts/bundle.sh      # 生成 build/Islet.app（开沙盒，临时签名）
open build/Islet.app
```

`bundle.sh` 默认用 `/Applications/Xcode.app`。要用别的 Xcode，就设置 `DEVELOPER_DIR`。第一次编译时 Swift Package Manager 会下载依赖。其中的 GhosttyKit 库是预编译好的。它从 libghostty-spm 的 GitHub Release 下载。

同一个包还能编出两个命令行工具：

```sh
swift build -c release --product islet-hostd   # 直连方式下主机上跑的服务
swift build -c release --product islet-probe
.build/release/islet-probe selftest            # 离线自检，不需要主机
```

`islet-hostd` 的最低系统是 macOS 26，也就是包的部署目标。它的 CPU 架构跟编译它的那台 Mac 一样。主机是 Intel 的 Mac 时，加上 `--arch x86_64`。要装自己编的这一个，就在主机上运行 `.build/release/islet-hostd install`。

## 安全和隐私

**密钥和令牌存在哪**

| 什么 | 存在哪 |
|---|---|
| islet 的 SSH 私钥 | 本机的 macOS 钥匙串，服务名 `<bundle id>.ssh-key` |
| 直连用的令牌 | 本机的 macOS 钥匙串，服务名 `<bundle id>.direct-token` |
| SSH 密码 | 不保存，只用一次，装好 islet 的公钥就丢掉 |
| 主机上的令牌 | 只存 SHA-256 摘要，在 `~/.local/state/islet-hostd/devices.json`（目录权限 700，文件权限 600） |
| 主机列表和设置 | islet 的偏好设置（里面没有密钥和令牌） |

**`islet-hostd` 在哪些地址上监听**

它只肯在 `127.0.0.1`、`::1` 和主机自己的 Tailscale 地址上监听。Tailscale 地址指 Tailscale 网卡上这两段里的地址：

- `100.64.0.0/10`
- `fd7a:115c:a1e0::/48`

`0.0.0.0`、`::` 和局域网地址都会被拒绝，并说明原因。没有有效的令牌或当前的配对码，客户端什么也做不了。

`islet-hostd` 不加 TLS，流量靠 Tailscale 的 WireGuard 加密。所以不要把它的端口暴露到 Tailscale 之外。它的日志里，令牌和配对码都换成了 `…`。

**数据经过哪里**

- islet 只连你添加的主机。它没有自己的服务器，也不发送统计数据。
- 终端输出、你的输入、上传和取回的文件、剪贴板内容，只在本机和主机之间传。走的是 SSH 或 Tailscale。
- 上传的文件存在主机上 herdr-core 的状态目录里：

  ```text
  ~/.local/state/herdr-core/default/files/<会话>/
  ```

  会话用 `hc rm` 删掉时，这些文件一起删掉。islet 开的会话带一条权限规则，让 Claude 读 `files` 目录时不用问你。这条规则是 `--allowedTools 'Read(//<files 目录>/**)'`。
- islet 要显示模型、上下文用量、最近用过的目录和以前的对话。为此它在主机上跑一个只读的小脚本，读 Claude Code 的本地文件，不改它们。
- 剪贴板只在你推送或拉回时传，或者你打开了自动同步时传。
- App 跑在 macOS 的 App 沙盒里，只有发起网络连接和访问你选中的文件这两项权限。

## 许可证

islet 按 [Apache License 2.0](LICENSE) 发布。它用到和打包进去的第三方软件见 [NOTICE](NOTICE) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

herdr-core、Claude Code 和 Tailscale 都不属于 islet。它们是独立的产品，要你自己安装。
