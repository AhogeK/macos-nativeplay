# 冻结取证字段、独立看门狗日志与静态审计

日期：2026-11-30  
背景：第三次专家反馈要求在下一轮冻结现场前补齐槽位归属、pacer 状态、drawable/可见性/cb 状态，以及一份不会被轮转的独立看门狗日志。本文件为新报告，不修改既有报告。未提交 commit；用户仍在线游玩，本轮未重建 app bundle、未轮转日志。

## 1. 静态审计结果

按专家要求先自查两处常见冻结路径，无需等待复现：

- **`preRender` 早退**：`describe` 失败、纹理创建失败、`makeCommandBuffer` 失败、两处 render encoder 失败等全部在 `cb.commit()` 之前 `return nil`；调用方 `startPreRenderLoop` 的 `else` 分支统一 `releaseSlot(slot)`。未发现未归还槽位。
- **`presentReady` 早退**：drawable 尺寸不符、`makeCommandBuffer` 失败、render encoder 失败均先 `releaseSlot` 再 `return false`；`nextDrawable() == nil` 在 VSync 与低延迟两条路径也都先 `releaseSlot`。未发现未归还槽位。
- **槽位归还绑定**：`presentReady` 的槽位归还在 `cb.addCompletedHandler`，不是 `drawable.addPresentedHandler`；因此 `presentedTime == 0` 的帧仍会在 GPU 完成后归还槽位。专家关于 `zero` 的容忍结论成立。
- **pacer 唤醒**：`.hold` 与 `nextDrawable == nil` 的重试都使用 `DispatchQueue.global(qos: .userInteractive).asyncAfter` 重新 signal `presentWake`，不排在常驻串行 present 队列后面。`setLowLatency` 重置 pacer 时，尚无定时器的引用可取消；最多产生一次多余唤醒，不会造成 `ready` 永不被唤醒。未发现漏挂定时器路径。

审计未发现新的槽位泄漏或 pacer 漏唤醒；这不排除尚未观测到的现场路径。

## 2. 新增取证字段

### 2.1 槽位生命周期

- `Sources/FramePlanning/SlotLifecycle.swift`：纯模型，阶段为 `available`、`borrowedByPreRender`、`inFlightPreRenderGPU`、`readyForPresent`、`borrowedByPresent`、`inFlightPresentGPU`，记录阶段变更时刻与 `heldMs(now:)`。
- `Tests/FramePlanningTests/SlotLifecycleTests.swift`：3 个 RED-first 测试。
- `Sources/PS5Stream/ReadyTexturePool.swift`：每槽维护生命周期状态，`borrow` / `giveBack` / `markInFlightPreRender` / `markReadyForPresent` / `markBorrowedByPresent` / `markInFlightPresent` 更新阶段；`diagnostics()` 返回 `phase:heldMs` 字符串。
- `Renderer` 在 ready 入队、两条 present 取帧路径、preRender commit、present commit 处打点。

### 2.2 pacer 状态

- `LowLatencyPacer` 新增只读 `committedAt` 与 `holdActive(now:)`；`Tests/FramePlanningTests/LowLatencyPacerStateTests.swift` 3 个 RED-first 测试。

### 2.3 heartbeat 与独立日志

- heartbeat 新增：`no_drawable`、`slot <phase:heldMs>`、`pacerHold`、`pacerAgeMs`、`cbState/cbError`。原有 `visible` 保留。
- `StallWatchdog` 触发时，除 stdout 与 Stage 0 event 外，追加写入 `~/Library/Logs/PS5Stream-watchdog.log`；只追加，不在启动时清空或轮转，避免现场证据再次丢失。

## 3. 验证

- `swift test` 全量通过（含新增 6 个测试）。
- `swift build` 通过；`git diff --check` 干净。
- 未运行 `Tools/make-app.sh`：用户仍在线游玩，不中断现场，也不轮转日志。
- 未提交 commit；既有报告未修改。

## 4. 请专家判断

1. 当前槽位阶段划分是否足以区分 `borrow()` 阻塞、pre-render GPU 未回调、present GPU 未回调三类冻结？是否需要再把 `presentWake` / `preRenderWake` 的信号计数写入 heartbeat？
2. 250 ms 的看门狗阈值与“各 signal 一次”的恢复动作是否合适？是否需要区分“只留证不恢复”与“强制恢复”两种模式？
3. VSync `10.7 ms`：专家建议暂不移动 `markPresentTaken`，先跑带 `pre_enc/pres_enc` 的真机 60 s。若实测两段均 `< 1 ms`，除了 gate/dispatch 与 `presentedTime` 口径，还有哪些大于 1 ms 的可疑区间？
4. 独立 watchdog 日志路径与追加策略是否满足现场取证要求；是否需要把普通 stall（非 watchdog 触发）也写入该文件？
## 5. 历史报告口径更正（本基线适用）

- `--test-overlay` 是本基线内的诊断入口，不是外部既有能力；旧报告中“未纳入本次范围”的表述已被本基线取代。
- 真机 `total p50/p95 = 3.6/8.1 ms` 与后续 `3.7/9.0 ms` 均高于 3–6 ms 目标；旧报告的“达到目标区间”表述不成立，按“软件路径达标但 p95 略高”处理。
- round 7 中的拔屏/改刷新率步骤是当时的历史取证过程，不是当前操作清单。
- `.omp/report/2026-11-29/source-backbone-bundle.md` 含本机绝对路径且未被索引引用，不纳入 Stage 2 基线提交。
