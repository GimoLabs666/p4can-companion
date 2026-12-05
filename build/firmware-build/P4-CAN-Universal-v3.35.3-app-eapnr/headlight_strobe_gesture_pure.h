// 远光灯按键手势：连按 N 下触发 / 再按一下退出。
//
// 输入是「高灯状态上升沿」而不是原始按键位：0x3F5 VCFRONT_lighting 的 d3 bit5:4
// 是车自己报的高灯状态（0 IDLE / 1 INTERMITTENT / 2 LATCHED / 3 DAS_AUTO），
// 无论司机按的是拨杆还是无拨杆车型方向盘上的远光键，车都会把这次请求报出来。
// 这样一套手势逻辑在两种车型上都能用，不必分别去猜按键位。
#pragma once
#include <stdint.h>

struct HsGestureStatePure {
  uint8_t count;      // 本轮已计入的按键次数
  uint32_t firstMs;   // 本轮第一次按键时刻
  uint32_t lastEdgeMs;// 上一次被接受的边沿（去抖用）
};

static inline void hsGestureResetPure(HsGestureStatePure &s) {
  s.count = 0;
  s.firstMs = 0;
  s.lastEdgeMs = 0;
}

// 高灯状态的「按了一下」边沿：
//   1 INTERMITTENT（闪一下）/ 2 LATCHED（远光常开）都算；
//   3 DAS_AUTO 是 AP 自己在管远光，不算人按；0 IDLE 是松开。
static inline bool hsHighBeamPressEdgePure(uint8_t state, uint8_t prev) {
  if (state != 1u && state != 2u) return false;
  return prev != state;
}

// 记一次边沿；凑够 required 次（且都落在 window 内、相邻间隔 ≥ guard）返回 true。
// 返回 true 时计数清零，下一轮从零开始。
static inline bool hsGestureEdgePure(HsGestureStatePure &s, uint32_t now, uint8_t required,
                                     uint32_t window, uint32_t guard) {
  if (s.lastEdgeMs && (uint32_t)(now - s.lastEdgeMs) < guard) return false;
  if (s.count == 0 || (uint32_t)(now - s.firstMs) > window) {
    s.count = 1;
    s.firstMs = now;
  } else {
    if (s.count < 0xFFu) s.count++;
  }
  s.lastEdgeMs = now;
  if (s.count >= required) {
    hsGestureResetPure(s);
    return true;
  }
  return false;
}
