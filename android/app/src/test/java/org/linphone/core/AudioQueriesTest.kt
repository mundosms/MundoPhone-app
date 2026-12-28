package org.linphone.core

import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Un AudioManager que no contesta no puede parar a quien descuelga (A52s, 24/12/2026: 5,1 s). */
class AudioQueriesTest {
    @Test
    fun `una consulta atascada no detiene a quien la pide`() {
        val release = CountDownLatch(1)
        val done = CountDownLatch(1)
        val start = System.nanoTime()
        AudioQueries.post {
            release.await(5, TimeUnit.SECONDS)
            done.countDown()
        }
        val elapsedMs = (System.nanoTime() - start) / 1_000_000
        assertTrue("ha esperado $elapsedMs ms", elapsedMs < 1_000)
        assertEquals(1L, done.count)
        release.countDown()
        assertTrue(done.await(5, TimeUnit.SECONDS))
    }

    @Test
    fun `van en orden y un fallo no para las siguientes`() {
        val order = Collections.synchronizedList(arrayListOf<Int>())
        val done = CountDownLatch(1)
        AudioQueries.post { order.add(1) }
        AudioQueries.post { throw IllegalStateException("AudioManager") }
        AudioQueries.post { order.add(2) }
        AudioQueries.post { done.countDown() }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals(listOf(1, 2), order)
    }

    @Test
    fun `la periodica no acumula mientras la anterior no vuelve`() {
        val periodic = AudioQueries.Periodic()
        val release = CountDownLatch(1)
        assertTrue(periodic.post { release.await(5, TimeUnit.SECONDS) })
        assertFalse(periodic.post { })
        release.countDown()
        val done = CountDownLatch(1)
        AudioQueries.post { done.countDown() }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertTrue(periodic.post { })
    }
}
