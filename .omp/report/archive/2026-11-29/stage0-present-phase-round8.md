# Stage 0 round 8：HUD 显示 Direct，21 ms 是 vsync 调度，不是合成

日期：2026-11-29  
环境：三屏在线；内置 XDR 2056×1329 缩放模式，120 Hz；原生全屏 2056×1290；drawable 4112×2580；本地 1080p60 HEVC 片段，15 秒。  
代码：`dd7139d` + 未提交 Stage 0 / 4 MB 缓冲 / 诊断开关。

## 1. 结论先行

1. **Metal Performance HUD 对两条路径都显示 `Direct`**：`CADisplayLink` 和 `CAMetalDisplayLink`、4112×2580、三屏、缩放模式。21 ms 不能再归因于 `Composited`。
2. **`zero` 改成每秒增量后，31–33 帧集中在全屏过渡**：第一秒 `30`，第二秒 `3`，之后恒为 `0`。专家关于“全屏动画前 0.5 秒”的判断成立；09:35 的 `4.7 ms` 不能再用 `presentedTime == 0` 回退解释（但旧代码的 `at` 口径仍可能不同）。
3. **`CAMetalDisplayLink(preferredFrameLatency = 1.0)` 没有改善**：120 Hz range 仍 `gpu→pres 21.1`、`lead 16.6`；60 Hz range 直接掉到 30 fps、`present gap 33.3`，不可用。
4. **`displaySyncEnabled = false` 移除了 21 ms**：`gpu→pres 0.2`、`c→pres 3.1`、`lead -4.2`、`total 16.7`、60 fps、`present gap 16.6`。代价是撕裂。
5. 剩下的 `total 16.7` 里 **`qwait 13.3` 是最大项**；解码即提交/readyTexture 环可以把它压到约 0，目标 `total 3–6 ms`。

## 2. HUD 原始信息

`MTL_HUD_ENABLED=1`，截图在原生全屏、120 Hz、三屏、缩放模式：

```text
M2 Max                          macOS 27.2
4112X2580                       Direct
Metal: 539.90MB       App: 507.33MB
Game Mode                       On
FPS                             59.26
GPU                             2.44ms
Frame Interval                  16.87ms
```

两条路径（CADisplayLink、CAMetalDisplayLink）截图都显示 `Direct`；HUD 没有 Present Delay 行。

## 3. 受控结果

### 3.1 CADisplayLink，120 Hz，三屏，缩放

```text
gpu→pres 20.8/21.4   c→pres 23.8/24.2   lead 16.6/16.7
qwait 6.7   cb-lag 0.5   draw 0.0/0.1   enc 0.3   gpu 2.5
total 30.8   present gap 16.7/25.0
zero 第一秒 30，第二秒 3，之后 0
```

### 3.2 CAMetalDisplayLink，120 Hz range，preferredFrameLatency 1.0

```text
gpu→pres 21.1/21.5   c→pres 24.2/24.6   lead 16.6/16.6
qwait 7.8（前两秒 28）   draw 0.0   enc 0.3   gpu 2.5
total 32.4（前两秒 53）   present gap 16.7
zero 0
```

`preferredFrameLatency = 1.0` 没有把 `lead` 从 16.6 降下来。

### 3.3 CAMetalDisplayLink，60 Hz range，preferredFrameLatency 1.0

```text
shown 30 fps   skipped 28–31   present gap 33.3
gpu→pres 21.6   lead 8.3   total 61.9   qwait 37.5
zero 0
```

这条路径只有 30 fps，不能作为产品模式。

### 3.4 displaySyncEnabled = false，CADisplayLink，120 Hz

```text
gpu→pres 0.2/0.5   c→pres 3.1/3.3   lead -4.2/-3.6
qwait 13.3   enc 0.3   gpu 2.4   total 16.7/21.1
present gap 16.6/17.4   shown 60 fps   zero 0
```

21 ms 的 present 段消失，画面出现撕裂；`qwait` 变成新的最大项。

## 4. 解释

- **Direct + 21 ms 同时成立**：HUD 的 `Direct` 只说明 layer 直接扫描出，不说明提交帧一定落在最近的目标上。21 ms 是“提交后等 vsync 目标”的时间，不是 WindowServer 合成。
- **sync-off 证明 present 段可以 0.2 ms**：一旦不等 vsync，`gpu→pres` 从 21 ms 变成 0.2 ms。所以 21 ms 是节拍等待，不是 GPU/编码/合成。
- **`CAMetalDisplayLink` 的 target 仍是 2 拍 ahead**：`preferredFrameLatency = 1.0` 没有改变 `lead 16.6`；60 Hz range 还掉到 30 fps。C 方向可以放弃。
- **`zero` 是过渡帧**：第一秒 30 + 第二秒 3，之后 0；与原生全屏动画时长吻合。09:35 的 4.7 需要用旧代码的 `at` 口径复核，不能再简单归为回退。
- **剩余瓶颈是 `qwait 13.3`**：帧在解码后等显示拍；sync-off 下不需要等拍，解码即提交可以把这部分压掉。

## 5. 下一步建议

1. **停止显示路径实验**：HUD 已证明 Direct；原生 1728×1117 只作为可选确认，不再作为主线。
2. **产品决策**：默认 vsync（21 ms、无撕裂）vs 默认关闭的“低延迟（允许撕裂）”开关。sync-off 实测 `total 16.7`，已经比 21 ms 低；如果用户接受撕裂，这是当前唯一能稳定移除 21 ms 的开关。
3. **Stage 2（真正的应用侧优化）**：
   - 在 sync-off 模式下，`submit`/`enqueue` 解码完成即尝试渲染，gate 仍按 60 Hz 节拍；
   - 或 readyTexture 环 + 解码即预渲染，显示拍只做最终 scale/present；
   - 目标：`qwait 13.3 → 0–4 ms`，`total 3–6 ms`；
   - 默认 vsync 模式保持不变，先不动默认体验。
4. **真机 PS5 60 秒**：在 sync-off + early commit 落地后，用真机确认 `total` 与撕裂观感；本地片段只证明提交路径。

## 6. 代码状态

- `zero` 改为每秒增量（`lastFallbackReported`）。
- `PS5STREAM_METAL_LINK=1` + `PS5STREAM_FRAME_LATENCY=1|2` + `PS5STREAM_LINK_HZ=60|120`：CAMetalDisplayLink 诊断路径。
- `PS5STREAM_SYNC_OFF=1`：`displaySyncEnabled = false` 诊断开关。
- `--screen builtin` 原生全屏；`--test-overlay` 固定屏幕但非全屏，不用于本次结论。
- `swift build -c release` / `Tools/make-app.sh` / `swift test --filter FramePlanningTests` 通过；`git diff --check` 干净。
