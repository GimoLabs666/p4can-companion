### 修复：灵动岛 / 锁屏实时活动不显示数据

三处问题都会让卡片停在「创建时的那一帧」，看起来就是没有数据：

1. **pending 期间的更新被系统丢弃**（iOS 26 起活动先进入 pending 才上屏）。
   现在 `Activity.request` 后若仍是 pending，会等它转 `.active` 再补推一帧（最多等 3 s）。
2. **进后台那 0.25–1 s 的空档**：以前要等下一次轮询才推，iOS 可能已经把 App 挂起。
   现在 `sceneDidEnterBackground` 立刻用当前快照推一帧，这一帧就是第一眼看到的内容。
3. **挡位取值过窄**：以前只认 `r79` 组的 `gearName`，缺这一组就显示「—」。
   现在会兜底到全字段 `gearName` / `gear`。

另外：

- 实时活动控制器固定 `@MainActor`，并 `@preconcurrency import ActivityKit`（`Activity` 句柄不再跨隔离域）
- Widget：`buses` 为空时显示「等待设备数据…」，不再是整片空白
- 系统 → 维护页的「实时活动状态」一行，仍显示 `显示中 / 等待上屏 / 未创建 + 推送次数 + 距今多久`，可直接用来定位

### 验证记录

在模拟器上用本机 mock 跑通并留了日志证据：

```
[P4LA] requested id=… state=active
[P4LA] updated state=active gear=D buses=3
[P4Widget] island gear=D buses=3 soc=68
```

即：App 推得出去、ActivityKit 收得到、Widget 解得出正确数据。

已知限制：`simctl` 截图不含灵动岛的 SystemAperture 图层，所以「像素级是否好看」仍只能在真机上看。
