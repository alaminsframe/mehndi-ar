package com.mehndiar.mehndi_ar.ar

import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin

data class AnchorParams(
    val designId: String = "",
    val offsetU: Float = 0f,
    val offsetV: Float = 0f,
    val scale: Float = 1f,
    val rotationRad: Float = 0f,
    val opacity: Float = 0.90f,
    val skinBlendStrength: Float = 0.85f,
    val stainR: Float = 0.29f,
    val stainG: Float = 0.075f,
    val stainB: Float = 0.043f,
    val isLightInk: Boolean = false,
    val mirrorHorizontal: Boolean = false,
)

data class HandMeshPacket(
    val vertexData: FloatArray, // Interleaved: ndcX, ndcY, texU, texV, edgeFalloff (5 floats/vertex)
    val vertexCount: Int,
    val side: String, // "palm" or "back"
    val handedness: String, // "left" or "right"
)

/**
 * Builds a smooth, deformable anatomical 3D Hand UV Mesh (palm, wrist cuff,
 * and 3-column cylindrical ribbons for all 5 articulated fingers) directly in
 * Canonical Hand-Local UV Space so designs remain permanently anchored across
 * hand rotation, finger curling, and camera exit/re-entry.
 */
object HandMeshBuilder {
    private const val FLOATS_PER_VERTEX = 5

    // Canonical UV map matching Dart HandMeshTopology & built-in assets/designs/*.png
    private val canonicalUV = arrayOf(
        0.50f to 0.86f, // 0: WRIST
        0.30f to 0.78f, // 1: THUMB_CMC
        0.20f to 0.68f, // 2: THUMB_MCP
        0.13f to 0.56f, // 3: THUMB_IP
        0.09f to 0.45f, // 4: THUMB_TIP
        0.34f to 0.48f, // 5: INDEX_MCP
        0.32f to 0.34f, // 6: INDEX_PIP
        0.31f to 0.22f, // 7: INDEX_DIP
        0.30f to 0.12f, // 8: INDEX_TIP
        0.48f to 0.45f, // 9: MIDDLE_MCP
        0.48f to 0.29f, // 10: MIDDLE_PIP
        0.48f to 0.17f, // 11: MIDDLE_DIP
        0.48f to 0.06f, // 12: MIDDLE_TIP
        0.62f to 0.47f, // 13: RING_MCP
        0.63f to 0.32f, // 14: RING_PIP
        0.64f to 0.20f, // 15: RING_DIP
        0.65f to 0.10f, // 16: RING_TIP
        0.74f to 0.52f, // 17: PINKY_MCP
        0.77f to 0.39f, // 18: PINKY_PIP
        0.79f to 0.29f, // 19: PINKY_DIP
        0.81f to 0.20f, // 20: PINKY_TIP
    )

    private val fingerChains = arrayOf(
        intArrayOf(1, 2, 3, 4),     // Thumb
        intArrayOf(5, 6, 7, 8),     // Index
        intArrayOf(9, 10, 11, 12),  // Middle
        intArrayOf(13, 14, 15, 16), // Ring
        intArrayOf(17, 18, 19, 20), // Pinky
    )

    private val fingerWidthRatios = floatArrayOf(0.115f, 0.095f, 0.098f, 0.092f, 0.078f)
    private val fingerUvHalfWidths = floatArrayOf(0.050f, 0.044f, 0.046f, 0.043f, 0.036f)

    /**
     * Detects whether the Palm or Back of the hand faces the camera using
     * the 3D cross product normal (IndexMCP - Wrist) x (PinkyMCP - Wrist).
     */
    fun detectSurfaceSide(
        landmarks: Array<Vec3f>,
        handedness: String,
        isMirroredFrontCamera: Boolean,
    ): String {
        val w = landmarks[0]
        val idx = landmarks[5]
        val pky = landmarks[17]
        val v1x = idx.x - w.x
        val v1y = idx.y - w.y
        val v2x = pky.x - w.x
        val v2y = pky.y - w.y
        var nz = v1x * v2y - v1y * v2x
        if (handedness.equals("left", ignoreCase = true)) nz = -nz
        if (isMirroredFrontCamera) nz = -nz
        return if (nz > 0f) "palm" else "back"
    }

    /**
     * Generates triangles covering:
     *  - Subdivided radial Palm/Back-of-Hand fan (smooth curvature + wrist cuff)
     *  - Articulated 3-column finger ribbons for all 5 fingers
     */
    fun buildMesh(
        landmarks: Array<Vec3f>,
        handedness: String,
        surfaceSide: String,
        anchor: AnchorParams,
    ): HandMeshPacket {
        // Max triangles: ~16 palm/wrist + 5 fingers * 3 segs * 4 tris = ~76 triangles = 228 vertices
        val out = FloatArray(320 * FLOATS_PER_VERTEX)
        var cursor = 0

        val autoMirror = (handedness.equals("left", ignoreCase = true) xor (surfaceSide == "back"))
        val effectiveMirror = autoMirror xor anchor.mirrorHorizontal

        fun pushVertex(imgX: Float, imgY: Float, rawU: Float, rawV: Float, falloff: Float) {
            val ndcX = imgX * 2f - 1f
            val ndcY = 1f - imgY * 2f
            val (tu, tv) = transformUv(rawU, rawV, anchor, effectiveMirror)
            out[cursor++] = ndcX
            out[cursor++] = ndcY
            out[cursor++] = tu
            out[cursor++] = tv
            out[cursor++] = falloff
        }

        fun pushTriangle(
            x0: Float, y0: Float, u0: Float, v0: Float, f0: Float,
            x1: Float, y1: Float, u1: Float, v1: Float, f1: Float,
            x2: Float, y2: Float, u2: Float, v2: Float, f2: Float,
        ) {
            pushVertex(x0, y0, u0, v0, f0)
            pushVertex(x1, y1, u1, v1, f1)
            pushVertex(x2, y2, u2, v2, f2)
        }

        val wrist = landmarks[0]
        val thumbCmc = landmarks[1]
        val thumbMcp = landmarks[2]
        val idxMcp = landmarks[5]
        val midMcp = landmarks[9]
        val ringMcp = landmarks[13]
        val pkyMcp = landmarks[17]

        // Anatomical hand width scale (distance between index MCP and pinky MCP)
        val palmWidth = max(0.06f, hypot(pkyMcp.x - idxMcp.x, pkyMcp.y - idxMcp.y))

        // Palm center centroid
        val cx = (wrist.x + idxMcp.x + midMcp.x + ringMcp.x + pkyMcp.x) * 0.2f
        val cy = (wrist.y + idxMcp.y + midMcp.y + ringMcp.y + pkyMcp.y) * 0.2f
        val cu = 0.50f
        val cv = 0.66f

        // Compute slightly widened anatomical palm perimeter for realistic edge coverage
        val wristAxisX = wrist.x - midMcp.x
        val wristAxisY = wrist.y - midMcp.y
        val palmPerpX = (pkyMcp.x - idxMcp.x)
        val palmPerpY = (pkyMcp.y - idxMcp.y)

        // Wrist left & right cuff corners (slightly below wrist for bridal bracelets)
        val wristLeftX = wrist.x - palmPerpX * 0.36f + wristAxisX * 0.08f
        val wristLeftY = wrist.y - palmPerpY * 0.36f + wristAxisY * 0.08f
        val wristRightX = wrist.x + palmPerpX * 0.36f + wristAxisX * 0.08f
        val wristRightY = wrist.y + palmPerpY * 0.36f + wristAxisY * 0.08f

        // Outer pinky palm edge midpoint
        val outerPalmX = (wristRightX + pkyMcp.x) * 0.52f + palmPerpX * 0.06f
        val outerPalmY = (wristRightY + pkyMcp.y) * 0.52f + palmPerpY * 0.06f

        // Ordered perimeter around the palm center (clockwise in image space)
        val ringX = floatArrayOf(
            wristLeftX, thumbCmc.x, thumbMcp.x, idxMcp.x, midMcp.x,
            ringMcp.x, pkyMcp.x, outerPalmX, wristRightX,
        )
        val ringY = floatArrayOf(
            wristLeftY, thumbCmc.y, thumbMcp.y, idxMcp.y, midMcp.y,
            ringMcp.y, pkyMcp.y, outerPalmY, wristRightY,
        )
        val ringU = floatArrayOf(0.35f, 0.30f, 0.22f, 0.34f, 0.48f, 0.62f, 0.74f, 0.76f, 0.65f)
        val ringV = floatArrayOf(0.87f, 0.78f, 0.68f, 0.48f, 0.45f, 0.47f, 0.52f, 0.70f, 0.87f)
        val ringFalloff = floatArrayOf(0.75f, 0.72f, 0.68f, 0.90f, 0.95f, 0.92f, 0.85f, 0.65f, 0.75f)

        // 1. Subdivided radial palm fan (2 rings: inner 55% + outer 100%)
        val nRing = ringX.size
        for (i in 0 until nRing) {
            val next = (i + 1) % nRing
            val mid0X = (cx + ringX[i]) * 0.5f
            val mid0Y = (cy + ringY[i]) * 0.5f
            val mid0U = (cu + ringU[i]) * 0.5f
            val mid0V = (cv + ringV[i]) * 0.5f

            val mid1X = (cx + ringX[next]) * 0.5f
            val mid1Y = (cy + ringY[next]) * 0.5f
            val mid1U = (cu + ringU[next]) * 0.5f
            val mid1V = (cv + ringV[next]) * 0.5f

            // Inner triangle
            pushTriangle(
                cx, cy, cu, cv, 1.0f,
                mid0X, mid0Y, mid0U, mid0V, 0.96f,
                mid1X, mid1Y, mid1U, mid1V, 0.96f,
            )
            // Outer quad split into 2 triangles
            pushTriangle(
                mid0X, mid0Y, mid0U, mid0V, 0.96f,
                ringX[i], ringY[i], ringU[i], ringV[i], ringFalloff[i],
                ringX[next], ringY[next], ringU[next], ringV[next], ringFalloff[next],
            )
            pushTriangle(
                mid0X, mid0Y, mid0U, mid0V, 0.96f,
                ringX[next], ringY[next], ringU[next], ringV[next], ringFalloff[next],
                mid1X, mid1Y, mid1U, mid1V, 0.96f,
            )
        }

        // 2. Forearm / Wrist Cuff Extension (for bridal bracelets)
        val foreLeftX = wristLeftX + wristAxisX * 0.24f
        val foreLeftY = wristLeftY + wristAxisY * 0.24f
        val foreRightX = wristRightX + wristAxisX * 0.24f
        val foreRightY = wristRightY + wristAxisY * 0.24f
        pushTriangle(
            wristLeftX, wristLeftY, 0.35f, 0.87f, 0.75f,
            foreLeftX, foreLeftY, 0.36f, 0.97f, 0.25f,
            foreRightX, foreRightY, 0.64f, 0.97f, 0.25f,
        )
        pushTriangle(
            wristLeftX, wristLeftY, 0.35f, 0.87f, 0.75f,
            foreRightX, foreRightY, 0.64f, 0.97f, 0.25f,
            wristRightX, wristRightY, 0.65f, 0.87f, 0.75f,
        )

        // 3. Articulated 3-column cylindrical ribbons for all 5 fingers
        for (fIdx in fingerChains.indices) {
            val chain = fingerChains[fIdx]
            val baseHalfW = palmWidth * fingerWidthRatios[fIdx]
            val uvHalfW = fingerUvHalfWidths[fIdx]

            for (seg in 0 until chain.size - 1) {
                val aIdx = chain[seg]
                val bIdx = chain[seg + 1]
                val a = landmarks[aIdx]
                val b = landmarks[bIdx]

                val dx = b.x - a.x
                val dy = b.y - a.y
                val len = max(1e-4f, hypot(dx, dy))
                // Perpendicular unit vector across finger width
                val nx = -dy / len
                val ny = dx / len

                // Slight anatomical taper toward fingertip
                val taperA = 1.0f - seg * 0.14f
                val taperB = 1.0f - (seg + 1) * 0.16f
                val hwA = baseHalfW * taperA
                val hwB = baseHalfW * taperB

                val (uA, vA) = canonicalUV[aIdx]
                val (uB, vB) = canonicalUV[bIdx]
                val uvW_A = uvHalfW * taperA
                val uvW_B = uvHalfW * taperB

                // Left half strip (left edge -> center ridge)
                val aLx = a.x - nx * hwA
                val aLy = a.y - ny * hwA
                val bLx = b.x - nx * hwB
                val bLy = b.y - ny * hwB
                val aRx = a.x + nx * hwA
                val aRy = a.y + ny * hwA
                val bRx = b.x + nx * hwB
                val bRy = b.y + ny * hwB

                // Left quad (2 triangles)
                pushTriangle(
                    aLx, aLy, uA - uvW_A, vA, 0.22f,
                    bLx, bLy, uB - uvW_B, vB, 0.20f,
                    b.x, b.y, uB, vB, 0.94f,
                )
                pushTriangle(
                    aLx, aLy, uA - uvW_A, vA, 0.22f,
                    b.x, b.y, uB, vB, 0.94f,
                    a.x, a.y, uA, vA, 0.96f,
                )

                // Right quad (2 triangles)
                pushTriangle(
                    a.x, a.y, uA, vA, 0.96f,
                    b.x, b.y, uB, vB, 0.94f,
                    bRx, bRy, uB + uvW_B, vB, 0.20f,
                )
                pushTriangle(
                    a.x, a.y, uA, vA, 0.96f,
                    bRx, bRy, uB + uvW_B, vB, 0.20f,
                    aRx, aRy, uA + uvW_A, vA, 0.22f,
                )
            }
        }

        val vertexCount = cursor / FLOATS_PER_VERTEX
        return HandMeshPacket(
            vertexData = out.copyOf(cursor),
            vertexCount = vertexCount,
            side = surfaceSide,
            handedness = handedness,
        )
    }

    private fun transformUv(
        u: Float,
        v: Float,
        anchor: AnchorParams,
        mirrorHorizontal: Boolean,
    ): Pair<Float, Float> {
        val safeScale = anchor.scale.coerceIn(0.35f, 2.6f)
        val pivotU = 0.50f
        val pivotV = 0.66f
        val baseU = if (mirrorHorizontal) (1f - u) else u
        val du = baseU - pivotU - anchor.offsetU
        val dv = v - pivotV - anchor.offsetV
        val cosR = cos(-anchor.rotationRad.toDouble()).toFloat()
        val sinR = sin(-anchor.rotationRad.toDouble()).toFloat()
        val ru = (du * cosR - dv * sinR) / safeScale
        val rv = (du * sinR + dv * cosR) / safeScale
        return (ru + pivotU) to (rv + pivotV)
    }
}
