package io.github.stockyandere.mvtool

import java.nio.ByteBuffer
import kotlin.math.abs

/** Align the first project sample to a complete AAC-LC access unit. */
internal class AacTiming(val frames: Long, val rate: Int, delay: Int) {
    val skip = (delay + 1023) / 1024
    val prefix = skip * 1024 - delay
    val packets = (frames + 1023) / 1024
    // Some encoders do not flush their full delay on an empty EOS buffer.
    val inputFrames = (packets + skip) * 1024

    fun timeUs(index: Int) = index * 1024L * 1_000_000 / rate

    /** [read] fills a slice without changing its position. Never trim project PCM. */
    fun fill(first: Long, pcm: ByteBuffer, read: (Long, ByteBuffer) -> Int): Int {
        val count = minOf((inputFrames - first).coerceAtLeast(0), pcm.remaining() / 4L).toInt()
        val left = (prefix - first).coerceIn(0L, count.toLong()).toInt()
        repeat(left) { pcm.putInt(0) }
        val start = first + left - prefix
        val take = minOf(count - left.toLong(), (frames - start).coerceAtLeast(0)).toInt()
        if (take > 0) {
            val data = pcm.slice()
            data.limit(take * 4)
            check(read(start, data.slice().order(pcm.order())) == take) { "음악 샘플을 읽지 못했습니다" }
            pcm.position(pcm.position() + take * 4)
        }
        repeat(count - left - take) { pcm.putInt(0) }
        return count
    }
}

/** Two isolated impulses in a separate, in-memory encode. Neither is ever muxed. */
internal class AacProbe {
    private var frame = 0
    private val peaks = IntArray(2)
    private val positions = IntArray(2)

    fun observe(stereo: ByteBuffer) {
        while (stereo.remaining() >= 4) {
            val value = abs(stereo.short.toInt()) + abs(stereo.short.toInt())
            val i = if (frame < SECOND) 0 else 1
            if (value > peaks[i]) {
                peaks[i] = value
                positions[i] = frame
            }
            frame++
        }
    }

    fun delay(): Int? {
        val first = positions[0] - FIRST
        val second = positions[1] - SECOND
        if (peaks.any { it < 2000 } || first !in 0..4096 || abs(first - second) > 2) return null
        return first
    }

    companion object {
        const val FIRST = 2048
        const val SECOND = 8192
        const val LENGTH = 16L * 1024

        fun fill(start: Long, data: ByteBuffer): Int {
            val n = data.remaining() / 4
            repeat(n) { i ->
                val impulse: Short = if (start + i == FIRST.toLong() || start + i == SECOND.toLong()) 26000 else 0
                data.putShort(impulse).putShort(impulse)
            }
            return n
        }
    }
}
