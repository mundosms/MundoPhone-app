/*
 * Copyright (c) 2026 MundoSMS.
 *
 * This file is part of MundoPhone (fork of linphone-android).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <http://www.gnu.org/licenses/>.
 */
package org.linphone.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CallAudioCheckTest {
    private fun measure(ring: Long = 1400) = CallAudioCheck.Measure("abc", "2026-12-21 12:34:47.241", true, ring)

    /** La fórmula de msvolume.c, tal cual: update_energy y ms_volume_linear_to_dbm0. */
    private fun sdkVolume(rms: Double): Float = (10 * kotlin.math.log10((rms + 1) / (32768 * 0.7))).toFloat()

    @Test
    fun marksSeparateDigitalSilenceFromNoise() {
        val zeros = CallAudioCheck.toDbfs(sdkVolume(0.0))
        assertEquals(-90.3f, zeros, 0.2f)
        // -40 dBFS de verdad: rms = 327,68
        assertEquals(-40f, CallAudioCheck.toDbfs(sdkVolume(327.68)), 0.2f)
        val marks =
            listOf(sdkVolume(0.0), sdkVolume(3.0), sdkVolume(60.0), sdkVolume(300.0), sdkVolume(2000.0), -120f, Float.NaN)
        assertEquals("_..oO__", marks.map { CallAudioCheck.mark(CallAudioCheck.toDbfs(it)) }.joinToString(""))
    }

    @Test
    fun aMicrophoneThatStartsLateIsSeen() {
        val m = measure()
        for (i in 0 until 20) m.add(i * 100L, if (i < 14) -90.3f else -20f, -60f, false, false, i >= 4, 5)
        val l = m.line(9900, 558, 600, "Microphone")
        assertTrue(l, "sonó 1400 ms" in l)
        assertTrue(l, "micro: primer sonido 1400 ms, máx -20 dB" in l)
        assertTrue(l, "recibido: primer sonido 0 ms" in l)
        assertTrue(l, "modo llamada 400 ms" in l)
        assertTrue(l, "RTP 558 desde 0 ms" in l)
        assertTrue(l, "micro ______________OOOOOO" in l)
    }

    @Test
    fun aMuteMicrophoneSaysNeverAndWhoMutedIt() {
        val m = measure(-1)
        for (i in 0 until 10) m.add(i * 100L, -90.3f, -20f, i < 3, true, false, 5)
        val l = m.line(1000, 50, 50, "Microphone")
        assertTrue(l, "sonó ? ms" in l)
        assertTrue(l, "micro: primer sonido nunca" in l)
        assertTrue(l, "por el usuario 3/10, por Android 10/10" in l)
    }

    @Test
    fun theProfileIsCappedButTheMaximumIsNot() {
        val m = measure()
        for (i in 0 until 150) m.add(i * 100L, if (i == 140) -10f else -60f, -60f, false, false, true, 5)
        val l = m.line(60000, 1, 1, "Microphone")
        assertTrue(l, "máx -10 dB" in l)
        assertEquals(CallAudioCheck.PROFILE_MARKS, l.substringAfter("· micro .").substringBefore(" ·").length + 1)
    }

    @Test
    fun onlyTheLastCallsAreKept() {
        val l = (1..40).fold(emptyList<String>()) { acc, i -> CallAudioCheck.keep(acc, "$i") }
        assertEquals(30, l.size)
        assertEquals("11", l.first())
        assertEquals("40", l.last())
    }
}
