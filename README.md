# K60 ColorOS Fix

[![Device](https://img.shields.io/badge/Device-Redmi%20K60%20(mondrian%20%2F%20SM8475)-brightgreen)](#适用范围与前提)
[![ROM](https://img.shields.io/badge/ROM-ColorOS%2017.0.1%20(Android%2017)-blue)](#原厂移植包获取)
[![KSU](https://img.shields.io/badge/KSU%20Module-v3.5-orange)](https://github.com/Lan13443/K60-ColorOS-Fix/releases)
[![LSPosed](https://img.shields.io/badge/LSPosed%20APK-v1.10-purple)](https://github.com/Lan13443/K60-ColorOS-Fix/releases)
[![SELinux](https://img.shields.io/badge/SELinux-Enforcing%20%E2%9C%93-success)](#安全与底层原则)

专为 **Redmi K60（`mondrian` / 骁龙 8+ Gen 1 `SM8475`）刷入 ColorOS 17.0.1 移植包** 打造的 **KernelSU + LSPosed 一体化修复与深度优化方案**。

采用**纯用户态 / Systemless 方案**：不修改 `/system`、`/vendor`、`/odm`、`/product` 及任何底层引导分区，全程保持 **`SELinux=Enforcing`**，卸载即可无痕还原。

---

## 原厂移植包获取

本模块适配以下原作者发布的 Redmi K60 ColorOS 17.0.1 移植刷机包，请先前往原作者频道获取并刷入底包：

- **原作者刷机包 Telegram 获取链接**：<https://t.me/tahasupdates/62>（`mondrian_ColorOS_17.0.1_tahakeles17` / `CPH2585_17.0.1.200`）

> 感谢移植包原作者的辛勤付出，本项目仅针对该包在 Redmi K60 硬件上的已知 Bug 与流畅度瓶颈进行模块级修复与调优。

---

## 对比原厂移植包提升了多少？（实测数据）

以下全部数据均在 **Redmi K60 (`mondrian`) + `ColorOS 17.0.1` 实机** 上通过 `dumpsys gfxinfo`、`atrace`、`logcat` 与系统节点实测对比得出：

| 优化维度 | 原厂移植包（优化前） | 使用本模块后（`KSU v3.5` + `LSP v1.10`） | 实际提升幅度 |
| :--- | :---: | :---: | :---: |
| **刚解锁 `+0.85s` 立刻下拉控制中心** | 掉帧 **`27.4% ~ 33.9%`**<br>`P90 = 31 ~ 40ms`，`Missed Vsync = 21 ~ 27` | 掉帧 **`4.05% ~ 5.44%`**<br>`P50/90/95 = 6 / 12~13 / 17ms`，`Missed Vsync = 1 ~ 2` | **掉帧率直降 ~86%**<br>**丢帧削减 92% ~ 95%** |
| **刚解锁 `+0.85s` 立刻下拉通知中心** | 明显卡顿掉帧 | 掉帧 **`6.62%`**<br>`P50/90 = 6 / 14ms`，`Slow uploads = 1` | **全程跟手丝滑** |
| **解锁后 `+3.0s / +12.0s` 下拉控制中心** | 掉帧 **`15.15%`**（`P90 = 30ms`）<br>解锁瞬间 Skia 字形缓存被清空至 **`9.26 KB`** | 掉帧 **`5.26% ~ 6.98%`**（`P50/90 = 5~8 / 11~16ms`）<br>`Glyph Cache` 跨锁屏稳保持 **`13.6 MB`** | **掉帧率降 65%**<br>**缓存命中率保底 99%+** |
| **下拉控制中心 `SurfaceFlinger` 截屏风暴** | **`81 ~ 85` 次** `captureLayers` / 1.1s | **`7 ~ 8` 次**（刚解锁） / **`11` 次**（稳态） | **模糊截屏负载暴降 91%** |
| **全景/全屏 AOD 熄屏与亮屏** | 锁屏/熄屏瞬间出现 **`0x39 ↔ 0x38` 闪屏**、<br>亮度断崖突变、60/120Hz 切频卡顿 | **零闪屏（`NOLP_DELTA = 0`）**、<br>平滑亮度过渡、全程 120Hz 无掉帧 | **彻底消除闪屏与亮度突变** |
| **开机速度** | 早期启动 `CameraManager` 同步注册阻塞主流程 | 异步卸载早期阻塞注册 + 去重防重入 | **显著缩短开机至锁屏耗时** |
| **反扣锁屏误唤醒与人脸解锁循环** | 手机反扣锁屏后反复触发抬起唤醒与人脸解锁失败 | 距离传感器门控拦截贴近状态误触发 | **彻底根治反扣耗电与亮屏循环** |
| **小米相机功能修复** | 水印显示 `POCO F5 Pro`、无实况照片选项、<br>64MP 模式拍出全绿/反色损坏图 | 水印修正为 **`Redmi K60`**、恢复**实况照片 (LiveShot)**、<br>**64MP 软件 JPEG 编码**成像色彩完全正常 | **相机核心 Bug 全部修复** |
| **SM8475 日用流畅度与待机功耗** | 后台与前台抢核、待机小核/GPU 频率偏高、无 USAP | 精准大/中核调度 + **待机低功耗底线**（A510 300MHz /<br>X2 自动休眠 `min_cpus=0` / GPU 220MHz / BBR / USAP） | **启动与滑动更快，待机零额外耗电** |

---

## 到底修复和优化了什么？（核心原理一览）

### 一、LSPosed 模块：`K60 ColorOS Fix` (`v1.10`)
1. **SystemUI 解锁后 GPU/字形缓存与强制 GC 防护（`v1.9`）**：
   - ColorOS 17 原生会在每次解锁（`keyguard gone`）和收起通知栏（`notificationshade gone`）时调用 `OplusSysUiSchedMgr.trimMemory` 与 `WindowManagerGlobal.trimMemory(20)`，清空 99.7% 的 Skia 字形缓存和 GPU 纹理缓存，并因 SystemUI 正常常驻内存（~440MB > 350MB 阈值）每次解锁都强行触发 `Runtime.gc()` / 双次 `System.gc()`。
   - 本模块仅精准拦截日常无压力场景的缓存清空与强制 GC，真实低内存（`RUNNING_LOW/CRITICAL` 等）与切换字体刷新 100% 放行。
2. **SystemUI 120Hz `BlurShot` 模糊截屏风暴治理（`v1.10`）**：
   - 原生 `PlatformBlurManagerImpl` 在下拉瞬间（`panelExpandBoost=true`）将模糊采样拉满到 `MOTION_120 (8ms)`。刚解锁 3 秒内动态壁纸与桌面图标飞入动画持续出帧，触发 1.1 秒内 `85` 次全屏截屏模糊，导致 `RenderThread::prepareTree` 单帧卡死 `15ms`、主线程阻塞 `26ms`。
   - **修复策略**：解锁后 `0 ~ 3.0s` 内下拉通知/控制中心自动切换为 `STATIC (-1)` 单帧高清静态毛玻璃（3.1 秒后若面板仍开启自动无缝恢复 30FPS 动态模糊）；日常在视频/游戏界面下拉时将 `120FPS (1)` 限流为 `30FPS (4)`；音量条模糊不受影响。
3. **全景 AOD 零闪屏与亮度平滑过渡（`system_server`）**：
   - 针对 K60 华星非 LTPO 120Hz 面板（`m11a_42_02_0a`）对齐 `doze-hbm (DBV 252)` / `doze-lbm (DBV 20)` 亮度曲线并升级 AOD 过渡刷新率投票至 120Hz，消除亮度断崖突变与 60/120Hz 切频掉帧。
4. **反扣防误触修复 + 开机相机注册异步提速（`system_server`）**：
   - 给 `WakeGestureListener` / `TkPickup` 增加距离传感器贴近拦截；将开机早期同步阻塞 `system_server` 的 `CameraManager` 回调注册安全卸载到后台线程。
5. **小米相机三大修复（`com.android.camera`）**：
   - 机型水印 `POCO F5 Pro` → **`Redmi K60`**；
   - 开启**实况照片（LiveShot）**开关；
   - 接管 `VirtualCameraReprocessor` 的 64MP 管线走软件 JPEG 编码，修复 64MP 照片全绿/反色损坏。
6. **ColorOSEnhance 渲染同帧节流（`com.android.systemui`）**：
   - 如安装了 `ColorOSEnhance`，对 `GlassEffectHelper.refreshRenderEffect` 做 16ms 同帧合并与尾帧同步，消除自定义大时钟/毛玻璃引发的额外掉帧；未安装则自动无害跳过。

### 二、KernelSU 模块：`K60 ColorOS Fix` (`v3.5`)
1. **SM8475（骁龙 8+ Gen 1）日用流畅 + 省电调度体系**：
   - 针对 TSMC 4nm 工艺精细标定三集群 WALT / CoreCtl / UClamp 参数：小核解锁 `300MHz` 真低频底线、大核 `1651MHz` 高能效甜点频、超大核 X2 空闲自动归零（`min_cpus=0`），Adreno 730 GPU `220MHz` 休眠底线 + `64ms` 快休眠。
   - **零 Fork 事件驱动瞬时加速**：解锁瞬间、电源键/AOD 切换、下拉控制/通知中心（`panel_open`）、应用冷热启动时在 `<0.5ms` 内通过精准 `cpuset + UClamp` 护航 `SystemUI / SurfaceFlinger / BlurService`，并把 `GMS / Athena / Metis` 等解锁唤醒风暴隔离至小核，平时 0% 空闲 CPU 占用。
2. **原生属性优化（`system.prop`）**：
   - `persist.systemui.trim.memory.value=-1`、`trim.cache.value=-1`、`unlock.clean.max.count=0`（原生协同保留 SystemUI 缓存）；
   - `persist.sys.oplus.blur.max_active_windows=1`（按 `BlurService` 原生优先级 `控制中心(0) > 音量(1) > 桌面(2)`，打开控制中心时自动暂停被遮挡的桌面冗余模糊，消除双窗口并发争抢）；
   - 开启 **USAP** 应用进程池加速冷启动、**TCP BBR** 拥塞控制、UFS `mq-deadline` 调度、HybridSwap 核心 UI 进程防换出、ART `bg-dexopt=speed` 且 10 年不降级、关闭 `SurfaceFlinger` 调试追踪开销。
3. **安全默认：保留系统原厂温控（支持散热背夹玩家手动解锁）**：
   - 公开版默认 **`REMOVE_SYS_THERMAL=0`**，完整保留原厂系统温控，日常游戏/充电无过热风险。
   - 若你使用外挂散热器需要解除系统温控，请参考下方「进阶配置」。

---

## 安装与使用方法

### 前提环境
- 设备：**Redmi K60 (`mondrian` / 23013RK75C)**
- 系统：**`mondrian_ColorOS_17.0.1_tahakeles17`（`CPH2585_17.0.1.200`）**
- Root 框架：**KernelSU / KernelSU-Next / Magisk** + **Zygisk + LSPosed**

### 安装步骤（4 步搞定）
1. **前往 [Releases 页面](https://github.com/Lan13443/K60-ColorOS-Fix/releases) 下载两个文件**：
   - KernelSU 模块包：`K60-ColorOS-Fix-KSU-v3.5.zip`
   - LSPosed 模块安装包：`K60ColorOSFix-LSPosed-v1.10.apk`
2. **刷入 KernelSU 模块**：
   - 打开 KernelSU / KernelSU-Next 管理器 → 模块 → 从本地安装 `K60-ColorOS-Fix-KSU-v3.5.zip`（暂时不要重启）。
3. **安装并激活 LSPosed 模块**（国行 ColorOS 安装器会拦截模块内静默安装，因此建议手动安装 APK）：
   - 直接点击安装 `K60ColorOSFix-LSPosed-v1.10.apk`；
   - 打开 **LSPosed 管理器** → 模块 → 启用 **`K60 ColorOS Fix`** → **手动勾选以下 3 个作用域**：
     - ✅ **系统框架**（`android`）
     - ✅ **系统界面**（`com.android.systemui`）
     - ✅ **相机**（`com.android.camera`）
4. **重启手机**，全部修复与调度优化自动生效。

（当然如果你觉得刷入有用帮到了你可以点个免费的Star支持一下）

### 可选加分项：首次刷完执行核心系统 App AOT 编译（强烈推荐）
模块已通过 `system.prop` 确保后续自动编译为 `speed` 且永不降级；如果你想刷完**立刻**获得最高流畅度，可在重启后通过 ADB 或 Root 终端执行一次（约 30 秒）：
```sh
su -c "cmd package compile -m speed -f com.android.systemui com.android.launcher com.oplus.blur com.k60.colorosfix"
```

---

## 进阶配置（`/data/adb/modules/k60_coloros17_aio/config.sh`）

所有开关均可随时编辑，**升级模块时自动保留**：

- **一键切换全屏 AOD 亮度档位**：在 KernelSU 管理器中点击本模块的 **「操作 (Action)」** 按钮，即可在 **`明亮清晰 (DBV 252)`** 与 **`低亮护眼 (DBV 20)`** 之间实时切换。
- **配置项一览**：
  ```sh
  AOD_DOZE_LEVEL=1              # 1=明亮清晰(DBV 252), 2=低亮护眼(DBV 20)
  LOCK_120HZ=1                  # 1=锁定 120Hz 防非 LTPO 闪屏, 0=恢复动态刷新率
  TRANSITION_BOOST=1            # 1=开启 AOD/解锁/通知控制中心瞬时加速
  APP_LAUNCH_BOOST=1            # 1=开启 0.65s 应用启动爆发加速
  SM8475_CUSTOM_SCHED=1         # 1=开启骁龙 8+ Gen 1 专属大小核/GPU/总线调优
  REMOVE_SYS_THERMAL=0          # 默认 0 保留原厂温控；改为 1 可停用系统层温控（仅限搭配散热背夹！）
  AOD_SKIP_LPM_WHEN_BL_ACTIVE=1 # 1=全景 AOD 跳过 0x39<->0x38 硬件切换彻底消除闪屏
  ```
- **仅限外挂散热器用户的去温控开启方法**：
  - 将 `/data/adb/modules/k60_coloros17_aio/config.sh` 中的 `REMOVE_SYS_THERMAL=0` 改为 `1`；
  - 如还需同时关闭温控降亮/降帧属性，可取消 `/data/adb/modules/k60_coloros17_aio/system.prop` 底部 `# Optional Thermal Unlock` 4 行注释后重启（内核底层硬件高温熔断保护始终保留）。

---

## 注意事项与安全说明

1. **严禁跨机型刷入**：模块仅针对 **Redmi K60 (`mondrian` / `taro`)** 硬件参数（SM8475 频点、华星 `m11a_42_02_0a` 面板 DBV）定制，安装脚本内置 `ro.board.platform == taro` 校验，非 K60 会自动中止安装。
2. **底包版本依赖**：LSPosed 端对小米相机水印/实况的 Hook（混淆类 `jd.b`）及部分 ColorOS 17 SystemUI 内部类强绑定当前 `ColorOS 17.0.1 (CPH2585_17.0.1.200)` 移植包。若后续 ROM 大更新导致内部类变更，所有 Hook 均有 `findClassIfExists + try/catch` 兜底，不会引发卡开机或崩溃，但部分条目需随新版底包适配。
3. **安全与无痕卸载**：
   - 全程不触碰 `/system`、`/vendor`、`/odm`、`/product` 及任何引导/内核分区，保持 `SELinux=Enforcing`。
   - 如需还原，在 KernelSU 中卸载模块并关闭/卸载 `K60 ColorOS Fix` 应用后重启，`uninstall.sh` 会自动恢复所有系统属性、调度参数、温控服务与默认状态。
4. **隐私声明**：公开版已完全移除开发者本机配置与 ADB 公钥，源码全部透明开源（`ksu-module/` 与 `lsposed-module/`），欢迎审阅或自行编译。

---

## 许可证

MIT License — Author: **Lan1344** ([GitHub @Lan13443](https://github.com/Lan13443))
由Gemini Neon + Antigravity协助开发