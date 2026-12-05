// 前大灯爆闪 · 0x249 SCCM_highBeamStalkStatus
//
// 集成位置（P4-CAN Universal v3.29.3）：
//   1) vehicle_logic.h：在 sendStalkFrameCanB() 之前声明
//        static volatile bool headlightStrobeActiveFlag = false;
//      并在 sendStalkFrameCanB()/sendStalkFrameCanA() 开头加
//        if (headlightStrobeActiveFlag) return;
//   2) vehicle_logic.h：在 sendStalkFrameCanA() 之后 #include "headlight_strobe.h"
//   3) can_runtime.h：blinkATxTick() 之后调用 headlightStrobeTick();
//   4) web_api.h：注册 /api/headlight-strobe/{config,stats,trigger,stop}
//
// 0x249 位定义（opendbc tesla_model3_party.dbc）：
//   SCCM_highBeamStalkStatus : start bit 12, 2 bits
//   0 = IDLE, 1 = PULL（闪一下）, 2 = PUSH（远光常开）, 3 = SNA
//   位于 byte1 的 bit5:4；byte1 低半字节是 rolling counter，byte2 低半字节是转向。
//
// 设计约束：
// - 只使用已捕获的真实 0x249 模板，不凭空造帧；
// - 爆闪期间独占 0x249：其它注入（转向灯/ALC/一shot）被 sendStalkFrame* 的
//   headlightStrobeActiveFlag 守卫挡住，物理拨杆仍由整车正常工作；
// - 结束/中断时发送触发前的高灯状态（preHighBeam），再释放 0x249。

#pragma once
#include <stdint.h>
#include "headlight_strobe_gesture_pure.h"

enum HeadlightStrobeStateCode : uint8_t {
  HS_STATE_IDLE = 0,
  HS_STATE_ACTIVE = 1,
  HS_STATE_COMPLETE = 2,
  HS_STATE_STOPPED = 3,
  HS_STATE_BLOCKED = 4,
};

enum HeadlightStrobeTriggerSource : uint8_t {
  HS_TRIGGER_APP = 0,
  HS_TRIGGER_S3XY = 1,
  HS_TRIGGER_HOLD = 2,      // 物理拨杆按住（Web 开关控制）
  HS_TRIGGER_GESTURE = 3,   // 连按远光灯 3 下（无拨杆车型的主要触发方式）
};

enum HeadlightStrobeBeam : uint8_t {
  HS_BEAM_IDLE = 0,
  HS_BEAM_PULL = 1,
  HS_BEAM_PUSH = 2,
};

struct HeadlightStrobeConfig {
  uint16_t count;       // 1..30，一次 on/off 算一次（COUNT 模式）
  uint16_t intervalMs;  // 50..1000，每次 on/off 之间的半周期
  uint8_t trigger;      // 0=APP/网页, 1=S3XY
  uint16_t durationMs;  // 0=按 count 计算；>0 表示固定总时长（100..30000），优先级高于 count
  uint8_t stopMode;     // 0=到时自动停, 1=只能手动停（持续频闪）, 2=到时或手动都可
  uint16_t maxRunMs;    // 安全上限 500..60000，任何模式到点强制停
  uint8_t holdEnabled;  // 1 = 按住远光拨杆持续爆闪（Web 开关）
  uint16_t holdDelayMs; // 按住多久才开始爆闪（0..10000，默认 2500）
};

struct HeadlightStrobeState {
  bool active;
  uint16_t count;
  uint16_t intervalMs;
  uint8_t trigger;
  uint32_t startedAtMs;
  uint32_t lastToggleMs;
  uint32_t epochAtStart;
  uint16_t flashesDone;
  bool onPhase;
  uint8_t preHighBeam;
  uint8_t state;
  const char *blockReason;
  uint32_t txOk;
  uint32_t txFail;
  uint8_t restoreBeam;  // 结束时恢复到哪个高灯状态
  uint32_t totalMs;     // 本次运行的总时长（按模式算出来的）
  uint32_t durationMs;  // 本次生效的 durationMs
  uint8_t stopMode;     // 本次生效的 stopMode
};

// ── 远光灯按键手势：连按 3 下开始 / 再按一下退出 ───────────────────
// 输入是车自己报的 0x3F5 高灯状态边沿，所以拨杆和无拨杆车型通用。
#define HS_GESTURE_PRESSES      3u
#define HS_GESTURE_WINDOW_MS 2500u
#define HS_GESTURE_EDGE_GUARD_MS 120u
#define HS_GESTURE_HOLD_STOP_MS  600u   // 非 IDLE 持续这么久 = 司机按住，退出爆闪

static HsGestureStatePure hsGesture = {0, 0, 0};
static uint8_t hsGesturePrevState = 0xFF;   // 上一次 0x3F5 高灯状态，0xFF = 未知
static volatile uint8_t hsGesturePresses = 0;
static volatile uint32_t hsGestureStarts = 0;
static volatile uint32_t hsGestureStops = 0;
static volatile uint8_t hsGestureLastState = 0xFF;
static volatile uint32_t hsGestureHoldSinceMs = 0;

static HeadlightStrobeConfig headlightStrobeConfig = {10, 100, HS_TRIGGER_APP, 0, 0, 30000, 0, 2500};

static HeadlightStrobeState headlightStrobeState = {
    false, 10, 100, HS_TRIGGER_APP, 0, 0, 0, 0, false, HS_BEAM_IDLE,
    HS_STATE_IDLE, "", 0, 0, HS_BEAM_IDLE, 0, 0, 0};

static portMUX_TYPE headlightStrobeMux = portMUX_INITIALIZER_UNLOCKED;

static inline uint16_t headlightStrobeClampCount(int value) {
  if (value < 1) return 1;
  if (value > 30) return 30;
  return (uint16_t)value;
}

static inline uint16_t headlightStrobeClampInterval(int value) {
  if (value < 50) return 50;
  if (value > 1000) return 1000;
  return (uint16_t)value;
}

static inline uint16_t headlightStrobeClampDuration(int value) {
  if (value <= 0) return 0;
  if (value < 100) return 100;
  if (value > 30000) return 30000;
  return (uint16_t)value;
}

static inline uint16_t headlightStrobeClampMaxRun(int value) {
  if (value < 500) return 500;
  if (value > 60000) return 60000;
  return (uint16_t)value;
}

static inline uint16_t headlightStrobeClampHoldDelay(int value) {
  if (value <= 0) return 0;
  if (value > 10000) return 10000;
  return (uint16_t)value;
}

static inline uint8_t headlightStrobeClampStopMode(int value) {
  if (value < 0 || value > 2) return 0;
  return (uint8_t)value;
}

static inline bool headlightStrobeIsActive() {
  return headlightStrobeState.active;
}

static inline void headlightStrobeSetBlocked(const char *reason) {
  portENTER_CRITICAL(&headlightStrobeMux);
  // 运行中不清 active：以前这里会把正在跑的爆闪直接掐掉，
  // 表现就是「按住起爆瞬间被自己判成 ALREADY_ACTIVE 并停止」。
  if (!headlightStrobeState.active) {
    headlightStrobeState.state = HS_STATE_BLOCKED;
    headlightStrobeState.blockReason = reason ? reason : "";
  }
  portEXIT_CRITICAL(&headlightStrobeMux);
}

// ── 模板：有真帧用真帧，无拨杆车型用合成基帧 ─────────────────────
// 无拨杆车型（Highland 3 / 新 Y 等）没有 SCCM 拨杆，总线上可能一帧 0x249 都没有，
// 旧实现因此直接拦成 STALKLESS_UNSUPPORTED，远光爆闪用不了。
// 这里按上游做法：没有真帧时用全 0 基帧（d2=d3=0，与原 SUPER_3CAN 表等价），
// 高灯 nibble 由我们写、计数器与 CRC 仍按 0x249 模型算，所以帧本身是合法的。
static volatile bool hsSyntheticTemplate = false;
static volatile uint32_t hsSyntheticTx = 0;
static volatile uint32_t hsSyntheticStarts = 0;

static bool headlightStrobeTemplate(uint8_t &counter, uint8_t stock[4], bool &synthetic) {
  if (stalkFrameSnapshot(counter, stock)) {
    synthetic = false;
    return true;
  }
  if (activeTurnSignalVariant != TURN_SIGNAL_STALKLESS) return false;
  memset(stock, 0, 4);
  synthetic = true;
  return true;
}

// 用最新真实 0x249 模板发一帧；高灯 nibble 单独覆盖，转向/其它位保持模板值。
// 无拨杆车型没有模板时改用合成基帧（见上）。
static bool headlightStrobeSend(uint8_t beam) {
  uint8_t counter = 0;
  uint8_t stock[4] = {0};
  bool synthetic = false;
  if (!headlightStrobeTemplate(counter, stock, synthetic)) return false;
  if (synthetic) hsSyntheticTx++;

  stock[1] = (uint8_t)((stock[1] & 0xCFu) | ((beam & 0x03u) << 4));
  const uint8_t turn = (uint8_t)(stock[2] & 0x0Fu);
  const uint32_t epoch = canTxEpochSnapshot();
  const uint8_t traceSource = CAN_TX_TRACE_SOURCE_S3XY_BUTTON;

  if (activeProfileIsYl()) {
    twai_message_t out = {};
    out.identifier = LEFTSTALK_ID;
    out.data_length_code = 4;
    if (!stalkFramePreparePure(stock, 4, counter, turn, out.data)) return false;
    if (!twaiNonSummonAdmissionOpen()) return false;
    return canTxTwaiTransmitTagged(&out, epoch, traceSource) == ESP_OK;
  }
  if (activeCanAIsBody()) {
    struct CanFrame out = {};
    out.can_id = LEFTSTALK_ID;
    out.can_dlc = 4;
    if (!stalkFramePreparePure(stock, 4, counter, turn, out.data)) return false;
    esp_err_t err = ESP_FAIL;
    const bool attempted =
        canTxNativeASendTagged(&out, epoch, traceSource, err, nullptr);
    return attempted && err == ESP_OK;
  }
  return false;
}

// ── 按住与恢复状态（提前声明：stop() 要清计时并排恢复确认）──────────

// 恢复确认：stop() 先尽力发一帧，再由 tick 在 30 ms 后补发一帧收尾，
// 覆盖「web 任务 stop 与 CAN tick 并发，最后一帧可能是 PULL」的窗口。
static bool hsRestorePending = false;
static uint8_t hsPendingRestoreBeam = 0;
static uint8_t hsRestoreSuccesses = 0;
static uint8_t hsRestoreAttempts = 0;
static uint32_t hsRestoreNextMs = 0;

static uint32_t hsHoldSeenRx = 0;
static uint32_t hsHoldPullSinceMs = 0;   // 本轮连续 PULL 的起点
static uint32_t hsHoldLastRxMs = 0;
static uint8_t hsHoldPullFrames = 0;
static uint8_t hsHoldFreeFrames = 0;
static bool hsHoldRequireRelease = false; // 停止后必须先松开，才允许再次按住起爆
// 现场诊断：最长一次「连续 PULL」持续了多久、见过几帧 PULL。
static uint32_t hsHoldPullMaxMs = 0;
static uint32_t hsHoldPullTotal = 0;
static uint8_t hsHoldLastBeam = 0;


static bool headlightStrobeBegin(uint8_t source, bool manual = false);
static void headlightStrobeStop(const char *reason, bool restore);

// 由 CAN RX 调用：只看 0x3F5 VCFRONT_lighting 的高灯状态位（车自己报的结果）。
//
// 连按 3 下 → 开始连续爆闪；退出有两种判据，都是为了在「我们在闪」时把司机按键
// 和我们自己造成的状态跳变区分开：
//   · 状态进入 LATCHED(2)：远光常开，是司机按下并保持，爆闪本身只会产生 0/1 交替；
//   · 非 IDLE 状态持续 ≥ HS_GESTURE_HOLD_STOP_MS：爆闪半周期只有 100 ms 左右，
//     持续这么久只能是司机按住。短促一按若被车报成 INTERMITTENT，会和爆闪混淆，
//     这时用 App 的「停止并恢复」。
static void headlightStrobeObserveCan(uint16_t id, uint8_t dlc, const uint8_t *data, uint32_t now) {
  if (id != 0x3F5u || dlc < 4u || !data) return;
  const uint8_t state = (uint8_t)((data[3] >> 4) & 0x03u);
  if (state == hsGesturePrevState) return;
  const uint8_t prev = hsGesturePrevState;
  hsGesturePrevState = state;
  hsGestureLastState = state;

  const bool gestureRun = headlightStrobeIsActive() && headlightStrobeState.trigger == HS_TRIGGER_GESTURE;
  if (gestureRun) {
    // 退出判据一：司机把远光按下并保持（LATCHED）。
    if (state == 2u && prev != 2u) {
      headlightStrobeStop("GESTURE_STOP", true);
      hsGestureStops++;
    }
    hsGestureHoldSinceMs = (state != 0u) ? now : 0u;
    return;
  }
  // 爆闪是别的入口起的 / 正在恢复：这段时间的状态跳变不是司机按键。
  if (headlightStrobeIsActive() || hsRestorePending) return;
  if (!hsHighBeamPressEdgePure(state, prev == 0xFF ? 0u : prev)) return;
  hsGestureHoldSinceMs = now;

  if (hsGestureEdgePure(hsGesture, now, HS_GESTURE_PRESSES, HS_GESTURE_WINDOW_MS,
                        HS_GESTURE_EDGE_GUARD_MS)) {
    hsGesturePresses = HS_GESTURE_PRESSES;
    if (headlightStrobeBegin(HS_TRIGGER_GESTURE, true)) hsGestureStarts++;
    hsGestureHoldSinceMs = 0;
    return;
  }
  hsGesturePresses = hsGesture.count;
}

// tick 里调用：非 IDLE 状态持续太久 → 认定司机按住远光，退出爆闪。
static void headlightStrobeGestureTick(uint32_t now) {
  if (!headlightStrobeIsActive() || headlightStrobeState.trigger != HS_TRIGGER_GESTURE) return;
  if (hsGestureHoldSinceMs == 0u) return;
  if ((uint32_t)(now - hsGestureHoldSinceMs) < HS_GESTURE_HOLD_STOP_MS) return;
  headlightStrobeStop("GESTURE_STOP", true);
  hsGestureStops++;
  hsGestureHoldSinceMs = 0;
}

// source: 0=APP, 1=S3XY, 2=HOLD, 3=GESTURE。manual=true 表示「按住/手势」这类连续模式：
// 不看保存的次数与时长，一直闪到 stop()，只受 maxRunMs 安全上限兜底。
static bool headlightStrobeBegin(uint8_t source, bool manual) {
  if (headlightStrobeState.active) {
    headlightStrobeSetBlocked("ALREADY_ACTIVE");
    return false;
  }
  // 无拨杆车型不再直接拦截：没有 0x249 模板时用合成基帧（见 headlightStrobeTemplate）。
  // 既不是有拨杆也不是无拨杆（变体还没判定出来）时仍然拦住，避免瞎发帧。
  if (activeTurnSignalVariant != TURN_SIGNAL_STALK &&
      activeTurnSignalVariant != TURN_SIGNAL_STALKLESS) {
    headlightStrobeSetBlocked("VARIANT_UNKNOWN");
    return false;
  }
  if (!activeProfileIsYl() && !activeCanAIsBody()) {
    headlightStrobeSetBlocked("BUS_UNSUPPORTED");
    return false;
  }
  // HOLD（物理拨杆）不受 trigger 选择影响；APP/S3XY 必须与配置一致。
  // HOLD 与 GESTURE 是“司机现场操作”，不受触发入口设置影响。
  if (source != HS_TRIGGER_HOLD && source != HS_TRIGGER_GESTURE &&
      source != headlightStrobeConfig.trigger) {
    headlightStrobeSetBlocked("SOURCE_MISMATCH");
    return false;
  }

  uint8_t counter = 0;
  uint8_t stock[4] = {0};
  bool synthetic = false;
  if (!headlightStrobeTemplate(counter, stock, synthetic)) {
    headlightStrobeSetBlocked("NO_STOCK_TEMPLATE");
    return false;
  }
  hsSyntheticTemplate = synthetic;
  if (synthetic && hsSyntheticStarts < 0xFFFFFFFFu) hsSyntheticStarts++;

  bool turnBusy = false;
  portENTER_CRITICAL(&blinkAMux);
  turnBusy = activeTurn != STALK_IDLE || oneShotTurn != STALK_IDLE || autoArmed;
  portEXIT_CRITICAL(&blinkAMux);
  if (turnBusy) {
    headlightStrobeSetBlocked("TURN_SIGNAL_ACTIVE");
    return false;
  }
  if (hsRestorePending) {
    headlightStrobeSetBlocked("RESTORE_PENDING");
    return false;
  }

  const uint32_t now = (uint32_t)millis();
  const uint16_t cfgCount = headlightStrobeClampCount(headlightStrobeConfig.count);
  const uint16_t cfgInterval =
      headlightStrobeClampInterval(headlightStrobeConfig.intervalMs);
  // manual：手势/按住 = 连续闪，只受 maxRunMs 兜底；否则按保存的模式来。
  const uint16_t cfgDuration = manual
      ? (uint16_t)0
      : headlightStrobeClampDuration(headlightStrobeConfig.durationMs);
  const uint8_t cfgStopMode = manual
      ? (uint8_t)1
      : headlightStrobeClampStopMode(headlightStrobeConfig.stopMode);
  const uint16_t cfgMaxRun = headlightStrobeClampMaxRun(headlightStrobeConfig.maxRunMs);
  // 三种模式：
  //   MANUAL   —— 只受 stop 控制，跑满 maxRunMs 强制停
  //   DURATION —— 固定总时长 durationMs
  //   COUNT    —— count × 2 × intervalMs
  const uint32_t runTotal = (source == HS_TRIGGER_HOLD || manual)
      ? (uint32_t)cfgMaxRun   // 按住期间持续，最长 maxRunMs 兜底
      : (cfgStopMode == 1
             ? (uint32_t)cfgMaxRun
             : (cfgDuration > 0
                    ? (uint32_t)cfgDuration
                    : (uint32_t)cfgCount * 2u * (uint32_t)cfgInterval));

  portENTER_CRITICAL(&headlightStrobeMux);
  headlightStrobeState.count = cfgCount;
  headlightStrobeState.intervalMs = cfgInterval;
  // 记录「本次是谁触发的」：holdTick 靠它判断 holdActive。
  // 以前写的是配置项（APP/S3XY），按住起爆后会被判成非 HOLD，
  // 下一拍重复调用 begin() → ALREADY_ACTIVE → 爆闪被掐掉。
  headlightStrobeState.trigger = (uint8_t)source;
  headlightStrobeState.totalMs = runTotal;
  headlightStrobeState.durationMs = cfgDuration;
  headlightStrobeState.stopMode = cfgStopMode;
  headlightStrobeState.startedAtMs = now;
  headlightStrobeState.lastToggleMs = now;
  headlightStrobeState.epochAtStart = canTxEpochSnapshot();
  headlightStrobeState.flashesDone = 0;
  headlightStrobeState.onPhase = false;
  headlightStrobeState.preHighBeam = (uint8_t)((stock[1] >> 4) & 0x03u);
  // 按住拨杆结束时，物理拨杆已经松开 -> 恢复到 IDLE，而不是触发前的 PULL。
  headlightStrobeState.restoreBeam = (source == HS_TRIGGER_HOLD)
      ? (uint8_t)HS_BEAM_IDLE
      : headlightStrobeState.preHighBeam;
  headlightStrobeState.txOk = 0;
  headlightStrobeState.txFail = 0;
  headlightStrobeState.state = HS_STATE_ACTIVE;
  headlightStrobeState.blockReason = "";
  headlightStrobeState.active = true;
  headlightStrobeActiveFlag = true;
  portEXIT_CRITICAL(&headlightStrobeMux);
  return true;
}

// 结束并恢复触发前高灯状态；reason 为 nullptr 表示完成。
static void headlightStrobeStop(const char *reason, bool restore) {
  portENTER_CRITICAL(&headlightStrobeMux);
  const bool wasActive = headlightStrobeState.active;
  const uint8_t pre = headlightStrobeState.restoreBeam;
  headlightStrobeState.active = false;
  headlightStrobeState.onPhase = false;
  headlightStrobeState.state = reason ? HS_STATE_STOPPED : HS_STATE_COMPLETE;
  headlightStrobeState.blockReason = reason ? reason : "COMPLETE";
  portEXIT_CRITICAL(&headlightStrobeMux);

  // 任何一次停止都要先松开拨杆才算「重新武装」：
  // 否则 maxRunMs 到时 / 点停止后，heldLongEnough 仍为真，下一拍立刻又起爆。
  hsHoldPullSinceMs = 0;
  hsHoldPullFrames = 0;
  hsHoldFreeFrames = 0;
  hsHoldRequireRelease = true;

  if (wasActive && restore) {
    // 先尽力恢复；无论成败都排一次确认重发，由 tick 在 30 ms 后补发，
    // 盖住「tick 已经读过 active、stop 之后又发出一帧 PULL」的跨核窗口。
    (void)headlightStrobeSend(pre);
    hsPendingRestoreBeam = pre;
    hsRestorePending = true;
    hsRestoreSuccesses = 0;
    hsRestoreAttempts = 0;
    hsRestoreNextMs = (uint32_t)millis() + 30u;
    // 独占标志保持到确认完成，避免转向注入插进恢复中间。
  } else {
    headlightStrobeActiveFlag = false;
  }
}

// 按住拨杆检测：读最新真实 0x249（整车 SCCM 发来的，不含本机注入）的高灯状态。
static void headlightStrobeHoldTick(uint32_t now);

// 恢复确认：失败按 50 ms 重试，最多约 2 s；连续两帧成功才释放 0x249 独占。
static void headlightStrobeRestoreTick(uint32_t now) {
  if (!hsRestorePending) return;
  if ((int32_t)(now - hsRestoreNextMs) < 0) return;
  hsRestoreAttempts++;
  if (headlightStrobeSend(hsPendingRestoreBeam)) {
    hsRestoreSuccesses++;
    // 连续两帧恢复才收工：第一帧可能正好和 tick 已发出的 PULL 交错，
    // 第二帧（再 50 ms）负责把最终状态压回 IDLE / 原状态。
    if (hsRestoreSuccesses >= 2) {
      hsRestorePending = false;
      headlightStrobeActiveFlag = false;
      return;
    }
    hsRestoreNextMs = now + 50u;
    return;
  }
  if (hsRestoreAttempts >= 40) {
    hsRestorePending = false;
    headlightStrobeActiveFlag = false;
    portENTER_CRITICAL(&headlightStrobeMux);
    headlightStrobeState.blockReason = "RESTORE_FAILED";
    portEXIT_CRITICAL(&headlightStrobeMux);
    return;
  }
  hsRestoreNextMs = now + 50u;
}

static void headlightStrobeTick() {
  const uint32_t tickNow = (uint32_t)millis();
  headlightStrobeRestoreTick(tickNow);
  headlightStrobeHoldTick(tickNow);
  if (!headlightStrobeState.active) return;

  // canTxEpochSnapshot() 拿不到屏障锁时返回 0（真实 epoch 从 1 起）；
  // 0 只能视为「本拍未知」，不能当成 epoch 变化，否则会随机掐掉正在跑的爆闪。
  const uint32_t epochNow = canTxEpochSnapshot();
  if (epochNow != 0) {
    if (headlightStrobeState.epochAtStart == 0) {
      headlightStrobeState.epochAtStart = epochNow;
    } else if (epochNow != headlightStrobeState.epochAtStart) {
      headlightStrobeStop("CAN_EPOCH_CHANGED", true);
      return;
    }
  }

  const uint32_t now = (uint32_t)millis();
  const uint32_t half = headlightStrobeState.intervalMs;
  const uint32_t total = headlightStrobeState.totalMs;

  if ((uint32_t)(now - headlightStrobeState.startedAtMs) >= total) {
    headlightStrobeStop(nullptr, true);
    return;
  }
  if ((uint32_t)(now - headlightStrobeState.lastToggleMs) < half) return;

  const bool turnOn = !headlightStrobeState.onPhase;
  if (!headlightStrobeSend(turnOn ? HS_BEAM_PULL : HS_BEAM_IDLE)) {
    portENTER_CRITICAL(&headlightStrobeMux);
    headlightStrobeState.txFail++;
    const bool tooMany = headlightStrobeState.txFail >= 5;
    portEXIT_CRITICAL(&headlightStrobeMux);
    if (tooMany) headlightStrobeStop("SEND_FAILED", true);
    return;
  }

  portENTER_CRITICAL(&headlightStrobeMux);
  headlightStrobeState.lastToggleMs = now;
  headlightStrobeState.onPhase = turnOn;
  headlightStrobeState.txOk++;
  if (turnOn && headlightStrobeState.flashesDone < 0xFFFFu) {
    headlightStrobeState.flashesDone++;
  }
  portEXIT_CRITICAL(&headlightStrobeMux);
}

// ── 按住拨杆 → 持续爆闪（Web 开关 holdEnabled 控制）────────────────
// 说明：本机 TX 不会被自己接收，rx249 只随整车 SCCM 的 0x249 递增，
// 所以 realRaw249[1] 的 bit5:4 就是物理拨杆的真实状态。

static void headlightStrobeHoldTick(uint32_t now) {
  const bool holdOn = headlightStrobeConfig.holdEnabled != 0;
  const bool holdActive =
      headlightStrobeState.active && headlightStrobeState.trigger == HS_TRIGGER_HOLD;

  // 开关关掉：正在爆闪就立刻停，并清掉按压计数。
  if (!holdOn) {
    if (holdActive) headlightStrobeStop("HOLD_DISABLED", true);
    hsHoldPullFrames = 0;
    hsHoldFreeFrames = 0;
    return;
  }

  uint32_t rx = 0;
  uint8_t beam = HS_BEAM_IDLE;
  bool ckOk = false;
  portENTER_CRITICAL(&blinkAMux);
  rx = rx249;
  beam = (uint8_t)((realRaw249[1] >> 4) & 0x03u);
  ckOk = cksumSelfTest;
  portEXIT_CRITICAL(&blinkAMux);
  (void)ckOk;   // 自检只用于展示：判定不再依赖它

  const bool newFrame = (rx != hsHoldSeenRx);
  if (newFrame) {
    hsHoldSeenRx = rx;
    hsHoldLastRxMs = now;
    hsHoldLastBeam = beam;
    if (beam == HS_BEAM_PULL) {
      if (hsHoldPullFrames < 0xFF) hsHoldPullFrames++;
      hsHoldPullTotal++;
      hsHoldFreeFrames = 0;
      if (hsHoldPullSinceMs == 0) hsHoldPullSinceMs = now;
      const uint32_t held = (uint32_t)(now - hsHoldPullSinceMs);
      if (held > hsHoldPullMaxMs) hsHoldPullMaxMs = held;
    } else {
      if (hsHoldFreeFrames < 0xFF) hsHoldFreeFrames++;
      hsHoldPullFrames = 0;
      hsHoldPullSinceMs = 0;
    }
  }
  // 注意：这里不再因为「一段时间没有新帧」就把按住计时清零。
  // 有些车型的 0x249 是事件型报文——按住期间根本不发新帧，
  // 旧逻辑会在 500 ms 后清掉计时，导致「2.5 秒」永远攒不够。

  // 停止后必须先看到一帧明确非 PULL，才允许再次按住起爆。
  if (hsHoldRequireRelease) {
    if (newFrame && beam != HS_BEAM_PULL) hsHoldRequireRelease = false;
    hsHoldPullSinceMs = 0;
    hsHoldPullFrames = 0;
    return;
  }

  if (holdActive) {
    // 松开判定：连续 2 帧明确不是 PULL 才停（≈40 ms），保住「松手即停」体感。
    // 不再用「无帧 500 ms」停 —— 事件型 SCCM 在按住期间同样没有新帧。
    const bool longEnough =
        (uint32_t)(now - headlightStrobeState.startedAtMs) >= 150u;
    if (newFrame && hsHoldFreeFrames >= 2u && longEnough)
      headlightStrobeStop("HOLD_RELEASE", true);
    return;
  }

  // 必须持续 holdDelayMs（默认 2500 ms）才起爆，避免误触。
  const uint32_t needMs = headlightStrobeClampHoldDelay(headlightStrobeConfig.holdDelayMs);
  const bool heldLongEnough =
      hsHoldPullSinceMs != 0 && (uint32_t)(now - hsHoldPullSinceMs) >= needMs;
  // 允许按住期间完全没有新帧：只要最近一次收到的仍是 PULL 且在 4 s 内。
  const bool stillPulled =
      hsHoldPullFrames >= 1u && (uint32_t)(now - hsHoldLastRxMs) <= 4000u;
  if (heldLongEnough && stillPulled) {
    if (!headlightStrobeBegin(HS_TRIGGER_HOLD)) {
      hsHoldPullFrames = 0;   // 被拦（无模板/转向中）时不要每帧重试
    }
  }
}
