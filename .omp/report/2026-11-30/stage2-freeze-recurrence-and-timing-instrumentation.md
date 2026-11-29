# Stage 2 后续：冻结复现、VSync 幽灵延迟与 HUD 指标修正

日期：2026-11-30  
背景：第二次专家反馈指出 VSync `total 35 ms` 有约 `10.7 ms` 未入账、`pacer_hold` 分组口径错误、`presentedTime == 0` 统计被误读；同时现场报告“上版关 VSync 又冻住”。本文件只记录这些新发现与新改动，先前报告保持不变。未提交 commit。

## 1. 冻结复现与证据缺口

- 用户反馈：上一版低延迟模式（`displaySyncEnabled = false`）再次出现画面冻结。
- 该轮主日志在本地 smoke 前被轮转，现场进程随后退出，无法采样；证据缺口如实记录，不用旧日志推断本次根因。
- 仅存 `/tmp/ps5stream-stall-1795974581.log` 等 01:49 的 stall trace，内容是 `present gap 25–54 ms` 抖动，不构成硬冻结证据，不据此下结论。
- 结论：**本轮冻结根因未定位**。已加入恢复与留证机制（第 5 节）；待现场进程证据补充。

## 2. VSync `10.7 ms` 幽灵延迟

专家的算术核对：

| 模式 | dec→pre | ready_wait | pres_c→pres | 三项和 | total p50 | 未解释 |
|---|---:|---:|---:|---:|---:|---:|
| Low latency | 0.0 | 0.0 | 3.3 | 3.3 | 3.7 | 0.4 ms |
| VSync | 0.0 | 0.1 | 24.2 | 24.3 | 35.0 | **10.7 ms** |

为定位差额，新增两段打点：

- `pre_enc` = `preRenderCommittedAt - preRenderStartedAt`
- `pres_enc` = `presentCommittedAt - presentTaken`

`StagePhaseTiming` 增加对应纯逻辑属性，`Tests/FramePlanningTests/StagePhaseTimingTests.swift` 先 RED 后 GREEN。`Stage0Trace.summary()` 现在输出 `pre_enc ... pres_enc ...`。

本地 overlay 复测（1080p60，VSync）：`pre_enc 0.2/0.6`、`pres_enc 0.1/0.1`、`pres_c→pres 13.3`、`total 13.6 ms`，账能对上；**无法解释真机 35 ms 的 10.7 ms 差额**；带新埋点的真机 60 s VSync 数据待补。

## 3. `pacer_hold` 与 `zero` 口径修正

- 原报告按 `pacer_hold <20` 与 `>=20` 分组是错误阈值。专家指出 60 fps 下每秒 p95 对应第 3 慢帧，应改为 `==0` 与 `>=3`。
- 按 `==0` / `1–2` / `>=3` 在扩展窗口重算，`total p95` 无方向性差异；低延迟 `p95 9 ms` 更可能来自帧到达抖动，而非 pacer 误拦。原精确窗口因日志轮转无法重算；此结论替代旧报告中的 `<20` 分组结论。
- `zero` 是**每秒 fallback 帧数**，不是“出现 fallback 的秒数”。旧报告写的“VSync 62、低延迟 88 个秒窗口”是误读；正确为：VSync 62 帧 / 198 s，低延迟 88 帧 / 416 s。单秒峰值待补测。

## 4. HUD 主指标修正

按专家回复，HUD 不再用 pre-render latency 冒充呈现延迟：

- `Stage0Trace.latencyPair()` 从有效 `totalSamples`（过滤 `presentedTime == 0`）取 p50/p95。
- `HUDMetrics.latencyP50/P95` 改由它填充。
- `HUDView` 标签改为 `Latency (Dec→Screen) P50/P95`；GPU 耗时保留在原来的 detail 行。

## 5. 低延迟 StallWatchdog

- 新增 `Sources/FramePlanning/StallWatchdog.swift` 与 3 个 RED-first 测试（`StallWatchdogTests`）。
- 触发条件：低延迟模式下 `ready > 0` 或 (`pending > 0 && avail == 0`)，且距上次 present 进展超过 250 ms。
- 动作：heartbeat 强制 `presentWake` 和 `preRenderWake` 各 signal 一次；把 `ready/avail/pending/cb c/e` 写入 Stage 0 event 与 stdout，便于下次复现定位。
- 这是**恢复 + 留证机制**，不等同于已找到本轮冻结的根因。

## 6. 验证

- `swift test` 全量通过（含 `StagePhaseTimingTests` 6 项、`StallWatchdogTests` 3 项）。
- `Tools/make-app.sh` 构建 `build/PS5Stream.app` 成功。
- 本地 12 s 低延迟 smoke：60 fps，`total 3.5/7.8 ms`，无 watchdog 触发。
- `git diff --check` 干净；未提交 commit。

## 7. 请专家判断

1. **冻结根因证据**：当前留证字段为 `ready/avail/pending/cb c/e` 与 Stage 0 event。是否需要补充 `presentWake` 计数、`lowLatencyPacer.lastCommitAt`、drawable visibility 或 command buffer status，才能在下一轮现场证据中一次性定位？
2. **VSync `10.7 ms`**：本地 `pres_enc 0.1` 与 `pre_enc 0.2` 无法解释真机差额。专家倾向哪个剩余区间（例如 `presentTaken` 之前的 gate/dispatch，或 `presentedTime` callback 口径）？是否需要把 `markPresentTaken` 移到 `nextDrawable` 之后并单独拆分？
3. **抗撕裂路径**：内置 XDR 上是否建议先做 `displaySyncEnabled = false` + 黑边相位对齐（Scanline Sync）原型，还是优先检查外接屏 Adaptive Sync？现场已反馈当前撕裂“不算明显”，但尚未封板。
4. **`zero` 容忍度**：VSync 62 帧 / 198 s、低延迟 88 帧 / 416 s 的 fallback 是否需要继续追查，还是按统计噪声接受并继续过滤？
