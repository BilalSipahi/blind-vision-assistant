package com.example.blindvision

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class PhoneSpeakerBeaconTest {
    /** 1000 Hz, stereo, 16 bit; [frames] örnek. */
    private fun wav(frames: Int): ByteArray {
        val b = ByteArray(44 + frames * 4) { if (it >= 44) 7 else 0 }
        b[22] = 2
        b[24] = (1000 and 0xFF).toByte()
        b[25] = (1000 shr 8).toByte()
        return b
    }

    @Test
    fun darbedenSonraSessizlikEklenir() {
        val pcm = PhoneSpeakerBeacon.loopedPcm(wav(100), 250)
        assertEquals(250 * 4, pcm.size)
        assertArrayEquals(ByteArray(400) { 7 }, pcm.copyOfRange(0, 400))
        assertArrayEquals(ByteArray(600), pcm.copyOfRange(400, 1000))
    }

    @Test
    fun uzunSesKesilmez() {
        assertEquals(400 * 4, PhoneSpeakerBeacon.loopedPcm(wav(400), 250).size)
    }
}
