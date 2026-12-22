# m2392 SoundTrigger Stage-1 Model for Super XiaoAI

- `XiaoAiTongXueMi.udm` (`69,816` bytes, SHA-256 verified at build time):
  Kalama (SM8550) EAI2 v2.12 Stage-1 (`PDK6_1st_stage`) wakeup model for
  "小爱同学", extracted from Xiaomi 13 Ultra (`ishtar`, SM8550) `XiaoAiTongXue.uim`.
- Installed to `/odm/etc/XiaoAiTongXueMi.udm` (`0644`, `vendor_configs_file`),
  which `com.miui.voicetrigger` reads directly into `KeyphraseSoundModel`.
- Paired with:
  1. `resourcemanager_kalama_qrd.xml`: `QC_VOICE_UI` PDK-only `stream_config`
     for Xiaomi vendor UUID `61696d69-30f2-11e6-b0ac-40a8f03d3f1b` (LPI
     `DUAL_MIC_16KHZ_16BIT_FFNS` / NLPI `DUAL_MIC_16KHZ_16BIT_FFECNS`) and
     `enable_debug_dumps="false"`.
  2. `work/hyperos4_port/lib/patch_pal_st_lab.py`: patches `libar-pal.so`
     `SVAInterface::GenerateCallbackEvent()` so PAL retains the FTRT keyword
     audio buffer (`read_offset_ = 0`) when `VoiceTrigger` passes standard
     `RecognitionConfig(captureRequested=true, data=null)`.
