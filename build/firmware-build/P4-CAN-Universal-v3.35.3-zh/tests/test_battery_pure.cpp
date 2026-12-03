// Host test for battery_pure.h:
//   c++ -std=c++17 -Wall -Wextra -o /tmp/t tests/test_battery_pure.cpp && /tmp/t
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

#include "../battery_pure.h"

// Pack little-endian @1 fields exactly the way the decoder reads them.
static void putBits(uint8_t *d, uint8_t start, uint8_t len, uint32_t v) {
  for (uint8_t i = 0; i < len; i++) {
    const uint8_t bit = (uint8_t)(start + i);
    if ((v >> i) & 1u) d[bit >> 3] |= (uint8_t)(1u << (bit & 7u));
    else d[bit >> 3] &= (uint8_t)~(1u << (bit & 7u));
  }
}

static void make292(uint8_t *d, uint16_t mn, uint16_t ui, uint16_t mx, uint16_t ave,
                    uint16_t bol, uint8_t tempPct = 0) {
  memset(d, 0, 8);
  putBits(d, 0, 10, mn);
  putBits(d, 10, 10, ui);
  putBits(d, 20, 10, mx);
  putBits(d, 30, 10, ave);
  putBits(d, 40, 10, bol);
  putBits(d, 50, 8, tempPct);
}

static void make352(uint8_t *d, uint16_t full, uint16_t remaining, uint8_t buffer,
                    bool complete = false) {
  memset(d, 0, 8);
  putBits(d, 0, 11, full);
  putBits(d, 11, 11, remaining);
  putBits(d, 22, 11, remaining);   // expected
  putBits(d, 33, 11, remaining);   // ideal
  putBits(d, 44, 11, 0);
  putBits(d, 55, 8, buffer);
  putBits(d, 63, 1, complete ? 1u : 0u);
}

int main() {
  uint8_t d[8];

  // ---- 0x292 ---------------------------------------------------------------
  {
    BatterySocFramePure f;
    // 68.4 % UI, bricks 67.9..68.8, ave 68.3, BOL 78.8 kWh (a Model Y LR pack).
    make292(d, 679, 684, 688, 683, 788, 120);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK);
    assert(f.uiX10 == 684 && f.minX10 == 679 && f.maxX10 == 688 && f.aveX10 == 683);
    assert(f.bolValid && f.bolKwhX10 == 788);

    // BOL SNA: SOC still usable, baseline missing.
    make292(d, 500, 505, 510, 505, BATTERY_BOL_SNA);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK);
    assert(!f.bolValid && f.bolKwhX10 == 0);

    // BOL implausible (10.0 kWh): treated as missing, not as a real pack.
    make292(d, 500, 505, 510, 505, 100);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK && !f.bolValid);

    // Bounds: 0 % and 100 % exactly are valid.
    make292(d, 0, 0, 0, 0, 788);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK && f.uiX10 == 0);
    make292(d, 1000, 1000, 1000, 1000, 788);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK && f.uiX10 == 1000);

    // 100.1 % and the 10-bit ceiling are out of range.
    make292(d, 900, 1001, 1001, 1000, 788);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OUT_OF_RANGE);
    memset(d, 0xFF, 8);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OUT_OF_RANGE);

    // min > max: a different layout on this ID.
    make292(d, 800, 600, 400, 600, 788);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_INCONSISTENT);
    // Within the 1.0 % rounding slack is still fine.
    make292(d, 685, 684, 680, 680, 788);
    assert(batteryDecodeSocPure(d, 8, f) == BATTERY_STATUS_OK);

    // Wrong length / null.
    make292(d, 679, 684, 688, 683, 788);
    assert(batteryDecodeSocPure(d, 6, f) == BATTERY_STATUS_BAD_DLC);
    assert(batteryDecodeSocPure(nullptr, 8, f) == BATTERY_STATUS_BAD_DLC);
    // A failed decode leaves no stale fields behind.
    assert(f.uiX10 == 0 && !f.bolValid);
  }

  // ---- 0x352 ---------------------------------------------------------------
  {
    BatteryEnergyFramePure e;
    // 75.0 kWh full, 51.3 kWh remaining, 3.8 kWh buffer.
    make352(d, 750, 513, 38, false);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_OK);
    assert(e.fullPackKwhX10 == 750 && e.nominalRemainingKwhX10 == 513);
    assert(e.bufferValid && e.bufferKwhX10 == 38 && !e.fullChargeComplete);

    make352(d, 750, 750, 38, true);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_OK && e.fullChargeComplete);

    // SNA in either energy.
    make352(d, BATTERY_ENERGY_SNA, 513, 38);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_SNA);
    make352(d, 750, BATTERY_ENERGY_SNA, 38);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_SNA);

    // Buffer SNA: energy usable, buffer not.
    make352(d, 750, 513, BATTERY_BUFFER_SNA);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_OK && !e.bufferValid);

    // Implausible pack size, either way.
    make352(d, 120, 60, 10);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_OUT_OF_RANGE);
    make352(d, 1500, 600, 10);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_OUT_OF_RANGE);

    // Remaining above full.
    make352(d, 750, 760, 38);
    assert(batteryDecodeEnergyPure(d, 8, e) == BATTERY_STATUS_INCONSISTENT);

    assert(batteryDecodeEnergyPure(d, 7, e) == BATTERY_STATUS_BAD_DLC);
  }

  // ---- SOC from energy (fallback) -----------------------------------------
  {
    BatteryEnergyFramePure e = {};
    uint16_t soc = 0;
    e.fullPackKwhX10 = 750; e.nominalRemainingKwhX10 = 513; e.bufferKwhX10 = 38; e.bufferValid = true;
    // (51.3 - 3.8) / (75.0 - 3.8) = 66.7 %
    assert(batterySocFromEnergyPure(e, soc) && soc == 667);
    // Without a buffer it is the plain ratio: 68.4 %.
    e.bufferValid = false;
    assert(batterySocFromEnergyPure(e, soc) && soc == 684);
    // Below the buffer clamps to 0, not negative.
    e.bufferValid = true; e.nominalRemainingKwhX10 = 20;
    assert(batterySocFromEnergyPure(e, soc) && soc == 0);
    // Full clamps to 100.0.
    e.nominalRemainingKwhX10 = 750;
    assert(batterySocFromEnergyPure(e, soc) && soc == 1000);
    // Degenerate inputs.
    e.fullPackKwhX10 = 0;
    assert(!batterySocFromEnergyPure(e, soc));
    e.fullPackKwhX10 = 30; e.bufferKwhX10 = 30;
    assert(!batterySocFromEnergyPure(e, soc));
  }

  // ---- Health -------------------------------------------------------------
  {
    uint16_t raw = 0, shown = 0;
    // 72.9 / 78.8 = 92.5 %
    assert(batteryHealthPure(729, 788, true, raw, shown) == BATTERY_STATUS_OK);
    assert(raw == 925 && shown == 925);
    // New pack reads above nameplate: raw kept, shown capped at 100.0.
    assert(batteryHealthPure(800, 788, true, raw, shown) == BATTERY_STATUS_OK);
    assert(raw == 1015 && shown == 1000);
    // No baseline.
    assert(batteryHealthPure(729, 0, false, raw, shown) == BATTERY_STATUS_NO_BASELINE);
    assert(raw == 0 && shown == 0);
    // Two frames describing different packs.
    assert(batteryHealthPure(300, 788, true, raw, shown) == BATTERY_STATUS_INCONSISTENT);
    assert(batteryHealthPure(1000, 788, true, raw, shown) == BATTERY_STATUS_INCONSISTENT);
    assert(batteryHealthPure(0, 788, true, raw, shown) == BATTERY_STATUS_NO_DATA);
  }

  // ---- Freshness, bus filter, names ---------------------------------------
  {
    assert(!batteryFreshPure(false, 0, 100));
    assert(batteryFreshPure(true, 1000, 1000 + BATTERY_FRESH_MS));
    assert(!batteryFreshPure(true, 1000, 1001 + BATTERY_FRESH_MS));
    // millis() wrap.
    assert(batteryFreshPure(true, 0xFFFFFF00u, 0x00000100u));

    assert(batteryObserveBusPure(0, 0x292) && batteryObserveBusPure(0, 0x352));
    assert(!batteryObserveBusPure(1, 0x292) && !batteryObserveBusPure(2, 0x352));
    assert(!batteryObserveBusPure(0, 0x293));

    for (uint8_t s = 0; s <= BATTERY_STATUS_NO_BASELINE; s++)
      assert(strcmp(batteryStatusNamePure(s), "UNKNOWN") != 0);
  }

  printf("battery_pure: all assertions passed\n");
  return 0;
}
