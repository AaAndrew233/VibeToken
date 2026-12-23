<p align="center">
  <img src="docs/assets/app-icon.png" width="88" alt="">
</p>
<h1 align="center">VibeToken</h1>
<p align="center"><strong>Track AI coding tokens, estimated costs and remaining quotas from your Mac menu bar.</strong></p>
<p align="center">
  <a href="https://github.com/AaAndrew233/VibeToken/releases/latest"><strong>Download for macOS</strong></a> ·
  <a href="#install">Install</a> ·
  <a href="#data-sources">Data sources</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

![Dark quota dashboard with Codex and Antigravity pools, Colab compute units, Gemini API grants and reset times by agent](docs/screenshots/dashboard.png)

<p align="center"><sub>VibeToken dashboard with fictional accounts and sample usage.</sub></p>

## Install

**macOS 14 or later · Apple silicon · English and Simplified Chinese**

1. Download the `macos-arm64.zip` archive and matching `SHA256SUMS.txt` from [GitHub Releases](https://github.com/AaAndrew233/VibeToken/releases/latest). Check the archive’s SHA-256 digest before unzipping.
2. Drag `VibeToken.app` to Applications and open it. The [v0.1.12 preview](https://github.com/AaAndrew233/VibeToken/releases/tag/v0.1.12) is ad hoc signed and not notarized by Apple. macOS may show a security warning on first launch.
3. Click VibeToken in the menu bar. It discovers supported tools automatically. Local usage tracking needs neither a folder picker nor a relay account.

<details>
<summary><strong>Build from source (optional)</strong></summary>

Use Xcode 16 or the Swift 6 command-line tools. These commands build an ad hoc signed app in a new checkout:

```bash
git clone https://github.com/AaAndrew233/VibeToken.git
cd VibeToken
swift test
./scripts/build-app.sh
open dist/VibeToken.app
```

</details>

## From the menu bar to individual accounts

<table>
  <tr>
    <td width="50%" valign="top"><strong>What did I use today?</strong><br>Compare tokens and estimated costs for today, the last 24 hours, 7 days or 30 days. Expand Usage details to see trends and break down usage by model or tool.</td>
    <td width="50%" valign="top"><strong>How much quota is left?</strong><br>Open a relay card to see balances and reset times for each account. Separate short and weekly windows show which limit you’ll reach first.</td>
  </tr>
  <tr>
    <td valign="top"><img src="docs/screenshots/menu-popover.png" width="100%" alt="Menu bar showing today’s tokens, estimated cost and effective relay balances"></td>
    <td valign="top"><img src="docs/screenshots/accounts.png" width="100%" alt="Five-hour and weekly balances for two Antigravity accounts and an equal-weight Gemini pool estimate"></td>
  </tr>
</table>

Search the quota dashboard by agent or account, or choose **Needs attention** to find restrictions and missing readings. **A stale reading doesn’t mean the account is unavailable.** When a reset time passes, VibeToken waits for a new reading instead of assuming the balance is back at 100%.

Choose live, 5-minute, 30-minute or manual refresh for local usage. Live mode watches file changes and checks again every minute. Settings remembers Dock visibility and launch at login. If macOS requests approval, go to System Settings → General → Login Items.

## Data sources

VibeToken tracks usage across **22 coding tools**. Tools that report usage but no subscription balance still count toward token and cost totals.

<details>
<summary><strong>All 22 usage sources and what VibeToken reads</strong></summary>

| Tool | Usage source |
| --- | --- |
| Codex Desktop / CLI | live and archived sessions, including local profiles |
| Claude Code + Claude Desktop Code/Cowork | project logs, profiles, and Cowork session roots |
| Gemini CLI | current JSONL, legacy JSON, and nested subagent sessions |
| OpenCode | read-only SQLite with legacy JSON fallback |
| GitHub Copilot CLI | exact shutdown model metrics |
| Cursor | official account usage export, refreshed at most every 5 minutes |
| Cline | standalone and VS Code-family task logs with migrated-copy deduplication |
| Roo Code | VS Code-family task logs, including current and legacy indexes |
| Kiro CLI | native session logs; Token totals are explicitly estimated from observed text |
| Grok Build TUI / CLI | exact per-turn usage and per-model splits |
| DimAgent | read-only usage ledger with fork replay deduplication |
| OpenClaw | agent sessions, named profiles, and legacy data roots |
| pi | exact assistant-message usage, including cache reads and writes |
| Qwen Code | Gemini-style usage metadata with exclusive cache and reasoning categories |
| Kimi Code | current agent wires and legacy Kimi session stores |
| MiMoCode | read-only SQLite; imported external sessions are excluded |
| Amp | usage ledger with message-level fallback |
| Droid | exact cumulative totals; time distribution is derived from observed growth |
| Hermes | default and named-profile SQLite stores |
| Trae CLI | trace-level model usage with span deduplication |
| Antigravity | current offline protobuf databases and legacy local language-server fallback |
| ZCode | read-only message usage database |

VibeToken filters duplicate events and replayed records from supported forks and subagents. It does not infer exact counts from ordinary ChatGPT or Claude desktop chats. Kiro CLI lacks native counts, so its text-based estimates are labeled separately.

</details>

### Subscriptions and cloud usage

| Source | What you can check | Setup |
| --- | --- | --- |
| Codex | Local session usage and cost; pool capacity and recovery | Local usage is automatic. Quota comes only from Sub2API. |
| Claude Code | Short and weekly windows per account | Configure the status line below. |
| GitHub Copilot CLI | Quota reported by the session | Reads `assistant.usage` events automatically. |
| Antigravity | Current desktop account or model groups across relay accounts | Run the desktop app or connect Sub2API. Readings stay separate. |
| Google Colab | Compute units, hourly burn, active instances and billing alerts | Configure `colab-use`. |
| Gemini API | Monthly calls, estimated spend, Pro grants, routing and last account used | Configure `gemini-use`. |

<details>
<summary><strong>Set up Claude Code, Antigravity and cloud CLIs</strong></summary>

- **Claude Code**: use this command in `statusLine` with `jq` installed. If you already have a status line, pass the same input to this script and discard its output to keep your existing display. Append a stable alias such as `account-1` or `account-2` for each profile. The script stores only two quota windows and an observation timestamp locally.

  ```sh
  /bin/sh "/Applications/VibeToken.app/Contents/Resources/VibeToken_VibeToken.bundle/claude-quota.sh"
  ```

- **Antigravity desktop**: switching accounts and refreshing replaces the last reading. Use a relay pool to see multiple accounts together. Local readings older than an hour or past their reset time await an update.
- **Cloud cards**: VibeToken checks `PATH` and then `~/.local/bin`. The CLIs handle authentication. A missing command or account leaves the card unconfigured without blocking other sources.
- **Colab**: `colab-use usage-all --json` runs every 8 minutes with a 15-second timeout. An active instance or positive burn rate triggers a warning. If an account fails, only reporting accounts contribute to both balance and baseline.
- **Gemini API**: `gemini-use usage --json` runs on refresh with a 5-second timeout. Calls come from local records; spend is an estimate. Enter `YYYY-MM` for a past month or follow the billing and AI Studio links to check actual spend.

</details>

### Relay pools

Connect your own Sub2API service with an administrator account under **Relay Capacity**. Codex and Antigravity have separate summaries. Open either card to inspect the corresponding accounts. Shadow accounts do not count twice.

**Why does the Antigravity example show 40% remaining?** Studio has 80% and 60% left, so its tighter limit is 60%. Lab has 20% and 70% left, so its limit is 20%. Giving each account equal weight yields `(60% + 20%) ÷ 2 = 40%`. The individual windows average 50% and 65%, but one account’s spare weekly quota cannot cover the other’s shortfall.

<details>
<summary><strong>Account status, weights, exclusions and refresh behavior</strong></summary>

- **Codex** shows available versus eligible accounts. The account sheet opens on available accounts and lists restrictions such as rate limits, cooldowns, disabled accounts and confirmed exhaustion separately. Subscription expiration dates do not determine availability. Pro accounts come first, then earlier recovery times within a plan.
- **Weights**: Plus counts as 1. Confirm a Pro plan and choose an estimated weight of 5, 10 or 20 rather than inferring capacity from price. Each dual-window account contributes its lower balance. Weekly-only Pro accounts stay out of the 5-hour denominator. Restricted accounts retain their weight but contribute zero.
- **Partial Codex readings**: A missing weight or a missing or stale required window excludes only that account from the effective estimate. Each window uses its own valid readings. Partial estimates are labeled; unknown balances do not count as zero. While refreshing or if the relay is unreachable, the card keeps the previous reading and its time for the current connection. A partial refresh does not advance the last successful sync.
- **Skip** keeps an account visible and counted but excludes it from Codex capacity totals, probes, validation and pool recovery estimates. Select a weight and save to include it again. Skipping does not change server scheduling or prevent a separately confirmed credential refresh.
- **Antigravity** shows coverage and earliest reset by model group. Effective capacity requires both windows from the same account. Each window’s average is independent. Restricted accounts with valid readings contribute zero. Missing, stale and durationless readings do not enter the averages. Older servers may show individual model balances only.
- **Refresh**: Codex checks for account changes every 30 seconds and requests fresh quota readings on startup, wake, pool changes and every 30 minutes. Routine Antigravity checks are spaced 5 minutes apart. A manual refresh requests fresh readings. An estimated recovery time does not guarantee a request will succeed.

</details>

## What the cost means

**Estimated cost is the API equivalent of recorded usage, not your subscription bill.** The menu bar shows USD and CNY separately (e.g. `$0.97 · ¥0.21`). Switch currencies in cost trends and breakdowns without changing token totals. There is no exchange-rate lookup or cross-currency addition.

VibeToken prices input, cache reads and writes, output and reasoning separately. Unpriced models still count toward tokens. If pricing is partial or unavailable, the app says so. Refresh applies new prices and aliases to existing records. Missing tiers, routes or token details require reprocessing source records that contain them.

<details>
<summary><strong>Models, context thresholds and limits of the estimate</strong></summary>

As of December 23, 2026, the [main catalog](Sources/VibeToken/Domain/PricingCatalog.swift) includes GPT-6.3 Astra, Claude Opus / Sonnet 5.6, Fable / Mythos, Gemini 4 and earlier models. The [extended catalog](Sources/VibeToken/Domain/AdditionalTextPricing.swift) covers selected Grok, DeepSeek, MiniMax, Kimi, MiMo, Qwen, GLM, Mistral, Amazon Ergo and Meta Muse models and specific provider routes. The main catalog lists the pricing sources for each provider.

- **Models and routes.** OpenClaw prefers a reported response model. VibeToken does not infer a version from `auto`, `opus` or `sonnet`. Opus 5.6 Fast requires an explicit `google-vertex-anthropic` route. Gemini Decision 2 is input-only; records with output or cache usage stay unpriced.
- **Kimi.** API-equivalent K3.2 Flash estimates start on December 21. `moonshotai-cn` and `kimi-code-plan-cn` use CNY; other records use a USD baseline. The catalog also includes K2.6 and K2.7 Code, including Highspeed.
- **Provider prices.** Bailian DeepSeek V4.1 Flash uses peak and off-peak rates for `alibaba-cn` (CNY) and `alibaba` (Singapore international, USD). The undated alias maps to 1214 starting at 10:00 Beijing time on December 22. Hyper GLM-5.4 and DeepSeek 1214 standard and economy estimates start on December 23, the verification date. Venice DeepSeek 1214 Unrestricted switches from half price to standard at 20:00 UTC on December 23.

- **Rate changes.** Overview and trends separate service tiers and apply documented price changes, promotions and redirects by request time. Date-only changes use midnight UTC except for the China routes below. Meta Muse Spark 1.2 and 1.3 Contributor retain historical prices but are unpriced from 16:00 UTC on December 16, 2026. Direct DeepSeek time-of-day rates start at 16:00 UTC on August 16, 2026. The holiday calendar runs through 2027. Potential peak hours outside that calendar stay unpriced.
- **CNY routes.** Estimates start at midnight Beijing time on December 16, 2026 for Bailian `vanchin/deepseek-v4.1-flash-1214` and Volcengine Ark Seed Evolving, Seed / Coze 2.2 Turbo and DeepSeek V4.1 Flash standard and economy. Ark Flash online standard and economy peak hours are 09:00–12:00 and 14:00–18:00 Beijing time, Monday to Friday. Only published Flex and Batch combinations are priced. OpenCode and OpenClaw records with Ark audio details use audio rates; ambiguous audio/cache overlap stays unpriced.
- **Gemini Live.** Only existing Gemini CLI records with adequate detail are priced. `gemini-live-1` separates text, audio and image/video tokens. `gemini-live-duplex-1` uses final audio-only and audio/video seconds plus background thinking usage. No duration is inferred or minimum added beyond reported figures. Incomplete records still contribute known tokens. Upgrades add nullable counters without backfilling old rows or storing media.
- **Context length.** Thresholds apply to each prompt, including cache reads and writes. Long rates start above 100,000 tokens for Haiku 5.5, at 200,000 for Grok 4 models, above 200,000 for Gemini 3.1 Pro Preview, above 272,000 for GPT-6 models and above 512,000 for MiniMax M3.
- **Cache writes.** Each token counts once. When logs report durations, Codex distinguishes 30-minute and 12-hour writes. Claude Code and Kimi K3 models distinguish 5-minute and 1-hour writes. Missing durations use the shorter rate. Refresh cannot separate writes already indexed as ordinary input.
- **Service tiers.** Codex uses the reported `service_tier` first, then the turn or same-model thread setting. Claude’s `speed` is distinct from Priority. Only eligible background requests explicitly marked Standard get 2-hour or 8-hour discounts. Unsupported tiers stay unpriced.
- **Gemini and Antigravity.** Gemini CLI counts visible output, thinking and tool input once each. Antigravity exports prefer the response model. Known reasoning levels do not imply faster service, and Auto alone cannot identify a model.
- **OpenCode Console.** Route-specific prices apply only to matching `opencode` routes. Muse Ember 1.0 uses the long rate above 200,000 input tokens per request. The base DeepSeek V4.1 Flash route uses the promotional rate at verification; no end date was announced.

Scheduled changes take effect automatically. VibeToken does not fetch prices online, so new models still require a catalog update. Where price history is incomplete, estimates use the available rates. They exclude cache storage duration, regional surcharges, free allowances, negotiated discounts, taxes and tool calls. Check your relay provider’s bill for actual charges.

</details>

## Privacy

- **Local storage**: VibeToken opens source logs and databases read-only and keeps the usage index on your Mac. It does not store or upload conversation bodies.
- **Network access**: Cursor uses your existing session to fetch the official usage export at most once every 5 minutes. Sub2API contacts your configured service when connected. The Colab CLI uses the network; the Gemini API card reads local records. Legacy Antigravity data may require its running local language server.
- **Redirects**: In source builds, credentialed Sub2API, Cursor usage and local Antigravity requests reject HTTP redirects. Enter the final Sub2API address directly.
- **Relay sessions**: Sub2API sessions are stored in permission-restricted files, not Keychain. Other processes running as the same macOS user may be able to read them. Automatic monitoring and quota-only refreshes do not request relay account credential rotation. Explicitly confirming a plan and quota update can rotate credentials on the server.

## Contribute

[Report an issue](https://github.com/AaAndrew233/VibeToken/issues) or read the [contributing guide](CONTRIBUTING.md). Include the app version and tool name, and redact account details, server addresses and credentials.

[MIT license](LICENSE)
