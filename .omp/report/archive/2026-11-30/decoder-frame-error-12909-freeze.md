# 低延迟再次冻结：VideoToolbox `-12909` 连续解码失败

日期：2026-11-30  
背景：用户再次报告低延迟模式冻结。现场进程仍在运行，直接 `sample` 并读取 heartbeat/日志；没有轮转日志。本文件为新报告，不修改既有报告。未提交 commit。

## 1. 现场证据

冻结进程 PID 22232（旧构建，低延迟开启）。heartbeat：

```
heartbeat: record age 121.8 s, decode age 121.6 s, emit age 121.6 s,
link ticks 254079, taken 119841, pending 0, ready 0, avail 2,
low yes, visible no, cb c/e/x 239682/119841/0,
present cb/fb 103468/768, throttle/pending 0/0, fail d/t/c/e 0/0/0/0
```

- `pending 0 / ready 0 / avail 2`：不存在 ready 槽或 present 队列卡死；`fail` 全 0。
- `present cb/fb 103468/768`：present 命令缓冲大量完成，`fb` 是 `presentedTime == 0` 的 fallback 计数，不是冻结原因。
- `decode age 121.6 s`：已经约 2 分钟没有新解码帧。
- `visible no`：用户切到终端报告时窗口被遮挡；但解码错误在此之前已开始。

最后一条正常 stats 是 02:43:19：

```
in 60 fps, shown 60 fps, skipped 0 | GPU 2.33 ms | ... total 5.2/19.6 ms
| net 8.4 Mbit/s ... | lost 0, decode errors 0
```

紧接着日志进入连续：

```
decoder: frame error -12909
```

共 8099 条（旧日志未限流）。`-12909` 为 VideoToolbox `kVTVideoDecoderBadDataErr`。`sample` 未见 present/pacer 死锁；这是**解码会话失效**，不是显示队列冻结。

## 2. 根因判断

- `HEVCDecoder` 只在 `kVTInvalidSessionErr` 时清空 session；`-12909` 只打印并返回 false。
- 调用方 `StreamClient.process` 每次失败都 `requestKeyframe()`；但 session 本身已进入持续拒绝状态，后续帧（包括可能的 IDR）仍返回 `-12909`，形成“请求 keyframe → 仍失败”的死循环。
- 没有连续失败后的 session 重建，因此无法从解码器状态损坏中恢复。

## 3. 修复

新增 `Sources/FramePlanning/DecoderRecoveryPolicy.swift` 与 4 个 RED-first 测试：

- 连续失败达到阈值（默认 30 帧）且距上次重建 ≥ 2 s 时，返回“重建 session”。
- 成功解码一帧即清零连续失败计数。
- 冷却时间防止反复重建。

`HEVCDecoder` 接线：

- 成功帧调用 `recordSuccess()`。
- `status != noErr || handler status != noErr` 时累计失败；达到策略阈值后 `rebuildSession()`，并打印 `decoder: rebuilding session after repeated failures`。
- 错误日志限流为最多 1 条/秒，并附带 `(suppressed N)`，避免再次刷出 8000+ 行。
- 外层的 `kVTInvalidSessionErr` 仍立即清空 session。

## 4. 验证与现场

- `swift test` 全量通过（含 4 个新测试）。
- `swift build` 通过；`Tools/make-app.sh` 已生成新的 `build/PS5Stream.app`。
- 旧冻结进程仍在运行；新 bundle 已替换，重新启动 app 即加载修复。
- 未提交 commit；既有报告未修改。

## 5. 请专家判断

1. `-12909` 连续出现且 keyframe 请求无效时，除了重建 `VTDecompressionSession`，是否还需要丢弃当前 parameter set 并等待下一组 VPS/SPS/PPS？当前重建复用已有 parameter set。
2. 是否应把“连续失败时先暂停喂帧直到下一个 IDR”作为独立策略，避免继续把坏帧喂给已损坏的 session？
3. 若新构建仍复现，需要保留首个失败 access unit 的 NAL 类型序列和 parameter set 哈希；这能否在不泄露画面内容的前提下提供足够信息？
