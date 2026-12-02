# EASU + RCAS 发糊修复：显示原生尺寸、锐化强度语义、HDR 阈值

日期：2026-11-30 · 状态：已实现并本地验证，待真机菜单复核

## 1. 结论

用户看到的“整体更糊、菜单文字发软”成立，根因不是 EASU 算法本身，而是接入层的三个问题：

1. **4K 先输出 3840×2160，再被 `copyfrag` 双线性拉到 XDR 的 4112×2313**，1.07× 非整数缩放给全屏加了一层低通。
2. **RCAS 的 shader 参数语义是反的**：原实现 `exp2(-sharpness)`，参数从 0.2 提到 0.7 反而更弱；此前“0.2 几乎没效果”的判断基于错误的方向。
3. **HDR RCAS 从 PQ 0.48 就开始衰减正向锐化**，100–300 nits 的白色 UI 字正好被削掉。

现在改为：

- `2160p` 在 XDR 上直接输出 **4112×2313**，`presentReady` 做 **1:1 nearest**，不再二次缩放；
- 非 1:1 的呈现（如 1440p → XDR）改用已有的 **16-tap Catmull-Rom**，不再用 bilinear；
- RCAS 参数改为 **0.0–1.0 的 strength，数值越大越锐**，默认 **0.70**，设置面板加滑块；
- HDR 正向锐化保护起点从 **PQ 0.48** 提到 **0.65**。

## 2. 锐化强度语义修正

旧 shader：

```metal
lobe = ... * exp2(-clamp(u.sharpness, 0.0, 2.0));
```

这意味着 `sharpness=0.2` 的 lobe 系数是 `0.87`，`0.7` 只有 `0.62`，所以“调大”实际是变软。

新 shader：

```metal
if (u.sharpness <= 0.001) { return float4(base, 1.0); }
float atten = exp2(-2.0 * (1.0 - clamp(u.sharpness, 0.0, 1.0)));
float lobe = ... * atten;
```

- `0.0`：完全关闭 RCAS；
- `0.7`：atten≈0.66，比旧 0.2 的 0.87 更强；
- `1.0`：atten=1.0，最强。

设置面板新增 `Sharpness` 滑块（0–1，默认 0.70，持久化）。`Renderer` 每帧读取当前值写入 `RcasUniforms`，不重建管线。

SDR 探针梯度（同一帧、EASU+RCAS）：

| strength | gradient |
|---:|---:|
| 0.0 | 0.01145 |
| 0.7 | 0.01211 |
| 1.0 | 0.01272 |

## 3. 4K 显示原生尺寸

`TargetResolution.outputSize(for:)`：

- `p2160`：若 drawable 的 16:9 有效区宽度 ≥ 3840，直接返回该有效区；XDR 为 **4112×2313**。
- 否则返回 3840×2160（小屏保持超采样）。
- `p1440`：固定 2560×1440。

`presentReady` 先按 `ready.out` 的宽高比在 drawable 内求 viewport：

- viewport == ready 尺寸：`copyfrag` **nearest**，1:1 像素拷贝；
- 不相等：用 `presentPipeline`（`pfrag`，16-tap Catmull-Rom）缩放，不再双线性。

这样 XDR 的 4K 路径没有第二次重采样；1440p/小屏仍有高质量重采样。

## 4. HDR 阈值

`rcas` shader 的 HDR 正向衰减：

```metal
delta = delta > 0.0
    ? delta * (1.0 - smoothstep(0.65, 0.80, e))
    : delta;
```

PQ 0.65 约 400 nits；菜单白字和普通高光保留锐化，只有强光源开始渐弱。

HDR 探针（`hdr10` 120 帧，4K）：

| strength | max nits | source max | gradient |
|---:|---:|---:|---:|
| 0.7 | 306.3 | 312.0 | 0.01018 |
| 1.0 | 306.3 | 312.0 | 0.01075 |

峰值仍低于源帧 312.0 nits，未出现高光过冲。

## 5. 动态门禁复测

`motion` 120 帧，strength=0.7：

```json
{"n":119,"mean":1.1269,"min":1.0339,"max":1.2313}
```

比旧参数下的 1.19 更低，没有数倍级高频跳变。仍缺少 120 帧左右分屏肉眼复核。

## 6. 本地 Renderer 验证

XDR drawable 4112×2658，低延迟，HDR 合成片：

| 模式 | 输出 | GPU | shown | queue peak | zero |
|---|---|---:|---:|---:|---:|
| Crisp 4K HDR | 4112×2313 | 2.12–3.29 ms | 60 | 1 | 0 |
| Off Catmull | 4112×2658 | 2.23 ms | 60 | 1 | 0 |
| Crisp 1440p SDR | 2560×1440 | 1.97 ms | 60 | 1 | 0 |

Crisp 现在跳过 `ArtifactCleaner`：探针的 EASU+RCAS 数据和 400% 裁切都是在原始 decoded planes 上测的；deband 在 1080p 文本上进 EASU 前会先软化边缘。Off 仍保留 clean-up。

典型日志：

```text
native 1080p60 HDR10 · EASU+RCAS 4K | 1920x1080 -> 4112x2313 | in 60 fps, shown 60 fps | GPU 2.85 ms | queue peak 1 ... zero 0
native 1080p60 SDR clean · Catmull-Rom | 1920x1080 -> 4112x2658 | ... GPU 2.23 ms
native 1080p60 SDR · EASU+RCAS 1440p | 1920x1080 -> 2560x1440 | ... GPU 1.97 ms
```

局限：`FileSource` 仍强制 8-bit `420v`，HDR 本地冒烟是 8-bit PQ，不是 PS5 真机的 `x420` 10-bit；`PS5 原生截图是 SDR 且经过传输压缩，只能做主观参考，不能做像素级 PSNR 基准。

## 7. 验证

```bash
swift build
swift test --filter FramePlanningTests   # 17 tests / 4 suites passed
swift build -c release --product EnhancementProbe
Tools/make-app.sh                        # build 43
```

本地 HDR/SDR/Off/1440p 冒烟均启动成功，无 decode/present fail。

### 7.1 当前显示的额外缩放

截图 HUD 已确认新管线：`EASU+RCAS 4112×2313 S0.70`。但当前系统是 **2056×1329 @2x（backing 4112×2658）**，内置 XDR 面板原生是 **3456×2234**。WindowServer 会把 4112 backing 再缩到 3456 扫描输出，约 **0.84×**；这层缩放发生在 `Renderer` 之外，任何 4K 纹理都会被它低通。

1080p 视频全屏可能走 direct scanout，绕过这层合成缩放，所以“1080p 视频比你清楚”并不等价于渲染器更差。判断渲染器是否清晰，应先把内置屏切到 **1728×1117（原生 3456×2234）**，此时 4K 输出约 3456×1944，present 仍 1:1。

## 8. 待确认

1. PS5 真机同一菜单页 `Off` ↔ `Crisp`，白字、手柄图标、棕榈树轮廓是否比 Off 更紧实；HUD 应显示 `Low latency · EASU+RCAS 4112×2313 S0.70`。
2. 4K GPU 在本机约 2.7–3.3 ms；真机 10-bit `x420` 下若超过 3.0 ms，优先把 Target 降 1440p 或把 Sharpness 降到 0.6。
3. 4K 目标在 XDR 上占用 2×4112×2313 + 1×4112×2313 RGBA16F，约 228 MB，比 3840 目标高约 15%；长跑内存仍需观察。
