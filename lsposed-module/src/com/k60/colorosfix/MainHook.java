package com.k60.colorosfix;

import android.content.ComponentCallbacks2;
import android.content.Context;
import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.graphics.RenderEffect;
import android.graphics.YuvImage;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureResult;
import android.hardware.camera2.TotalCaptureResult;
import android.media.Image;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Message;
import android.os.SystemClock;
import android.util.Log;
import android.view.View;
import android.view.ViewTreeObserver;

import java.io.ByteArrayOutputStream;
import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.lang.reflect.Member;
import java.nio.ByteBuffer;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Set;
import java.util.WeakHashMap;
import java.util.concurrent.Executor;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

public final class MainHook implements IXposedHookLoadPackage {
    private static final String TAG = "K60ColorOSFix";

    // WakeGestureListener / TkPickup state (system_server)
    private static final Object PROX_LOCK = new Object();
    private static volatile long sLastTriggerRequestMs = 0L;
    private static volatile boolean sProxNear = false;
    private static boolean sProxRegistered = false;
    private static SensorManager sActiveSensorManager = null;
    private static SensorEventListener sProxListener = null;

    // Early-boot async CameraManager / ICameraService offload (system_server boot speedup)
    private static volatile boolean sCameraServerReady = false;
    private static final ThreadLocal<Boolean> sInAsyncCamReg = new ThreadLocal<Boolean>() {
        @Override
        protected Boolean initialValue() {
            return Boolean.FALSE;
        }
    };
    private static final Object CAM_REG_LOCK = new Object();
    private static final Set<Object> sPendingCamCallbacks =
            Collections.newSetFromMap(new IdentityHashMap<Object, Boolean>());
    private static final Set<Object> sCancelledCamCallbacks =
            Collections.newSetFromMap(new IdentityHashMap<Object, Boolean>());
    private static final Set<Object> sPendingVoidOffloads =
            Collections.newSetFromMap(new IdentityHashMap<Object, Boolean>());
    private static ExecutorService sCamRegExecutor = null;

    // Panoramic AOD smooth brightness & 120Hz transition state (system_server)
    // Xiaomi m11a_42_02_0a DT: mi,doze-hbm-dbv-level=252/4095 -> 252/4095*10239 = 630.0f
    // mi,doze-lbm-dbv-level=20/4095 -> clamped to mMinBrightness = 222.0f
    private static final float DOZE_HBM_MATCHED_BRT = 630.0f;
    private static final float DOZE_LBM_MATCHED_BRT = 222.0f;
    private static volatile int sPanoramicStatus = 0; // 0=DEFAULT, 1=ON_TO_DOZE, 2=AOD_TO_ON, 3=DOZE_TO_DOZE, 4=OFF_TO_DOZE
    private static volatile boolean sInAodOrTransition = false;
    private static volatile long sPanoramicStatusChangeMs = 0L;
    private static volatile long sSleepRampStartMs = 0L;
    private static volatile long sWakeRampStartMs = 0L;
    private static volatile long sWakeUntilMs = 0L;

    // 64MP software JPEG worker (com.android.camera)
    private static ExecutorService sJpegExecutor = null;

    // SystemUI AOD smoothness state (com.android.systemui)
    private static final AtomicBoolean sAodEnhanceGuarded = new AtomicBoolean(false);
    private static final AtomicBoolean sAodGuardFirstHit = new AtomicBoolean(false);
    private static final AtomicBoolean sGlassHelperHooked = new AtomicBoolean(false);
    private static final AtomicBoolean sGlassCoalesceFirstHit = new AtomicBoolean(false);
    private static volatile Object sAodModuleInstance = null;
    private static Handler sSysUiMainHandler = null;
    private static final ThreadLocal<Boolean> sInDeferredGlassRefresh = new ThreadLocal<Boolean>() {
        @Override
        protected Boolean initialValue() {
            return Boolean.FALSE;
        }
    };
    private static final WeakHashMap<Object, Long> sLastGlassRefreshMs = new WeakHashMap<Object, Long>();
    private static final WeakHashMap<Object, Runnable> sPendingGlassRefresh = new WeakHashMap<Object, Runnable>();

    // SystemUI Post-Unlock GPU/Glyph Cache & Forced-GC Guard (com.android.systemui)
    private static final AtomicBoolean sSchedTrimFirstHit = new AtomicBoolean(false);
    private static final AtomicBoolean sWmTrimFirstHit = new AtomicBoolean(false);
    private static final AtomicBoolean sUnlockGcFirstHit = new AtomicBoolean(false);
    private static final AtomicBoolean sBouncerGcFirstHit = new AtomicBoolean(false);

    // SystemUI Post-Unlock & Panel-Expand BlurShot Storm Guard (com.android.systemui, v1.10)
    private static final long POST_UNLOCK_STATIC_BLUR_MS = 3000L;
    private static final AtomicLong sLastUnlockUptimeMs = new AtomicLong(0L);
    private static final AtomicLong sBlurRestoreGen = new AtomicLong(0L);
    private static final AtomicBoolean sShadeBlurResumed = new AtomicBoolean(false);
    private static final AtomicBoolean sBlurGuardFirstHit = new AtomicBoolean(false);
    private static final AtomicBoolean sBlurClampFirstHit = new AtomicBoolean(false);
    private static final ThreadLocal<Boolean> sInSetPlatformBlurMode = new ThreadLocal<Boolean>() {
        @Override
        protected Boolean initialValue() {
            return Boolean.FALSE;
        }
    };
    private static final ThreadLocal<Boolean> sCurVolumeBlurActive = new ThreadLocal<Boolean>() {
        @Override
        protected Boolean initialValue() {
            return Boolean.FALSE;
        }
    };
    private static final ThreadLocal<Boolean> sReenteringBlurFreq = new ThreadLocal<Boolean>() {
        @Override
        protected Boolean initialValue() {
            return Boolean.FALSE;
        }
    };

    private static Handler getSysUiMainHandler() {
        Handler h = sSysUiMainHandler;
        if (h == null) {
            Looper main = Looper.getMainLooper();
            if (main != null) {
                h = new Handler(main);
                sSysUiMainHandler = h;
            }
        }
        return h;
    }

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) {
        if (lpparam == null || lpparam.packageName == null) {
            return;
        }
        if ("android".equals(lpparam.packageName)) {
            hookSystemServer(lpparam.classLoader);
            hookSystemServerBootSpeedup(lpparam.classLoader);
            hookPanoramicAodSmoothness(lpparam.classLoader);
        } else if ("com.android.camera".equals(lpparam.packageName)) {
            hookMiuiCamera(lpparam.classLoader);
        } else if ("com.android.systemui".equals(lpparam.packageName)) {
            hookSystemUiAodSmoothness(lpparam.classLoader);
            hookSystemUiUnlockCacheGuard(lpparam.classLoader);
            hookSystemUiBlurStormGuard(lpparam.classLoader);
        }
    }

    // -------------------------------------------------------------------------
    // Bug A: Fix face-down lock wake / face-unlock loop in services.jar
    // Root cause: Port author's WakeGestureListener$TkPickup checks values[0] >= 0.5f,
    // which treats Xiaomi pickup sensor value 2.0 (put-down/face-down) as pickup (1.0),
    // and lacks initial replay debounce + proximity covered check.
    // -------------------------------------------------------------------------
    private static void hookSystemServer(ClassLoader cl) {
        try {
            Class<?> wakeCls = XposedHelpers.findClassIfExists(
                    "com.android.server.policy.WakeGestureListener", cl);
            Class<?> tkCls = XposedHelpers.findClassIfExists(
                    "com.android.server.policy.WakeGestureListener$TkPickup", cl);
            if (wakeCls == null || tkCls == null) {
                Log.w(TAG, "WakeGestureListener or TkPickup not found; skipping Bug A hook");
                return;
            }

            XposedHelpers.findAndHookMethod(wakeCls, "requestWakeUpTrigger", new XC_MethodHook() {
                @Override
                protected void afterHookedMethod(MethodHookParam param) {
                    try {
                        if (!XposedHelpers.getBooleanField(param.thisObject, "tkPickup")) {
                            return;
                        }
                        sLastTriggerRequestMs = SystemClock.elapsedRealtime();
                        SensorManager sm = (SensorManager) XposedHelpers.getObjectField(
                                param.thisObject, "mSensorManager");
                        registerProxGuard(sm);
                    } catch (Throwable t) {
                        Log.e(TAG, "requestWakeUpTrigger hook error", t);
                    }
                }
            });

            XposedHelpers.findAndHookMethod(wakeCls, "cancelWakeUpTrigger", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    unregisterProxGuard();
                }
            });

            XposedHelpers.findAndHookMethod(wakeCls, "tkOnPickup", new XC_MethodHook() {
                @Override
                protected void afterHookedMethod(MethodHookParam param) {
                    unregisterProxGuard();
                }
            });

            XposedHelpers.findAndHookMethod(tkCls, "onSensorChanged", SensorEvent.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            SensorEvent event = (SensorEvent) param.args[0];
                            if (event == null || event.values == null || event.values.length == 0) {
                                return;
                            }
                            float v = event.values[0];
                            // Xiaomi pickup sensor: 1.0 = picked up, 2.0 = put down / flat
                            if (v < 0.5f || v >= 1.5f) {
                                Log.i(TAG, "TkPickup BLOCK non-pickup value=" + v);
                                param.setResult(null);
                                return;
                            }
                            long dt = SystemClock.elapsedRealtime() - sLastTriggerRequestMs;
                            if (dt < 450L) {
                                Log.i(TAG, "TkPickup BLOCK initial replay dt=" + dt + "ms v=" + v);
                                param.setResult(null);
                                return;
                            }
                            if (sProxNear) {
                                Log.i(TAG, "TkPickup BLOCK proximity NEAR dt=" + dt + "ms v=" + v);
                                param.setResult(null);
                                return;
                            }
                            Log.i(TAG, "TkPickup ALLOW pickup dt=" + dt + "ms v=" + v);
                        }
                    });

            XposedBridge.log(TAG + ": Hooked WakeGestureListener & TkPickup in android");
        } catch (Throwable t) {
            XposedBridge.log(t);
        }
    }

    private static void registerProxGuard(SensorManager sm) {
        if (sm == null) {
            return;
        }
        synchronized (PROX_LOCK) {
            if (sProxRegistered) {
                return;
            }
            try {
                Sensor prox = sm.getDefaultSensor(Sensor.TYPE_PROXIMITY);
                if (prox == null) {
                    return;
                }
                final float maxRange = prox.getMaximumRange();
                sProxListener = new SensorEventListener() {
                    @Override
                    public void onSensorChanged(SensorEvent event) {
                        if (event == null || event.values == null || event.values.length == 0) {
                            return;
                        }
                        float dist = event.values[0];
                        sProxNear = (dist < maxRange && dist < 5.0f);
                    }

                    @Override
                    public void onAccuracyChanged(Sensor sensor, int accuracy) {
                    }
                };
                if (sm.registerListener(sProxListener, prox, SensorManager.SENSOR_DELAY_NORMAL)) {
                    sActiveSensorManager = sm;
                    sProxRegistered = true;
                } else {
                    sProxListener = null;
                }
            } catch (Throwable t) {
                Log.e(TAG, "registerProxGuard error", t);
            }
        }
    }

    private static void unregisterProxGuard() {
        synchronized (PROX_LOCK) {
            if (!sProxRegistered) {
                return;
            }
            try {
                if (sActiveSensorManager != null && sProxListener != null) {
                    sActiveSensorManager.unregisterListener(sProxListener);
                }
            } catch (Throwable t) {
                Log.e(TAG, "unregisterProxGuard error", t);
            } finally {
                sProxRegistered = false;
                sActiveSensorManager = null;
                sProxListener = null;
                sProxNear = false;
            }
        }
    }

    // -------------------------------------------------------------------------
    // Boot Speedup: Offload synchronous early-boot camera/torch initializations
    // in system_server while cameraserver is still probing Xiaomi's 7 cameras
    // (~10s..35s uptime), so WindowManagerService, OplusScreenOffTorchHelper,
    // Osense CameraScene, and FlashlightCalc never block boot for ~22.4s.
    // -------------------------------------------------------------------------
    private static boolean shouldOffloadBootCamReg() {
        if (Boolean.TRUE.equals(sInAsyncCamReg.get())) {
            return false;
        }
        if (sCameraServerReady) {
            return false;
        }
        if (SystemClock.elapsedRealtime() > 55000L) {
            sCameraServerReady = true;
            return false;
        }
        return true;
    }

    private static void logBoot(String msg) {
        Log.i(TAG, msg);
        XposedBridge.log(TAG + ": " + msg);
    }

    private static ExecutorService getCamRegExecutor() {
        synchronized (CAM_REG_LOCK) {
            if (sCamRegExecutor == null) {
                sCamRegExecutor = Executors.newSingleThreadExecutor(new ThreadFactory() {
                    @Override
                    public Thread newThread(Runnable r) {
                        Thread t = new Thread(r, "K60AsyncCamReg");
                        t.setDaemon(true);
                        return t;
                    }
                });
            }
            return sCamRegExecutor;
        }
    }

    private static void hookVoidEarlyBootOffload(ClassLoader cl, String className,
                                                 final String methodName,
                                                 final boolean marksCamServerReady,
                                                 Object... paramTypes) {
        try {
            Class<?> cls = XposedHelpers.findClassIfExists(className, cl);
            if (cls == null) {
                Log.w(TAG, "BootSpeedup: class not found: " + className);
                return;
            }
            Object[] hookArgs = new Object[paramTypes.length + 1];
            System.arraycopy(paramTypes, 0, hookArgs, 0, paramTypes.length);
            hookArgs[paramTypes.length] = new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(final MethodHookParam param) {
                    if (!shouldOffloadBootCamReg()) {
                        return;
                    }
                    final Object self = param.thisObject;
                    if (self == null) {
                        return;
                    }
                    final Object[] copiedArgs = (param.args != null && param.args.length > 0)
                            ? param.args.clone() : new Object[0];
                    synchronized (CAM_REG_LOCK) {
                        if (!sPendingVoidOffloads.add(self)) {
                            param.setResult(null);
                            logBoot("BootSpeedup: dedup " + self.getClass().getSimpleName()
                                    + "." + methodName + " thread=" + Thread.currentThread().getName()
                                    + " uptime=" + SystemClock.elapsedRealtime() + "ms");
                            return;
                        }
                    }
                    param.setResult(null);
                    final String label = self.getClass().getSimpleName() + "." + methodName;
                    logBoot("BootSpeedup: offload " + label
                            + " thread=" + Thread.currentThread().getName()
                            + " uptime=" + SystemClock.elapsedRealtime() + "ms");

                    getCamRegExecutor().execute(new Runnable() {
                        @Override
                        public void run() {
                            long t0 = SystemClock.elapsedRealtime();
                            sInAsyncCamReg.set(Boolean.TRUE);
                            try {
                                XposedBridge.invokeOriginalMethod(param.method, self, copiedArgs);
                                if (marksCamServerReady) {
                                    sCameraServerReady = true;
                                }
                                logBoot("BootSpeedup: async " + label + " done in "
                                        + (SystemClock.elapsedRealtime() - t0) + "ms (uptime="
                                        + SystemClock.elapsedRealtime() + "ms)");
                            } catch (Throwable t) {
                                logBoot("BootSpeedup: async " + label + " err: " + t.getMessage());
                            } finally {
                                sInAsyncCamReg.set(Boolean.FALSE);
                                synchronized (CAM_REG_LOCK) {
                                    sPendingVoidOffloads.remove(self);
                                }
                            }
                        }
                    });
                }
            };
            XposedHelpers.findAndHookMethod(cls, methodName, hookArgs);
            XposedBridge.log(TAG + ": BootSpeedup hooked " + className + "." + methodName);
        } catch (Throwable t) {
            XposedBridge.log(TAG + ": BootSpeedup failed hooking " + className + "." + methodName + ": " + t);
        }
    }

    private static void hookSystemServerBootSpeedup(ClassLoader cl) {
        try {
            // 1. CameraManager.registerAvailabilityCallback(AvailabilityCallback, Handler)
            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "registerAvailabilityCallback",
                    CameraManager.AvailabilityCallback.class,
                    Handler.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (!shouldOffloadBootCamReg()) {
                                return;
                            }
                            final CameraManager.AvailabilityCallback cb =
                                    (CameraManager.AvailabilityCallback) param.args[0];
                            if (cb == null) {
                                return;
                            }
                            final CameraManager cm = (CameraManager) param.thisObject;
                            Handler h = (Handler) param.args[1];
                            if (h == null) {
                                Looper looper = Looper.myLooper();
                                h = new Handler(looper != null ? looper : Looper.getMainLooper());
                            }
                            final Handler effectiveHandler = h;
                            final String callerThread = Thread.currentThread().getName();
                            final long reqUp = SystemClock.elapsedRealtime();

                            synchronized (CAM_REG_LOCK) {
                                sCancelledCamCallbacks.remove(cb);
                                sPendingCamCallbacks.add(cb);
                            }
                            param.setResult(null);
                            logBoot("BootSpeedup: offload registerAvailabilityCallback(Handler) thread="
                                    + callerThread + " uptime=" + reqUp + "ms cb=" + cb.getClass().getSimpleName());

                            getCamRegExecutor().execute(new Runnable() {
                                @Override
                                public void run() {
                                    synchronized (CAM_REG_LOCK) {
                                        sPendingCamCallbacks.remove(cb);
                                        if (sCancelledCamCallbacks.remove(cb)) {
                                            return;
                                        }
                                    }
                                    long t0 = SystemClock.elapsedRealtime();
                                    sInAsyncCamReg.set(Boolean.TRUE);
                                    try {
                                        cm.registerAvailabilityCallback(cb, effectiveHandler);
                                        sCameraServerReady = true;
                                        logBoot("BootSpeedup: async registerAvailabilityCallback done in "
                                                + (SystemClock.elapsedRealtime() - t0) + "ms (uptime="
                                                + SystemClock.elapsedRealtime() + "ms) cb="
                                                + cb.getClass().getSimpleName());
                                    } catch (Throwable t) {
                                        logBoot("BootSpeedup: async registerAvailabilityCallback err: " + t.getMessage());
                                    } finally {
                                        sInAsyncCamReg.set(Boolean.FALSE);
                                    }
                                }
                            });
                        }
                    });

            // 2. CameraManager.registerAvailabilityCallback(Executor, AvailabilityCallback)
            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "registerAvailabilityCallback",
                    Executor.class,
                    CameraManager.AvailabilityCallback.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (!shouldOffloadBootCamReg()) {
                                return;
                            }
                            final Executor exec = (Executor) param.args[0];
                            final CameraManager.AvailabilityCallback cb =
                                    (CameraManager.AvailabilityCallback) param.args[1];
                            if (exec == null || cb == null) {
                                return;
                            }
                            final CameraManager cm = (CameraManager) param.thisObject;
                            synchronized (CAM_REG_LOCK) {
                                sCancelledCamCallbacks.remove(cb);
                                sPendingCamCallbacks.add(cb);
                            }
                            param.setResult(null);
                            logBoot("BootSpeedup: offload registerAvailabilityCallback(Executor) thread="
                                    + Thread.currentThread().getName() + " uptime="
                                    + SystemClock.elapsedRealtime() + "ms cb=" + cb.getClass().getSimpleName());

                            getCamRegExecutor().execute(new Runnable() {
                                @Override
                                public void run() {
                                    synchronized (CAM_REG_LOCK) {
                                        sPendingCamCallbacks.remove(cb);
                                        if (sCancelledCamCallbacks.remove(cb)) {
                                            return;
                                        }
                                    }
                                    long t0 = SystemClock.elapsedRealtime();
                                    sInAsyncCamReg.set(Boolean.TRUE);
                                    try {
                                        cm.registerAvailabilityCallback(exec, cb);
                                        sCameraServerReady = true;
                                        logBoot("BootSpeedup: async registerAvailabilityCallback(Exec) done in "
                                                + (SystemClock.elapsedRealtime() - t0) + "ms cb="
                                                + cb.getClass().getSimpleName());
                                    } catch (Throwable t) {
                                        logBoot("BootSpeedup: async registerAvailabilityCallback(Exec) err: " + t.getMessage());
                                    } finally {
                                        sInAsyncCamReg.set(Boolean.FALSE);
                                    }
                                }
                            });
                        }
                    });

            // 3. CameraManager.registerTorchCallback(TorchCallback, Handler)
            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "registerTorchCallback",
                    CameraManager.TorchCallback.class,
                    Handler.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (!shouldOffloadBootCamReg()) {
                                return;
                            }
                            final CameraManager.TorchCallback cb =
                                    (CameraManager.TorchCallback) param.args[0];
                            if (cb == null) {
                                return;
                            }
                            final CameraManager cm = (CameraManager) param.thisObject;
                            Handler h = (Handler) param.args[1];
                            if (h == null) {
                                Looper looper = Looper.myLooper();
                                h = new Handler(looper != null ? looper : Looper.getMainLooper());
                            }
                            final Handler effectiveHandler = h;
                            synchronized (CAM_REG_LOCK) {
                                sCancelledCamCallbacks.remove(cb);
                                sPendingCamCallbacks.add(cb);
                            }
                            param.setResult(null);
                            logBoot("BootSpeedup: offload registerTorchCallback(Handler) thread="
                                    + Thread.currentThread().getName() + " uptime="
                                    + SystemClock.elapsedRealtime() + "ms cb=" + cb.getClass().getSimpleName());

                            getCamRegExecutor().execute(new Runnable() {
                                @Override
                                public void run() {
                                    synchronized (CAM_REG_LOCK) {
                                        sPendingCamCallbacks.remove(cb);
                                        if (sCancelledCamCallbacks.remove(cb)) {
                                            return;
                                        }
                                    }
                                    long t0 = SystemClock.elapsedRealtime();
                                    sInAsyncCamReg.set(Boolean.TRUE);
                                    try {
                                        cm.registerTorchCallback(cb, effectiveHandler);
                                        sCameraServerReady = true;
                                        logBoot("BootSpeedup: async registerTorchCallback(Handler) done in "
                                                + (SystemClock.elapsedRealtime() - t0) + "ms cb="
                                                + cb.getClass().getSimpleName());
                                    } catch (Throwable t) {
                                        logBoot("BootSpeedup: async registerTorchCallback(Handler) err: " + t.getMessage());
                                    } finally {
                                        sInAsyncCamReg.set(Boolean.FALSE);
                                    }
                                }
                            });
                        }
                    });

            // 4. CameraManager.registerTorchCallback(Executor, TorchCallback)
            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "registerTorchCallback",
                    Executor.class,
                    CameraManager.TorchCallback.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (!shouldOffloadBootCamReg()) {
                                return;
                            }
                            final Executor exec = (Executor) param.args[0];
                            final CameraManager.TorchCallback cb =
                                    (CameraManager.TorchCallback) param.args[1];
                            if (exec == null || cb == null) {
                                return;
                            }
                            final CameraManager cm = (CameraManager) param.thisObject;
                            synchronized (CAM_REG_LOCK) {
                                sCancelledCamCallbacks.remove(cb);
                                sPendingCamCallbacks.add(cb);
                            }
                            param.setResult(null);
                            logBoot("BootSpeedup: offload registerTorchCallback(Executor) thread="
                                    + Thread.currentThread().getName() + " uptime="
                                    + SystemClock.elapsedRealtime() + "ms cb=" + cb.getClass().getSimpleName());

                            getCamRegExecutor().execute(new Runnable() {
                                @Override
                                public void run() {
                                    synchronized (CAM_REG_LOCK) {
                                        sPendingCamCallbacks.remove(cb);
                                        if (sCancelledCamCallbacks.remove(cb)) {
                                            return;
                                        }
                                    }
                                    long t0 = SystemClock.elapsedRealtime();
                                    sInAsyncCamReg.set(Boolean.TRUE);
                                    try {
                                        cm.registerTorchCallback(exec, cb);
                                        sCameraServerReady = true;
                                        logBoot("BootSpeedup: async registerTorchCallback(Exec) done in "
                                                + (SystemClock.elapsedRealtime() - t0) + "ms cb="
                                                + cb.getClass().getSimpleName());
                                    } catch (Throwable t) {
                                        logBoot("BootSpeedup: async registerTorchCallback(Exec) err: " + t.getMessage());
                                    } finally {
                                        sInAsyncCamReg.set(Boolean.FALSE);
                                    }
                                }
                            });
                        }
                    });

            // 5. Cancel queued registrations cleanly if unregistered before completion
            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "unregisterAvailabilityCallback",
                    CameraManager.AvailabilityCallback.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            Object cb = param.args[0];
                            if (cb == null) return;
                            synchronized (CAM_REG_LOCK) {
                                if (sPendingCamCallbacks.contains(cb)) {
                                    sCancelledCamCallbacks.add(cb);
                                    param.setResult(null);
                                }
                            }
                        }
                    });

            XposedHelpers.findAndHookMethod(
                    CameraManager.class,
                    "unregisterTorchCallback",
                    CameraManager.TorchCallback.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            Object cb = param.args[0];
                            if (cb == null) return;
                            synchronized (CAM_REG_LOCK) {
                                if (sPendingCamCallbacks.contains(cb)) {
                                    sCancelledCamCallbacks.add(cb);
                                    param.setResult(null);
                                }
                            }
                        }
                    });

            // 6. Offload OplusScreenOffTorchHelper.tryInitCamera() (Blocker #2: called synchronously
            //    on SystemServer main thread during MakeWindowManagerServiceReady -> getCameraIdList())
            hookVoidEarlyBootOffload(cl,
                    "com.android.server.power.OplusScreenOffTorchHelper",
                    "tryInitCamera", true);

            // 7. Offload FlashlightCalc.initTorchCallback(Context, Handler) (calls getCameraIdList())
            hookVoidEarlyBootOffload(cl,
                    "com.android.server.hans.ostats.calc.FlashlightCalc",
                    "initTorchCallback", true, Context.class, Handler.class);

            // 8. Offload ShoulderSingleKeyPolicy.tryInitCamera() (calls getCameraIdList())
            hookVoidEarlyBootOffload(cl,
                    "com.android.server.policy.ShoulderSingleKeyPolicy",
                    "tryInitCamera", true);

            // 9. Offload Osense CameraScene.registerCameraListener() (direct ICameraService.addListener())
            hookVoidEarlyBootOffload(cl,
                    "com.android.server.oplus.osense.feature.uaf.scene.list.CameraScene",
                    "registerCameraListener", false);

            XposedBridge.log(TAG + ": Hooked CameraManager + OplusScreenOffTorchHelper early-boot async offload in android (v1.5)");
        } catch (Throwable t) {
            XposedBridge.log(t);
        }
    }

    // -------------------------------------------------------------------------
    // Panoramic AOD Smooth Brightness & 120Hz Transition Fix (system_server)
    // 1. Calibrates DozeBrightnessStrategy target from ~3063 (DBV 1225) to 630.0
    //    (DBV 252 = Xiaomi m11a DT mi,doze-hbm-dbv-level 0xFC), eliminating the
    //    2-stage brightness cliff when hardware LPM (doze_brightness=1) engages.
    // 2. Replaces mismatched -1.5%/frame OPPO nit stepper & 60Hz half-vsync skip
    //    with a 120Hz perceptual exponential-DBV glide during ON_TO_DOZE (520ms)
    //    and AOD_TO_ON (360ms).
    // 3. Prevents OplusAODRefreshRateController (priority 121) & POLICY_FOD from
    //    capping Panoramic AOD sleep/wake renderFrameRate to 60Hz.
    // -------------------------------------------------------------------------
    private static int readSysPropInt(ClassLoader cl, String key, int defVal) {
        try {
            Class<?> sp = XposedHelpers.findClass("android.os.SystemProperties", cl);
            Object v = XposedHelpers.callStaticMethod(sp, "getInt", key, defVal);
            if (v instanceof Integer) {
                return (Integer) v;
            }
        } catch (Throwable ignored) {
        }
        return defVal;
    }

    private static float getCalibratedDozeBrightness(ClassLoader cl) {
        int lvl = readSysPropInt(cl, "persist.k60.aod.doze_level", 1);
        return (lvl == 2) ? DOZE_LBM_MATCHED_BRT : DOZE_HBM_MATCHED_BRT;
    }

    private static boolean isLock120HzEnabled(ClassLoader cl) {
        return readSysPropInt(cl, "persist.k60.aod.lock_120hz", 1) != 0;
    }

    private static void hookPanoramicAodSmoothness(final ClassLoader cl) {
        // 1. Calibrate DozeBrightnessStrategyExtImpl.updateBrightness(float) -> 630.0f (DBV 252)
        try {
            Class<?> dozeExtCls = XposedHelpers.findClassIfExists(
                    "com.android.server.display.brightness.strategy.DozeBrightnessStrategyExtImpl", cl);
            if (dozeExtCls != null) {
                XposedHelpers.findAndHookMethod(dozeExtCls, "updateBrightness", float.class,
                        new XC_MethodHook() {
                            @Override
                            protected void beforeHookedMethod(MethodHookParam param) {
                                float req = (Float) param.args[0];
                                if (req > 0.0f && !Float.isNaN(req)) {
                                    float calibrated = getCalibratedDozeBrightness(cl);
                                    param.setResult(calibrated);
                                }
                            }
                        });
                XposedBridge.log(TAG + ": Hooked DozeBrightnessStrategyExtImpl.updateBrightness -> calibrated DBV 252 (630.0)");
            } else {
                Log.w(TAG, "DozeBrightnessStrategyExtImpl not found");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        // 2. Track Panoramic AOD state transitions (ON_TO_DOZE / AOD_TO_ON / DOZE / DEFAULT)
        try {
            Class<?> panoCls = XposedHelpers.findClassIfExists(
                    "com.android.server.display.feature.postprocess.OplusFeaturePanoramicBrightness", cl);
            Class<?> reqCls = XposedHelpers.findClassIfExists(
                    "android.hardware.display.DisplayManagerInternal$DisplayPowerRequest", cl);
            if (panoCls != null && reqCls != null) {
                XposedHelpers.findAndHookMethod(panoCls, "animatePanoramicStateChange",
                        reqCls, int.class, int.class, new XC_MethodHook() {
                            @Override
                            protected void afterHookedMethod(MethodHookParam param) {
                                try {
                                    int st = XposedHelpers.getIntField(param.thisObject, "mPanoramicStatus");
                                    int prev = sPanoramicStatus;
                                    if (st != prev) {
                                        long now = SystemClock.uptimeMillis();
                                        sPanoramicStatus = st;
                                        sPanoramicStatusChangeMs = now;
                                        sInAodOrTransition = (st != 0);
                                        if (st == 1) {
                                            sSleepRampStartMs = 0L;
                                            sWakeUntilMs = 0L;
                                        } else if (st == 2) {
                                            sWakeRampStartMs = 0L;
                                            sWakeUntilMs = now + 520L;
                                        } else if (st == 3 || st == 4) {
                                            sSleepRampStartMs = 0L;
                                            sWakeRampStartMs = 0L;
                                            sWakeUntilMs = 0L;
                                        } else {
                                            sSleepRampStartMs = 0L;
                                        }
                                        Log.i(TAG, "PanoramicState: " + prev + " -> " + st);
                                    }
                                } catch (Throwable t) {
                                    Log.e(TAG, "animatePanoramicStateChange hook error", t);
                                }
                            }
                        });
                XposedHelpers.findAndHookMethod(panoCls, "setAnimating",
                        boolean.class, boolean.class, new XC_MethodHook() {
                            @Override
                            protected void afterHookedMethod(MethodHookParam param) {
                                boolean animating = (Boolean) param.args[0];
                                boolean isPrimary = (Boolean) param.args[1];
                                if (isPrimary && !animating && sPanoramicStatus == 2) {
                                    sPanoramicStatus = 0;
                                    sInAodOrTransition = false;
                                    sWakeRampStartMs = 0L;
                                }
                            }
                        });
                XposedBridge.log(TAG + ": Hooked OplusFeaturePanoramicBrightness state tracker");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        // 3. Smooth 120Hz perceptual exponential-DBV brightness glide in RampAnimatorExtImpl
        try {
            Class<?> rampCls = XposedHelpers.findClassIfExists(
                    "com.android.server.display.RampAnimatorExtImpl", cl);
            if (rampCls != null) {
                // Disable half-vsync (60Hz) frame skipping during Panoramic AOD sleep/wake ramps
                XposedHelpers.findAndHookMethod(rampCls, "isVsyncHalfOpt",
                        long.class, float.class, new XC_MethodHook() {
                            @Override
                            protected void beforeHookedMethod(MethodHookParam param) {
                                int st = sPanoramicStatus;
                                long now = SystemClock.uptimeMillis();
                                boolean inSleep = (st == 1) && (now - sPanoramicStatusChangeMs < 1400L);
                                boolean inWake = (st == 2 && (now - sPanoramicStatusChangeMs < 1000L)) || (now < sWakeUntilMs);
                                if (inSleep || inWake) {
                                    param.setResult(Boolean.FALSE);
                                }
                            }
                        });

                // Perceptual exponential-DBV curve synchronized to Panoramic AOD animation duration
                XposedHelpers.findAndHookMethod(rampCls, "getAmount",
                        float.class, float.class, float.class, float.class, float.class,
                        new XC_MethodHook() {
                            @Override
                            protected void beforeHookedMethod(MethodHookParam param) {
                                int st = sPanoramicStatus;
                                long now = SystemClock.uptimeMillis();
                                boolean inSleep = (st == 1) && (now - sPanoramicStatusChangeMs >= 0L)
                                        && (now - sPanoramicStatusChangeMs < 1400L);
                                boolean inWake = ((st == 2) && (now - sPanoramicStatusChangeMs >= 0L)
                                        && (now - sPanoramicStatusChangeMs < 1000L))
                                        || (st == 0 && now < sWakeUntilMs);
                                if (!inSleep && !inWake) {
                                    return;
                                }
                                float target = (Float) param.args[0];
                                float current = (Float) param.args[1];
                                float timeDelta = (Float) param.args[2];
                                if (Float.isNaN(target) || Float.isNaN(current) || target <= 0.0f || current <= 0.0f) {
                                    return;
                                }
                                float diff = Math.abs(target - current);
                                if (diff < 0.5f) {
                                    return;
                                }
                                float dt = Math.max(0.004f, Math.min(timeDelta, 0.050f));
                                float calibratedDoze = getCalibratedDozeBrightness(cl);

                                if (inSleep) {
                                    // ON_TO_DOZE: glide smoothly to calibrated DBV 252 in 520ms (finishes before STATE_DOZE)
                                    if (Math.abs(target - calibratedDoze) > 15.0f) {
                                        return;
                                    }
                                    if (sSleepRampStartMs == 0L) {
                                        sSleepRampStartMs = now;
                                    }
                                    float elapsedSec = (now - sSleepRampStartMs) * 0.001f;
                                    if (elapsedSec >= 0.56f) {
                                        param.setResult(diff);
                                        return;
                                    }
                                    float remSec = Math.max(0.016f, 0.52f - elapsedSec);
                                    float curSafe = Math.max(current, 10.0f);
                                    float tgtSafe = Math.max(target, 10.0f);
                                    float step;
                                    if (current > target) {
                                        double k = Math.log(curSafe / tgtSafe) / remSec;
                                        if (k < 2.2) k = 2.2;
                                        float expStep = (float) (curSafe * (1.0 - Math.exp(-k * dt)));
                                        float minStep = Math.max(6.0f, (diff / remSec) * dt * 0.40f);
                                        step = Math.max(expStep, minStep);
                                    } else {
                                        step = (diff / remSec) * dt;
                                    }
                                    param.setResult(Math.min(diff, Math.max(step, 1.0f)));
                                } else {
                                    // AOD_TO_ON: smooth perceptual bloom from DBV 252 -> normal target in 360ms
                                    if (Math.abs(target - calibratedDoze) <= 15.0f) {
                                        return;
                                    }
                                    if (sWakeRampStartMs == 0L) {
                                        sWakeRampStartMs = now;
                                    }
                                    float elapsedSec = (now - sWakeRampStartMs) * 0.001f;
                                    if (elapsedSec >= 0.40f) {
                                        sWakeUntilMs = 0L;
                                        param.setResult(diff);
                                        return;
                                    }
                                    float remSec = Math.max(0.016f, 0.36f - elapsedSec);
                                    float curSafe = Math.max(current, 10.0f);
                                    float tgtSafe = Math.max(target, 10.0f);
                                    float step;
                                    if (target > current) {
                                        double k = Math.log(tgtSafe / curSafe) / remSec;
                                        if (k < 2.2) k = 2.2;
                                        float expStep = (float) (curSafe * (Math.exp(k * dt) - 1.0));
                                        float minStep = Math.max(8.0f, (diff / remSec) * dt * 0.45f);
                                        step = Math.max(expStep, minStep);
                                    } else {
                                        double k = Math.log(curSafe / tgtSafe) / remSec;
                                        if (k < 2.2) k = 2.2;
                                        float expStep = (float) (curSafe * (1.0 - Math.exp(-k * dt)));
                                        step = Math.max(expStep, 6.0f);
                                    }
                                    float clamped = Math.min(diff, Math.max(step, 1.0f));
                                    if (clamped >= diff - 0.5f) {
                                        sWakeUntilMs = 0L;
                                    }
                                    param.setResult(clamped);
                                }
                            }
                        });
                XposedBridge.log(TAG + ": Hooked RampAnimatorExtImpl 120Hz perceptual Panoramic AOD curve");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        // 4. Eliminate 60Hz renderRate cap during Panoramic AOD / FOD transitions
        try {
            Class<?> rrPolicyCls = XposedHelpers.findClassIfExists(
                    "com.android.server.wm.OplusRefreshRatePolicyImpl", cl);
            if (rrPolicyCls != null) {
                XposedHelpers.findAndHookMethod(rrPolicyCls, "requestRefreshRate",
                        int.class, int.class, float.class, Bundle.class, new XC_MethodHook() {
                            @Override
                            protected void beforeHookedMethod(MethodHookParam param) {
                                int priority = (Integer) param.args[0];
                                int status = (Integer) param.args[1];
                                float rate = (Float) param.args[2];
                                // priority 121 (0x79) = OplusAODRefreshRateController vote (60.0Hz)
                                if (priority == 121 && status == 1 && rate > 0.0f && rate < 119.0f
                                        && isLock120HzEnabled(cl)) {
                                    param.args[2] = 120.0f;
                                    Log.i(TAG, "AOD refreshRate vote upgraded: priority=121 " + rate + " -> 120.0Hz");
                                }
                            }
                        });
                XposedBridge.log(TAG + ": Hooked OplusRefreshRatePolicyImpl.requestRefreshRate (priority=121 -> 120Hz)");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        try {
            Class<?> vrrPolicyCls = XposedHelpers.findClassIfExists(
                    "com.oplus.vrr.OPlusRefreshRatePolicy", cl);
            if (vrrPolicyCls != null) {
                XposedHelpers.findAndHookMethod(vrrPolicyCls, "setRefreshRatePolicy",
                        int.class, int.class, boolean.class, new XC_MethodHook() {
                            @Override
                            protected void beforeHookedMethod(MethodHookParam param) {
                                int refreshRate = (Integer) param.args[0];
                                int policy = (Integer) param.args[1];
                                boolean statusOn = (Boolean) param.args[2];
                                // policy 4 = POLICY_FOD; avoid 60Hz cap during AOD/Lockscreen when 120Hz lock is active
                                if (statusOn && refreshRate == 60
                                        && (policy == 4 || sInAodOrTransition)
                                        && isLock120HzEnabled(cl)) {
                                    param.args[0] = 120;
                                    Log.i(TAG, "VRR policy upgraded: policy=" + policy + " 60 -> 120Hz");
                                }
                            }
                        });
                XposedBridge.log(TAG + ": Hooked OPlusRefreshRatePolicy.setRefreshRatePolicy (AOD/FOD -> 120Hz)");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }
    }

    // -------------------------------------------------------------------------
    // Bug B & Bug C: Fix MiuiCamera watermark ("Redmi K60") and 64MP JPEG reprocess
    // -------------------------------------------------------------------------
    private static void hookMiuiCamera(final ClassLoader cl) {
        // Bug B: Override jd.b.i2() -> ["Redmi", "K60"] & restore Live Photo (jd.b.G6() -> true)
        try {
            Class<?> featCls = XposedHelpers.findClassIfExists("jd.b", cl);
            if (featCls != null) {
                XposedHelpers.findAndHookMethod(featCls, "i2", new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        param.setResult(new String[]{"Redmi", "K60"});
                    }
                });
                XposedHelpers.findAndHookMethod(featCls, "G6", new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        param.setResult(Boolean.TRUE);
                    }
                });
                XposedBridge.log(TAG + ": Hooked jd.b.i2() -> [Redmi, K60] & jd.b.G6() -> true (LiveShot)");
            } else {
                Log.w(TAG, "jd.b not found in com.android.camera");
            }
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        // Bug C Part 2: Route 64MP JPEG requests away from broken VirtualCamera (Camera 5)
        try {
            final Class<?> reproCls = XposedHelpers.findClassIfExists(
                    "com.xiaomi.camera.imagecodec.impl.VirtualCameraReprocessor", cl);
            final Class<?> dataCls = XposedHelpers.findClassIfExists(
                    "com.xiaomi.camera.imagecodec.ReprocessData", cl);
            final Class<?> poolCls = XposedHelpers.findClassIfExists(
                    "com.xiaomi.camera.imagecodec.ImagePool", cl);
            final Class<?> customResCls = XposedHelpers.findClassIfExists(
                    "com.xiaomi.protocol.ICustomCaptureResult", cl);
            if (reproCls == null || dataCls == null) {
                Log.w(TAG, "VirtualCameraReprocessor or ReprocessData not found");
                return;
            }

            sJpegExecutor = Executors.newSingleThreadExecutor();

            XposedHelpers.findAndHookMethod(reproCls, "submit", dataCls, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    final Object data = param.args[0];
                    if (data == null) {
                        return;
                    }
                    try {
                        int outFmt = (Integer) XposedHelpers.callMethod(data, "getOutputFormat");
                        if (outFmt != ImageFormat.JPEG) {
                            return;
                        }
                        int outW = (Integer) XposedHelpers.callMethod(data, "getOutputWidth");
                        int outH = (Integer) XposedHelpers.callMethod(data, "getOutputHeight");
                        List<?> mainList = (List<?>) XposedHelpers.callMethod(data, "getMainImage");
                        if (mainList == null || mainList.isEmpty()) {
                            return;
                        }
                        Image img = (Image) mainList.get(0);
                        if (img == null || img.getFormat() != ImageFormat.YUV_420_888) {
                            return;
                        }
                        final int inW = img.getWidth();
                        final int inH = img.getHeight();
                        if (inW <= 0 || inH <= 0 || (inW & 1) != 0 || (inH & 1) != 0) {
                            return;
                        }
                        // Only intercept 64MP requests (> 4624x3472); keep normal 16MP/Portrait/Night on hardware Camera 5
                        if (Math.max(outW, inW) <= 4624 && Math.max(outH, inH) <= 3472) {
                            return;
                        }

                        final Object listener = XposedHelpers.callMethod(data, "getResultListener");
                        final String imageTag = (String) XposedHelpers.callMethod(data, "getImageTag");
                        int q = (Integer) XposedHelpers.callMethod(data, "getJpegQuality");
                        final int jpegQuality = (q >= 70 && q <= 100) ? q : 97;
                        final boolean fromPool = (Boolean) XposedHelpers.callMethod(data, "isImageFromPool");
                        final Object dataStatusCb = XposedHelpers.callMethod(data, "getDataStatusCallback");
                        final int rotDeg = resolveRotationDegrees(data, customResCls);

                        // Take ownership: prevent Camera 5 crash / 1728x1728 clamp
                        param.setResult(null);

                        if (listener == null) {
                            releaseInputImage(img, mainList, fromPool, dataStatusCb, poolCls);
                            return;
                        }

                        final long t0 = SystemClock.elapsedRealtime();
                        final String[] layoutTag = new String[1];
                        final byte[] nv21;
                        try {
                            nv21 = imageToNv21Rotated(img, rotDeg, layoutTag);
                        } finally {
                            releaseInputImage(img, mainList, fromPool, dataStatusCb, poolCls);
                        }
                        final long copyMs = SystemClock.elapsedRealtime() - t0;
                        final int jpegW = (rotDeg == 90 || rotDeg == 270) ? inH : inW;
                        final int jpegH = (rotDeg == 90 || rotDeg == 270) ? inW : inH;
                        final int reqW = outW;
                        final int reqH = outH;

                        sJpegExecutor.execute(new Runnable() {
                            @Override
                            public void run() {
                                try {
                                    long tc = SystemClock.elapsedRealtime();
                                    YuvImage yuvImage = new YuvImage(
                                            nv21, ImageFormat.NV21, jpegW, jpegH, new int[]{jpegW, jpegW});
                                    ByteArrayOutputStream baos = new ByteArrayOutputStream(
                                            Math.max(1024 * 1024, (jpegW * jpegH) / 6));
                                    boolean ok = yuvImage.compressToJpeg(
                                            new Rect(0, 0, jpegW, jpegH), jpegQuality, baos);
                                    if (!ok) {
                                        throw new IllegalStateException("YuvImage.compressToJpeg returned false");
                                    }
                                    byte[] jpegBytes = baos.toByteArray();
                                    long compMs = SystemClock.elapsedRealtime() - tc;
                                    Log.i(TAG, "64MP SW-JPEG ok: in=" + inW + "x" + inH
                                            + " out=" + jpegW + "x" + jpegH
                                            + " rot=" + rotDeg
                                            + " req=" + reqW + "x" + reqH
                                            + " layout=" + layoutTag[0]
                                            + " q=" + jpegQuality
                                            + " bytes=" + jpegBytes.length
                                            + " copy=" + copyMs + "ms comp=" + compMs + "ms");
                                    XposedHelpers.callMethod(listener, "onJpegAvailable", jpegBytes, imageTag);
                                } catch (Throwable t) {
                                    Log.e(TAG, "64MP SW-JPEG failed for tag=" + imageTag, t);
                                    try {
                                        XposedHelpers.callMethod(listener, "onError",
                                                String.valueOf(t.getMessage()), imageTag);
                                    } catch (Throwable ignored) {
                                    }
                                }
                            }
                        });
                    } catch (Throwable t) {
                        Log.e(TAG, "VirtualCameraReprocessor.submit hook error", t);
                    }
                }
            });

            XposedBridge.log(TAG + ": Hooked VirtualCameraReprocessor.submit for 64MP SW-JPEG (v1.5)");
        } catch (Throwable t) {
            XposedBridge.log(t);
        }
    }

    private static int resolveRotationDegrees(Object reprocessData, Class<?> customResCls) {
        int deg = -1;
        try {
            Object customRes = XposedHelpers.callMethod(reprocessData, "getTotalCaptureResult");
            if (customRes != null && customResCls != null) {
                Object tcrObj = null;
                try {
                    tcrObj = XposedHelpers.callStaticMethod(
                            customResCls, "toTotalCaptureResult", customRes, -1, true);
                } catch (Throwable ignored) {
                    try {
                        tcrObj = XposedHelpers.callStaticMethod(
                                customResCls, "toTotalCaptureResult", customRes, -1);
                    } catch (Throwable ignored2) {
                    }
                }
                if (tcrObj instanceof TotalCaptureResult) {
                    Integer jo = ((TotalCaptureResult) tcrObj).get(CaptureResult.JPEG_ORIENTATION);
                    if (jo != null) {
                        deg = jo;
                    }
                }
            }
        } catch (Throwable t) {
            Log.w(TAG, "resolveRotationDegrees TCR warn: " + t.getMessage());
        }
        if (deg < 0) {
            try {
                deg = (Integer) XposedHelpers.callMethod(reprocessData, "getOrientation");
            } catch (Throwable ignored) {
                deg = 0;
            }
        }
        deg = ((deg % 360) + 360) % 360;
        if (deg != 0 && deg != 90 && deg != 180 && deg != 270) {
            deg = ((deg + 45) / 90 * 90) % 360;
        }
        return deg;
    }

    private static void releaseInputImage(Image img, List<?> mainList, boolean fromPool,
                                          Object dataStatusCb, Class<?> poolCls) {
        try {
            if (fromPool) {
                try {
                    img.close();
                } catch (Throwable ignored) {
                }
                if (poolCls != null) {
                    Object pool = XposedHelpers.callStaticMethod(poolCls, "getInstance");
                    if (pool != null) {
                        XposedHelpers.callMethod(pool, "releaseImage", img);
                    }
                }
            } else {
                if (dataStatusCb != null) {
                    XposedHelpers.callMethod(dataStatusCb, "onImageClosed", mainList);
                } else {
                    img.close();
                }
            }
        } catch (Throwable t) {
            Log.w(TAG, "releaseInputImage warning: " + t.getMessage());
            try {
                img.close();
            } catch (Throwable ignored) {
            }
        }
    }

    private static byte[] imageToNv21Rotated(Image image, int rotDeg, String[] layoutOut) {
        int width = image.getWidth();
        int height = image.getHeight();
        Image.Plane[] planes = image.getPlanes();
        ByteBuffer yBuf = planes[0].getBuffer();
        ByteBuffer uBuf = planes[1].getBuffer();
        ByteBuffer vBuf = planes[2].getBuffer();
        int yRowStride = planes[0].getRowStride();
        int yPixelStride = planes[0].getPixelStride();
        int uRowStride = planes[1].getRowStride();
        int uPixelStride = planes[1].getPixelStride();
        int vRowStride = planes[2].getRowStride();
        int vPixelStride = planes[2].getPixelStride();

        int ySize = width * height;
        byte[] nv21 = new byte[ySize + (ySize / 2)];

        // 1. Copy & rotate Y plane into nv21[0 .. ySize-1] using single allocation
        ByteBuffer yDup = yBuf.duplicate();
        yDup.rewind();
        if (rotDeg == 0) {
            if (yPixelStride == 1 && yRowStride == width) {
                yDup.get(nv21, 0, ySize);
            } else if (yPixelStride == 1) {
                for (int r = 0; r < height; r++) {
                    yDup.position(r * yRowStride);
                    yDup.get(nv21, r * width, width);
                }
            } else {
                for (int r = 0; r < height; r++) {
                    int rowOff = r * yRowStride;
                    int dstOff = r * width;
                    for (int c = 0; c < width; c++) {
                        nv21[dstOff + c] = yDup.get(rowOff + c * yPixelStride);
                    }
                }
            }
        } else {
            byte[] yRow = new byte[width];
            for (int r = 0; r < height; r++) {
                readYRow(yDup, r * yRowStride, yPixelStride, width, yRow);
                if (rotDeg == 90) {
                    int dstCol = height - 1 - r;
                    int dstIdx = dstCol;
                    for (int c = 0; c < width; c++) {
                        nv21[dstIdx] = yRow[c];
                        dstIdx += height;
                    }
                } else if (rotDeg == 180) {
                    int dstBase = (height - 1 - r) * width + (width - 1);
                    for (int c = 0; c < width; c++) {
                        nv21[dstBase - c] = yRow[c];
                    }
                } else { // 270
                    int dstIdx = (width - 1) * height + r;
                    for (int c = 0; c < width; c++) {
                        nv21[dstIdx] = yRow[c];
                        dstIdx -= height;
                    }
                }
            }
        }

        // 2. Detect semi-planar NV21 vs NV12 vs general planar
        int uvHeight = height / 2;
        int uvWidth = width / 2;
        ByteBuffer uDup = uBuf.duplicate();
        ByteBuffer vDup = vBuf.duplicate();
        uDup.rewind();
        vDup.rewind();
        int uLim = uDup.limit();
        int vLim = vDup.limit();

        int chromaMode = 2; // 0 = NV21, 1 = NV12, 2 = PLANAR
        if (uPixelStride == 2 && vPixelStride == 2 && uRowStride == vRowStride && uvWidth >= 4) {
            boolean matchNv21 = true;
            boolean matchNv12 = true;
            int[] sampleRows = {0, uvHeight / 4, uvHeight / 2, (uvHeight * 3) / 4};
            int checks = Math.min(16, uvWidth - 1);
            for (int sr : sampleRows) {
                int base = sr * vRowStride;
                for (int k = 0; k < checks; k++) {
                    int idx = base + k * 2;
                    if (idx + 1 < vLim && idx < uLim) {
                        if (vDup.get(idx + 1) != uDup.get(idx)) matchNv21 = false;
                    } else {
                        matchNv21 = false;
                    }
                    if (idx + 1 < uLim && idx < vLim) {
                        if (uDup.get(idx + 1) != vDup.get(idx)) matchNv12 = false;
                    } else {
                        matchNv12 = false;
                    }
                }
            }
            if (matchNv21 && !matchNv12) {
                chromaMode = 0;
            } else if (matchNv12 && !matchNv21) {
                chromaMode = 1;
            } else if (matchNv21) {
                chromaMode = 0;
            }
        }

        if (chromaMode == 0) {
            layoutOut[0] = "QTI-NV12(v0)->NV21(yS=" + yRowStride + ",uvS=" + vRowStride + ")";
        } else if (chromaMode == 1) {
            layoutOut[0] = "NV12(u0)->NV21(yS=" + yRowStride + ",uvS=" + uRowStride + ")";
        } else {
            layoutOut[0] = "PLANAR(yS=" + yRowStride + ",uPS=" + uPixelStride + ",vPS=" + vPixelStride + ")";
        }

        // 3. Copy & rotate VU (NV21) chroma plane into nv21[ySize .. end]
        byte[] vuRow = new byte[width];
        byte[] tmpRow = (chromaMode == 0 || chromaMode == 1) ? new byte[width] : null;
        byte[] uPlanar = (chromaMode == 2) ? new byte[uRowStride] : null;
        byte[] vPlanar = (chromaMode == 2) ? new byte[vRowStride] : null;

        for (int r = 0; r < uvHeight; r++) {
            readVuRow(chromaMode, uDup, vDup, uLim, vLim, r, width, uvWidth,
                    uRowStride, vRowStride, uPixelStride, vPixelStride,
                    vuRow, tmpRow, uPlanar, vPlanar);

            if (rotDeg == 0) {
                System.arraycopy(vuRow, 0, nv21, ySize + r * width, width);
            } else if (rotDeg == 90) {
                // Destination UV grid is uvHeight wide x uvWidth tall (row stride = uvHeight * 2 = height)
                int dstCol = uvHeight - 1 - r;
                int dstIdx = ySize + dstCol * 2;
                int dstRowStep = uvHeight * 2;
                for (int c = 0; c < uvWidth; c++) {
                    int s = c * 2;
                    nv21[dstIdx] = vuRow[s];
                    nv21[dstIdx + 1] = vuRow[s + 1];
                    dstIdx += dstRowStep;
                }
            } else if (rotDeg == 180) {
                int dstBase = ySize + (uvHeight - 1 - r) * width + (uvWidth - 1) * 2;
                for (int c = 0; c < uvWidth; c++) {
                    int s = c * 2;
                    int d = dstBase - s;
                    nv21[d] = vuRow[s];
                    nv21[d + 1] = vuRow[s + 1];
                }
            } else { // 270
                int dstRowStep = uvHeight * 2;
                int dstIdx = ySize + (uvWidth - 1) * dstRowStep + r * 2;
                for (int c = 0; c < uvWidth; c++) {
                    int s = c * 2;
                    nv21[dstIdx] = vuRow[s];
                    nv21[dstIdx + 1] = vuRow[s + 1];
                    dstIdx -= dstRowStep;
                }
            }
        }
        return nv21;
    }

    private static void readYRow(ByteBuffer yDup, int rowOff, int yPixelStride, int width, byte[] dst) {
        if (yPixelStride == 1) {
            yDup.position(rowOff);
            yDup.get(dst, 0, width);
        } else {
            for (int c = 0; c < width; c++) {
                dst[c] = yDup.get(rowOff + c * yPixelStride);
            }
        }
    }

    private static void readVuRow(int chromaMode, ByteBuffer uDup, ByteBuffer vDup,
                                  int uLim, int vLim, int r, int width, int uvWidth,
                                  int uRowStride, int vRowStride, int uPixelStride, int vPixelStride,
                                  byte[] vuRow, byte[] tmpRow, byte[] uPlanar, byte[] vPlanar) {
        if (chromaMode == 0) {
            // On Redmi K60 (SM8475) + ColorOS gralloc, Camera 0 Venus semi-planar buffer is
            // NV12 [U0, V0, U1, V1...] while ImageReader maps planes[2] at byte 0 and planes[1] at byte 1.
            // Swap adjacent (U, V) pairs -> (V, U) so YuvImage(NV21) receives true NV21!
            int rowOff = r * vRowStride;
            int avail = vLim - rowOff;
            if (avail >= width) {
                vDup.position(rowOff);
                vDup.get(tmpRow, 0, width);
            } else if (avail == width - 1) {
                vDup.position(rowOff);
                vDup.get(tmpRow, 0, width - 1);
                int lastVIdx = r * uRowStride + width - 2;
                tmpRow[width - 1] = (lastVIdx >= 0 && lastVIdx < uLim) ? uDup.get(lastVIdx) : (byte) 128;
            } else {
                for (int c = 0; c < uvWidth; c++) {
                    int ui = rowOff + c * 2;
                    int vi = r * uRowStride + c * 2;
                    tmpRow[c * 2] = (ui < vLim) ? vDup.get(ui) : (byte) 128;
                    tmpRow[c * 2 + 1] = (vi < uLim) ? uDup.get(vi) : (byte) 128;
                }
            }
            for (int c = 0; c < width; c += 2) {
                vuRow[c] = tmpRow[c + 1];     // V (Cr)
                vuRow[c + 1] = tmpRow[c];     // U (Cb)
            }
        } else if (chromaMode == 1) {
            int rowOff = r * uRowStride;
            int avail = uLim - rowOff;
            if (avail >= width) {
                uDup.position(rowOff);
                uDup.get(tmpRow, 0, width);
            } else {
                int take = Math.max(0, Math.min(avail, width - 1));
                if (take > 0) {
                    uDup.position(rowOff);
                    uDup.get(tmpRow, 0, take);
                }
                int lastVIdx = r * vRowStride + width - 2;
                tmpRow[width - 1] = (lastVIdx >= 0 && lastVIdx < vLim) ? vDup.get(lastVIdx) : (byte) 128;
            }
            for (int c = 0; c < width; c += 2) {
                vuRow[c] = tmpRow[c + 1];     // V
                vuRow[c + 1] = tmpRow[c];     // U
            }
        } else {
            int uOff = r * uRowStride;
            int vOff = r * vRowStride;
            int uLen = Math.min(uRowStride, Math.max(0, uLim - uOff));
            int vLen = Math.min(vRowStride, Math.max(0, vLim - vOff));
            if (uLen > 0) {
                uDup.position(uOff);
                uDup.get(uPlanar, 0, uLen);
            }
            if (vLen > 0) {
                vDup.position(vOff);
                vDup.get(vPlanar, 0, vLen);
            }
            for (int c = 0; c < uvWidth; c++) {
                int vi = c * vPixelStride;
                int ui = c * uPixelStride;
                vuRow[c * 2] = (vi < vLen) ? vPlanar[vi] : (byte) 128;
                vuRow[c * 2 + 1] = (ui < uLen) ? uPlanar[ui] : (byte) 128;
            }
        }
    }

    // -------------------------------------------------------------------------
    // SystemUI AOD Smoothness (com.android.systemui) - 100% compatible with ColorOSEnhance
    // 1. Dynamic AodEnhance Idle-Leak Guard:
    //    ColorOSEnhance unconditionally hooks 120Hz clock alpha & ViewTreeObserver.onGlobalLayout
    //    and recursively crawls the view tree calling Resources.getResourcePackageName() even when
    //    the user has [aod] enabled=false. This guard checks ColorOSEnhance's live Config.enabled
    //    field (~5ns): skips tree-crawling ONLY while [aod] enabled=false, passes through 100% if
    //    the user turns AodEnhance ON, and never touches FluidCloud/ControlCenter/StatusIcons/Nav.
    // 2. Same-Frame GlassEffectHelper.refreshRenderEffect() Coalescer:
    //    ColorOS 17 Glass Clock fires refreshRenderEffect() up to 5x within a single 8.3ms frame
    //    during wake (rebuilding multi-pass AGSL RuntimeShader + RenderEffectMultiInput). Coalescing
    //    within a 16ms window with a guaranteed trailing refresh preserves 100% final visual parity
    //    while eliminating redundant shader rebuild storms.
    // -------------------------------------------------------------------------
    private static void hookSystemUiAodSmoothness(ClassLoader cl) {
        // 1. Lazy detector for ColorOSEnhance's AodEnhance ViewOverrides listeners
        try {
            XposedHelpers.findAndHookMethod(
                    ViewTreeObserver.class,
                    "addOnGlobalLayoutListener",
                    ViewTreeObserver.OnGlobalLayoutListener.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (sAodEnhanceGuarded.get()) {
                                return;
                            }
                            Object l = param.args[0];
                            if (l != null && l.getClass().getName().startsWith("dev.howard.aodenhance.ViewOverrides")) {
                                installAodEnhanceIdleGuard(l.getClass().getClassLoader());
                            }
                        }
                    });
            XposedHelpers.findAndHookMethod(
                    View.class,
                    "addOnAttachStateChangeListener",
                    View.OnAttachStateChangeListener.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (sAodEnhanceGuarded.get()) {
                                return;
                            }
                            Object l = param.args[0];
                            if (l != null && l.getClass().getName().startsWith("dev.howard.aodenhance.ViewOverrides")) {
                                installAodEnhanceIdleGuard(l.getClass().getClassLoader());
                            }
                        }
                    });
            XposedBridge.log(TAG + ": Installed SystemUI AodEnhance idle-leak detector");
        } catch (Throwable t) {
            XposedBridge.log(t);
        }

        // 2. Lazy detector for KeyguardPersonalityClocks GlassEffectHelper plugin ClassLoader
        try {
            XposedHelpers.findAndHookMethod(
                    View.class,
                    "setRenderEffect",
                    RenderEffect.class,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            if (sGlassHelperHooked.get()) {
                                return;
                            }
                            Object v = param.thisObject;
                            if (v != null && v.getClass().getName().startsWith("com.oplus.keyguard.clock.")) {
                                installGlassEffectCoalescer(v.getClass().getClassLoader());
                            }
                        }
                    });
            XposedBridge.log(TAG + ": Installed SystemUI GlassEffectHelper coalescer detector");
        } catch (Throwable t) {
            XposedBridge.log(t);
        }
    }

    private static boolean hookOptional(Class<?> cls, String name, Object... paramTypesAndCallback) {
        try {
            XposedHelpers.findAndHookMethod(cls, name, paramTypesAndCallback);
            return true;
        } catch (Throwable ignored) {
            return false;
        }
    }

    private static void installAodEnhanceIdleGuard(ClassLoader aodCl) {
        if (aodCl == null || !sAodEnhanceGuarded.compareAndSet(false, true)) {
            return;
        }
        try {
            Class<?> voCls = aodCl.loadClass("dev.howard.aodenhance.ViewOverrides");
            final Field fModule = voCls.getDeclaredField("module");
            fModule.setAccessible(true);
            final Field fConfig = fModule.getType().getDeclaredField("config");
            fConfig.setAccessible(true);
            final Field fEnabled = fConfig.getType().getDeclaredField("enabled");
            fEnabled.setAccessible(true);

            // Capture live AodModule reference (without blocking clockRoot/shadeAttached registration so live-toggling
            // [aod] enabled=true later in ColorOSEnhance still discovers and styles all views immediately).
            XC_MethodHook captureModule = new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    try {
                        Object vo = param.thisObject;
                        if (vo != null) {
                            Object mod = fModule.get(vo);
                            if (mod != null) {
                                sAodModuleInstance = mod;
                            }
                        }
                    } catch (Throwable ignored) {
                    }
                }
            };

            XC_MethodHook skipVoidWhenDisabled = new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    try {
                        Object vo = param.thisObject;
                        if (vo == null) {
                            return;
                        }
                        Object mod = fModule.get(vo);
                        if (mod == null) {
                            return;
                        }
                        sAodModuleInstance = mod;
                        Object cfg = fConfig.get(mod);
                        if (cfg != null && !fEnabled.getBoolean(cfg)) {
                            if (sAodGuardFirstHit.compareAndSet(false, true)) {
                                Log.i(TAG, "AodEnhance idle-leak guard active (skipped "
                                        + param.method.getName() + " while [aod] enabled=false)");
                            }
                            param.setResult(null);
                        }
                    } catch (Throwable ignored) {
                        // Fail-open if ColorOSEnhance internals change in a future release
                    }
                }
            };

            XC_MethodHook passthroughArg1WhenDisabled = new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    try {
                        Object vo = param.thisObject;
                        if (vo == null) {
                            return;
                        }
                        Object mod = fModule.get(vo);
                        if (mod == null) {
                            return;
                        }
                        sAodModuleInstance = mod;
                        Object cfg = fConfig.get(mod);
                        if (cfg != null && !fEnabled.getBoolean(cfg)) {
                            param.setResult(param.args[1]);
                        }
                    } catch (Throwable ignored) {
                    }
                }
            };

            int hooked = 0;
            if (hookOptional(voCls, "clockRoot", View.class, captureModule)) hooked++;
            if (hookOptional(voCls, "shadeAttached", View.class, captureModule)) hooked++;
            if (hookOptional(voCls, "setUiState", String.class, boolean.class, captureModule)) hooked++;

            // Short-circuit ALL idle tree-crawls, refreshes, and OnGlobalLayout lambdas when [aod] enabled=false
            if (hookOptional(voCls, "discover", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "discoverClock", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "discoverClockSafely", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "statusInflated", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "widgetView", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "refresh", skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "refreshNow", skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "refreshNow", boolean.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "apply", View.class, boolean.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "lambda$shadeAttached$2", View.class, skipVoidWhenDisabled)) hooked++;
            if (hookOptional(voCls, "lambda$clockRoot$5", View.class, skipVoidWhenDisabled)) hooked++;

            // Fast-path 120Hz View.setAlpha / setTransitionAlpha / setClipBounds interceptors when [aod] enabled=false
            if (hookOptional(voCls, "interceptAlpha", View.class, float.class, passthroughArg1WhenDisabled)) hooked++;
            if (hookOptional(voCls, "interceptTransitionAlpha", View.class, float.class, passthroughArg1WhenDisabled)) hooked++;
            if (hookOptional(voCls, "interceptClip", View.class, Rect.class, passthroughArg1WhenDisabled)) hooked++;

            // Belt-and-suspenders cross-class hook on ClockElements.discover (immune to ART private-method inlining)
            Class<?> clockElemCls = XposedHelpers.findClassIfExists("dev.howard.aodenhance.ClockElements", aodCl);
            if (clockElemCls != null) {
                XC_MethodHook skipClockDiscoverWhenDisabled = new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        try {
                            Object mod = sAodModuleInstance;
                            if (mod == null) {
                                return;
                            }
                            Object cfg = fConfig.get(mod);
                            if (cfg != null && !fEnabled.getBoolean(cfg)) {
                                if (sAodGuardFirstHit.compareAndSet(false, true)) {
                                    Log.i(TAG, "AodEnhance idle-leak guard active (skipped ClockElements.discover while [aod] enabled=false)");
                                }
                                param.setResult(null);
                            }
                        } catch (Throwable ignored) {
                        }
                    }
                };
                if (hookOptional(clockElemCls, "discover", View.class, java.util.function.BiConsumer.class,
                        skipClockDiscoverWhenDisabled)) {
                    hooked++;
                }
            }

            XposedBridge.log(TAG + ": Hooked ColorOSEnhance ViewOverrides idle-leak guard v1.8 ("
                    + hooked + " entrypoints, active ONLY when [aod] enabled=false)");
            Log.i(TAG, "Hooked ColorOSEnhance ViewOverrides idle-leak guard v1.8 (" + hooked + " entrypoints)");
        } catch (Throwable t) {
            sAodEnhanceGuarded.set(false);
            Log.w(TAG, "installAodEnhanceIdleGuard skipped: " + t.getMessage());
        }
    }

    private static void installGlassEffectCoalescer(ClassLoader pluginCl) {
        if (pluginCl == null || !sGlassHelperHooked.compareAndSet(false, true)) {
            return;
        }
        try {
            Class<?> glassCls = pluginCl.loadClass(
                    "com.oplus.keyguard.clock.common.view.livecontent.effect.shader.glass.GlassEffectHelper");
            XposedHelpers.findAndHookMethod(glassCls, "refreshRenderEffect", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (Looper.myLooper() != Looper.getMainLooper()) {
                        return;
                    }
                    if (Boolean.TRUE.equals(sInDeferredGlassRefresh.get())) {
                        return;
                    }
                    final Object self = param.thisObject;
                    if (self == null) {
                        return;
                    }
                    long now = SystemClock.uptimeMillis();
                    Long prev = sLastGlassRefreshMs.get(self);
                    if (prev != null && (now - prev) < 16L) {
                        if (sGlassCoalesceFirstHit.compareAndSet(false, true)) {
                            Log.i(TAG, "GlassEffectHelper coalescer active (merged redundant same-frame refreshRenderEffect)");
                        }
                        param.setResult(Boolean.TRUE);
                        if (!sPendingGlassRefresh.containsKey(self)) {
                            final WeakReference<Object> ref = new WeakReference<Object>(self);
                            final Member method = param.method;
                            Runnable trailing = new Runnable() {
                                @Override
                                public void run() {
                                    Object target = ref.get();
                                    if (target == null) {
                                        return;
                                    }
                                    sPendingGlassRefresh.remove(target);
                                    sLastGlassRefreshMs.put(target, SystemClock.uptimeMillis());
                                    sInDeferredGlassRefresh.set(Boolean.TRUE);
                                    try {
                                        XposedBridge.invokeOriginalMethod(method, target, new Object[0]);
                                    } catch (Throwable ignored) {
                                    } finally {
                                        sInDeferredGlassRefresh.set(Boolean.FALSE);
                                    }
                                }
                            };
                            Handler h = getSysUiMainHandler();
                            if (h != null) {
                                sPendingGlassRefresh.put(self, trailing);
                                h.postDelayed(trailing, 16L);
                            }
                        }
                        return;
                    }
                    Runnable stale = sPendingGlassRefresh.remove(self);
                    if (stale != null) {
                        Handler h = getSysUiMainHandler();
                        if (h != null) {
                            h.removeCallbacks(stale);
                        }
                    }
                    sLastGlassRefreshMs.put(self, now);
                }
            });
            XposedBridge.log(TAG + ": Hooked GlassEffectHelper.refreshRenderEffect same-frame coalescer (16ms + trailing sync)");
            Log.i(TAG, "Hooked GlassEffectHelper.refreshRenderEffect same-frame coalescer");
        } catch (Throwable t) {
            sGlassHelperHooked.set(false);
            Log.w(TAG, "installGlassEffectCoalescer skipped: " + t.getMessage());
        }
    }

    // -------------------------------------------------------------------------
    // SystemUI Post-Unlock Cache & Forced-GC Guard (com.android.systemui, v1.9)
    // Root causes proven via ColorOS 17 SystemUI DEX + gfxinfo telemetry:
    // 1. ResourceTrimmer$onKeyguardGone -> OplusSysUiSchedMgr.trimMemory("keyguard gone")
    //    and ShadeControllerImpl.makeExpandedInvisible -> trimMemory("notificationshade gone")
    //    invoke WindowManagerGlobal.trimMemory(20) + trimCaches(0 = CACHE_TRIM_ALL),
    //    wiping 99.75% of Skia Glyph Cache (3.60 MB -> 9.26 KB) & 99.2% of GPU Image Textures
    //    (19.93 MB -> 156 KB) at the exact moment of unlock, plus freeApkFilePages() after idle.
    // 2. ChargingAnimationImpl$1.onStateChanged() directly calls WindowManagerGlobal.trimMemory(20)
    //    on every unlock (bypassing OplusSysUiSchedMgr & persist.systemui.* props).
    // 3. OplusNotificationShadeWindowViewExImpl$1$1.queueIdle() triggers Runtime.getRuntime().gc()
    //    on every unlock whenever SystemUI PSS > 350MB (normal ColorOS 17 PSS is ~440MB).
    // 4. PrimaryBouncerInteractor$bgHandler$1(what=1) runs System.gc() + runFinalization() + System.gc().
    // Safety: Genuine low-memory trims (RUNNING_LOW/CRITICAL/MODERATE/COMPLETE) and direct
    // OplusFontUtils.doUpdateTypeface -> HardwareRenderer.trimCaches font switches pass through 100%.
    // -------------------------------------------------------------------------
    private static void hookSystemUiUnlockCacheGuard(ClassLoader cl) {
        int hooked = 0;

        // 1. Skip OplusSysUiSchedMgr.trimMemory on routine unlock / shade-close (keeps Glyph & GPU caches warm)
        try {
            Class<?> schedMgrCls = XposedHelpers.findClassIfExists(
                    "com.oplusos.systemui.common.sched.OplusSysUiSchedMgr", cl);
            if (schedMgrCls != null) {
                XposedHelpers.findAndHookMethod(schedMgrCls, "trimMemory", String.class, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        Object arg0 = (param.args != null && param.args.length > 0) ? param.args[0] : null;
                        if ("keyguard gone".equals(arg0)) {
                            sLastUnlockUptimeMs.set(SystemClock.uptimeMillis());
                        }
                        if ("keyguard gone".equals(arg0) || "notificationshade gone".equals(arg0)) {
                            if (sSchedTrimFirstHit.compareAndSet(false, true)) {
                                Log.i(TAG, "UnlockCacheGuard active: skipped OplusSysUiSchedMgr.trimMemory(" + arg0 + ")");
                            }
                            param.setResult(null);
                        }
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "UnlockCacheGuard: OplusSysUiSchedMgr.trimMemory hook skipped: " + t.getMessage());
        }

        // 2. Skip routine UI_HIDDEN(20) / BACKGROUND(40) WindowManagerGlobal.trimMemory strictly in SystemUI
        //    (blocks ChargingAnimationImpl$1.onStateChanged & non-critical background trims; passes real OOM trims)
        try {
            Class<?> wmgCls = XposedHelpers.findClassIfExists("android.view.WindowManagerGlobal", cl);
            if (wmgCls != null) {
                XposedHelpers.findAndHookMethod(wmgCls, "trimMemory", int.class, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        int level = ((Integer) param.args[0]).intValue();
                        if (level == ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN
                                || level == ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) {
                            if (sWmTrimFirstHit.compareAndSet(false, true)) {
                                Log.i(TAG, "UnlockCacheGuard active: skipped WindowManagerGlobal.trimMemory(level=" + level + ")");
                            }
                            param.setResult(null);
                        }
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "UnlockCacheGuard: WindowManagerGlobal.trimMemory hook skipped: " + t.getMessage());
        }

        // 3. Skip forced post-unlock Runtime.gc() IdleHandler in OplusNotificationShadeWindowViewExImpl
        try {
            Class<?> idleGcCls = XposedHelpers.findClassIfExists(
                    "com.oplus.systemui.shade.OplusNotificationShadeWindowViewExImpl$1$1", cl);
            if (idleGcCls != null) {
                XposedHelpers.findAndHookMethod(idleGcCls, "queueIdle", new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        if (sUnlockGcFirstHit.compareAndSet(false, true)) {
                            Log.i(TAG, "UnlockCacheGuard active: skipped post-unlock forced Runtime.gc() IdleHandler");
                        }
                        param.setResult(Boolean.FALSE);
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "UnlockCacheGuard: OplusNotificationShadeWindowViewExImpl$1$1 hook skipped: " + t.getMessage());
        }

        // 4. Skip double System.gc() + runFinalization() in PrimaryBouncerInteractor$bgHandler$1 (what == 1)
        try {
            Class<?> bouncerBgCls = XposedHelpers.findClassIfExists(
                    "com.android.systemui.bouncer.domain.interactor.PrimaryBouncerInteractor$bgHandler$1", cl);
            if (bouncerBgCls != null) {
                XposedHelpers.findAndHookMethod(bouncerBgCls, "handleMessage", Message.class, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        Object arg0 = (param.args != null && param.args.length > 0) ? param.args[0] : null;
                        if (arg0 instanceof Message && ((Message) arg0).what == 1) {
                            if (sBouncerGcFirstHit.compareAndSet(false, true)) {
                                Log.i(TAG, "UnlockCacheGuard active: skipped PrimaryBouncerInteractor double System.gc()");
                            }
                            param.setResult(null);
                        }
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "UnlockCacheGuard: PrimaryBouncerInteractor$bgHandler$1 hook skipped: " + t.getMessage());
        }

        XposedBridge.log(TAG + ": Installed SystemUI Post-Unlock Cache & GC Guard v1.9 (" + hooked + "/4 hooks)");
        Log.i(TAG, "Installed SystemUI Post-Unlock Cache & GC Guard v1.9 (" + hooked + "/4 hooks)");
    }

    // -------------------------------------------------------------------------
    // SystemUI Post-Unlock & Panel-Expand BlurShot Storm Guard (com.android.systemui, v1.10)
    // Root causes proven via SurfaceFlinger/BlurService atrace + ColorOS 17 DEX:
    // 1. PlatformBlurManagerImpl.setPlatformBlurMode forces MOTION_120 (blurFrequency=1 -> 8ms)
    //    whenever panelExpandBoost=true (shade pull-down/close).
    // 2. Right after unlock (0..3.0s), ColorfulEngine (2K unlock video) and Launcher (icon fly-in)
    //    submit frames every Vsync below VRI-NotificationShade, triggering ~70-85 SurfaceFlinger
    //    captureLayers calls/sec -> BlurService [Blur-6797] 5-7.5ms/frame -> ContinuousBlurDrawable
    //    onBlurComplete -> RenderThread prepareTree 12-15ms -> Main Thread draw-VRI 22-26ms stall.
    // Fix:
    //   - Within 3.0s of unlock (non-volume shade), switch VRI-NotificationShade to STATIC (-1)
    //     for a crisp single-capture frosted backdrop with zero continuous captureLayers storm,
    //     and seamlessly restore MOTION (4 = 30fps) at t+3.1s if shade remains open.
    //   - Outside the 3.0s post-unlock window, clamp panelExpandBoost MOTION_120 (1) -> MOTION (4)
    //     so pulling down over live video/games keeps smooth dynamic blur at 75% lower capture cost.
    //   - Volume slider (volumeBlurActive=true / applyVolumeMotionFrequency) passes through untouched.
    // -------------------------------------------------------------------------
    private static void hookSystemUiBlurStormGuard(ClassLoader cl) {
        int hooked = 0;

        // 1. Record exact unlock animation start timestamp (complements trimMemory("keyguard gone"))
        try {
            Class<?> unlockAnimCls = XposedHelpers.findClassIfExists(
                    "com.oplus.keyguard.OplusKeyguardUnlockAnimationControllerExImpl", cl);
            Class<?> npvcCls = XposedHelpers.findClassIfExists(
                    "com.android.systemui.shade.NotificationPanelViewController", cl);
            if (unlockAnimCls != null && npvcCls != null) {
                XposedHelpers.findAndHookMethod(unlockAnimCls, "onUnlockAnimationStarted", npvcCls, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        sLastUnlockUptimeMs.set(SystemClock.uptimeMillis());
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "BlurStormGuard: onUnlockAnimationStarted hook skipped: " + t.getMessage());
        }

        // 2. Track PlatformBlurManagerImpl.setPlatformBlurMode + resumeBlur/pauseBlur lifecycle
        try {
            Class<?> pbmCls = XposedHelpers.findClassIfExists(
                    "com.oplus.systemui.panelanimation.platformblur.PlatformBlurManagerImpl", cl);
            Class<?> modeCls = XposedHelpers.findClassIfExists(
                    "com.android.systemui.panelanimation.platformblur.PlatformBlurManager$PlatformBlurMode", cl);
            if (pbmCls != null && modeCls != null) {
                XposedHelpers.findAndHookMethod(pbmCls, "setPlatformBlurMode", modeCls, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        boolean vol = false;
                        try {
                            if (param.thisObject != null) {
                                vol = XposedHelpers.getBooleanField(param.thisObject, "volumeBlurActive");
                            }
                        } catch (Throwable ignored) {
                        }
                        sCurVolumeBlurActive.set(Boolean.valueOf(vol));
                        sInSetPlatformBlurMode.set(Boolean.TRUE);
                    }

                    @Override
                    protected void afterHookedMethod(MethodHookParam param) {
                        sInSetPlatformBlurMode.set(Boolean.FALSE);
                        sCurVolumeBlurActive.set(Boolean.FALSE);
                    }
                });
                XposedHelpers.findAndHookMethod(pbmCls, "resumeBlur", String.class, new XC_MethodHook() {
                    @Override
                    protected void afterHookedMethod(MethodHookParam param) {
                        sShadeBlurResumed.set(true);
                    }
                });
                XposedHelpers.findAndHookMethod(pbmCls, "pauseBlur", String.class, boolean.class, new XC_MethodHook() {
                    @Override
                    protected void afterHookedMethod(MethodHookParam param) {
                        sShadeBlurResumed.set(false);
                        sBlurRestoreGen.incrementAndGet();
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "BlurStormGuard: PlatformBlurManagerImpl hook skipped: " + t.getMessage());
        }

        // 3. Intercept Blur.setBlurFrequency(Context, int) for shade calls only
        try {
            final Class<?> blurCls = XposedHelpers.findClassIfExists("com.oplus.posteffect.Blur", cl);
            if (blurCls != null) {
                XposedHelpers.findAndHookMethod(blurCls, "setBlurFrequency", Context.class, int.class, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        if (Boolean.TRUE.equals(sReenteringBlurFreq.get())) {
                            return;
                        }
                        if (!Boolean.TRUE.equals(sInSetPlatformBlurMode.get())) {
                            return;
                        }
                        if (Boolean.TRUE.equals(sCurVolumeBlurActive.get())) {
                            return;
                        }
                        if (param.args == null || param.args.length < 2 || !(param.args[1] instanceof Integer)) {
                            return;
                        }
                        int freq = ((Integer) param.args[1]).intValue();
                        if (freq <= 0) {
                            return;
                        }
                        long unlockMs = sLastUnlockUptimeMs.get();
                        long now = SystemClock.uptimeMillis();
                        long elapsed = (unlockMs > 0L) ? (now - unlockMs) : Long.MAX_VALUE;
                        if (elapsed >= 0L && elapsed < POST_UNLOCK_STATIC_BLUR_MS) {
                            param.args[1] = Integer.valueOf(-1);
                            if (sBlurGuardFirstHit.compareAndSet(false, true)) {
                                Log.i(TAG, "BlurStormGuard active: post-unlock (" + elapsed
                                        + "ms) shade blurFrequency " + freq + " -> -1 (STATIC)");
                            }
                            final long gen = sBlurRestoreGen.incrementAndGet();
                            final Context appCtx = (param.args[0] instanceof Context)
                                    ? ((Context) param.args[0]).getApplicationContext() : null;
                            Handler h = getSysUiMainHandler();
                            if (h != null && appCtx != null) {
                                long delay = (POST_UNLOCK_STATIC_BLUR_MS + 100L) - elapsed;
                                if (delay < 150L) {
                                    delay = 150L;
                                }
                                h.postDelayed(new Runnable() {
                                    @Override
                                    public void run() {
                                        if (sBlurRestoreGen.get() != gen || !sShadeBlurResumed.get()) {
                                            return;
                                        }
                                        sReenteringBlurFreq.set(Boolean.TRUE);
                                        try {
                                            XposedHelpers.callStaticMethod(blurCls, "setBlurFrequency", appCtx, 4);
                                        } catch (Throwable ignored) {
                                        } finally {
                                            sReenteringBlurFreq.set(Boolean.FALSE);
                                        }
                                    }
                                }, delay);
                            }
                        } else {
                            sBlurRestoreGen.incrementAndGet();
                            if (freq == 1) {
                                param.args[1] = Integer.valueOf(4);
                                if (sBlurClampFirstHit.compareAndSet(false, true)) {
                                    Log.i(TAG, "BlurStormGuard active: panelExpandBoost blurFrequency 1 (120fps) -> 4 (30fps)");
                                }
                            }
                        }
                    }
                });
                hooked++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "BlurStormGuard: Blur.setBlurFrequency hook skipped: " + t.getMessage());
        }

        XposedBridge.log(TAG + ": Installed SystemUI BlurShot Storm Guard v1.10 (" + hooked + "/3 hooks)");
        Log.i(TAG, "Installed SystemUI BlurShot Storm Guard v1.10 (" + hooked + "/3 hooks)");
    }
}
