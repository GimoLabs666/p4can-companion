// ─────────────────────────────────────────────────────────────
// EAP / TLSSC 免重启补发（eapnr3）
//
// 目标固件：P4-CAN Universal v3.35.3（中 / 英文同源）
// eapnr4：Model Y L 不补发；逐帧改写车端已是目标值时不重复发；诊断计数细分（见 service_settings.h）
//
// 原有逻辑（service_settings.h: chinaRestoreEcho）：
//   车发 0x331 → 改 byte0 低 6 位为 0x1B → 补发一帧。
//   车机只在自己启动时读一次 DAS 配置；如果那一刻总线上没有改过的 0x331，
//   就会锁存“封禁”，必须人工重启车机。
//
// 补发只在「车辆刚从休眠 / 断电醒来」时进行：
//   1) 缓存最近一次补丁后的 0x331（固定 6 字节，与 chinaRestoreEcho 一致）
//   2) 开窗时机：CHASSIS 总线安静 ≥ 10 s 之后出现第一帧报文
//        · P4 断电上电（POWERON / BROWNOUT）视为刚经历过安静
//        · 软件重启 / OTA / 看门狗 / 运行中切换开关都不会开窗
//   3) 窗口内 10 Hz 补发缓存帧；看到车端自己的 0x331 立即结束本次窗口，
//      交回 chinaRestoreEcho 的读-改-重发，不与原车帧交替
//   4) 60 s、600 帧、总线再次安静 1 s 任一到达即结束
//   5) NVS 写入放在 loop()，不在 CAN 任务里阻塞
//
// eapnr2 → eapnr3 修复：
//   · 缓存长度：eapnr2 固定按 8 字节写 NVS 并补发 8 字节 0x331，原车是 6 字节
//   · 总线休眠时补发：eapnr2 上电后不管有没有车端报文就开始发，向休眠总线
//     连发 60 s，会唤醒 / 拖住整车网络
//   · P4 常电时 eapnr2 只在 P4 上电那一次补发，之后每次车辆唤醒都不补，
//     车机仍要手动重启
//   · 原车 0x331 间隔 > 2 s 时 eapnr2 会和车端帧交替发
//   · 只认 CHASSIS 总线的 0x331
// ─────────────────────────────────────────────────────────────
#pragma once
#include <esp_system.h>

#define EAP_NR_NS          "eapnr"
#define EAP_NR_KEY_ON      "on"
#define EAP_NR_KEY_FRAME   "frame6"   // 12 字符 hex，6 字节
#define EAP_NR_KEY_LEGACY  "frame"    // eapnr1/2 写的 8 字节缓存，长度错误，启动时删除

#define EAP_NR_DLC              6u
#define EAP_NR_WINDOW_MS    60000u
#define EAP_NR_PERIOD_MS      100u
#define EAP_NR_MAX_FRAMES     600u
#define EAP_NR_STOCK_QUIET_MS 6000u  // 车端 0x331 静默这么久才恢复补发（避免与真帧交替）
#define EAP_NR_REARM_GAP_MS   6000u  // 窗口结束后 0x331 静默这么久 = 车机重启过，重新开窗
#define EAP_NR_MAX_WINDOWS       3u  // 每个上电周期最多开窗次数（含首次）
#define EAP_NR_BUS_ALIVE_MS   1000u  // 总线 1 秒内有报文才算“车醒着”
#define EAP_NR_SLEEP_MS     10000u   // CHASSIS 安静这么久视为车辆休眠
#define EAP_NR_DEAD_MS       1000u   // 窗口内总线安静这么久就停发
#define EAP_NR_TICK_GAP_MS    500u   // tick 间隔超过它说明 CAN 任务暂停过，安静计时作废

enum : uint8_t {
  EAP_NR_ARM_NONE = 0, EAP_NR_ARM_POWERON = 1, EAP_NR_ARM_WAKE = 2, EAP_NR_ARM_REARM = 3,
};
enum : uint8_t {
  EAP_NR_END_NONE = 0, EAP_NR_END_STOCK = 1, EAP_NR_END_TIMEOUT = 2,
  EAP_NR_END_MAX = 3, EAP_NR_END_DISABLED = 4, EAP_NR_END_BUS_QUIET = 5,
};

static portMUX_TYPE eapNrMux = portMUX_INITIALIZER_UNLOCKED;
static volatile bool eapNrEnabled = true;

// 缓存
static uint8_t eapNrFrame[EAP_NR_DLC] = {};
static volatile bool eapNrFrameValid = false;
static volatile bool eapNrPersisted = false;
static volatile bool eapNrPersistPending = false;

// 休眠 / 唤醒检测（只在 CAN B 任务里读写）
static bool eapNrPowerOnBoot = false;
static bool eapNrAsleep = false;
static uint32_t eapNrQuietSinceMs = 0;
static uint32_t eapNrLastTickMs = 0;
static uint32_t eapNrLastRxCount = 0;
static uint8_t eapNrResetReason = 0;
static volatile uint32_t eapNrWakeCount = 0;

// 窗口
static volatile bool eapNrWindowActive = false;
static volatile bool eapNrWindowDone = false;
static volatile bool eapNrBootEligible = false;   // 本轮唤醒开过窗（App 字段名沿用 eapnr2）
static volatile uint8_t eapNrArmReason = EAP_NR_ARM_NONE;
static volatile uint8_t eapNrEndReason = EAP_NR_END_NONE;
static volatile uint32_t eapNrArmedMs = 0;
static volatile uint16_t eapNrBurst = 0;
static volatile uint8_t  eapNrWindows = 0;      // 本轮上电开过几次窗
static volatile bool     eapNrStockHold = false; // 车端正在发，补发让位
static volatile uint32_t eapNrStockSeqAtEnd = 0; // 上次窗口结束时的 stockRx（诊断）
static volatile uint32_t eapNrLastBusMs = 0;      // CHASSIS 最近一次有新报文的时刻

// 统计
static volatile uint32_t eapNrStockRx = 0;
static volatile uint32_t eapNrStockMs = 0;
static volatile uint32_t eapNrReplayOk = 0;
static volatile uint32_t eapNrReplayFail = 0;
static volatile uint32_t eapNrReplayBusy = 0;
static volatile uint32_t eapNrReplaySkip = 0;
static volatile uint32_t eapNrStockYield = 0;   // 因车端在发而让位的周期数
static volatile uint32_t eapNrLastReplayMs = 0;
static volatile int16_t eapNrLastErr = 0;

// 恢复开关已开且车型受支持（Model Y L 未经实车确认，不补发）。
static bool eapNrPrereq() { return chinaRestoreActive(); }

static void eapNrEnd(uint8_t reason) {
  if (!eapNrWindowActive) return;
  eapNrWindowActive = false;
  eapNrWindowDone = true;
  eapNrEndReason = reason;
  eapNrStockHold = false;
  // 记下“窗口结束时车端已经发过多少帧”，重开窗口要求之后还出现过新车端帧。
  eapNrStockSeqAtEnd = eapNrStockRx;
}

// ── NVS ───────────────────────────────────────────────────────
static int8_t eapNrNib(char c) {
  if (c >= '0' && c <= '9') return (int8_t)(c - '0');
  if (c >= 'a' && c <= 'f') return (int8_t)(c - 'a' + 10);
  if (c >= 'A' && c <= 'F') return (int8_t)(c - 'A' + 10);
  return -1;
}

static void eapNrLoad() {
  const esp_reset_reason_t rr = esp_reset_reason();
  eapNrResetReason = (uint8_t)rr;
  eapNrPowerOnBoot = (rr == ESP_RST_POWERON || rr == ESP_RST_BROWNOUT);
  // 断电上电 = 刚经历过安静，第一帧车端报文即视为唤醒。
  eapNrAsleep = eapNrPowerOnBoot;

  Preferences p;
  if (!p.begin(EAP_NR_NS, true)) return;
  eapNrEnabled = p.getBool(EAP_NR_KEY_ON, true);
  const String hex = p.getString(EAP_NR_KEY_FRAME, "");
  const bool legacy = p.isKey(EAP_NR_KEY_LEGACY);
  p.end();

  if (legacy) {
    Preferences w;
    if (w.begin(EAP_NR_NS, false)) { w.remove(EAP_NR_KEY_LEGACY); w.end(); }
  }

  if (hex.length() != EAP_NR_DLC * 2) return;
  uint8_t buf[EAP_NR_DLC] = {};
  for (uint8_t i = 0; i < EAP_NR_DLC; i++) {
    const int8_t a = eapNrNib(hex[i * 2]), b = eapNrNib(hex[i * 2 + 1]);
    if (a < 0 || b < 0) return;
    buf[i] = (uint8_t)((a << 4) | b);
  }
  if ((buf[0] & 0x3FU) != 0x1BU) return;
  memcpy(eapNrFrame, buf, sizeof(buf));
  eapNrFrameValid = true;
  eapNrPersisted = true;
}

// loop() 调用：把 CAN 任务标记的新缓存写进 NVS，每次上电最多一次。
static void eapNrService() {
  if (!eapNrPersistPending || eapNrPersisted) return;
  if (!eapNrEnabled || !eapNrPrereq()) return;
  uint8_t buf[EAP_NR_DLC];
  portENTER_CRITICAL(&eapNrMux);
  memcpy(buf, eapNrFrame, sizeof(buf));
  eapNrPersistPending = false;
  portEXIT_CRITICAL(&eapNrMux);
  char hex[EAP_NR_DLC * 2 + 1];
  for (uint8_t i = 0; i < EAP_NR_DLC; i++) snprintf(hex + i * 2, 3, "%02X", buf[i]);
  hex[EAP_NR_DLC * 2] = '\0';
  Preferences p;
  if (!p.begin(EAP_NR_NS, false)) return;
  const size_t n = p.putString(EAP_NR_KEY_FRAME, hex);
  p.end();
  if (n > 0) eapNrPersisted = true;
}

static bool eapNrSetEnabled(bool on, const char *&note) {
  note = "applied";
  Preferences p;
  if (!p.begin(EAP_NR_NS, false)) { note = "nvs-open-failed"; return false; }
  const size_t n = p.putBool(EAP_NR_KEY_ON, on);
  p.end();
  if (n == 0) { note = "nvs-write-failed"; return false; }
  eapNrEnabled = on;
  // 只影响下一次车辆唤醒。关闭会立刻结束正在进行的窗口；打开不会补开窗口。
  if (!on) eapNrEnd(EAP_NR_END_DISABLED);
  else if (eapNrFrameValid && !eapNrPersisted) eapNrPersistPending = true;
  return true;
}

// ── 观察车端 0x331 ────────────────────────────────────────────
static void eapNrCache331(uint8_t dlc, const uint8_t *data) {
  const uint32_t now = (uint32_t)millis();
  eapNrStockRx++;
  eapNrStockMs = now ? now : 1u;

  // 车端 DAS 已经在发配置：补发先让位（不结束窗口）。
  // 旧实现这里直接结束窗口，之后同一上电周期内车机再重启就再也没有补发，
  // 车机读到“封禁”配置又重启一次 —— 这正是挂 P 档反复黑屏重启的来源。
  eapNrStockHold = true;

  if (dlc != EAP_NR_DLC) return;
  uint8_t patched[EAP_NR_DLC];
  memcpy(patched, data, EAP_NR_DLC);
  patched[0] = (uint8_t)((patched[0] & 0xC0U) | 0x1BU);

  portENTER_CRITICAL(&eapNrMux);
  const bool changed = !eapNrFrameValid || memcmp(eapNrFrame, patched, EAP_NR_DLC) != 0;
  if (changed) {
    memcpy(eapNrFrame, patched, EAP_NR_DLC);
    eapNrFrameValid = true;
    if (!eapNrPersisted) eapNrPersistPending = true;
  }
  portEXIT_CRITICAL(&eapNrMux);
}

static void eapNrObserve331(uint8_t bus, const twai_message_t &f) {
  if (bus != P4_CHASSIS || f.extd || f.rtr || f.identifier != 0x331u) return;
  eapNrCache331(f.data_length_code, f.data);
}

static void eapNrObserve331(const CanFrame &f) {
  if (f.bus != P4_CHASSIS || (f.can_id & 0xC0000000UL) != 0 || f.can_id != 0x331u) return;
  eapNrCache331(f.can_dlc, f.data);
}

// ── 休眠 / 唤醒检测 ───────────────────────────────────────────
static void eapNrArm(uint8_t reason, uint32_t now) {
  eapNrArmReason = reason;
  if (eapNrWindows < 0xFFu) eapNrWindows++;
  eapNrStockHold = false;
  eapNrBootEligible = true;
  eapNrWindowDone = false;
  eapNrEndReason = EAP_NR_END_NONE;
  eapNrBurst = 0;
  eapNrLastReplayMs = 0;
  eapNrArmedMs = now ? now : 1u;
  eapNrWindowActive = true;
}

// 返回本 tick CHASSIS 是否有新报文。
static bool eapNrTrackBus(uint32_t now) {
  if (!p4CanOnline[P4_CHASSIS] || !p4CanHandles[P4_CHASSIS]) {
    eapNrLastTickMs = 0;
    eapNrQuietSinceMs = 0;
    return false;
  }
  const uint32_t cnt = __atomic_load_n(&p4CanRxCount[P4_CHASSIS], __ATOMIC_RELAXED);
  // CAN 任务刚恢复或首次运行：之前没在看总线，安静计时从现在重来。
  if (eapNrLastTickMs == 0 || (uint32_t)(now - eapNrLastTickMs) > EAP_NR_TICK_GAP_MS) {
    eapNrLastRxCount = cnt;
    eapNrQuietSinceMs = now ? now : 1u;
    eapNrLastTickMs = now ? now : 1u;
    return false;
  }
  eapNrLastTickMs = now ? now : 1u;

  if (cnt != eapNrLastRxCount) {
    eapNrLastRxCount = cnt;
    eapNrQuietSinceMs = 0;
    eapNrLastBusMs = now ? now : 1u;
    if (eapNrAsleep) {
      eapNrAsleep = false;
      eapNrWakeCount++;
      // 同一批报文里车端 0x331 已经先到：DAS 已在发配置，不需要补。
      const bool stockSeen = eapNrStockMs && (uint32_t)(now - eapNrStockMs) < EAP_NR_SLEEP_MS;
      if (eapNrEnabled && eapNrPrereq() && !stockSeen)
        eapNrArm(eapNrWakeCount == 1u && eapNrPowerOnBoot ? EAP_NR_ARM_POWERON : EAP_NR_ARM_WAKE, now);
    }
    return true;
  }
  if (eapNrQuietSinceMs == 0) eapNrQuietSinceMs = now ? now : 1u;
  const uint32_t quiet = (uint32_t)(now - eapNrQuietSinceMs);
  if (eapNrWindowActive && quiet >= EAP_NR_DEAD_MS) eapNrEnd(EAP_NR_END_BUS_QUIET);
  if (!eapNrAsleep && quiet >= EAP_NR_SLEEP_MS) eapNrAsleep = true;
  return false;
}

// 窗口结束后，若 0x331 长时间静默（车机又重启了），有界地重开一次窗口。
// 上限 EAP_NR_MAX_WINDOWS：任何上电周期都不会无限期往总线上写 0x331。
static void eapNrMaybeRearm(uint32_t now) {
  if (!eapNrEnabled || !eapNrPrereq()) return;
  if (!eapNrFrameValid) return;
  if (eapNrWindows >= EAP_NR_MAX_WINDOWS) return;
  // 车端 0x331 至少要见过一次（否则没有可补发的形状）。
  if (eapNrStockRx == 0u || !eapNrFrameValid) return;
  // 总线必须是活的：车辆休眠时安静，不能往睡着的总线补发（eapnr2 的老问题）。
  if (eapNrLastBusMs == 0u || (uint32_t)(now - eapNrLastBusMs) > EAP_NR_BUS_ALIVE_MS) return;
  // 0x331 静默够久 = 车机重启过 / 正在重启，这时补发正好赶在它读配置之前。
  if (eapNrStockMs == 0u || (uint32_t)(now - eapNrStockMs) < EAP_NR_REARM_GAP_MS) return;
  eapNrArm(EAP_NR_ARM_REARM, now);
}

// ── 周期补发（CAN B 任务 service 段） ─────────────────────────
static void eapNrTick() {
  const uint32_t now = (uint32_t)millis();
  eapNrTrackBus(now);

  if (!eapNrWindowActive) {
    eapNrMaybeRearm(now);
    return;
  }
  if (!eapNrEnabled || !eapNrPrereq()) { eapNrEnd(EAP_NR_END_DISABLED); return; }
  if ((uint32_t)(now - eapNrArmedMs) > EAP_NR_WINDOW_MS) { eapNrEnd(EAP_NR_END_TIMEOUT); return; }
  if (eapNrBurst >= EAP_NR_MAX_FRAMES) { eapNrEnd(EAP_NR_END_MAX); return; }
  if (!eapNrFrameValid) { eapNrReplaySkip++; return; }
  // 车端在发就让位：只在 0x331 静默够久时才补发，绝不和真帧交替注入。
  // （旧实现只在“2 秒内有帧”时让位，原车帧间隔大于 2 秒就会变成交替发。）
  if (eapNrStockMs && (uint32_t)(now - eapNrStockMs) < EAP_NR_STOCK_QUIET_MS) {
    eapNrStockHold = true;
    eapNrStockYield++;
    return;
  }
  eapNrStockHold = false;
  if (!twaiReady || canTxAdministrativeHold || canUsbPassive()) return;
  if (eapNrLastReplayMs && (uint32_t)(now - eapNrLastReplayMs) < EAP_NR_PERIOD_MS) return;

  CanFrame out = {};
  out.bus = P4_CHASSIS;
  out.can_id = 0x331u;
  out.can_dlc = EAP_NR_DLC;
  portENTER_CRITICAL(&eapNrMux);
  memcpy(out.data, eapNrFrame, EAP_NR_DLC);
  portEXIT_CRITICAL(&eapNrMux);

  if (!canTxBarrierMutex || xSemaphoreTake(canTxBarrierMutex, 0) != pdTRUE) {
    eapNrReplayBusy++;
    return;
  }
  esp_err_t err = ESP_ERR_INVALID_STATE;
  const uint32_t epoch = canTxEpochSnapshot();
  // 拿屏障期间车端帧可能已经到达并结束窗口，发送前再确认。
  if (eapNrWindowActive && !canTxAdministrativeHold && !canUsbPassive() && p4CanAllRunning() &&
      epoch != 0u && epoch == canTxBarrierState.epoch &&
      (P4_CHASSIS != p4CanBusB() || twaiNonSummonAdmissionOpen())) {
    err = p4CanSendFrame(&out);
  }
  xSemaphoreGive(canTxBarrierMutex);

  eapNrLastErr = (int16_t)err;
  if (err == ESP_ERR_TIMEOUT) { eapNrReplayBusy++; return; }
  eapNrLastReplayMs = now ? now : 1u;
  eapNrBurst++;
  if (err == ESP_OK) eapNrReplayOk++;
  else eapNrReplayFail++;
}

static const char *eapNrArmName(uint8_t r) {
  switch (r) {
    case EAP_NR_ARM_POWERON: return "poweron";
    case EAP_NR_ARM_WAKE: return "wake";
    case EAP_NR_ARM_REARM: return "rearm";
    default: return "none";
  }
}
static const char *eapNrEndName(uint8_t r) {
  switch (r) {
    case EAP_NR_END_STOCK: return "stock";
    case EAP_NR_END_TIMEOUT: return "timeout";
    case EAP_NR_END_MAX: return "max-frames";
    case EAP_NR_END_DISABLED: return "disabled";
    case EAP_NR_END_BUS_QUIET: return "bus-quiet";
    default: return "";
  }
}

static String eapNrStatsJson() {
  uint8_t buf[EAP_NR_DLC];
  portENTER_CRITICAL(&eapNrMux);
  memcpy(buf, eapNrFrame, sizeof(buf));
  const bool valid = eapNrFrameValid;
  portEXIT_CRITICAL(&eapNrMux);

  String j = "{";
  j += "\"version\":4";
  j += ",\"enabled\":"; j += eapNrEnabled ? "true" : "false";
  j += ",\"prereq\":"; j += eapNrPrereq() ? "true" : "false";
  j += ",\"cacheValid\":"; j += valid ? "true" : "false";
  j += ",\"cacheLen\":"; j += String(valid ? (unsigned)EAP_NR_DLC : 0u);
  j += ",\"cacheHex\":\"";
  if (valid) for (uint8_t i = 0; i < EAP_NR_DLC; i++) { char b[3]; snprintf(b, sizeof(b), "%02X", buf[i]); j += b; }
  j += "\",\"persisted\":"; j += eapNrPersisted ? "true" : "false";
  j += ",\"stockRx\":"; j += String((unsigned long)eapNrStockRx);
  j += ",\"stockMs\":"; j += String((unsigned long)eapNrStockMs);
  j += ",\"replayOk\":"; j += String((unsigned long)eapNrReplayOk);
  j += ",\"replayFail\":"; j += String((unsigned long)eapNrReplayFail);
  j += ",\"replayBusy\":"; j += String((unsigned long)eapNrReplayBusy);
  j += ",\"replaySkip\":"; j += String((unsigned long)eapNrReplaySkip);
  j += ",\"burst\":"; j += String((unsigned)eapNrBurst);
  j += ",\"lastMs\":"; j += String((unsigned long)eapNrLastReplayMs);
  j += ",\"lastErr\":"; j += String((int)eapNrLastErr);
  j += ",\"bootEligible\":"; j += eapNrBootEligible ? "true" : "false";
  j += ",\"windowActive\":"; j += eapNrWindowActive ? "true" : "false";
  j += ",\"windowDone\":"; j += eapNrWindowDone ? "true" : "false";
  j += ",\"armReason\":\""; j += eapNrArmName(eapNrArmReason);
  j += "\",\"endReason\":\""; j += eapNrEndName(eapNrEndReason);
  j += "\",\"asleep\":"; j += eapNrAsleep ? "true" : "false";
  j += ",\"wakeCount\":"; j += String((unsigned long)eapNrWakeCount);
  j += ",\"windows\":"; j += String((unsigned)eapNrWindows);
  j += ",\"stockHold\":"; j += eapNrStockHold ? "true" : "false";
  j += ",\"stockYield\":"; j += String((unsigned long)eapNrStockYield);
  j += ",\"powerOnBoot\":"; j += eapNrPowerOnBoot ? "true" : "false";
  j += ",\"resetReason\":"; j += String((unsigned)eapNrResetReason);
  j += "}";
  return j;
}
