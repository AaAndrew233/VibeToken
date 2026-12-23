# Changelog

## [Unreleased]

## [0.1.12] - 2026-12-23

### Added

- Price Claude Opus and Sonnet 5.6, input-only Gemini Decision 2, Kimi K3.2 Flash, Kimi K2.6 / K2.7 Code and selected GLM vision models. Keep unsupported tiers unpriced.
- Separate Bailian, Hyper and Venice rates from upstream DeepSeek and GLM rates. Apply peak hours and the Venice promotion cutoff by request time.

### Fixed

- Preserve known provider IDs for route-specific USD and CNY estimates. Prefer the reported response model in OpenClaw when available.
- Count Kimi cache writes separately from ordinary input and distinguish 5-minute and 1-hour writes where reported. This does not rewrite older usage records.
- Keep valid Gemini Decision 2 input priced in both totals and trends when a conflicting record appears in the same time range.

### Security

- Reject redirects on authenticated Sub2API, Cursor usage and legacy Antigravity requests. Use the final relay address directly.
- Strip local build paths from macOS releases and check tracked files and built apps for sensitive data in CI.

## [0.1.11] - 2026-12-17

### Added

- Track USD and CNY independently in the menu bar, overview, trends and breakdowns. No exchange-rate requests or conversion.
- Add selected Bailian and Volcengine Ark rates, including supported Flex/Batch, audio and peak-hour pricing. End Meta Muse Contributor pricing at retirement while preserving historical estimates.
- Estimate Gemini Live 1 by modality and Live Duplex 1 by reported seconds and thinking tokens when local records are complete. The local index adds optional counters without rewriting existing usage.
- Expanded the bundled text pricing catalog with selected Grok, DeepSeek, MiniMax, Kimi, MiMo, Qwen, GLM, Mistral, Amazon Ergo and Meta Muse models, including DeepSeek peak and off-peak pricing.
- Recognize more GPT, Claude, Gemini and Antigravity model identifiers and service tiers. Apply scheduled Gemini Flash and Gemini 4 cache-write price changes without a network request.
- Discover Antigravity relay accounts on macOS and show per-account model-group quotas and resets in the dashboard, menu bar and account sheet. Older Sub2API servers can report per-model balances instead.
- Show equal-account estimates for each Antigravity relay model group’s 5-hour and weekly windows, including coverage and earliest reset, above individual account readings.
- Align the Codex and Antigravity relay summary cards. Antigravity shows the mean of each account’s limiting window per model group and opens its own detail tab.

- Added Google Colab compute-unit and Gemini API Pro-grant cards to the quota dashboard and menu bar. Both support per-account details. Colab alerts on live billing, and Gemini shows monthly local estimates with official billing links.

- Added a native quota dashboard and a scrollable menu bar list for every detected agent. Both show account coverage, per-window balances and reset times. The relay pool has a dedicated tab with account details and existing capacity configuration.
- The Codex quota card shows the Sub2API relay pool in both views and opens its account details. Local Codex sessions continue to supply token and cost statistics.
- Added local Copilot quota event readings and an optional Claude Code status line bridge. Expired local windows display a pending state until a fresh reading arrives.
- Quota discovery now works independently of usage history. Both quota views prioritize sources with readings. Antigravity Desktop supplies model-group limits and reset times through its running local service.

### Changed

- Restyled the Sub2API account quota sheet in the dashboard and menu bar. Plans sit under account names, and each reported window has a balance bar with its reset time below.
- Restyled the menu bar popover, quota dashboard, relay account table and Settings with manhwa-inspired panel borders, clearer numerical hierarchy and a softer night palette.

### Fixed

- Keep Codex relay balances visible when individual accounts are missing readings or weights. Show 5-hour and weekly balances independently, mark partial updates and retain the previous reading and timestamp through a failed refresh.

- Corrected Gemini CLI token totals by counting visible output, thinking and tool input once. Prefer the actual response model over the Antigravity display name and recognize documented model aliases and dated snapshots.
- Separate reported pricing tiers before aggregation, preserve Codex thread defaults across incremental reads and apply eligible background discounts. Distinguish OpenCode Console routes from upstream models and count OpenCode cache writes.
- Split overview and trend estimates by effective price and per-request context length, so crossing a promotion boundary no longer reprices earlier calls at the last rate. Corrected GPT-5.6 Sol and Claude Sonnet 5 historical estimates.
- Read nested Codex usage details and distinguish long-lived cache writes in Codex and Claude Code without adding them to token totals twice. Existing records without duration details keep the short-duration estimate.
- Added missing Claude Opus/Sonnet/Haiku 5.5, Fable/Mythos 5.1 and 5.2, and Gemini 4 Carbon/Argon/Neon/Hydrogen text prices. The overview and trends apply Haiku's 100,000-token threshold to each prompt, including cache reads and writes.
- Restored cost estimates and pricing coverage for recorded `gpt-6.3-astra` usage with official short- and long-context Standard, Fast and Batch rates.
- Persisted Dock and launch-at-login choices in a fixed preferences domain across bundled and development launches, with migration that preserves newer settings. Kept launch-at-login choices when macOS registration fails, restored saved choices on startup without duplicate registration, and displayed pending approval or registration failures in Settings.
- Added GPT-6.2 Astra/Sol and GPT-6.1 Sol/Terra official prices so their collected tokens contribute to cost estimates and pricing coverage.
- Updated GPT-6/GPT-5.6 long-context output rates from the November 26, 2026 official table.
- Added explicit Ultrafast suffix pricing, including GPT-6.2's promotion boundary at March 1, 2027, 00:00 Pacific time. Unsupported processing tiers remain unpriced instead of silently using Standard rates.
- Verified new-model usage from Codex parsing through cost coverage without changing the ingestion format or uploading usage to a third party.

## [0.1.10] - 2026-11-11

### Added

- Added persistent Pro $100 / $200 / $500 plan selections, independent of optional legacy 5x / 10x / 20x estimated weights. Monthly prices are not converted into quota weights.
- Added verified weekly-only Pro quota support, per-window capacity denominators, and configuration access after an incomplete initial refresh. Reported 5-hour limits remain enforced.
- Added a persistent Skip option for any account, including Free and unknown plans. Skipped accounts retain their list entries and counts without blocking totals or verified quota refreshes; summaries show the skipped count, and an entirely skipped pool remains unknown.

### Changed

- Marked manually weighted pool capacity as estimated and suppressed totals when weights or applicable quota data are unknown. API token pricing is unchanged.

### Fixed

- Recognized `prolite`, `pro` / `chatgptpro`, and `promax` consistently as Pro $100 / $200 / $500 in quota display, configuration, sorting, and pool aggregation. Preserved manual plan and weight selections without assigning Plus 1x to an unrecognized plan.
- Stopped showing zero-duration quota windows as "5h 100%". Recognized Pro plans can display verified weekly quotas without manual confirmation; real 5-hour limits and legacy window data remain enforced.
- Separated relay account availability from quota freshness so missing, stale, or expired exhaustion records no longer make otherwise schedulable accounts unavailable. Tabs and account summaries share the same classification.
- Preserved confirmed runtime restrictions and valid exhaustion in either window, with specific labels for paused scheduling, cooldowns, overloads, disabled or errored accounts, and exhausted quotas.
- Removed plan expiration display and decoding because the upstream field can retain an outdated subscription date.
- Continued scanning recently modified Codex sessions even when their date directory is older than the lookback window, so long-running sessions are not omitted from usage totals.
- Required quota-exhaustion records to pass timestamp verification instead of treating cached 100% usage as proof of a successful refresh.
- Made recovery scheduling tests start their countdown at the first quota probe, avoiding initialization-dependent failures on slower CI machines.

## [0.1.9] - 2026-09-24

### Changed

- Added current GPT-6 Sol and GPT-6 Luna pricing across Standard, Flex, Batch, Fast, and long-context tiers.
- Added current GPT-5 Pro family entries and corrected GPT-5.6 Sol, Terra, and Luna long-context output prices.
- Refreshed the bundled OpenAI pricing verification metadata to September 24, 2026.

## [0.1.8] - 2026-09-14

### Fixed

- Added a confirmed manual refresh path that updates Sub2API OAuth credentials and current plan expiration dates before running the existing verified quota refresh.
- Kept startup, wake, polling, and scheduled quota refreshes read-only; partial credential refreshes now report the verified success count instead of publishing a false success.

## [0.1.7] - 2026-09-11

### Fixed

- Kept the Settings window above the menu bar popover and persisted Dock visibility and launch-at-login preferences across app restarts.

## [0.1.6] - 2026-09-05

### Changed

- Added official GPT-6 Astra and current GPT-5.6 pricing, including distinct cache-write rates, short/long context pricing at the 272K input-token boundary, and Standard, Flex, Batch, Fast, and Priority tiers.

## [0.1.5] - 2026-09-04

### Changed

- Reduced background filesystem work in live refresh mode by using file events for immediate updates, extending the fallback scan to 60 seconds, coalescing burst writes, and caching source discovery and watch targets.
- Account quota rows now show the 5-hour and 7-day reset times below their remaining balances regardless of balance or whether a reset timestamp has passed.

## [0.1.4] - 2026-08-24

### Changed

- Removed redundant internal account IDs from named relay account rows while retaining a fallback identifier for unnamed accounts.
- Aligned the relay availability count and plan summary with schedulable accounts, excluding runtime-unavailable accounts without changing quota-capacity weighting.

## [0.1.3] - 2026-08-21

### Changed

- Removed the duplicate Dock and startup controls from the menu bar popover; these options now live only in the dedicated Settings window.
- Kept the menu bar popover visible when opening or using the Settings window.
- Updated English and Simplified Chinese documentation and visual QA records.

## [0.1.2] - 2026-08-20

### Added

- Added a dedicated Settings window for Dock icon visibility and launch at login.
- Added available and unavailable account tabs with counts in the Sub2API capacity view.
- Added plan expiration display, account-specific recovery times, and explicit rate-limited or unavailable labels.

### Changed

- Restored language, time range, refresh mode, and relay capacity controls to their existing menu and relay locations.
- Updated English and Simplified Chinese documentation and visual QA records.

## [0.1.1] - 2026-08-20

### Added

- Account quota lists now prioritize valid Pro accounts, then earlier recovery times within each plan, followed by valid Plus accounts.
- Invalid, stale, unobserved, and unavailable accounts are placed at the bottom of the quota list.
- Account quota rows keep the 5-hour and 7-day values together and show account-specific recovery times only for rate-limited accounts.

### Changed

- The same stable sorting rule is used by the live Sub2API account list and the visual test fixture.
- English and Simplified Chinese documentation now describe quota ordering and recovery-time display behavior.

## [0.1.0] - 2026-08-19

- Initial public preview release.
