package com.eazy.pos

import java.io.ByteArrayOutputStream
import kotlin.math.min
import kotlin.math.roundToInt

internal object SunmiRasterEncoder {
    fun encode(pixels: ByteArray, width: Int, height: Int, targetWidth: Int): ByteArray {
        require(width > 0 && height > 0 && pixels.size.toLong() == width.toLong() * height * 4)
        require(targetWidth == 384 || targetWidth == 576)

        var left = width
        var right = -1
        var bottom = -1
        for (y in height - 1 downTo 0) {
            val row = y * width * 4
            if (bottom < 0) {
                if ((0 until width).none { x -> ink(pixels, row + x * 4, 244.8) }) continue
                bottom = y
            }
            for (x in 0 until left) {
                if (ink(pixels, row + x * 4, 244.8)) {
                    left = x
                    break
                }
            }
            for (x in width - 1 downTo right + 1) {
                if (ink(pixels, row + x * 4, 244.8)) {
                    right = x
                    break
                }
            }
            if (left == 0 && right == width - 1) break
        }

        val cropHeight = if (bottom < 0) height else min(height, bottom + 33)
        val cropLeft = (left - 8).coerceAtLeast(0)
        val contentWidth = if (bottom < 0) 0 else min(width - 1, right + 8) - cropLeft + 1
        val outputWidth = min(targetWidth, contentWidth)
        val resize = contentWidth > targetWidth
        val outputHeight = if (resize) {
            (cropHeight * targetWidth.toDouble() / contentWidth).roundToInt().coerceAtLeast(1)
        } else {
            cropHeight
        }
        val rowBytes = targetWidth / 8
        val padding = (targetWidth - outputWidth) / 2
        val output = ByteArrayOutputStream(outputHeight * rowBytes)
        var top = 0
        while (top < outputHeight) {
            val rows = min(128, outputHeight - top)
            output.write(byteArrayOf(0x1d, 0x76, 0x30, 0, rowBytes.toByte(), 0, rows.toByte(), 0))
            val block = ByteArray(rows * rowBytes)
            for (y in 0 until rows) {
                val sourceY = (top + y) * cropHeight.toDouble() / outputHeight
                val row = (top + y) * width * 4
                for (x in 0 until outputWidth) {
                    val dark = if (resize) {
                        val sourceX = x * contentWidth.toDouble() / outputWidth
                        scaledInk(pixels, width, cropLeft, contentWidth, cropHeight, sourceX, sourceY)
                    } else {
                        ink(pixels, row + (cropLeft + x) * 4, 193.8)
                    }
                    if (dark) {
                        val dot = x + padding
                        val index = y * rowBytes + dot / 8
                        block[index] = (block[index].toInt() or (0x80 shr (dot % 8))).toByte()
                    }
                }
            }
            output.write(block)
            top += rows
        }
        return output.toByteArray()
    }

    private fun ink(pixels: ByteArray, offset: Int, cutoff: Double): Boolean =
        unsigned(pixels[offset + 3]) >= 128 &&
            dark(unsigned(pixels[offset]), unsigned(pixels[offset + 1]), unsigned(pixels[offset + 2]), cutoff)

    private fun scaledInk(
        pixels: ByteArray,
        width: Int,
        left: Int,
        cropWidth: Int,
        cropHeight: Int,
        x: Double,
        y: Double,
    ): Boolean {
        val x0 = x.toInt()
        val y0 = y.toInt()
        val x1 = min(x0 + 1, cropWidth - 1)
        val y1 = min(y0 + 1, cropHeight - 1)
        val dx = x - x0
        val dy = y - y0
        val a = (y0 * width + left + x0) * 4
        val b = (y0 * width + left + x1) * 4
        val c = (y1 * width + left + x0) * 4
        val d = (y1 * width + left + x1) * 4
        if (sample(pixels, a + 3, b + 3, c + 3, d + 3, dx, dy) < 128) return false
        return dark(
            sample(pixels, a, b, c, d, dx, dy),
            sample(pixels, a + 1, b + 1, c + 1, d + 1, dx, dy),
            sample(pixels, a + 2, b + 2, c + 2, d + 2, dx, dy),
            193.8,
        )
    }

    private fun sample(pixels: ByteArray, a: Int, b: Int, c: Int, d: Int, x: Double, y: Double): Int {
        val top = unsigned(pixels[a]) * (1 - x) + unsigned(pixels[b]) * x
        val bottom = unsigned(pixels[c]) * (1 - x) + unsigned(pixels[d]) * x
        return (top * (1 - y) + bottom * y).toInt()
    }

    private fun dark(red: Int, green: Int, blue: Int, cutoff: Double): Boolean =
        if (red == green && red == blue) red < cutoff else red * 0.299 + green * 0.587 + blue * 0.114 < cutoff

    private fun unsigned(value: Byte): Int = value.toInt() and 0xff
}
