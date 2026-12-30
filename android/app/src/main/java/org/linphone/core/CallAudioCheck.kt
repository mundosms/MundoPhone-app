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

import android.content.Context
import android.media.AudioManager
import android.os.SystemClock
import androidx.annotation.WorkerThread
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.tools.Log
import org.linphone.utils.AudioUtils
import org.linphone.utils.Event

/**
 * MundoPhone: cuánto sonido hubo en cada sentido de cada llamada, para saber desde el móvil si el micrófono grababa voz o
 * silencio (21/12/2026: «si descuelgan pronto no se les oye»; ni el registro ni el borde lo podían decir). Mide, y con lo
 * medido decide una sola cosa: quitar un Bluetooth cuyo micrófono no da nada (ver BluetoothMicGuard).
 *
 * NO guarda audio ni con quién se habló: niveles, tiempos y el Call-ID, que es lo que permite buscarla en el servidor. Una
 * línea por llamada, en el registro y en un fichero aparte con las últimas [MAX_CALLS], que se vuelca al enviar los
 * registros: «Limpiar los registros» vacía el registro del SDK, y con él se perdía la llamada que había fallado.
 */
object CallAudioCheck {
    private const val TAG = "[MundoPhone audio]"
    private const val FILE = "call-audio-check.txt"
    private const val MAX_CALLS = 30

    /** Una marca cada 100 ms durante los primeros 10 s; después, una muestra por segundo solo para los totales. */
    private const val SAMPLE_MS = 100L
    private const val SLOW_SAMPLE_MS = 1_000L
    const val PROFILE_MARKS = 100

    /** Consultar a Android si silencia el micrófono es una llamada al sistema: una de cada 5 muestras. */
    private const val SILENCED_EVERY = 5

    /**
     * De lo que dan Call.recordVolume y playVolume a dB sobre el máximo (dBFS). El SDK (msvolume.c) calcula
     * 10·log10((rms + 1) / (32768 · 0,7)): 10 y no 20 sobre una amplitud, así que hay que doblarlo. Muestras todas a cero
     * dan -43,6 (aquí, -90,3), y -120 si por ahí no ha pasado nada.
     */
    fun toDbfs(volume: Float): Float = if (volume.isNaN() || volume <= -120f) -120f else 2 * volume - 3.1f

    /** Los mismos cortes con que el borde mide las grabaciones, para poder comparar las dos cosas. */
    fun mark(level: Float): Char = when {
        level <= -88f -> '_'
        level < -50f -> '.'
        level < -35f -> 'o'
        else -> 'O'
    }

    /** Lo medido en una llamada; sin Android dentro, para poder probarlo. */
    class Measure(private val callId: String, private val hour: String, private val incoming: Boolean, private val ringMs: Long) {
        private val mic = StringBuilder()
        private val received = StringBuilder()
        private var maxMic = -120f
        private var maxReceived = -120f
        private var firstMic = -1L
        private var firstReceived = -1L
        private var firstSent = -1L
        private var communicationMode = -1L
        private var muted = 0
        private var silenced = 0
        var samples = 0
            private set

        /** [ms] desde que la llamada tiene audio. [silencedBySystem]: Android entrega ceros a la app en vez del micrófono. */
        fun add(ms: Long, micLevel: Float, receivedLevel: Float, isMuted: Boolean, silencedBySystem: Boolean, communication: Boolean, sent: Long) {
            samples++
            val markMic = mark(micLevel)
            val markReceived = mark(receivedLevel)
            if (mic.length < PROFILE_MARKS) {
                mic.append(markMic)
                received.append(markReceived)
            }
            if (micLevel > maxMic) maxMic = micLevel
            if (receivedLevel > maxReceived) maxReceived = receivedLevel
            if (firstMic < 0 && markMic != '_') firstMic = ms
            if (firstReceived < 0 && markReceived != '_') firstReceived = ms
            if (communicationMode < 0 && communication) communicationMode = ms
            if (firstSent < 0 && sent > 0) firstSent = ms
            if (isMuted) muted++
            if (silencedBySystem) silenced++
        }

        private fun at(ms: Long) = if (ms < 0) "nunca" else "$ms ms"

        fun line(durationMs: Long, sent: Long, recv: Long, input: String, output: String = "?", bluetoothFailedAt: Long = -1): String =
            "$hour ${if (incoming) "entrante" else "saliente"} [$callId] " +
                (if (incoming) "sonó ${if (ringMs < 0) "?" else ringMs.toString()} ms, " else "") +
                "duró ${durationMs / 1000} s · micro: primer sonido ${at(firstMic)}, máx ${maxMic.toInt()} dB, " +
                "RTP $sent desde ${at(firstSent)} · recibido: primer sonido ${at(firstReceived)}, máx ${maxReceived.toInt()} dB, RTP $recv · " +
                "modo llamada ${at(communicationMode)} · entrada $input · salida $output · " +
                (if (bluetoothFailedAt >= 0) "Bluetooth mudo, quitado a los $bluetoothFailedAt ms · " else "") +
                "silenciado por el usuario $muted/$samples, " +
                "por Android $silenced/$samples · micro $mic · recibido $received"
    }

    private class Active(val measure: Measure, val start: Long) {
        var sent = 0L
        var recv = 0L
        var input = "?"
        val outputs = LinkedHashSet<String>()
        val guard = BluetoothMicGuard()

        // Los escribe el hilo de AudioQueries
        @Volatile var silenced = false

        @Volatile var communication = false
        val queries = AudioQueries.Periodic()
        var turn = 0
    }

    // Solo en el hilo del Core
    private val ringing = HashMap<String, Long>()
    private val active = HashMap<String, Active>()

    val coreListener = object : CoreListenerStub() {
        @WorkerThread
        override fun onCallStateChanged(core: Core, call: Call, state: Call.State?, message: String) {
            val callId = call.callLog.callId ?: return
            val now = SystemClock.elapsedRealtime()
            when (state) {
                Call.State.IncomingReceived -> ringing.getOrPut(callId) { now }
                Call.State.Connected -> ringing[callId]?.let { if (it > 0) ringing[callId] = it - now }
                Call.State.StreamsRunning -> if (!active.containsKey(callId)) start(call, callId, now)
                Call.State.End, Call.State.Error, Call.State.Released -> finish(callId, now)
                else -> {}
            }
        }
    }

    @WorkerThread
    private fun start(call: Call, callId: String, now: Long) {
        val hour = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.ROOT).format(Date())
        // en Connected se guarda en negativo lo que sonó
        val ring = ringing.remove(callId)?.let { if (it <= 0) -it else -1L } ?: -1L
        val a = Active(Measure(callId, hour, call.dir == Call.Dir.Incoming, ring), now)
        active[callId] = a
        sample(call, callId, a)
    }

    @WorkerThread
    private fun sample(call: Call, callId: String, a: Active) {
        if (active[callId] !== a) return
        // En espera no hay audio que medir: no cuenta como silencio
        if (call.state == Call.State.StreamsRunning) {
            val audio = coreContext.context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            // Nunca en el hilo del Core: Android puede tardar segundos en contestar (ver AudioQueries)
            val askSilenced = a.turn++ % SILENCED_EVERY == 0
            a.queries.post {
                a.communication = audio.mode == AudioManager.MODE_IN_COMMUNICATION
                if (askSilenced) a.silenced = silencedBySystem(audio)
            }
            call.audioStats?.let {
                a.sent = it.rtpPacketSent.toLong()
                a.recv = it.rtpPacketRecv.toLong()
            }
            val ms = SystemClock.elapsedRealtime() - a.start
            val micLevel = toDbfs(call.recordVolume)
            val muted = call.microphoneMuted || !call.core.isMicEnabled
            val output = call.outputAudioDevice?.type
            a.measure.add(
                ms,
                micLevel,
                toDbfs(call.playVolume),
                muted,
                a.silenced,
                a.communication,
                a.sent
            )
            // El tipo y no el nombre: el de un Bluetooth suele llevar el de su dueño. Con Bluetooth el SDK cambia de
            // micrófono por su cuenta y `entrada` sigue diciendo Microphone: el que manda es el de salida.
            a.input = call.inputAudioDevice?.type?.name ?: "?"
            a.outputs.add(output?.name ?: "?")
            if (a.guard.add(ms, output == AudioDevice.Type.Bluetooth, mark(micLevel) == '_', muted)) leaveBluetooth(call, ms)
        } else {
            a.guard.paused()
        }
        val next = if (a.measure.samples < PROFILE_MARKS) SAMPLE_MS else SLOW_SAMPLE_MS
        coreContext.postOnCoreThreadDelayed({ sample(call, callId, a) }, next)
    }

    /** Sin esto no se oye a nadie en ningún lado. Con Android Auto quien contesta conduce: al altavoz, no al auricular. */
    @WorkerThread
    private fun leaveBluetooth(call: Call, ms: Long) {
        val speaker = coreContext.isConnectedToAndroidAuto
        Log.w("$TAG El micrófono del Bluetooth no ha dado nada en $ms ms: se pasa al ${if (speaker) "altavoz" else "auricular"}")
        if (speaker) AudioUtils.routeAudioToSpeaker(call) else AudioUtils.routeAudioToEarpiece(call)
        coreContext.bluetoothMicFailedEvent.postValue(Event(speaker))
    }

    /** ¿Se ha quitado ya el Bluetooth en esta llamada? Entonces no se vuelve a poner solo. */
    @WorkerThread
    fun bluetoothFailed(call: Call?): Boolean = (active[call?.callLog?.callId ?: return false]?.guard?.failedAt ?: -1) >= 0

    /** Android calla el micrófono de una app que no puede usarlo (en segundo plano, u otra lo tiene). Solo da las propias. */
    private fun silencedBySystem(audio: AudioManager): Boolean = try {
        android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q &&
            audio.activeRecordingConfigurations.any { it.isClientSilenced }
    } catch (e: Exception) {
        false
    }

    @WorkerThread
    private fun finish(callId: String, now: Long) {
        ringing.remove(callId)
        val a = active.remove(callId) ?: return
        if (a.measure.samples == 0) return
        val line = a.measure.line(now - a.start, a.sent, a.recv, a.input, a.outputs.joinToString(">"), a.guard.failedAt)
        Log.i("$TAG $line")
        try {
            val f = file()
            f.writeText(keep(if (f.isFile) f.readLines() else emptyList(), line).joinToString("\n"))
        } catch (e: Exception) {
            Log.w("$TAG Can't store the call measure: ${e.javaClass.simpleName}")
        }
    }

    fun keep(lines: List<String>, line: String): List<String> = (
        lines.filter {
        it.isNotBlank()
    } + line
    ).takeLast(MAX_CALLS)

    /** Las últimas llamadas, para el registro que se va a enviar (SupportLogsUpload). */
    @WorkerThread
    fun logLines(): List<String> = try {
        val lines = file().takeIf { it.isFile }?.readLines().orEmpty()
        listOf("$TAG ===== Últimas ${lines.size} llamadas (_ nada, . ruido, o débil, O voz; una marca cada 100 ms) =====") +
            lines.map { "$TAG $it" }
    } catch (e: Exception) {
        emptyList()
    }

    private fun file() = File(coreContext.context.noBackupFilesDir, FILE)
}
