# K60 ColorOS Fix

[![Device](https://img.shields.io/badge/Device-Redmi%20K60%20(mondrian%20%2F%20SM8475)-brightgreen)](#适用范围与前提)
[![ROM](https://img.shields.io/badge/ROM-ColorOS%2017.0.1%20(Android%2017)-blue)](#原厂移植包获取)
[![KSU](https://img.shields.io/badge/KSU%20Module-v3.8-orange)](https://github.com/Lan13443/K60-ColorOS-Fix/releases)
[![LSPosed](https://img.shields.io/badge/LSPosed%20APK-v1.14-purple)](https://github.com/Lan13443/K60-ColorOS-Fix/releases)
[![SELinux](https://img.shields.io/badge/SELinux-Enforcing%20%E2%9C%93-success)](#注意事项与安全说明)

专为 **Redmi K60（`mondrian` / 骁龙 8+ Gen 1 `SM8475`）刷入 ColorOS 17.0.1 移植包** 打造的 **KernelSU + LSPosed 一体化修复与深度优化方案**。

- **100% 面向原厂 ColorOS 17 生效**：不依赖任何第三方美化模块，纯净原厂系统即可吃满全部修复与流畅度提升。
- **纯用户态 / Systemless 方案**：绝不改写 `/system`、`/system_ext`、`/vendor`、`/odm`、`/product` 及任何底层引导分区，全程保持 **`SELinux=Enforcing`**，卸载即无痕还原。

---

## 原厂移植包获取

本模块适配以下原作者发布的 Redmi K60 ColorOS 17.0.1 移植刷机包，请先前往原作者频道获取并刷入底包：

- **原作者刷机包 Telegram 获取链接**：<https://t.me/tahasupdates/62>（`mondrian_ColorOS_17.0.1_tahakeles17` / `CPH2585_17.0.1.200`）

> 感谢移植包原作者的辛勤付出，本项目仅针对该包在 Redmi K60 硬件上的已知 Bug 与流畅度瓶颈进行模块级修复与调优。

---

## v3.8 + v1.14 对比原厂移植包实测提升了多少？

以下数据全部在 **Redmi K60 (`mondrian`) + `ColorOS 17.0.1` 实机** 上通过 `dumpsys gfxinfo`、`atrace`、`logcat` 与内核节点实测对比得出：

| 优化维度 | 原厂移植包（优化前） | 使用本模块后（`KSU v3.8` + `LSP v1.14`） | 实际提升幅度 |
| :--- | :---: | :---: | :---: |
| **解锁进桌面图标飞入动画** | `Launcher` 与 `ColorfulEngine` 锁屏时被限入 `/restricted`；首帧 `traversal 32.9ms`、`P90=11ms`、`P95=13ms`、`Legacy Jank 16.67%` | 零 Fork 瞬时拉入大核专线 `k60_ui (4-7)` + `top-app`；**`P90=6ms`、`P95=8ms`**（稳压 120Hz 单帧 `8.3ms` 内）、**`Missed Vsync=0`** | **P90 耗时 -45%**<br>**传统掉帧 -52%** |
| **刚解锁 `+0.85s` 立刻下拉控制中心** | 掉帧 **`27.4% ~ 33.9%`**<br>`P90 = 31 ~ 40ms`，`Missed Vsync = 21 ~ 27` | 掉帧 **`4.05% ~ 4.53%`**<br>`P50/90/95 = 6 / 12~14 / 17~18ms`，`Missed Vsync = 1 ~ 2` | **掉帧率直降 ~86%**<br>**丢帧削减 92% ~ 95%** |
| **流体岛（流体云）下拉与收回控制/通知中心** | 流体岛激活时下拉/收回掉帧 **`10.07% ~ 18.11%`**（`P90 = 22~26ms`），1s 定时进度刷新撞上手势动画 | 下拉/收回双向瞬时提频 + 550ms `STATIC (-1)` 背景模糊 + `MediaSeedling` 1s 定时刷新滑动期顺延 | **消除手势期位图上传与模糊抢占** |
| **音乐锁屏 → 全景 AOD 熄屏与时钟切换** | `P50=13ms / P90=46ms / P95=85ms`，`Blur` 持续满帧抢占 + 切 60Hz 掉帧 | **`P50=9ms / P90=32ms / P95=48ms`**，**`>15ms` GPU/RE/SF/Blur 卡顿清零**，全程稳 120Hz | **P95 延迟直降 44%**<br>**GPU/模糊卡顿清零** |
| **音乐 + 通知/系统音并行混音发糊** | `libeffectextimpl.so` 竞态导致硬件杜比 ADSP 以 **30~50 次/秒** 疯狂开关斩波（`updateBypassState 1↔0`），听感极糊 | 本机无痕 1 字节精准修复（`0x330c`）+ `post-fs-data.sh` 双 SHA-256 校验挂载，**抖动次数降至 `0`**，保留完整杜比全景声 | **彻底根治并行混音发糊**<br>**50Hz 斩波清零** |
| **全景/全屏 AOD 熄屏与亮屏** | 锁屏/熄屏瞬间 `0x39 ↔ 0x38` 闪屏、亮度断崖突变、60/120Hz 跳频卡顿 | **零闪屏（`NOLP_DELTA = 0`）**、平滑亮度曲线、全程 120Hz 流畅过渡 | **彻底消除闪屏与亮度突变** |
| **重启开机防二屏回弹 & 切后台防黑屏** | 1) AshLooper 超时被压到 38~45s 引发二屏回弹一屏假救砖；2) 开启 USAP 在 Android 17 + Zygisk Next 下引发 AppZygote 死锁黑屏 | 1) 自动守护 AshLooper `timeout >= 85`；2) 保持 USAP 关闭消除 AppZygote 死锁 | **彻底根治假救砖与切后台黑屏** |
| **开机速度 & 重启后 USB/ADB 稳定** | 1) 开机早期 `CameraManager` 同步阻塞；2) `persist.vendor.usb.config=mtp` 导致重启后 `mtp,adb` 锁死掉线 | 1) 异步卸载早期相机注册；2) 开启 USB 调试时自动对齐 `persist.vendor.usb.config=adb` 与开机自愈 | **开机更快 + 重启即连 ADB 不掉线** |
| **反扣锁屏误唤醒 & 小米相机修复** | 反扣反复人脸解锁；水印显示 `POCO F5 Pro`、无实况照片、64MP 拍照全绿反色 | 距离传感器门控拦截反扣误唤醒；水印改 **`Redmi K60`**、恢复**实况照片**、**64MP 软件 JPEG** 成像正常 | **核心硬件与相机 Bug 全修复** |
| **SM8475 场景自适应调度（性能 + 省电）** | 高性能模式不激进、待机小核/GPU 频率偏高、后台与前台抢核 | **亮屏联动系统「高性能模式」**（大核/X2 在线 + 515~710MHz GPU + 1.71GHz DDR）；**熄屏自动回落极致省电底线**（A510 300MHz / X2 休眠 / GPU 220MHz） | **日用激进丝滑 + 熄屏零额外待机耗电** |

---

## 到底修复和优化了什么？（模块架构清单）

### 一、KernelSU 模块：`K60 ColorOS Fix` (`v3.8`)
1. **SM8475 场景自适应 & 熄屏零功耗调度体系（`daemon.sh`）**：
   - **四档自适应调度（`PERF_PROFILE=auto`）**：自动读取 ColorOS 原生「高性能模式」开关（`high_performance_mode_on`）：
     - **亮屏 · 均衡档**：精细标定 WALT / CoreCtl / UClamp 甜点频，流畅省电兼顾；
     - **亮屏 · 高性能档**：X2 超大核 + 3×Gold 全在线零热插拔卡顿、GPU 515MHz 起跳 / 710MHz 唤醒 / `bus_split=0`、DDR 1.71GHz + L3 1.08GHz；
     - **亮屏 · 极致档（`extreme`）**：GPU 645~815MHz / DDR 2.09GHz / L3 1.38GHz 持续拉满；
     - **熄屏 / AOD 待机**：无论开哪一档，熄屏**无条件回落低功耗底线**（小核 300MHz、X2 休眠 `min_cpus=0`、GPU 220MHz + 64ms 快休眠）。
2. **解锁桌面图标飞入 & 流体岛零 Fork 瞬时护盾（`v3.8`）**：
   - 将 `com.android.launcher`（主线程 / `RenderThread` / `hwuiTask0-1`）与 `com.heytap.colorfulengine` 纳入零 Fork 缓存，解锁 `t=0ms` 立刻将其从 `/restricted` 拽入大核+超大核专线 `k60_ui (4-7)` + `top-app (uclamp 80%/65%)` 并持续 2.40s（防止锁屏收起事件 `[757,127,758,2]` 中途降档），新增 `boot+12s` 预建缓存覆盖重启后首次解锁。
   - 同时为通知/控制中心**下拉展开 (`[757,127,758,1]`) 与收回 (`[757,127,758,2]`)** 提供双向零 Fork 提频，并把 `GMS / Athena / Metis` 等唤醒风暴隔离至小核 `0-3`。
3. **本机无痕 1 字节杜比并行混音修复（`customize.sh` + `post-fs-data.sh`，`v3.7`）**：
   - 刷入时仅在校验本机 `/system_ext/lib64/libeffectextimpl.so` SHA-256 精确匹配后，复制一份到模块目录内原地修改 `0x330c` 单字节（`0x14 -> 0x1f`，禁用 `EffectDapController` 跨线程误判 Bypass，完整保留杜比全景声），不分发任何官方闭源库、绝不触碰 `/system_ext`。
   - 新增 `post-fs-data.sh` 双 SHA-256 校验安全挂载 + SUSFS 挂载隐藏，**完美兼容未安装 Metamodule 的 KernelSU-Next 3.x** 与 Magisk / APatch。
4. **系统稳定性与全套底层体检（`daemon.sh` + `system.prop`）**：
   - **防假救砖**：自动守护 AshLooper `timeout >= 85`（防止快速开机后自动缩水到 38~45s 触发二屏回弹一屏）；
   - **防切后台黑屏**：显式保持 USAP 关闭（`dalvik.vm.usap_pool_enabled=false` + `DeviceConfig`），消除 Android 17 + Zygisk Next 下 AppZygote 死锁；
   - **防重启后 ADB 掉线**：当用户已开启 USB 调试时，自动同步 `persist.vendor.usb.config=adb` 防止高通 `init.qcom.usb.rc` 重启写回 `mtp` 锁死 USB（也可在 `config.sh` 设 `KEEP_USB_ADB=1` 强制常驻开发者模式）；
   - **外围体验拉满**：HybridSwap 核心 UI 进程零换出保护、`BlurService` 单窗口上限（`max_active_windows=1`）、TCP BBR、UFS `mq-deadline` + 128KB 预读、ART `speed` 编译永不降级、停用残留孤儿 `mimd-service`；
   - **安全默认温控**：公开版默认 `REMOVE_SYS_THERMAL=0` 保留原厂温控，外挂散热器玩家可在 `config.sh` 一键开启去温控（内核底层高温熔断始终保留）。

### 二、LSPosed 模块：`K60 ColorOS Fix` (`v1.14`)
1. **SystemUI 模糊风暴、解锁与流体岛综合护盾（`v1.10 ~ v1.14`，8/8 Hook）**：
   - **解锁瞬间 & 音乐锁屏/全景 AOD**：在 `SmoothTransitionController`（`prepareSmtWhileGoingToSleepEarly` / `updatePanoramicAodUiState` / `notifyStartedWakingUp`）、`OplusKgdImmersiveController`、`OplusMediaPanelAnimator`、`onUnlockAnimationStarted` 与 `keyguard gone` 瞬间主动切 `STATIC (-1)` 静态背景模糊，彻底消除 `BlurShot` 截屏风暴；
   - **流体岛下拉/收回丝滑护盾**：监听 `PlatformBlurManagerImpl.updateMotionFrequency`、`OplusPanelViewPagerController.initExpanded`、`onPanelExpandedChanged`，在 550ms 下拉/收回手势窗口切静态模糊（静止展开 650ms 后无缝恢复 30fps 动态模糊，音量条不受影响）；同时监听 `MediaSeedling$mainHandler$1.handleMessage`，仅将手势期间撞上的后台 1 秒定时进度刷新（`what == 2`）顺延至滑动结束 60ms 后执行（绝不断链、不延迟真实播放/暂停切歌 `what == 1`）。
2. **音乐锁屏 120Hz 防降频 & BackdropBlur 同帧合并（`v1.11`）**：
   - 阻止 `OplusFrameRateManager` 在音乐锁屏/沉浸插件下把 SystemUI 强降到 60Hz；对 `OplusViewBackgroundRenderEffect` 做 16ms 同帧合并 + 尾帧同步。
3. **SystemUI 解锁后 GPU/字形缓存与强制 GC 防护（`v1.9`）**：
   - 精准拦截解锁与收起通知栏时的非低内存 `trimMemory`（保住 99%+ Skia 字形与 GPU 纹理缓存）以及 `PrimaryBouncerInteractor` / `NotificationShade` 强制 `System.gc()`；真实低内存与字体切换 100% 放行。
4. **全景 AOD 零闪屏与亮度曲线修复 + 反扣防误触 + 开机相机异步提速（`system_server`）**：
   - 针对 K60 华星 `m11a_42_02_0a` 非 LTPO 面板对齐 `DBV 252 / 20` 亮度与 120Hz 投票；给抬起唤醒/人脸解锁加距离传感器贴近门控；将开机早期阻塞 `system_server` 的 `CameraManager` 注册卸载到异步线程。
5. **小米相机三大修复（`com.android.camera`）**：
   - 水印 `POCO F5 Pro` → **`Redmi K60`**、开启**实况照片 (LiveShot)**、**64MP 模式软编 JPEG** 修复全绿/反色损坏。
6. **可选：来通知深度闪避（`AudioDuckClarity`） & `ColorOSEnhance` 兼容节流**：
   - `CRISP_NOTIF_DUCK` 默认 `0`（配合 v3.7+ 底层杜比修复实现清晰自然并行混音；若偏好通知时压低音乐 `-26dB/220ms` 可在 `config.sh` 改为 `1`）；
   - 如安装了 `ColorOSEnhance`，自动启用 `GlassEffectHelper` 同帧合并与空闲泄漏防护；未安装则自动无害跳过。

---

## 安装与使用方法

### 适用范围与前提
- **机型**：Redmi K60（`mondrian` / `23013RK75C` / `SM8475`）
- **底包**：`mondrian_ColorOS_17.0.1_tahakeles17`（`CPH2585_17.0.1.200`）
- **Root 环境**：KernelSU / KernelSU-Next（有无 Metamodule 均支持）/ Magisk + Zygisk + LSPosed

### 4 步安装
1. 前往 **[Releases 页面](https://github.com/Lan13443/K60-ColorOS-Fix/releases)** 下载最新版本两个文件：
   - KernelSU 模块包：`K60-ColorOS-Fix-KSU-v3.8.zip`
   - LSPosed 模块包：`K60ColorOSFix-LSPosed-v1.14.apk`
2. 在 KernelSU / KernelSU-Next / Magisk 中本地刷入 `K60-ColorOS-Fix-KSU-v3.8.zip`（暂时不要重启）。
3. 手动点击安装 `K60ColorOSFix-LSPosed-v1.14.apk`，并在 **LSPosed 管理器 → 模块 → `K60 ColorOS Fix`** 中启用并勾选 **3 个作用域**：
   - ✅ **系统框架**（`android`）
   - ✅ **系统界面**（`com.android.systemui`）
   - ✅ **相机**（`com.android.camera`）
4. **重启手机**，所有底层调优、并行混音补丁、流体岛与解锁流畅度优化全部自动生效。

> **小提示**：
> - 若希望两个媒体 App（如音乐 + 游戏/视频）同时出声不互相暂停，可在系统 **设置 → 声音与振动 → 多应用音量** 中开启开关。
> - 首次刷完推荐执行一次核心 UI AOT 编译（约 30 秒，后续已由 `system.prop` 保证永不降级）：
>   ```sh
>   su -c "cmd package compile -m speed -f com.android.systemui com.android.launcher com.oplus.blur com.heytap.colorfulengine com.k60.colorosfix"
>   ```

---

## 进阶配置（`/data/adb/modules/k60_coloros17_aio/config.sh`）

升级模块时自动保留用户配置；点击 KernelSU 模块列表中的 **「操作 (Action)」** 按钮可一键切换全景 AOD 亮度档位（`明亮清晰 DBV 252` ↔ `低亮护眼 DBV 20`）：

```sh
AOD_DOZE_LEVEL=1              # 1=明亮清晰(DBV 252), 2=低亮护眼(DBV 20)
LOCK_120HZ=1                  # 1=锁定 120Hz 防非 LTPO 闪屏, 0=恢复动态刷新率
TRANSITION_BOOST=1            # 1=开启 AOD/解锁图标飞入/通知控制中心下拉收回零 Fork 瞬时加速
APP_LAUNCH_BOOST=1            # 1=开启 0.70s 应用冷热启动爆发加速
SM8475_CUSTOM_SCHED=1         # 1=开启骁龙 8+ Gen 1 场景自适应调度
PERF_PROFILE=auto             # auto=联动系统高性能开关; balanced=均衡; performance=激进; extreme=极致(熄屏均回落省电)
REMOVE_SYS_THERMAL=0          # 默认 0 保留原厂温控；改 1 可解除系统层温控（仅限搭配散热背夹！）
AOD_SKIP_LPM_WHEN_BL_ACTIVE=1 # 1=全景 AOD 跳过 0x39<->0x38 硬件切换彻底消除闪屏
CRISP_NOTIF_DUCK=0            # 0=清晰自然并行混音(推荐); 1=来通知时深度压低音乐 -26dB/220ms
ASHLOOPER_MIN_TIMEOUT=85      # 防止 AshLooper 超时过短引发假救砖（0=不干预）
KEEP_USB_ADB=0                # 0=仅在已开 USB 调试时修复重启掉线; 1=强制常驻开发者模式与 ADB
```

- **外挂散热器去温控开启方法**：将 `config.sh` 中 `REMOVE_SYS_THERMAL=0` 改为 `1`；如还需关闭系统温控降亮/降帧属性，可取消 `/data/adb/modules/k60_coloros17_aio/system.prop` 第 6 节的 4 行注释后重启（内核硬件高温熔断保护始终保留）。

---

## 注意事项与安全说明

1. **严禁跨机型刷入**：本模块针对 **Redmi K60 (`mondrian` / `taro`)** 硬件参数定制，安装脚本内置 `ro.board.platform == taro` 硬校验，非 K60 会自动中止。
2. **底包版本校验**：杜比并行混音补丁在刷入和开机挂载阶段均有**输入 + 输出双 SHA-256 严格校验**，若底包版本不同会自动安全跳过；LSPosed 所有 Hook 均有 `findClassIfExists + try/catch` 兜底，不会引发卡开机或崩溃。
3. **无痕卸载与隐私安全**：
   - 全程不触碰只读系统与引导分区，保持 `SELinux=Enforcing`；停用/卸载模块或进入 KSU 安全模式重启即可 100% 恢复原厂状态。
   - 公开版已移除全部个人密钥与本机配置，且不分发任何厂商闭源二进制，源码完全透明开放。

---

## 许可证

MIT License — Author: **Lan1344** ([GitHub @Lan13443](https://github.com/Lan13443))
