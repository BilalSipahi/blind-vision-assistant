package com.example.blindvision

import org.junit.Assert.assertEquals
import org.junit.Test

class OnDeviceSpeechTest {
    @Test
    fun turkceYukluyseHazir() {
        assertEquals("installed", OnDeviceSpeech.statusFor(listOf("en-US", "tr-TR"), listOf("tr-TR")))
        assertEquals("installed", OnDeviceSpeech.statusFor(listOf("TR"), emptyList()))
    }

    @Test
    fun yukluDegilseHazirSayilmaz() {
        assertEquals("downloadable", OnDeviceSpeech.statusFor(listOf("en-US"), listOf("en-US", "tr-TR")))
        assertEquals("unsupported", OnDeviceSpeech.statusFor(listOf("en-US"), listOf("en-US", "trv-TW")))
        assertEquals("unsupported", OnDeviceSpeech.statusFor(emptyList(), emptyList()))
    }
}
