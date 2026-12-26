# K60 ColorOS Fix Configuration (editable anytime; preserved across upgrades)
# AOD_DOZE_LEVEL: 1 = 明亮清晰 (DBV 252), 2 = 低亮护眼 (DBV 20)
AOD_DOZE_LEVEL=1
# LOCK_120HZ: 1 = 锁定 120Hz 防非 LTPO 面板 60/120Hz 跳变闪屏, 0 = 恢复动态刷新率
LOCK_120HZ=1
# TRANSITION_BOOST: 1 = 开启电源键/熄屏AOD/亮屏与通知控制中心零 Fork 瞬时加速
TRANSITION_BOOST=1
# APP_LAUNCH_BOOST: 1 = 开启 0.65s 零 Fork 应用启动爆发加速（冷热启动更快，日常空闲零功耗）
APP_LAUNCH_BOOST=1
# SM8475_CUSTOM_SCHED: 1 = 开启骁龙 8+ Gen 1 (SM8475) 专属日用流畅+省电大小核/GPU/总线调优
SM8475_CUSTOM_SCHED=1
# REMOVE_SYS_THERMAL: 0 = 默认保留系统原厂温控（推荐日常使用）; 1 = 停用系统层温控 (horae/mi_thermald/tk_thermctl，仅限搭配外挂散热器使用，内核硬件温控仍保留)
REMOVE_SYS_THERMAL=0
# AOD_LPM_SETTLE_STEPS: 经典非全景 AOD (bl=0) 进入硬件 LPM 前的等待步数 (每步 50ms, 默认 9 = 450ms)
AOD_LPM_SETTLE_STEPS=9
# AOD_SKIP_LPM_WHEN_BL_ACTIVE: 1 = 全景 AOD 背光已在位(DBV 252/20)时跳过硬件 doze_brightness 切换，彻底消除 0x39<->0x38 闪屏（bl=0 时自动兜底）
AOD_SKIP_LPM_WHEN_BL_ACTIVE=1