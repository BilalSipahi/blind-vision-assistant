package com.example.blindvision

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack

/**
 * Düşen telefonun bulucu sesi. Bluetooth kulaklık bağlıyken de telefonun kendi
 * hoparlöründen çalar: ses kulaklıkta duyulursa telefonun yeri bulunamaz.
 */
class PhoneSpeakerBeacon(context: Context) {
    companion object {
        /** 44 baytlık başlıktan sonraki 16 bit PCM, [periodMs] olacak kadar sessizlikle. */
        fun loopedPcm(wav: ByteArray, periodMs: Int): ByteArray {
            require(wav.size > HEADER) { "WAV boş" }
            val bytesPerSecond = sampleRate(wav) * frameSize(wav)
            val period = (bytesPerSecond.toLong() * periodMs / 1000).toInt() / frameSize(wav) * frameSize(wav)
            return wav.copyInto(ByteArray(maxOf(period, wav.size - HEADER)), 0, HEADER)
        }

        fun sampleRate(wav: ByteArray) = le(wav, 24, 4)
        fun channels(wav: ByteArray) = le(wav, 22, 2)
        fun frameSize(wav: ByteArray) = channels(wav) * 2

        private fun le(b: ByteArray, at: Int, n: Int) =
            (0 until n).fold(0) { v, i -> v or ((b[at + i].toInt() and 0xFF) shl (8 * i)) }

        private const val HEADER = 44

        /** Alarm sesi kısıksa telefon yine de duyulsun; daha yüksekse dokunulmaz. */
        private const val MIN_VOLUME = 0.8f
    }

    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var track: AudioTrack? = null
    private var volumeBefore: Int? = null

    fun start(wav: ByteArray, periodMs: Int): Boolean {
        stop()
        val speaker = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER } ?: return false
        val pcm = loopedPcm(wav, periodMs)
        val created = AudioTrack.Builder()
            // Alarm kullanımı sessiz modda da duyulur.
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate(wav))
                    .setChannelMask(
                        if (channels(wav) == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
                    )
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(pcm.size)
            .build()
        track = created
        created.write(pcm, 0, pcm.size)
        created.setLoopPoints(0, pcm.size / frameSize(wav), -1)
        if (!created.setPreferredDevice(speaker)) {
            stop()
            return false
        }
        raiseVolume()
        created.play()
        return true
    }

    fun stop() {
        track?.let {
            runCatching { it.pause() }
            it.release()
        }
        track = null
        volumeBefore?.let { runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, it, 0) } }
        volumeBefore = null
    }

    private fun raiseVolume() {
        val now = audio.getStreamVolume(AudioManager.STREAM_ALARM)
        val wanted = (audio.getStreamMaxVolume(AudioManager.STREAM_ALARM) * MIN_VOLUME).toInt()
        if (now >= wanted) return
        // Rahatsız Etme açıksa sistem reddedebilir; ses yine çalar.
        runCatching {
            audio.setStreamVolume(AudioManager.STREAM_ALARM, wanted, 0)
            volumeBefore = now
        }
    }
}
