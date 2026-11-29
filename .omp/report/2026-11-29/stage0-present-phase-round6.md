# Stage 0 round 6：XDR 上复现 21 ms，瓶颈在 WindowServer 合成而非提交

日期：2026-11-29  
基线：`dd7139d` + 未提交的 Stage 0 / 4 MB 缓冲改动  
目标显示器：**内置 XDR 2056×1329@2x（120 Hz，4112×2658 drawable）**  
对照显示器：Mi Monitor 3440×1440@120（1x）

## 1. 结论先行

1. **目标屏（XDR）上复现了用户的 21 ms**：`gpu→pres 21.3 ms`，`total 31.7 ms`。
2. 应用侧没有晚提交：`cb-lag 0.5 ms`、`wake 0.0`、`disp 0.1`、`draw 0.0`、`enc 0.2 ms`。
3. 21 ms 全部发生在 GPU 完成之后、扫描出之前；其中约 `16.7 ms` 是 WindowServer 多等的一整帧，约 `4.6 ms` 是正常的合成/扫描偏移。
4. `maximumDrawableCount = 2` 在 XDR 上只把 `qwait` 从 7.3 ms 降到 1.7 ms，`gpu→pres` 仍是 21.2 ms；**它不能去掉合成器那一帧**。
5. 不同显示器行为不同：Mi 的 `cb-lag 7.2 ms`、`gpu→pres 15.3 ms`；XDR 的 `cb-lag 0.5 ms`、`gpu→pres 21.3 ms`。**当前代码没有按显示器适配提交相位或 drawable 深度**，只有分辨率/刷新率缓存。
6. 09:35 的 `gpu→pres 4.7 ms` 仍无法解释；一个尚未排除的可能是我把 `presentedTime == 0` 的回退时间当成了真实上屏时间。新加的 `zero` 计数会在下一次运行给出答案。

## 2. 这次新增的测量

`Stage0Trace` 每帧记录：

| 字段 | 含义 |
|---|---|
| `cb-lag` | `CACurrentMediaTime() − CADisplayLink.timestamp`，主线程回调相对本帧 vsync 的延迟 |
| `wake` | `CADisplayLink` 回调 → 渲染队列开始请求 drawable |
| `disp` | 回调 → `renderFrame` 开始 |
| `draw` | `nextDrawable()` 耗时 |
| `enc` | `renderStartedAt → cb.commit()` |
| `c→pres` | `cb.commit() → presentedTime` |
| `lead` | `presentedTime − displayLink.targetTimestamp` |
| `gpu→pres` | `gpuEndTime → presentedTime` |
| `total` | `decodedAt → presentedTime` |
| `in-gap` | 相邻两次 `video_cb` 到达间隔 |
| `zero` | `presentedTime == 0` 的回退次数（累计） |

测试窗口 `--test-overlay <screen-index>`：指定屏幕、无边框、置顶、不接收鼠标、不激活应用，避免“焦点显示器”干扰；日志首行确认屏幕与 drawable 尺寸。

## 3. 受控结果

### 3.1 目标屏 XDR，三缓冲（默认）

```bash
build/PS5Stream.app/Contents/MacOS/PS5Stream \
  --file /tmp/ps5-60fps-sample.mov --test-overlay 0 --no-hud --seconds 12
```

```text
render: drawable 4112×2658 (view 2056×1329 @2.0x)
window: test overlay 0 on Built-in Retina Display

in 60, shown 60, skipped 0, no_pend 0
present gap 16.7/16.7
qwait 7.3/7.5  cb-lag 0.5/0.5  wake 0.0/0.0  disp 0.1/0.1
draw 0.0/0.1  enc 0.2/0.4  gpu 2.4/3.1
gpu→pres 21.3/21.5  c→pres 24.2/24.3  lead 16.7/16.7
total 31.7/32.0
```

12 秒内所有列稳定，没有漂移。`gpu→pres = 21.3` 中约 `16.7` 是 120 Hz 的一整帧。

### 3.2 目标屏 XDR，双缓冲

```text
PS5STREAM_DRAWABLES=2
qwait 1.7/1.9  cb-lag 0.5/0.5  draw 0.1/0.1  enc 0.2/0.4
gpu→pres 21.2/21.5  c→pres 24.2/24.3  lead 16.7/16.7
total 26.0/26.3
```

`qwait` 降了 5.6 ms，`total` 从 31.7 降到 26.0，但 `gpu→pres` 没有变化。**合成器那一帧不是 drawable 深度造成的。**

### 3.3 对照屏 Mi Monitor

```text
render: drawable 3440×1440 (view 3440×1440 @1.0x)
window: test overlay 1 on Mi Monitor

cb-lag 7.2/7.3  wake 0.0/0.0  disp 0.0/0.1  draw 0.0/0.1  enc 0.1/0.5
gpu 1.8/2.9  gpu→pres 15.3/23.9  lead 16.7/25.0  total 26.1/34.4
```

Mi 的回调晚 7.2 ms，但合成器只多等约 1 帧；XDR 的回调准时，却多等 2 帧。两块屏的 `cb-lag + gpu→pres` 接近（22.5 vs 21.8），说明总等待量相似，只是分布不同。用户实际游玩的是 XDR，应以 XDR 为准。

## 4. 兼容性：当前代码做了什么、没做什么

现在代码只按显示器适配：

- `drawableSize = view 点尺寸 × backingScaleFactor`
- `maximumFramesPerSecond` 缓存
- `CADisplayLink.duration` 作为最小帧间隔

没有适配：

- `cb-lag`（主线程回调相位）
- `presentedTime − targetTimestamp`（合成器实际深度）
- `presentedTime == 0` 的回退
- 不同显示器的 `maximumDrawableCount` / 目标偏移
- 显示器切换时的 pacing 复位

因此同一套常量在 XDR 和 Mi 上必然有不同的 `gpu→pres`。如果要兼容，需要一个按 `CGDirectDisplayID` 持久化的 `PacingProfile`：

```text
struct PacingProfile {
    var callbackLagMs: Double      // 实测 cb-lag
    var compositorDepthFrames: Int // 实测 lead / duration
    var drawableCount: Int         // 2 or 3
    var targetOffsetFrames: Int    // 提交目标相对当前 vsync 的偏移
}
```

在启动/切换显示器后采样 2 秒，选 target offset 与 drawable count，并保存到 UserDefaults。但这只能在 **15–21 ms 之间选更优**；如果 WindowServer 固定多合成一帧，应用侧无法删除它。注意：`lead = 16.7` 也可能是“差一点错过合成截止时间”，早提交可能把 21.3 拉回 4.6；这两种解释目前无法用现有数据区分，见专家同步报告。

## 5. 09:35 的 4.7 ms 与现在的 21 ms

09:35 的日志（同一块 XDR，4112×2580）是：

```text
qwait 10.1  gpu 2.3  gpu→pres 4.7  total 18.0
```

现在（4112×2658）：

```text
qwait 7.3  gpu 2.4  gpu→pres 21.3  total 31.7
```

`gpu→pres` 正好差 `16.7 ms`。两种可能：

1. **真实差异**：09:35 时 WindowServer 走了直通扫描出；10:16 后因为多屏/显示模式/窗口状态退回合成。
2. **测量假象**：09:35 的 `presentedTime` 为 0，代码用回调时刻回退，得到偏小的 4.7 ms。当时 `presTimeZeroFallbacks` 没有打印，无法排除。

这次加上了 `zero` 计数。下一次 XDR 运行如果 `zero 0`，21 ms 是真实合成延迟；如果 `zero > 0`，09:35 的 4.7 需要作废重测。

## 6. 下一步（按优先级）

1. **XDR 上重跑 10 秒，确认 `zero` 计数**；若为 0，21 ms 成立。
2. **XDR 显示模式 A/B**：当前是 2056×1329 缩放模式（drawable 4112×2658），切到原生 1728×1117（drawable 3456×2234）再测；再对比“只保留内置屏”与“三屏同时在线”。这能直接验证 09:35 的直通是否被显示模式/多屏破坏。
3. **真机 PS5 前台 60 秒**：确认 `draw/enc/cb-lag` 与本地一致，`gpu→pres` 是否仍为 21 ms；本地片源只能证明提交路径，不能证明网络/解码。
4. **先做早期提交 A/B**：让帧在解码后、vsync 之前提交，而不是在显示回调之后提交；若 `lead` 从 16.7 变为 0、`gpu→pres` 回到 ~5 ms，则 21 ms 是“差一点错过截止时间”，预渲染方向成立。若 `lead` 仍为 16.7，再做第 2 步的显示模式 A/B；两者都失败才考虑 per-display profile 或 sync-off。

## 7. 代码状态

- `Sources/PS5Stream/Stage0Trace.swift`：`cb-lag / wake / disp / draw / enc / c→pres / lead / in-gap / zero`。
- `Sources/PS5Stream/Renderer.swift`：回调时间戳、drawable 请求/获取、commit、presented 时间接入 Stage 0；`presentedTime == 0` 计数。
- `Sources/PS5Stream/main.swift`：`--test-overlay <screen-index>` 固定屏幕测试窗口。
- `PS5STREAM_DRAWABLES=2|3`：A/B 环境变量；默认 3。
- 已回滚“提交提前一个刷新”的无效改动。
- `swift build -c release`、`swift test --filter FramePlanningTests`、`Tools/make-app.sh` 通过；`git diff --check` 干净。
