package io.github.stockyandere.mvtool

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AacTimingTest {
    @Test fun onlyConsistentProbePeaksAreAccepted() {
        for (delay in listOf(0, 1024, 1600, 2048, 2112, 4096)) {
            val signal = AacProbe()
            signal.observe(ByteBuffer.allocate(delay * 4))
            for (i in 0 until 16) {
                val data = ByteBuffer.allocate(4096).order(ByteOrder.LITTLE_ENDIAN)
                AacProbe.fill(i * 1024L, data)
                data.rewind()
                signal.observe(data)
            }
            assertEquals(delay, signal.delay())
        }
        assertNull(AacProbe().delay())
        val inconsistent = AacProbe()
        val data = ByteBuffer.allocate(16000 * 4)
        data.putShort(AacProbe.FIRST * 4, 23000)
        data.putShort((AacProbe.SECOND + 120) * 4, 23000)
        inconsistent.observe(data)
        assertNull(inconsistent.delay())
    }

    @Test fun partialBuffersPreserveBothEndsOfTheMusic() {
        for (delay in listOf(0, 1024, 1600, 2112, 4096)) {
            for (frames in listOf(1L, 1024L, 3303L, 44100L)) {
                val timing = AacTiming(frames, 44100, delay)
                assertEquals(timing.skip * 1024, delay + timing.prefix)
                val data = ByteBuffer.allocateDirect(317 * 4).order(ByteOrder.LITTLE_ENDIAN)
                var first = 0L
                while (true) {
                    data.clear()
                    val n = timing.fill(first, data) { start, dest ->
                        val count = dest.remaining() / 4
                        repeat(count) { dest.putInt((start + it + 1).toInt()) }
                        count
                    }
                    if (n == 0) break
                    data.flip()
                    repeat(n) {
                        val source = first + it - timing.prefix
                        val expected = if (source in 0L until frames) source.toInt() + 1 else 0
                        assertEquals(expected, data.int)
                    }
                    first += n
                }
                assertEquals(timing.inputFrames, first)
            }
        }
    }

    @Test fun timestampsStayOnTheSampleGridForLongSongs() {
        for (rate in listOf(44100, 48000)) {
            val timing = AacTiming(rate * 600L, rate, 1600)
            assertEquals(0L, timing.timeUs(0))
            for (i in 1 until timing.packets.toInt()) {
                assertEquals(i.toLong() * 1_024_000_000L / rate, timing.timeUs(i))
            }
        }
    }
}
