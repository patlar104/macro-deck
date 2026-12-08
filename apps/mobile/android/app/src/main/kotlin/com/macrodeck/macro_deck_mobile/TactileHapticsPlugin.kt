package com.macrodeck.macro_deck_mobile

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * Native Android tactile haptics plugin using `VibrationEffect.Composition` primitives
 * (PRIMITIVE_CLICK, PRIMITIVE_TICK, PRIMITIVE_LOW_TICK, PRIMITIVE_THUD) on API 30+
 * with graceful fallback to scaled `VibrationEffect.createOneShot`.
 */
class TactileHapticsPlugin(private val context: Context) : MethodChannel.MethodCallHandler {

    private val vibrator: Vibrator? by lazy {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val mgr = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            mgr?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "warmUp" -> result.success(vibrator?.hasVibrator() == true)
            "keyDown" -> {
                val intensity = (call.argument<Double>("intensity") ?: 0.85).toFloat().coerceIn(0.05f, 1f)
                val soft = call.argument<String>("profile") == "soft_tap"
                playPrimitive(
                    if (soft) VibrationEffect.Composition.PRIMITIVE_TICK else VibrationEffect.Composition.PRIMITIVE_CLICK,
                    intensity,
                    fallbackMs = if (soft) 10L else 14L
                )
                result.success(null)
            }
            "keyUp" -> {
                val intensity = ((call.argument<Double>("intensity") ?: 0.85).toFloat() * 0.45f).coerceIn(0.05f, 1f)
                playPrimitive(VibrationEffect.Composition.PRIMITIVE_LOW_TICK, intensity, fallbackMs = 7L)
                result.success(null)
            }
            "dialDetent" -> {
                val velocity = (call.argument<Double>("velocity") ?: 0.5).toFloat().coerceIn(0f, 1f)
                val scale = (call.argument<Double>("intensity") ?: 0.9).toFloat().coerceIn(0.05f, 1f)
                val isAccent = call.argument<Boolean>("isAccent") ?: false
                val strength = ((0.35f + velocity * 0.60f) * scale).coerceIn(0.05f, 1f)
                val prim = if (isAccent) {
                    VibrationEffect.Composition.PRIMITIVE_CLICK
                } else {
                    VibrationEffect.Composition.PRIMITIVE_TICK
                }
                playPrimitive(prim, strength, fallbackMs = if (isAccent) 14L else 8L)
                result.success(null)
            }
            "sliderTick" -> {
                val scale = (call.argument<Double>("intensity") ?: 0.85).toFloat().coerceIn(0.05f, 1f)
                val isBoundary = call.argument<Boolean>("isBoundary") ?: false
                val isCenter = call.argument<Boolean>("isCenterDetent") ?: false
                when {
                    isBoundary -> playPrimitive(VibrationEffect.Composition.PRIMITIVE_THUD, scale, fallbackMs = 22L)
                    isCenter -> playPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, (scale * 0.85f).coerceIn(0.05f, 1f), fallbackMs = 12L)
                    else -> playPrimitive(VibrationEffect.Composition.PRIMITIVE_LOW_TICK, (scale * 0.45f).coerceIn(0.05f, 1f), fallbackMs = 6L)
                }
                result.success(null)
            }
            "profileSwitch" -> {
                playDoublePulse()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun playPrimitive(primitiveId: Int, scale: Float, fallbackMs: Long) {
        val v = vibrator ?: return
        if (!v.hasVibrator()) return

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val supported = v.areAllPrimitivesSupported(primitiveId)
                if (supported) {
                    val effect = VibrationEffect.startComposition()
                        .addPrimitive(primitiveId, scale.coerceIn(0.05f, 1f))
                        .compose()
                    v.vibrate(effect)
                    return
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val amp = (scale * 255f).roundToInt().coerceIn(1, 255)
                v.vibrate(VibrationEffect.createOneShot(fallbackMs, amp))
            }
        } catch (_: SecurityException) {
            // Gracefully ignore if VIBRATE permission is unavailable on a restricted device.
        }
    }

    private fun playDoublePulse() {
        val v = vibrator ?: return
        if (!v.hasVibrator()) return

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                v.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_TICK, VibrationEffect.Composition.PRIMITIVE_CLICK)
            ) {
                val effect = VibrationEffect.startComposition()
                    .addPrimitive(VibrationEffect.Composition.PRIMITIVE_TICK, 0.55f, 0)
                    .addPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, 0.80f, 55)
                    .compose()
                v.vibrate(effect)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 10, 45, 14), intArrayOf(0, 120, 0, 190), -1))
            }
        } catch (_: SecurityException) {
            // Gracefully ignore if VIBRATE permission is unavailable on a restricted device.
        }
    }
}
