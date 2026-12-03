// Host test for service_settings.h (eapnr4): 0x331 per-frame rewrite + Model Y L guard.
//   c++ -std=c++17 -Wall -Wextra -o /tmp/t tests/test_service_settings_echo.cpp && /tmp/t
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

using portMUX_TYPE = int;
using esp_err_t = int;
#define portMUX_INITIALIZER_UNLOCKED 0
#define portENTER_CRITICAL(m) ((void)(m))
#define portEXIT_CRITICAL(m) ((void)(m))
#define pdMS_TO_TICKS(x) (x)
constexpr int pdTRUE = 1, ESP_OK = 0, ESP_ERR_INVALID_STATE = 0x103, ESP_ERR_TIMEOUT = 0x107;
constexpr uint8_t P4_BODY = 0, P4_CHASSIS = 1, P4_PARTY = 2;

static uint32_t fakeNow = 1000;
static uint32_t millis() { return fakeNow; }
static bool held = false, mutexBusy = false;
static int canTxBarrierMutex = 1;
static int xSemaphoreTake(int, int) { if (held || mutexBusy) return 0; held = true; return 1; }
static void xSemaphoreGive(int) { assert(held); held = false; }
static bool canTxAdministrativeHold = false, passive = false, allRunning = true, admission = true, isYl = false;
static bool canUsbPassive() { return passive; }
static bool p4CanAllRunning() { return allRunning; }
static uint8_t p4CanBusB() { return P4_CHASSIS; }
static bool twaiNonSummonAdmissionOpen() { return admission; }
static bool activeProfileIsYl() { return isYl; }
static struct { uint32_t epoch = 7; } canTxBarrierState;
static uint32_t canTxEpochSnapshot() { return canTxBarrierState.epoch; }

struct CanFrame { uint8_t bus = 0; uint32_t can_id = 0; uint8_t can_dlc = 0; uint8_t data[8] = {}; };
static int sent = 0; static esp_err_t nextErr = ESP_OK; static CanFrame last;
static esp_err_t p4CanSendFrame(const CanFrame *f) { assert(held); last = *f; sent++; return nextErr; }

static bool savedRestore = false, writeOk = true;
struct Preferences {
  bool begin(const char *, bool) { return true; }
  void end() {}
  bool getBool(const char *, bool) { return savedRestore; }
  size_t putBool(const char *, bool v) { if (!writeOk) return 0; savedRestore = v; return sizeof(bool); }
};

#include "../service_settings.h"

static void reset() {
  chinaRestoreEnabled = true; chinaRestoreTxOk = chinaRestoreTxFail = 0;
  chinaRestoreAlready = chinaRestoreBusy = chinaRestoreGated = 0;
  chinaRestoreLastTxMs = 0; chinaRestoreLastStock0 = 0;
  sent = 0; nextErr = ESP_OK; isYl = false; mutexBusy = false; passive = false;
  canTxAdministrativeHold = false; allRunning = true; admission = true; fakeNow = 1000;
}

int main() {
  const uint8_t stock[6] = {0x09, 0x22, 0x33, 0x44, 0x55, 0x66};   // car says "banned"
  const uint8_t already[6] = {0x5B, 0x22, 0x33, 0x44, 0x55, 0x66};  // low 6 bits already 0x1B

  // Rewrites a stock frame, keeps the top two bits, counts the stock byte.
  reset();
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(sent == 1 && last.bus == P4_CHASSIS && last.can_id == 0x331 && last.can_dlc == 6);
  assert(last.data[0] == 0x1B && memcmp(last.data + 1, stock + 1, 5) == 0);
  assert(chinaRestoreTxOk == 1 && chinaRestoreLastTxMs == fakeNow && chinaRestoreLastStock0 == 0x09);
  uint8_t top[6]; memcpy(top, stock, 6); top[0] = 0xC9;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, top, 7, fakeNow);
  assert(last.data[0] == 0xDB);

  // Car already sends the target value: no duplicate frame.
  reset();
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, already, 7, fakeNow);
  assert(sent == 0 && chinaRestoreAlready == 1 && chinaRestoreTxOk == 0);

  // Model Y L: never rewrites, and the switch cannot be turned on.
  reset(); isYl = true;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(sent == 0 && !chinaRestoreActive());
  chinaRestoreEnabled = false;
  const char *note = nullptr;
  assert(!serviceSettingsSetRestore(true, note) && strcmp(note, "profile-unsupported") == 0 && !chinaRestoreEnabled);
  // ...but turning it off is always allowed.
  chinaRestoreEnabled = true;
  assert(serviceSettingsSetRestore(false, note) && !chinaRestoreEnabled);

  // Disabled: nothing at all, not even counters.
  reset(); chinaRestoreEnabled = false;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(sent == 0 && chinaRestoreBusy == 0 && chinaRestoreGated == 0 && chinaRestoreAlready == 0);

  // Lock busy is counted as busy (yield), not as a failure.
  reset(); mutexBusy = true;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(sent == 0 && chinaRestoreBusy == 1 && chinaRestoreTxFail == 0);

  // Gates closed: counted as gated.
  reset(); passive = true;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(sent == 0 && chinaRestoreGated == 1);
  reset();
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 6, fakeNow);          // stale epoch
  assert(sent == 0 && chinaRestoreGated == 1);
  reset();
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow - 200);    // frame older than 100 ms
  assert(sent == 0 && chinaRestoreGated == 1);

  // TX queue full is busy; any other error is a failure.
  reset(); nextErr = ESP_ERR_TIMEOUT;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(chinaRestoreBusy == 1 && chinaRestoreTxFail == 0 && chinaRestoreLastTxMs == 0);
  reset(); nextErr = ESP_ERR_INVALID_STATE;
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, stock, 7, fakeNow);
  assert(chinaRestoreTxFail == 1 && chinaRestoreLastTxMs == 0);

  // Wrong bus / ID / length / null are ignored without counting.
  reset();
  chinaRestoreEcho(P4_PARTY, 0x331, 6, stock, 7, fakeNow);
  chinaRestoreEcho(P4_CHASSIS, 0x332, 6, stock, 7, fakeNow);
  chinaRestoreEcho(P4_CHASSIS, 0x331, 8, stock, 7, fakeNow);
  chinaRestoreEcho(P4_CHASSIS, 0x331, 6, nullptr, 7, fakeNow);
  assert(sent == 0 && chinaRestoreBusy == 0 && chinaRestoreGated == 0 && chinaRestoreAlready == 0);

  // Save failure is reported and leaves the state alone.
  reset(); chinaRestoreEnabled = false; writeOk = false;
  assert(!serviceSettingsSetRestore(true, note) && strcmp(note, "save-failed") == 0 && !chinaRestoreEnabled);
  writeOk = true;
  assert(serviceSettingsSetRestore(true, note) && chinaRestoreEnabled && savedRestore);

  assert(!held);
  printf("service_settings echo: all assertions passed\n");
  return 0;
}
