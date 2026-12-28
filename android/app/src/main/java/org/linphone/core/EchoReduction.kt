package org.linphone.core

import androidx.annotation.WorkerThread
import org.linphone.core.tools.Log

/**
 * MundoPhone: «Reducir el eco» (Ajustes, Llamadas), apagado de serie.
 *
 * Si Android declara que el teléfono ya cancela el eco, el SDK quita su cancelador (WebRTC AEC3). En un realme 12 con
 * altavoz el del teléfono no basta: la voz de la otra persona vuelve por su micrófono (28/12/2026). Con `ec_delay` positivo el
 * SDK usa el suyo y no activa el del teléfono. El valor es solo el retardo de partida: AEC3 calcula el real.
 *
 * Se lee al empezar el audio de cada llamada. AEC3 no trabaja por debajo de 16 kHz: en una llamada en PCMA/PCMU el SDK
 * lo descarta (aviso «Echo canceller does not support sampling rate») y tampoco activa el del teléfono. Por eso no
 * puede ir encendido de serie sin tocar el SDK.
 */
object EchoReduction {
    private const val TAG = "[MundoPhone eco]"
    private const val SECTION = "sound"
    private const val KEY = "ec_delay"
    private const val INITIAL_DELAY_MS = 100

    @WorkerThread
    fun isEnabled(core: Core): Boolean = core.config.getInt(SECTION, KEY, 0) > 0

    @WorkerThread
    fun setEnabled(core: Core, enabled: Boolean) {
        if (enabled) {
            core.isEchoCancellationEnabled = true
            core.config.setInt(SECTION, KEY, INITIAL_DELAY_MS)
        } else {
            core.config.cleanEntry(SECTION, KEY)
        }
        core.config.sync()
        Log.i("$TAG Reducir el eco: [${if (enabled) "encendido" else "apagado"}], desde la siguiente llamada")
    }
}
