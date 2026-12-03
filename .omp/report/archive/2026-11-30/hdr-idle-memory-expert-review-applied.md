# HDR 内存修复：专家 Review 结论与落地

日期：2026-11-30  
状态：专家已 Review，按建议完成两处收尾；准备按两个 commit 提交（不推送）。

## 1. 专家结论

- 30 分钟 Mi 屏后台 HDR（110,507 帧）footprint 240–252 MB、Swap 9 MB、Compressor 未增长，足以证明稳态渲染管线无持续泄漏。
- 允许先提交本轮修复作为安全底座；XDR 长时间 + 锁屏/息屏/唤醒仍需后续补测。
- `preRenderInFlight` 未归零时释放 ready slot，在当前单 `MTLCommandQueue` + 非 Heap 纹理下安全。
- `presentInFlight` 四条路径已配平，无漏减或重复递减。
- `PS5STREAM_IGNORE_OCCLUSION` 保留，作为 Release 压测开关。
- `MemoryGuard` 的 12 GB + 512 MB 净增 + 1.5 s `_exit(70)` 合理。
- `CVMetalTextureCache` 0.5 s + flush 足够。

## 2. 按专家意见补的两处

### 2.1 occlusion 状态加锁与 WorkItem 复查

`Sources/PS5Stream/Renderer.swift`：

- `viewDidMoveToWindow()`：`viewVisible` 与 `occlusionPaused = false` 在同一把 `lock` 内写入。
- `handleOcclusionChange(_:)`：`viewVisible` / `occlusionPaused` 的写入全部移入 `lock`。
- 1 秒 `DispatchWorkItem` 到期时重新读取：

```swift
let reallyVisible = self.window?.occlusionState.contains(.visible) == true
self.lock.lock()
self.viewVisible = reallyVisible
self.occlusionPaused = !reallyVisible
self.lock.unlock()
self.updatePauseState()
```

避免无遮挡通知的 borderless/overlay 窗口误暂停。

### 2.2 watchdog 增加 top MEM 红线

`.omp/tools/hdr-idle-watchdog.sh`：

- 启动时记录 `WindowServer top MEM` 基线。
- 每 15 秒复用已有 `top` 采样，解析 `PS5Stream` / `WindowServer` 的 `MEM`。
- 新增红线：
  - `PS5Stream top MEM >= 1536 MB`
  - `WindowServer top MEM >= baseline + 2048 MB`
- 原有 RSS/swap/compressor 红线保留；触发仍抓 `vmmap` + heartbeat + top，然后 `kill -9`。
- 已用假 PID 跑过 18 秒，top 解析与基线正常，无 `unbound variable`。

## 3. 验证

- `swift build`：通过
- `swift test --filter FramePlanningTests`：17 tests / 4 suites 通过
- `bash -n .omp/tools/hdr-idle-watchdog.sh`：通过
- 假 PID watchdog 采样：`WindowServer top MEM baseline=...`、`top mem app=0MB ws=...` 正常
- `git diff --check`：通过

## 4. 提交拆分

1. 运行时内存安全、暂停生命周期、HDR 收尾：`Sources/PS5Stream/*`
2. watchdog + 本轮 `.omp/report` 文档

不推送；XDR 长跑验证后再决定 push。
