<p align="center">
  <img src="docs/assets/app-icon.png" width="88" alt="">
</p>
<h1 align="center">VibeToken</h1>
<p align="center"><strong>在 Mac 菜单栏查看 AI 编程用量、预估费用和剩余额度。</strong></p>
<p align="center">
  <a href="https://github.com/AaAndrew233/VibeToken/releases/latest"><strong>下载 macOS 版</strong></a> ·
  <a href="#安装">安装</a> ·
  <a href="#数据源">数据源</a> ·
  <a href="#隐私">隐私</a> ·
  <a href="CHANGELOG.md">更新日志</a> ·
  <a href="README.md">English</a>
</p>

![深色模式下的额度驾驶舱，显示 Codex 和 Antigravity 中转池、Colab 计算单元、Gemini API 赠金及各 Agent 的重置时间](docs/screenshots/dashboard-zh.png)

<p align="center"><sub>VibeToken 驾驶舱实际界面，使用虚构账号和示例用量。</sub></p>

## 安装

**macOS 14 及以上 · Apple 芯片 · 简体中文 / English**

1. 从 [GitHub Releases](https://github.com/AaAndrew233/VibeToken/releases/latest) 下载 `macos-arm64.zip` 和同版本的 `SHA256SUMS.txt`，核对校验值后解压。
2. 将 `VibeToken.app` 拖入「应用程序」并打开。当前的 [v0.1.12 预览版](https://github.com/AaAndrew233/VibeToken/releases/tag/v0.1.12) 使用本地签名，未经 Apple 公证，首次启动时 macOS 可能显示安全提示。
3. 点击菜单栏中的 VibeToken。应用会自动查找支持的工具，无需选择日志目录，也无需连接中转服务就能查看本地用量。

<details>
<summary><strong>从源码构建（可选）</strong></summary>

需要 Xcode 16 或 Swift 6 命令行工具。以下命令在新目录中构建本地签名的应用：

```bash
git clone https://github.com/AaAndrew233/VibeToken.git
cd VibeToken
swift test
./scripts/build-app.sh
open dist/VibeToken.app
```

</details>

## 从菜单栏到账号明细

<table>
  <tr>
    <td width="50%" valign="top"><strong>菜单栏 · 今天花了多少？</strong><br>切换今天、24 小时、7 天或 30 天，查看 Token 和预估费用。展开「用量明细」可按模型或工具追踪消耗。</td>
    <td width="50%" valign="top"><strong>账号额度 · 还有多少能用？</strong><br>点击中转卡片，查看各账号的剩余比例和重置时间。短期与长期窗口分开显示，方便判断哪一个先限制使用。</td>
  </tr>
  <tr>
    <td valign="top"><img src="docs/screenshots/menu-popover-zh.png" width="100%" alt="菜单栏小窗显示今日用量、预估费用与中转池有效剩余"></td>
    <td valign="top"><img src="docs/screenshots/accounts-zh.png" width="100%" alt="两个 Antigravity 账号的 5 小时与 7 天窗口，以及 Gemini 模型组的等权汇总"></td>
  </tr>
</table>

在「额度驾驶舱」搜索 Agent 或账号，或切到「需关注」查找受限和缺少读数的账号。**待更新不等于不可用**：到了重置时间，应用会等待新读数，不会直接把余额填成 100%。

本地用量可选实时、每 5 分钟、每 30 分钟或手动刷新。实时模式监听文件变化，每分钟补扫一次。右上角的设置可调整程序坞图标和开机自启动；选择会自动保存。若 macOS 要求批准登录项，请在「系统设置 → 通用 → 登录项」中确认。

## 数据源

VibeToken 可以统计 **22 种编程工具**的用量。只有能提供额度数据的来源才会显示余额；仅有用量日志的工具仍计入 Token 和费用。

<details>
<summary><strong>查看全部 22 个用量来源及读取方式</strong></summary>

| 工具 | 读取方式 |
| --- | --- |
| Codex Desktop / CLI | 实时及归档会话，包含本地 profile |
| Claude Code + Claude Desktop Code/Cowork | 项目日志、profile 和 Cowork 会话目录 |
| Gemini CLI | 当前 JSONL、旧版 JSON 和嵌套子 Agent 会话 |
| OpenCode | 只读 SQLite，兼容旧版 JSON |
| GitHub Copilot CLI | 精确读取退出时的模型用量汇总 |
| Cursor | 读取官方账号用量导出，最多每 5 分钟请求一次 |
| Cline | 独立目录及 VS Code 系宿主任务日志，自动去除迁移副本 |
| Roo Code | VS Code 系宿主任务日志，兼容当前及旧版索引 |
| Kiro CLI | 原生会话日志；Token 根据可观察文本明确标记为估算 |
| Grok Build TUI / CLI | 精确读取每轮用量及多模型拆分 |
| DimAgent | 只读用量账本，并去除 fork replay |
| OpenClaw | Agent 会话、命名 profile 及旧版数据目录 |
| pi | 精确读取助手消息用量，包含缓存读取与写入 |
| Qwen Code | Gemini 风格用量字段，拆分缓存与推理 Token |
| Kimi Code | 当前 Agent wire 及旧版 Kimi 会话目录 |
| MiMoCode | 只读 SQLite，并排除外部导入会话 |
| Amp | 优先读取 usage ledger，兼容消息级回退 |
| Droid | 累计总量准确，时间分布按观察到的增量推导 |
| Hermes | 默认及命名 profile 的 SQLite 数据库 |
| Trae CLI | 按 trace 读取模型用量并去除重复 span |
| Antigravity | 当前离线 protobuf 数据库及旧版本机语言服务回退 |
| ZCode | 只读消息用量数据库 |

应用会过滤重复上报和部分分支、子 Agent 重放记录。普通 ChatGPT 或 Claude 桌面对话不会被当作精确用量。Kiro CLI 缺少原生计数，按文本估算并单独标注。

</details>

### 订阅和云端用量

| 来源 | 能看到什么 | 如何接入 |
| --- | --- | --- |
| Codex | 本机会话用量、费用；中转池的余额与恢复时间 | 本地用量自动读取，订阅额度只取自 Sub2API |
| Claude Code | 各账号的短期和每周额度 | 配置下方的状态行脚本 |
| GitHub Copilot CLI | 会话上报的额度 | 自动读取 `assistant.usage` 事件 |
| Antigravity | 桌面当前账号，或中转池的多账号模型组额度 | 运行桌面端，或连接 Sub2API；两者分开显示 |
| Google Colab | 剩余计算单元、每小时用量、活跃实例和计费提醒 | 配置 `colab-use` |
| Gemini API | 本月调用、估算消费、Pro 赠金、路由和最近使用的账号 | 配置 `gemini-use` |

<details>
<summary><strong>Claude Code、Antigravity 与云端 CLI 配置</strong></summary>

- **Claude Code**：把下面的命令用于 `statusLine`，需要 `jq`。如果已有状态行，将同一份输入传给脚本并忽略脚本输出，保留原有显示。多账号可分别在命令末尾加 `account-1`、`account-2` 等固定别名。脚本只在本机保存两个额度窗口和采集时间。

  ```sh
  /bin/sh "/Applications/VibeToken.app/Contents/Resources/VibeToken_VibeToken.bundle/claude-quota.sh"
  ```

- **Antigravity 桌面端**：切换登录后刷新，新读数会替换之前的账号，不能把两次登录当作同时在线。要同时查看多个账号，请使用中转池。超过一小时或已过重置时间的本地订阅读数会标为待更新。
- **云端卡片**：先查找 `PATH`，再检查 `~/.local/bin`。认证由本机 CLI 负责；缺少命令或账号时显示「未配置」，不影响其他来源。
- **Colab**：每 8 分钟运行 `colab-use usage-all --json`，超时 15 秒。活跃实例或消耗速率大于零时提醒。部分账号读取失败时，余额和基准只汇总成功的账号。
- **Gemini API**：刷新时运行 `gemini-use usage --json`，超时 5 秒。调用来自本地记录，消费是估算；可按 `YYYY-MM` 查历史月份，或进入官方账单和 AI Studio 核对实际支出。

</details>

### 中转账号池

在「中转额度」用管理员账号连接自己的 Sub2API 服务。Codex 和 Antigravity 分开汇总，点击卡片可进入对应平台。账号数按实体账号统计，不重复计算影子账号。

**为什么图中 Antigravity 的有效剩余是 40%？** Studio 的两个窗口分别剩 80% 和 60%，先受限的是 60%；Lab 分别剩 20% 和 70%，先受限的是 20%。两个账号等权，得到 `(60% + 20%) ÷ 2 = 40%`。单独看两个窗口的平均值是 50% 和 65%，但一个账号的周额度不能补给另一个账号。

<details>
<summary><strong>账号状态、权重、略过与刷新规则</strong></summary>

- **Codex**：按「当前可用 / 可调度」显示。账号明细默认打开「可用账号」，不可用账号会标明限流、冷却、停用或已确认耗尽等原因。套餐到期日期不参与判断。Pro 优先，同套餐内按恢复时间排序。
- **容量权重**：Plus 为 1，Pro 可确认套餐并选择 5、10 或 20 倍估算权重，不根据月费猜测。双窗口账号取较低余额，仅有周额度的 Pro 不计入 5 小时分母。受限账号保留权重但贡献为零。
- **Codex 部分估算**：账号权重未确认、必要读数缺失或过期时，仅将该账号移出有效剩余的计算，不按零扣减。5 小时和 7 天分别汇总各自的有效读数。卡片会标明部分估算和待更新数量。刷新中或中转连接失败时保留当前连接的上次读数和时间；部分更新不计为整池同步成功。
- **略过**：选「略过」并保存，账号仍在列表和数量中，但不参与 Codex 容量汇总、探测、验真和恢复时间估算。重新选择权重可恢复参与。此操作不改变后台调度，也不排除另行确认的凭证更新。
- **Antigravity**：按模型组分别汇总，标出覆盖账号数和最早重置时间。有效剩余只用两个窗口都有效的账号；各窗口的均值独立计算。受限账号的有效读数按零贡献处理。缺失、过期或时长不明的读数不参与平均。旧服务若只提供逐模型余额，会保留原有读数。
- **刷新**：Codex 每 30 秒检查账号变化，启动、唤醒、账号池变化和每 30 分钟会触发正式额度探测。Antigravity 常规查询间隔为 5 分钟，手动刷新会重新探测。到达预计恢复时间不代表请求一定成功。

</details>

## 如何理解费用

**预估费用是同等用量按 API 价格折算的金额，不是订阅账单。** 美元与人民币分别汇总，菜单栏同时显示两笔金额（例如 `$0.97 · ¥0.21`）。费用趋势与分布可切换币种；不查询汇率，不合并不同币种，切换不影响 Token 总数。

应用会分开核算输入、缓存读写、输出与推理。未匹配价格的模型仍统计 Token，并提示费用覆盖不完整或暂无定价。更新价格或别名后，刷新即可按已有字段重新估算。旧记录缺失的档位、线路和 Token 明细不能靠刷新补回，需从包含这些信息的原始记录重新采集。

<details>
<summary><strong>模型、上下文分档和估算边界</strong></summary>

截至 2026 年 12 月 23 日，[主价格表](Sources/VibeToken/Domain/PricingCatalog.swift)收录了 GPT-6.3 Astra、Claude Opus / Sonnet 5.6、Fable / Mythos、Gemini 4 等模型。[扩展价格表](Sources/VibeToken/Domain/AdditionalTextPricing.swift)覆盖部分 Grok、DeepSeek、MiniMax、Kimi、MiMo、Qwen、GLM、Mistral、Amazon Ergo、Meta Muse 模型及指定线路。各厂商的价格来源列在主表中。

- **模型与线路。** OpenClaw 优先采用明确返回的模型，不根据 `auto`、`opus` 或 `sonnet` 猜版本。Opus 5.6 的 Fast 价仅用于明确标记 `google-vertex-anthropic` 的记录。Gemini Decision 2 只计输入；混有输出或缓存用量时暂不估价。
- **Kimi。** K3.2 Flash 从 12 月 21 日起估算 API 等价费用，`moonshotai-cn` 和 `kimi-code-plan-cn` 以人民币计，其余按美元基准估算。另支持 K2.6、K2.7 Code 及其 Highspeed 版。
- **独立线路。** 百炼 DeepSeek V4.1 Flash 区分 `alibaba-cn`（人民币）和 `alibaba`（新加坡国际版，美元），按请求时间计算峰谷价。不带日期的别名从北京时间 12 月 22 日 10:00 起匹配 1214。Hyper 的 GLM-5.4 和 DeepSeek 1214 标准版、经济版从 12 月 23 日核价日起估算。Venice 的 DeepSeek 1214 Unrestricted 于 12 月 23 日 20:00 UTC 结束半价。

- **调价前后分开算。** 总览和趋势按请求发生时间应用已收录的调价、优惠和模型重定向规则，分开统计不同计费档位。除下列国内线路外，只公布日期时按 UTC 零点估算。Meta Muse Spark 1.2 / 1.3 的 Contributor 线路自 2026 年 12 月 16 日 16:00 UTC 起停止计价，保留此前价格。DeepSeek 直连分时价从 2026 年 8 月 16 日 16:00 UTC 起生效，节假日表覆盖到 2027 年底；无法确认是否为节假日的高峰时段不报价。
- **人民币线路。** 从 2026 年 12 月 16 日北京时间零点起估算百炼万擎 `vanchin/deepseek-v4.1-flash-1214`，以及火山方舟 Seed Evolving、Seed / Coze 2.2 Turbo、DeepSeek V4.1 Flash 标准和经济版。方舟 Flash 在线标准与经济版在北京时间周一至周五 09:00–12:00、14:00–18:00 按峰值计价。仅支持有报价的低优和批量组合。OpenCode、OpenClaw 记录包含音频明细时单独计算方舟音频；音频与缓存重叠不明时不报价。
- **Gemini Live。** 仅使用 Gemini CLI 本地记录里已有的明细。`gemini-live-1` 按文本、音频和图像/视频 Token 分计；`gemini-live-duplex-1` 使用最终上报的纯音频秒数、音视频秒数和后台推理用量。不从会话总时长推断，也不另加日志未反映的最低时长费。缺少必要明细时只统计可识别的 Token。升级只增加可空计数列，不回填旧记录，不保存媒体内容。
- **长上下文按单次请求判断。** 输入包括缓存读写。Haiku 5.5 超过 100,000、Grok 4 系列达到 200,000、Gemini 3.1 Pro Preview 超过 200,000、GPT-6 系列超过 272,000、MiniMax M3 超过 512,000 Token 时进入长上下文档。
- **缓存写入不重复计数。** 有时长明细时，Codex 区分 30 分钟和 12 小时，Claude Code 和 Kimi K3 系列区分 5 分钟和 1 小时。缺失时长时按短时估算。旧索引中已经并入普通输入的写入量无法通过刷新拆分。
- **只匹配已知档位。** Codex 优先使用本次请求上报的 `service_tier`，没有时才参考本轮或同模型的线程设置。Claude 的 `speed` 与 Priority 分开识别。仅符合条件且明确为 Standard 的后台请求应用 2 小时或 8 小时折扣。没有对应报价的档位不套用标准价。
- **Gemini 与 Antigravity。** Gemini CLI 的可见输出、思考和工具输入分别计入一次。Antigravity 导出记录优先使用实际响应模型；已确认的推理强度别名不等于加速档位，单凭 Auto 不推测上游模型。
- **OpenCode Console。** 仅明确标记为 `opencode` 的对应线路使用专属价。Muse Ember 1.0 单次输入超过 200,000 Token 时按长上下文计费。DeepSeek V4.1 Flash 普通线路使用核价时的促销价，截止日期未公布。

内置规则到期自动切换，不联网拉取新价格。新模型仍需更新价格表。历史价格不完整时按收录价估算；不含缓存存储时长、区域加价、免费额度、个别折扣、税费和工具调用费。中转服务的实际扣费以服务商账单为准。

</details>

## 隐私

- **保存在本机**：以只读方式访问工具的用量文件和数据库。用量索引保存在本机，不保存或上传对话正文。
- **需要联网的场景**：Cursor 使用现有登录态获取官方用量导出，最多每 5 分钟请求一次。连接 Sub2API 后会访问你配置的服务。Colab CLI 需要联网；Gemini API 卡片从本机记账记录读取。旧版 Antigravity 可能依赖正在运行的本机语言服务。
- **重定向**：当前源码构建的版本会拒绝 Sub2API、Cursor 用量导出和本机 Antigravity 的凭据请求发生 HTTP 跳转。请直接填写 Sub2API 的最终服务地址。
- **中转登录**：Sub2API 会话保存在受权限限制的本地文件中，不使用系统钥匙串。同一系统用户下的其他进程仍可能读取这些文件。自动监控和「仅刷新额度」不会主动轮换中转账号凭证；只有明确确认「更新套餐与额度」后才会请求服务端刷新凭证。

## 参与项目

欢迎[反馈问题](https://github.com/AaAndrew233/VibeToken/issues)或阅读[贡献指南](CONTRIBUTING.md)。反馈时请注明应用版本和工具名称，并遮挡账号、服务地址及凭据。

[MIT 许可证](LICENSE)
