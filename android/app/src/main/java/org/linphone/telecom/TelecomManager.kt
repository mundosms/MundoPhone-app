/*
 * Copyright (c) 2010-2023 Belledonne Communications SARL.
 *
 * This file is part of linphone-android
 * (see https://www.linphone.org).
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
package org.linphone.telecom

import android.content.Context
import androidx.annotation.MainThread
import androidx.annotation.WorkerThread
import androidx.core.telecom.CallAttributesCompat
import androidx.core.telecom.CallException
import androidx.core.telecom.CallsManager
import android.os.Build
import androidx.annotation.UiThread
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.core.AudioDevice
import org.linphone.core.Call
import org.linphone.core.Core
import org.linphone.core.CoreListenerStub
import org.linphone.core.MundoPhoneTiempos
import org.linphone.core.tools.Log
import org.linphone.utils.LinphoneUtils
import androidx.core.net.toUri
import androidx.core.text.isDigitsOnly
import org.linphone.compatibility.Compatibility

class TelecomManager
    @UiThread
    constructor(context: Context) {
    companion object {
        private const val TAG = "[Telecom Manager]"

        private val SAMSUNG_S23s =
            arrayListOf("dm3q", "dm1q", "dm2q", "r11s", "r11q", "SC-52D", "SCG19", "SC-51D", "SCG24", "SCG20")
    }

    private val callsManager = CallsManager(context)

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private val map = HashMap<String, TelecomCallControlCallback>()

    private val coreListener = object : CoreListenerStub() {
        @WorkerThread
        override fun onCallStateChanged(
            core: Core,
            call: Call,
            state: Call.State?,
            message: String
        ) {
            if (state == Call.State.IncomingReceived && !answeredRightAway()) {
                // MundoPhone: detrás del tono. Al entrar la llamada el SDK encola el tono en este hilo (startRinging), y
                // todo lo que hagan antes los oyentes lo retrasa: aquí, buscar el contacto (la 1.ª consulta a Android, 77-97
                // ms en un POCO en frío) y la información de conferencias. Con descolgado automático inmediato, como
                // siempre: no dar de alta en Telecom una llamada ya contestada.
                coreContext.postOnCoreThread {
                    if (!isEnabled) {
                        Log.i("$TAG Telecom Manager is disabled, not adding the call to it")
                    } else if (LinphoneUtils.isCallIncoming(call.state)) {
                        onCallCreated(call)
                    } else {
                        Log.w("$TAG Call isn't incoming anymore [${call.state}], not adding it to Telecom")
                    }
                }
            } else if (state == Call.State.IncomingReceived || state == Call.State.OutgoingProgress) {
                if (isEnabled) {
                    onCallCreated(call)
                }
            }
        }

        @WorkerThread
        override fun onLastCallEnded(core: Core) {
            currentlyFollowedCalls = 0
        }
    }

    private val hasTelecomFeature = Compatibility.hasTelecomManagerFeature(context)

    private var isEnabled = true

    private var currentlyFollowedCalls: Int = 0

    /** MundoPhone: lo llama LinphoneApplication justo después de arrancar el hilo del Core (antes, en el init). */
    @MainThread
    fun registerWithTelecom() {
        Log.i(
            "$TAG Feature is [${if (hasTelecomFeature) "available" else "not available"}]"
        )
        if (hasTelecomFeature) {
            isEnabled = corePreferences.useTelecomManager
            if (isEnabled) {
                try {
                    callsManager.registerAppWithTelecom(CallsManager.CAPABILITY_SUPPORTS_VIDEO_CALLING)
                    Log.i("$TAG App has been registered")
                } catch (e: Exception) {
                    Log.e("$TAG Can't init TelecomManager: $e")
                    isEnabled = false
                }
            } else {
                Log.w("$TAG TelecomManager has been disabled by user")
            }
        } else {
            isEnabled = false
        }
    }

    /**
     * MundoPhone: pide a Telecom la ruta [type] (altavoz o auricular) para [call] y llama a [apply] cuando Android la
     * confirma o pasa el tope (TelecomCallControlCallback.changeEndpointBeforeCore). Devuelve false si no se puede pedir
     * (sin Telecom para esa llamada, otra ruta, o Telecom ya está en ella): entonces el llamante cambia el SDK ya.
     */
    @WorkerThread
    fun changeEndpointBeforeCore(call: Call, type: AudioDevice.Type, apply: (String, Boolean) -> Unit): Boolean {
        val callId = call.callLog.callId.orEmpty()
        val callbacks = map[callId]
        if (callbacks == null) {
            Log.w("$TAG No Telecom callbacks for call ID [$callId], changing the SDK audio route without asking Telecom")
            return false
        }
        return callbacks.changeEndpointBeforeCore(type, apply)
    }

    /** MundoPhone: una salida aplicada directamente en el SDK sustituye a la que se esperaba de Telecom */
    @WorkerThread
    fun dropPendingEndpoint(call: Call, reason: String) {
        map[call.callLog.callId.orEmpty()]?.dropPendingEndpoint(reason)
    }

    private fun answeredRightAway() = corePreferences.autoAnswerEnabled && corePreferences.autoAnswerDelay == 0

    @WorkerThread
    fun onCallCreated(call: Call) {
        Log.i("$TAG Call to [${call.remoteAddress.asStringUriOnly()}] created in state [${call.state}]")

        val address = call.callLog.remoteAddress
        var uri = address.asStringUriOnly().toUri()

        val direction = if (call.dir == Call.Dir.Outgoing) {
            CallAttributesCompat.DIRECTION_OUTGOING
        } else {
            CallAttributesCompat.DIRECTION_INCOMING
        }

        val capabilities = CallAttributesCompat.SUPPORTS_SET_INACTIVE or CallAttributesCompat.SUPPORTS_TRANSFER

        val conferenceInfo = LinphoneUtils.getConferenceInfoIfAny(call)
        val displayName = if (call.conference != null || conferenceInfo != null) {
            conferenceInfo?.subject ?: call.conference?.subject ?: LinphoneUtils.getDisplayName(address)
        } else {
            val friend = coreContext.contactsManager.findContactByAddress(address)
            if (friend != null) {
                // Try to use phone number as tel: URI instead of using full sip: URI
                // to improve display & contact matching on connected devices such as watches
                val username = address.username
                if (!username.isNullOrEmpty() && (username.startsWith("+") || username.isDigitsOnly())) {
                    Log.i("$TAG Using [tel:$username] URI instead of [$uri] in CallAttributes")
                    uri = "tel:$username".toUri()
                } else {
                    val phoneNumber = LinphoneUtils.getPhoneNumberLinkedToSipAddressByPresence(friend, address)
                    if (!phoneNumber.isNullOrEmpty()) {
                        val normalized = LinphoneUtils.getDefaultAccount()?.normalizePhoneNumber(phoneNumber) ?: phoneNumber
                        Log.i("$TAG Using [tel:$normalized] (from presence) URI instead of [$uri] in CallAttributes")
                        uri = "tel:$normalized".toUri()
                    }
                }

                friend.name.orEmpty().ifEmpty { LinphoneUtils.getDisplayName(address) }
            } else {
                LinphoneUtils.getDisplayName(address)
            }
        }

        // MundoPhone: de vídeo solo la saliente que el usuario hace con vídeo; el resto, de audio. Upstream la da de
        // alta de vídeo siempre que el Core tenga vídeo, «porque indica que se admite», pero core-telecom
        // (1.1.0-alpha05, CallSession.switchToSpeakerForVideoCallIfNeeded y enforceVideoCallSpeakerFallback) pasa
        // ENTONCES la ruta de Telecom al altavoz por su cuenta al empezar, y la vuelve a llevar al altavoz cada vez que
        // cae en el auricular sin que la app lo haya pedido, mientras el SDK sigue en el auricular. Con la ruta de
        // Telecom distinta de la del SDK, Samsung tira de la de Telecom (21/10, A52s: AAUDIO_ERROR_DISCONNECTED; el «no
        // audio on earpiece» de los S23 de upstream), y pedirle a Telecom el altavoz antes de cambiar el SDK
        // (AudioUtils) no sirve de nada si Telecom ya estaba en él. Nosotros no aceptamos el vídeo solos
        // (MundoPhoneMigrations): una entrante empieza siempre de audio, y si luego se añade vídeo, la app pone el
        // altavoz (con Telecom) como siempre.
        val placingVideoCall = call.dir == Call.Dir.Outgoing && call.params.isVideoEnabled
        val type = if (!call.core.isVideoEnabled || !placingVideoCall) {
            CallAttributesCompat.CALL_TYPE_AUDIO_CALL
        } else if (Build.DEVICE in SAMSUNG_S23s) {
            Log.w("$TAG Samsung S23, S23 FE, S23+ or S23 Ultra detected [${Build.MODEL}], applying workaround to prevent no audio on earpiece issue")
            CallAttributesCompat.CALL_TYPE_AUDIO_CALL
        } else {
            CallAttributesCompat.CALL_TYPE_VIDEO_CALL
        }

        scope.launch {
            try {
                val callAttributes = CallAttributesCompat(
                    displayName,
                    uri,
                    direction,
                    type,
                    capabilities,
                    isLogExcluded = true
                )
                Log.i("$TAG Adding call to Telecom's CallsManager with attributes [$callAttributes]")

                callsManager.addCall(
                    callAttributes,
                    { callType -> // onAnswer
                        Log.i("$TAG We're asked to answer the call with type [$callType]")
                        MundoPhoneTiempos.answerRequested("Telecom")
                        coreContext.postOnCoreThread {
                            if (LinphoneUtils.isCallIncoming(call.state)) {
                                Log.i("$TAG Answering call")
                                coreContext.answerCall(call)
                            }
                        }
                    },
                    { disconnectCause -> // onDisconnect
                        Log.i(
                            "$TAG We're asked to terminate the call with reason [$disconnectCause]"
                        )
                        coreContext.postOnCoreThread {
                            coreContext.terminateCall(call)
                        }
                        currentlyFollowedCalls -= 1
                    },
                    { // onSetActive
                        Log.i("$TAG We're asked to resume the call")
                        coreContext.postOnCoreThread {
                            Log.i("$TAG Resuming call")
                            call.resume()
                        }
                    },
                    { // onSetInactive
                        Log.i("$TAG We're asked to pause the call")
                        coreContext.postOnCoreThread {
                            Log.i("$TAG Pausing call")
                            call.pause()
                        }
                    }
                ) {
                    val callbacks = TelecomCallControlCallback(call, this, scope)

                    // We must first call setCallback on callControlScope before using it
                    callbacks.onCallControlCallbackSet()
                    currentlyFollowedCalls += 1
                    Log.i("$TAG Call added to Telecom's CallsManager")

                    coreContext.postOnCoreThread {
                        val callId = call.callLog.callId.orEmpty()
                        if (callId.isNotEmpty()) {
                            Log.i("$TAG Storing our callbacks for call ID [$callId]")
                            map[callId] = callbacks
                        }
                    }
                }
            } catch (ce: CallException) {
                Log.e("$TAG Failed to add call to Telecom's CallsManager: $ce")
            } catch (se: SecurityException) {
                Log.e("$TAG Security exception trying to add call to Telecom's CallsManager: $se")
            } catch (ise: IllegalArgumentException) {
                Log.e("$TAG Illegal argument exception trying to add call to Telecom's CallsManager: $ise")
            } catch (e: Exception) {
                Log.e("$TAG Exception trying to add call to Telecom's CallsManager: $e")
            }
        }
    }

    @WorkerThread
    fun onCoreStarted(core: Core) {
        Log.i("$TAG Core has been started")
        if (hasTelecomFeature && isEnabled) {
            core.addListener(coreListener)
        } else {
            Log.w(
                "$TAG android.software.telecom feature is not available, enable audio focus requests in Linphone SDK"
            )
            coreContext.core.config.setBool("audio", "android_disable_audio_focus_requests", false)
        }
    }

    @WorkerThread
    fun onCoreStopped(core: Core) {
        Log.i("$TAG Core is being stopped")
        if (isEnabled && hasTelecomFeature) {
            coreContext.core.removeListener(coreListener)
        }
    }

    @WorkerThread
    fun enable() {
        if (!isEnabled && hasTelecomFeature) {
            Log.i("$TAG Feature is available but wasn't enabled yet, doing it now")
            isEnabled = true
            coreContext.core.addListener(coreListener)
        }
    }

    @WorkerThread
    fun disable() {
        if (isEnabled && hasTelecomFeature) {
            Log.w("$TAG Feature is available but is being disabled by user")
            isEnabled = false
            coreContext.core.removeListener(coreListener)
        }
    }
}
