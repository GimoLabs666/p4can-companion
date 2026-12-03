#pragma once
static portMUX_TYPE serviceSettingsMux=portMUX_INITIALIZER_UNLOCKED;
static bool chinaRestoreEnabled=false;
static uint32_t chinaRestoreTxOk=0,chinaRestoreTxFail=0;
// eapnr4 诊断：逐帧改写为什么没发、最近一次发出的时间与车端原值。
// 车端已经是目标值（不用改）、屏障锁忙（让位）、门未开（挂起 / 被动 / epoch / 超时）分开计数，
// 不再都混进 fail。排查「挂 P 档随机重启」时能直接看出逐帧改写到底发了多少。
static uint32_t chinaRestoreAlready=0,chinaRestoreBusy=0,chinaRestoreGated=0;
static uint32_t chinaRestoreLastTxMs=0;
static uint8_t chinaRestoreLastStock0=0;

// 0x331 DAS_autopilotConfig 只在 Standard 3/Y（Body+Chassis）上经过实车确认。
// Model Y L 的控制器分工不同（P4_CHASSIS 上跑的是 BODY 流量），0x331 的路由与字段语义都没验证过：
// 不改写、不补发、不允许打开开关。
static inline bool chinaRestoreProfileSupported(){return !activeProfileIsYl();}

static void serviceSettingsLoad(){Preferences p;if(p.begin("features",true)){chinaRestoreEnabled=p.getBool("chinaRestore",false);p.end();}}
// 失败时 note 说明原因：profile-unsupported / busy / save-failed。关闭总是允许。
static bool serviceSettingsSetRestore(bool enabled,const char *&note){
  note="applied";
  if(enabled&&!chinaRestoreProfileSupported()){note="profile-unsupported";return false;}
  if(!canTxBarrierMutex||xSemaphoreTake(canTxBarrierMutex,pdMS_TO_TICKS(100))!=pdTRUE){note="busy";return false;}
  Preferences p;bool saved=false;
  if(p.begin("features",false)){saved=p.putBool("chinaRestore",enabled)==sizeof(bool);p.end();}
  if(saved){portENTER_CRITICAL(&serviceSettingsMux);chinaRestoreEnabled=enabled;portEXIT_CRITICAL(&serviceSettingsMux);}
  xSemaphoreGive(canTxBarrierMutex);
  if(!saved)note="save-failed";
  return saved;
}
// 恢复是否真正生效：开关已打开且车型受支持。eapnr 补发也以此为前提。
static inline bool chinaRestoreActive(){
  portENTER_CRITICAL(&serviceSettingsMux);const bool on=chinaRestoreEnabled;portEXIT_CRITICAL(&serviceSettingsMux);
  return on&&chinaRestoreProfileSupported();
}
// One enqueue attempt per explicit click; no saved entry request or retry.
static esp_err_t serviceSettingsEnter(){
  const uint32_t epoch=canTxEpochSnapshot();
  if(!canTxBarrierMutex||xSemaphoreTake(canTxBarrierMutex,pdMS_TO_TICKS(100))!=pdTRUE)return ESP_ERR_INVALID_STATE;
  esp_err_t err=ESP_ERR_INVALID_STATE;
  if(!canTxAdministrativeHold&&!canUsbPassive()&&p4CanAllRunning()&&epoch!=0u&&epoch==canTxBarrierState.epoch&&(p4CanBusB()!=P4_BODY||twaiNonSummonAdmissionOpen())){
    CanFrame out;out.bus=P4_BODY;out.can_id=0x339u;out.can_dlc=8;memset(out.data,0,sizeof(out.data));out.data[5]=0x80u;
    err=p4CanSendFrame(&out);
  }
  xSemaphoreGive(canTxBarrierMutex);return err;
}
// ModelY_CH: DAS_autopilot bits0..2, DAS_autopilotBase bits3..5.
static inline void chinaRestoreCount(uint32_t &counter){portENTER_CRITICAL(&serviceSettingsMux);counter++;portEXIT_CRITICAL(&serviceSettingsMux);}
static void chinaRestoreEcho(uint8_t bus,uint32_t id,uint8_t dlc,const uint8_t *data,uint32_t epoch,uint32_t ms){
  if(bus!=P4_CHASSIS||id!=0x331u||dlc!=6u||!data)return;
  if(!chinaRestoreActive())return;
  // 车端这一帧已经是目标值：再发一份一模一样的帧没有意义，只会让总线上的 0x331 多一倍。
  if((data[0]&0x3Fu)==0x1Bu){chinaRestoreCount(chinaRestoreAlready);return;}
  if(!canTxBarrierMutex||xSemaphoreTake(canTxBarrierMutex,0)!=pdTRUE){chinaRestoreCount(chinaRestoreBusy);return;}
  if(!canTxAdministrativeHold&&!canUsbPassive()&&p4CanAllRunning()&&epoch!=0u&&epoch==canTxBarrierState.epoch&&(uint32_t)((uint32_t)millis()-ms)<=100u&&(bus!=p4CanBusB()||twaiNonSummonAdmissionOpen())){
    CanFrame out;out.bus=bus;out.can_id=id;out.can_dlc=dlc;memcpy(out.data,data,dlc);out.data[0]=(out.data[0]&0xC0u)|0x1Bu;
    const esp_err_t err=p4CanSendFrame(&out);
    const uint32_t now=(uint32_t)millis();
    portENTER_CRITICAL(&serviceSettingsMux);
    if(err==ESP_OK){chinaRestoreTxOk++;chinaRestoreLastTxMs=now?now:1u;chinaRestoreLastStock0=data[0];}
    else if(err==ESP_ERR_TIMEOUT)chinaRestoreBusy++;
    else chinaRestoreTxFail++;
    portEXIT_CRITICAL(&serviceSettingsMux);
  }else{
    chinaRestoreCount(chinaRestoreGated);
  }
  xSemaphoreGive(canTxBarrierMutex);
}
