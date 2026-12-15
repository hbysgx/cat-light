# cat-light

macOS 菜单栏应用，用于控制 MX-01P 蓝牙灯。

![设置界面](docs/screenshot.png)桌面宠物尺寸为 44×44（原尺寸的 50%），只出现在一个桌面空间，可拖动，双击打开「状态灯」设置。关闭设置窗口或隐藏宠物后，灯控仍在后台运行。

「状态灯」→「常驻」可开关「显示桌面宠物」，菜单栏也提供同一个开关。宠物灰色表示灯未连接，蓝色表示已连接、当前没有灯色，例如刚启动关灯后。红、绿、橙对应下表中的 Agent 状态。

灯采用共阳接法，通道写入 `0x00` 点亮，写入 `0x01` 熄灭。

| Agent 状态 | 灯色 | 红色通道 | 绿色通道 |
|---|---|---:|---:|
| 空闲 | 红 | `0x00` | `0x01` |
| 执行中 | 绿 | `0x01` | `0x00` |
| 等待交互 | 橙（红、绿同时亮） | `0x00` | `0x00` |

多个会话同时运行时，等待交互优先于执行中，执行中优先于空闲。

## 架构：灯控模块抽象

状态逻辑（Agent 跟随、亮灯策略、局域网控制）只产生语义指令 `LampCommand`（红/绿通道开关组合），由 `LampModule` 协议的实现翻译成具体硬件命令。当前实现是 `BLEManager`（MX-01P 蓝牙模块），它独占全部模块知识：通道地址 F001/F002、共阳电平语义（0x00 点亮）、红绿通道映射。更换硬件时新写一个 `LampModule` 实现并在 `LampModel` 中替换 `lamp` 即可，其余代码不用动。

在「状态灯 → 亮灯策略」可分别为三个 Agent 状态添加、删除和排序阶段。每个阶段可选择常亮、交替闪烁、间隔 1 秒闪烁、1／2／5／10／30／60 秒闪烁或熄灭，并设置持续分钟数。闪烁从熄灯开始，灭指定秒数后亮 1 秒，循环至阶段结束。交替闪烁每 1 秒在绿灯和红灯之间切换；间隔 1 秒闪烁按绿 1 秒、灭 1 秒、红 1 秒、灭 1 秒循环。默认先 1 秒闪烁 1 分钟，再 60 秒闪烁 10 分钟，累计 11 分钟后熄灯。填 0 可跳过阶段。Agent 状态变化会重新计时，修改策略会按已过时间立即生效。试灯、手动调试和局域网直控可即时控制灯色。

设置窗口右上角的 GitHub 图标可在默认浏览器打开项目仓库。

## 一键安装

支持 macOS 13 或更新版本，安装包同时支持 Apple Silicon 和 Intel。私有仓库需要已登录、有仓库读取权限的 GitHub CLI（`gh`）。

先用 wget 下载脚本，再执行：

```bash
wget -O install.sh https://raw.githubusercontent.com/hbysgx/cat-light/main/install.sh
bash install.sh
```

私有仓库请改用 `gh` 下载脚本后执行：

```bash
gh api -H 'Accept: application/vnd.github.raw+json' repos/hbysgx/cat-light/contents/install.sh > install.sh
bash install.sh
```

脚本从最新 GitHub Release 下载应用并验证 SHA-256，默认安装到 `~/Applications/cat-light.app`。安装过程中会询问是否设置蓝牙设备名称关键字：选择 `y` 后输入关键字，扫描列表只显示名称包含该关键字的设备；输入留空可清除关键字。也可跳过询问，直接通过环境变量指定：`CAT_LIGHT_DEVICE_KEYWORD=关键字 bash install.sh`。

可用 `CAT_LIGHT_VERSION=v1.0.0` 指定版本，或用 `--no-launch` 安装后暂缓启动。

已有安装包和校验文件时，可从该目录直接安装。例如，在项目根目录执行 `CAT_LIGHT_ASSET_DIR=build/release bash install.sh`。

## 源码构建与连接

源码构建需要 Xcode 命令行工具。GitHub Actions 会在推送 `v*` 版本标签时构建通用安装包并发布 GitHub Release。

```bash
./build.sh
open build/cat-light.app
```

在菜单栏点击灯泡图标，选择「设置…」→「状态灯」→「扫描设备」，连接 MX-01P。首次连接如遇到权限弹窗，请允许蓝牙访问。扫描列表最多显示五行，更多设备可滚动查看。无名称的设备会自动隐藏。

「蓝牙权限设置…」会打开 macOS 的「隐私与安全性 → 蓝牙」，可在这里查看并允许 cat-light。如果本机已有可用的 Apple 代码签名证书，可通过 `CAT_LIGHT_SIGN_IDENTITY="证书名称或指纹" ./build.sh` 使用固定身份构建，便于 macOS 在重新构建后识别同一个应用。

识别到两个可写特征后，应用会记住设备。开启「按需连接蓝牙」后，Agent 状态变化、试灯或局域网控灯指令会触发连接。应用优先连接上次使用的设备。设置「设备名称关键字」后，扫描列表只显示名称包含该关键字的设备。上次设备未匹配时，扫描结束只有一台设备匹配才会自动连接。关键字留空时，应用只会按需连接上次使用的设备。

每次连接先向 F001 和 F002 分别写入 `0x01` 关灯。不超过 5 秒的闪烁间隔保留连接。较长的熄灯间隔允许断开，并在下一次亮灯前约 3 秒发起连接，首次配对或灯效结束后，应用完成关灯并等待约 2 秒再断开。空闲时应用不会定时扫描或重连。通过「手动调试」连接的设备会保持连接，调试完成后可点击「断开」。

固定 F002（IO7）接红色、F001（IO8）接绿色，不再提供红绿通道互换设置。点击三种状态可试灯，试灯和手动控制会暂停自动跟随，但跟随状态不保存：每次启动应用时，只要任一 Agent 已配置 Hook 就会自动恢复跟随。原来的单通道、双通道和循环控制仍可在「手动调试」中使用。「登录时启动」由系统登录项管理。

## 接入 Agent

- **Orca 中的 Agent**：应用自动读取本机 Orca 会话状态，使用 Orca 已有的状态通道，包括 Orca 中运行的 Codex 和 Claude。状态在下一次轮询时更新，通常约 1–2 秒。
- **独立运行的 Codex、Claude Code 和 Trae CN**：在「Agent Hooks」选择「配置 Hook」或「全部配置」，然后重开对应 Agent。Codex 如果提示 Hook 待信任，使用 `/hooks` 审核。Trae CN 还需在「设置 → Hooks」打开全局 Hook，并把运行方式改为「本地自动运行」，否则 Hook 命令不会执行或会在沙箱中无法写入会话状态。Trae CN 在工具审批、提问和文档审阅时显示「等待交互」。独立会话的输入请求和审批覆盖取决于客户端触发的 Hook 事件。
- **豆包 PC**：在「Agent Hooks」点击豆包的「生成插件」（「全部配置」也会生成），再点击「显示插件包」，把 `cat-light-doubao.zip` 导入豆包的个人插件并启用，开始新一轮对话。这里只生成本地插件包，不会自动上传到账号，也不能检查豆包是否已启用。Hooks 仅适用于个人插件，不支持 ISV 或商店插件。插件包位于 `~/Library/Application Support/Agent Lamp/cat-light-doubao.zip`，源码位于同目录的 `doubao-plugin/`。插件包内只包含一个 Shell 启动器，实际 Hook 程序位于 `~/Library/Application Support/Agent Lamp/agent-lamp-hook`（由 cat-light 安装）。豆包导入插件时会给包内文件加上隔离标记，macOS 会拦截带隔离标记的 ad-hoc 签名二进制并弹出「Apple 无法验证」提示，但允许运行 Shell 脚本，因此不要把二进制直接放进插件包。接入 `UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop` 四个事件；主 Agent 的 `agent_id` 不会被误当成子 Agent，明确标记为非 `main_agent` 的事件会忽略。等待交互目前只识别已知的输入请求工具，不能保证覆盖豆包审批弹窗。客户端需允许 Hook 写入 `~/Library/Application Support/Agent Lamp`（权限配置中使用绝对路径），不要为此关闭全局沙箱。
- **移除豆包**：本机「删除 Hook」会清理本地条目、ZIP 和会话状态，但不会卸载豆包账号中已经导入的插件；请同时在豆包中停用或删除。更新 Hook 程序后需重新生成并导入插件包。生成的包包含当前构建架构的 macOS 程序，不适用于 Windows；跨 Intel / Apple Silicon 使用时请用 `./build.sh --release` 构建通用版本。
- 「删除 Hook」和「全部移除」只删除 cat-light 写入的条目，并清除对应的本地会话状态。现有的用户配置和 Orca Hook 会保留。默认配置文件为 `~/.codex/hooks.json`、`~/.claude/settings.json` 和 `~/.trae-cn/hooks.json`；豆包配置位于生成的插件根目录内 `com.doubao/hooks/hooks.json`。
- 独立 Agent Hook 只保存会话标识的摘要和运行状态。会话结束时清理对应记录。异常退出留下的状态在八小时后失效。

如果 Trae CN 显示「已配置」但状态不变化：

1. 「已配置」只表示配置条目和本地 Hook 程序存在，不代表事件已成功写入。
2. 查看 `~/Library/Application Support/Trae CN/logs/<本次启动目录>/Modular/agent-hooks.log`，检查 cat-light 命令是否触发，以及 `ExecEnv` 是否仍为 `Sandbox`。沙箱运行时需要允许写入 `~/Library/Application Support/Agent Lamp`（在权限配置中使用绝对路径），或由用户选择 Hook 的「本地自动运行」方式。
3. Trae 主会话也包含 `agent_id`（例如 `solo_agent`），不能沿用 Codex / Claude Code 的子 Agent 过滤规则。更新前的 Hook 程序可能因此静默忽略全部 Trae 事件；重新构建、运行新版应用并再次「全部配置」可更新本地 Hook 程序，不会删除其他工具的 Hook。

回归测试（需要 macOS 和 Swift 编译器；使用临时目录，不修改本机 Agent 配置）：

```bash
python3 tests/test_hooks.py
python3 tests/test_desktop_pet.py
python3 tests/test_lamp_timing.py
```

- 状态源全部不可用时，设置页显示「等待状态来源」。已经开始的亮灯策略会继续计时并在结束后熄灯。

## 局域网 Agent

打开「设置 → 局域网控制」，开启「允许局域网 Agent 控制」，然后点击「一键复制提示词」。提示词包含当前的局域网地址和控制 URL，直接发给 Agent 即可。服务默认关闭，启用后默认使用 TCP 端口 `41765`，可在同一页修改。

接口为 `POST /v1/light/<令牌>`，令牌是六位随机小写英文字母。请求使用 `Content-Type: application/json`，例如，用户说「打开绿灯」时发送 `{"color":"green"}`。令牌错误时，服务返回 HTTP 403 和 `invalid_token`。Agent 无需配置本地授权文件。

提示词预览支持拖选并用 ⌘C 复制片段。

| `color` | 操作 |
| --- | --- |
| `red` | 打开红灯 |
| `green` | 打开绿灯 |
| `orange` | 同时打开红灯和绿灯 |
| `off` | 关闭两盏灯 |
| `auto` | 交回本机控制 |

直接指令会覆盖本机自动状态，直到下一条指令、在应用里交回本机控制、关闭服务或重启应用。更换令牌、端口或本机 IP 后，请重新复制提示词。
