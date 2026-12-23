package com.mehndiar.mehndi_ar.ar

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max

/**
 * Low-latency One-Euro Filter (Casiez et al.) for jitter-free 3D hand tracking.
 */
class OneEuroFilter1D(
    private val minCutoff: Double = 1.25,
    private val beta: Double = 0.018,
    private val dCutoff: Double = 1.0,
) {
    private var hasPrev = false
    private var prevValue = 0.0
    private var prevDerivative = 0.0
    private var prevTimestampSec = 0.0

    fun reset() {
        hasPrev = false
        prevValue = 0.0
        prevDerivative = 0.0
        prevTimestampSec = 0.0
    }

    fun filter(value: Double, timestampSec: Double): Double {
        if (!hasPrev) {
            hasPrev = true
            prevValue = value
            prevDerivative = 0.0
            prevTimestampSec = timestampSec
            return value
        }

        val dt = max(1e-4, timestampSec - prevTimestampSec)
        val rawDeriv = (value - prevValue) / dt
        val ed = lowPass(rawDeriv, prevDerivative, alpha(dCutoff, dt))
        val cutoff = minCutoff + beta * abs(ed)
        val filtered = lowPass(value, prevValue, alpha(cutoff, dt))

        prevValue = filtered
        prevDerivative = ed
        prevTimestampSec = timestampSec
        return filtered
    }

    private fun alpha(cutoff: Double, dt: Double): Double {
        val tau = 1.0 / (2.0 * PI * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    private fun lowPass(x: Double, prevX: Double, a: Double): Double {
        return a * x + (1.0 - a) * prevX
    }
}

data class Vec3f(val x: Float, val y: Float, val z: Float)

/**
 * Smooths all 21 3D hand landmarks simultaneously while resetting cleanly
 * after hand re-entry so the Mehndi snaps immediately into its locked spot.
 */
class HandLandmarkSmoother3D(
    minCutoff: Double = 1.25,
    beta: Double = 0.018,
) {
    private val filters = Array(21 * 3) { OneEuroFilter1D(minCutoff = minCutoff, beta = beta) }
    private var lastTimestampSec = -1.0

    fun reset() {
        for (f in filters) f.reset()
        lastTimestampSec = -1.0
    }

    fun smooth(raw: List<Vec3f>, timestampSec: Double): Array<Vec3f> {
        if (lastTimestampSec > 0.0 && (timestampSec - lastTimestampSec) > 0.25) {
            // Hand re-entered frame after absence: snap immediately without slow drift.
            reset()
        }
        lastTimestampSec = timestampSec

        return Array(21) { i ->
            val p = raw[i]
            Vec3f(
                x = filters[i * 3].filter(p.x.toDouble(), timestampSec).toFloat(),
                y = filters[i * 3 + 1].filter(p.y.toDouble(), timestampSec).toFloat(),
                z = filters[i * 3 + 2].filter(p.z.toDouble(), timestampSec).toFloat(),
            )
        }
    }
}
