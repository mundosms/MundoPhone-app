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

import androidx.annotation.AnyThread
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * MundoPhone: hilo propio para preguntar cosas a AudioManager SOLO para el registro.
 *
 * Cada consulta espera al servicio de audio de Android, que puede tardar segundos en contestar: en un A52s con el coche,
 * las marcas de tiempo del descolgar pararon 5,1 s la respuesta a Telecom, que dio la llamada por no atendida, y el
 * micrófono fue en silencio toda la llamada. Lo que solo sirve para medir no puede ir por delante de contestar.
 *
 * Un solo hilo: las tareas salen en el orden en que se piden (poner y quitar un oyente, por ejemplo).
 */
object AudioQueries {
    private val executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "MundoPhone audio queries").apply { isDaemon = true }
    }

    /** Pide la consulta y vuelve al momento. */
    @AnyThread
    fun post(query: () -> Unit) {
        executor.execute {
            try {
                query()
            } catch (_: Exception) {
                // Solo es para el registro
            }
        }
    }

    /** Consulta periódica: si la anterior no ha vuelto, no se acumula otra. */
    class Periodic {
        private val pending = AtomicBoolean(false)

        @AnyThread
        fun post(query: () -> Unit): Boolean {
            if (!pending.compareAndSet(false, true)) return false
            AudioQueries.post {
                try {
                    query()
                } finally {
                    pending.set(false)
                }
            }
            return true
        }
    }
}
