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

/**
 * MundoPhone: ¿el micrófono del Bluetooth está muerto desde que empezó la llamada?
 *
 * En un A15, un A52s y un V2615 (24-29/12/2026), con un Bluetooth conectado, la entrante se contestaba, el grabador se
 * abría y entregaba ceros toda la llamada; quien llamaba no oía nada. Android no da ningún error.
 *
 * Un micrófono que funciona da ruido aunque nadie hable: en 13 llamadas buenas por Bluetooth el primer sonido llegó como
 * mucho a los 1,64 s. A los [LIMIT_MS] sin una sola muestra distinta de cero se da por muerto. Solo desde el principio:
 * a mitad de llamada hay auriculares que cortan el ruido y dan ceros más de 3 s mientras no se habla.
 *
 * Una decisión por llamada: si después se vuelve a elegir el Bluetooth a mano, se respeta. Sin Android dentro, para
 * poder probarlo.
 */
class BluetoothMicGuard {
    private var zerosSince = -1L

    /** Ya se ha decidido: o el micrófono dio sonido, o se ha dado por muerto. */
    private var decided = false

    /** Cuándo se dio por muerto, o -1. */
    var failedAt = -1L
        private set

    /**
     * Una muestra a los [ms] de empezar el audio. Devuelve true una sola vez, cuando hay que quitar el Bluetooth.
     * [silent]: ceros o nada. [muted]: lo ha silenciado el usuario, así que los ceros no dicen nada.
     */
    fun add(ms: Long, bluetooth: Boolean, silent: Boolean, muted: Boolean): Boolean {
        if (decided) return false
        if (ms > WINDOW_MS) {
            decided = true
            return false
        }
        if (!bluetooth || muted) {
            zerosSince = -1L
            return false
        }
        if (!silent) {
            decided = true
            return false
        }
        if (zerosSince < 0) zerosSince = ms
        if (ms - zerosSince < LIMIT_MS) return false
        decided = true
        failedAt = ms
        return true
    }

    /** En espera no hay audio: se empieza a contar de nuevo. */
    fun paused() {
        zerosSince = -1L
    }

    companion object {
        const val LIMIT_MS = 4_000L

        /** Pasado esto ya no se mira: no es «desde el principio». */
        const val WINDOW_MS = 9_000L
    }
}
