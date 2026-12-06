# HDR10 Stage 1 SDR 回归与 HDR→SDR 运行时切换

日期：2026-11-30  
范围：同一构建上验证 HDR10 会话切回 SDR 后的解码色彩、EDR 状态、画面与帧率。测试钩子只用于本次验证，不是产品交互。

## 1. 结论

SDR 回归通过，HDR→SDR 运行时切换通过。切换后 app 保持运行，解码色彩回到 BT.709，EDR 关闭，画面恢复 SDR，60 fps，decode errors 0，lost 0。

需要说明：切换测试中 PS5 旧会话释放较慢，app 在重新连接前会停一会儿。本次约 2 分钟，经历 3 次 `Remote is already in use` 重试；这是 PS5 Remote Play 会话释放，不是渲染卡死。实际产品路径不需要在会话中切换 HDR，因此该停顿不属于产品缺陷。

## 2. HDR 初始段

```text
stream: connecting ... HDR10 requested
decoder: first frame 1920x1080 format 'x420' transfer SMPTE_ST_2084_PQ primaries ITU_R_2020 matrix ITU_R_2020
render: HDR EDR on (PQ/Rec.2020, content max 1000 nits)
native 1080p60 HDR10 · Catmull-Rom
```

- 输出 4112×2580，60 fps，GPU 约 1.2–1.5 ms，queue peak 1。
- 没有 decode errors / lost。

## 3. HDR→SDR 切换

```text
test: reconnecting with SDR
test: ignoring intentional HDR reconnect stop
stream: console busy, retrying in 3 s (1/5)
stream: console busy, retrying in 3 s (2/5)
stream: console busy, retrying in 3 s (3/5)
stream: connected
decoder: format primaries ITU_R_709_2 transfer ITU_R_709_2 matrix ITU_R_709_2
render: HDR EDR off (SDR/sRGB)
native 1080p60 SDR clean · Catmull-Rom
```

- 旧会话停止约 03:49:22，SDR 新会话约 03:51:29 恢复；中间是 PS5 会话占用重试。
- 恢复后 SDR：60 fps，GPU 约 2.0–2.1 ms，latency p50 3–4 ms，queue peak 1。
- HUD 从 `HDR10` 回到 `SDR`；画面亮度/暗部由用户确认正常。
- 没有出现 HDR 色彩空间残留、`wantsExtendedDynamicRangeContent` 残留或 EDR 元数据残留。

## 4. 对专家结论的落地

- `maxLuminance` 继续使用 1000；未改成 4000。
- PQ 域 Catmull-Rom 保持不变，`pfrag` 末尾 `max(c.rgb, 0.0)` 保留。
- HDR 路径继续跳过 `ArtifactCleaner`；SDR 路径仍 `SDR clean`。
- 10-bit video range 公式未改动。
- SDR 回归已补，HDR→SDR 切换已实测。

## 5. 后续

Stage 1 可以封板。下一步进入 MetalFX spatial scaler；反向 SDR→HDR 切换不是产品路径，暂不单独增加测试钩子。
