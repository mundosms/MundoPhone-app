package org.linphone.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BluetoothMicGuardTest {
    /** El momento en que decide quitar el Bluetooth, o -1. [marks]: una cada 100 ms, `_` = ceros. */
    private fun run(marks: String, bluetooth: (Long) -> Boolean = { true }, muted: (Long) -> Boolean = { false }): Long {
        val g = BluetoothMicGuard()
        var times = 0
        marks.forEachIndexed { i, c -> if (g.add(i * 100L, bluetooth(i * 100L), c == '_', muted(i * 100L))) times++ }
        assertTrue(times <= 1)
        assertEquals(if (times == 1) true else false, g.failedAt >= 0)
        return g.failedAt
    }

    private val dead = "_".repeat(100)

    @Test
    fun `un microfono que solo da ceros se quita a los 4 s, una vez`() = assertEquals(4_000L, run(dead))

    @Test
    fun `las llamadas buenas no se tocan`() {
        // V2615, 25/12 17:27, la que más tardó en dar sonido por Bluetooth
        assertEquals(-1L, run("___________oooooooooooOOOOOOOOOOOo.o........." + dead))
        // Voz al principio y auricular que corta el ruido después
        assertEquals(-1L, run("_____oOOOOOOOOOOOOOo....____________________" + dead))
    }

    @Test
    fun `sin Bluetooth no decide nada`() = assertEquals(-1L, run(dead, bluetooth = { false }))

    @Test
    fun `silenciado por el usuario no cuenta`() {
        assertEquals(-1L, run(dead, muted = { true }))
        assertEquals(6_000L, run(dead, muted = { it < 2_000 }))
    }

    @Test
    fun `se cuenta desde que se pasa al Bluetooth`() = assertEquals(5_000L, run(dead, bluetooth = { it >= 1_000 }))

    @Test
    fun `a mitad de llamada no actua`() = assertEquals(-1L, run("_".repeat(300), bluetooth = { it >= 6_000 }))

    @Test
    fun `la espera vuelve a empezar la cuenta`() {
        val g = BluetoothMicGuard()
        g.add(0, true, true, false)
        g.paused()
        assertTrue(!g.add(4_100, true, true, false))
        assertTrue(g.add(8_100, true, true, false))
    }
}
