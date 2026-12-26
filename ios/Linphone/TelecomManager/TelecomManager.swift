/*
 * Copyright (c) 2010-2020 Belledonne Communications SARL.
 *
 * This file is part of linphone-iphone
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
// swiftlint:disable cyclomatic_complexity
// swiftlint:disable line_length
// swiftlint:disable type_body_length

import Foundation
import linphonesw
import UserNotifications
import os
import CallKit
import AVFoundation
import SwiftUI

class CallAppData: NSObject {
	var batteryWarningShown = false
	var videoRequested = false /*set when user has requested for video*/
	var isConference = false
	
}

class TelecomManager: ObservableObject {
	static let shared = TelecomManager()
	static var uuidReplacedCall: String?
	/// MundoPhone: la notificación de llamada perdida (una sola: cada perdida sustituye a la anterior). Se quita al ver el historial.
	static let notificacionPerdidaId = "call_request"
	/// MundoPhone: llamadas provisionales de push cuyo INVITE llegó con otro Call-ID (cola del Core; ver adoptPushCall)
	private var adoptedPushCallIds = Set<String>()
	
	let providerDelegate: ProviderDelegate // to support callkit
	let callController: CXCallController // to support callkit
	
	@Published var callInProgress: Bool = false
	@Published var callDisplayed: Bool = true
	@Published var callStarted: Bool = false
	@Published var outgoingCallStarted: Bool = false
	@Published var remoteConfVideo: Bool = false
	@Published var isRecordingByRemote: Bool = false
	@Published var isPausedByRemote: Bool = false
	@Published var refreshCallViewModel: Bool = false
	@Published var remainingCall: Bool = false
	@Published var callConnected: Bool = false
	@Published var meetingWaitingRoomDisplayed: Bool = false
	@Published var meetingWaitingRoomSelected: Address?
	@Published var meetingWaitingRoomName: String = ""
	@Published var participantsInvited: Bool = false
	
	var actionToFulFill: CXCallAction?
	var callkitAudioSessionActivated: Bool?
	var nextCallIsTransfer: Bool = false
	var speakerBeforePause: Bool = false
	var endCallkit: Bool = false
	var endCallKitReplacedCall: Bool = true
	
	var backgroundContextCall: Call?
	var backgroundContextCameraIsEnabled: Bool = false
	
	var referedFromCall: String?
	var referedToCall: String?
	var actionsToPerformOnceWhenCoreIsOn: [(() -> Void)] = []
	
	private init() {
		providerDelegate = ProviderDelegate()
		callController = CXCallController()
	}
	
	func addAllToLocalConference(core: Core) {
		// TODO
	}
	
	static func getAppData(sCall: Call) -> CallAppData? {
		if sCall.userData == nil {
			return nil
		}
		return Unmanaged<CallAppData>.fromOpaque(sCall.userData!).takeUnretainedValue()
	}
	static func setAppData(sCall: Call, appData: CallAppData?) {
		if sCall.userData != nil {
			Unmanaged<CallAppData>.fromOpaque(sCall.userData!).release()
		}
		if appData == nil {
			sCall.userData = nil
		} else {
			sCall.userData = UnsafeMutableRawPointer(Unmanaged.passRetained(appData!).toOpaque())
		}
	}
	
	func startCallCallKit(core: Core, addr: Address?, isSas: Bool, isVideo: Bool, isConference: Bool = false) throws {
		if addr == nil {
			Log.info("Can not start a call with null address!")
			return
		}
		
		if TelecomManager.callKitEnabled(core: core) {// && !nextCallIsTransfer != true {
			let uuid = UUID()
			let name = addr?.asStringUriOnly() ?? "Unknown"
			let handle = CXHandle(type: .generic, value: addr?.asStringUriOnly() ?? "")
			let startCallAction = CXStartCallAction(call: uuid, handle: handle)
			let transaction = CXTransaction(action: startCallAction)
			
			let callInfo = CallInfo.newOutgoingCallInfo(addr: addr!, isSas: isSas, displayName: name, isVideo: isVideo, isConference: isConference)
			providerDelegate.callInfos.updateValue(callInfo, forKey: uuid)
			providerDelegate.uuids.updateValue(uuid, forKey: "")
			
			setHeldOtherCalls(core: core, exceptCallid: "")
			providerDelegate.refreshConfiguration()
			requestTransaction(transaction, action: "startCall")
			DispatchQueue.main.async {
				withAnimation {
					self.callDisplayed = true
				}
			}
		} else {
			try doCall(core: core, addr: addr!, isSas: isSas, isVideo: isVideo, isConference: isConference)
		}
	}
	
	func setHeldOtherCalls(core: Core, exceptCallid: String) {
		for call in core.calls {
			if call.callLog?.callId != exceptCallid && call.state != .Paused && call.state != .Pausing && call.state != .PausedByRemote {
				setHeld(call: call, hold: true)
			} else if call.callLog?.callId == exceptCallid && (call.state == .Paused || call.state == .Pausing || call.state == .PausedByRemote) {
				setHeld(call: call, hold: true)
			}
		}
	}
	
	func setHeld(call: Call, hold: Bool) {
		
#if targetEnvironment(simulator)
		if hold {
			try?call.pause()
		} else {
			try?call.resume()
		}
#else
		let callid = call.callLog?.callId ?? ""
		let uuid = providerDelegate.uuids["\(callid)"]
		if uuid == nil {
			Log.error("Can not find correspondant call to set held.")
			return
		}
		let setHeldAction = CXSetHeldCallAction(call: uuid!, onHold: hold)
		let transaction = CXTransaction(action: setHeldAction)
		requestTransaction(transaction, action: "setHeld")
#endif
	}
	
	func startCall(core: Core, addr: String, isSas: Bool = false, isVideo: Bool, isConference: Bool = false) {
		do {
			let address = try Factory.Instance.createAddress(addr: addr)
			try startCallCallKit(core: core, addr: address, isSas: isSas, isVideo: isVideo, isConference: isConference)
		} catch {
			Log.error("[TelecomManager] unable to create address for a new outgoing call : \(addr) \(error) ")
		}
	}
	
	func doCallOrJoinConf(address: Address, isVideo: Bool = false, isConference: Bool = false) {
		if address.asStringUriOnly().hasPrefix("sip:conference-focus@sip.linphone.org") {
			do {
				let meetingAddress = try Factory.Instance.createAddress(addr: address.asStringUriOnly())
				
				DispatchQueue.main.async {
					withAnimation {
						self.meetingWaitingRoomDisplayed = true
						self.meetingWaitingRoomSelected = meetingAddress
					}
				}
			} catch {}
		} else {
			doCallWithCore(
				addr: address, isVideo: isVideo, isConference: isConference
			)
		}
	}
	
	func doCallWithCore(addr: Address, isVideo: Bool, isConference: Bool) {
		CoreContext.shared.doOnCoreQueue { core in
			do {
				try self.startCallCallKit(core: core, addr: addr, isSas: false, isVideo: isVideo, isConference: isConference)
			} catch {
				Log.error("[TelecomManager] unable to create address for a new outgoing call : \(addr) \(error) ")
			}
		}
	}
	
	private func makeRecordFilePath() -> String {
		var filePath = "recording_"
		let now = Date()
		let dateFormat = DateFormatter()
		dateFormat.dateFormat = "E-d-MMM-yyyy-HH-mm-ss"
		let date = dateFormat.string(from: now)
		filePath = filePath.appending("\(date).mkv")
		
		let paths = NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true)
		let writablePath = paths[0]
		return writablePath.appending("/\(filePath)")
	}
	
	/// MundoPhone: la dirección a la que se llama de verdad. Las llamadas de la centralita llegan con el From en @127.0.0.1
	/// (internas y externas) y así se guardan en el historial. Sin corregir el dominio, devolver una llamada desde el
	/// historial saldría hacia el propio iPhone (127.0.0.1:5060) y se quedaría en «llamando». Como en Android: si el
	/// dominio es una IP y el usuario es un número, o la IP es local o privada, se llama por el dominio de la cuenta, sin
	/// puerto.
	static func addressForOutgoingCall(core: Core, addr: Address) -> Address {
		if let paraLaCentralita = addressForPbxDomain(core: core, addr: addr) {
			return paraLaCentralita
		}
		guard let domain = addr.domain, isIpAddress(domain), let username = addr.username, !username.isEmpty else {
			return addr
		}
		let isPhoneNumber = username.hasPrefix("+") || username.allSatisfy { $0.isASCII && $0.isNumber }
		let isLocalIp = isLocalOrPrivateIp(domain)
		guard isPhoneNumber || isLocalIp,
			  let identityDomain = core.defaultAccount?.params?.identityAddress?.domain,
			  let newAddr = addr.clone() else {
			return addr
		}
		do {
			try newAddr.setDomain(newValue: identityDomain)
			try newAddr.setPort(newValue: 0)
		} catch {
			Log.error("[TelecomManager] MundoPhone: could not replace IP domain of \(addr.asStringUriOnly()): \(error)")
			return addr
		}
		Log.info("[TelecomManager] MundoPhone: [\(addr.asStringUriOnly())] has IP domain (phone number \(isPhoneNumber), local IP \(isLocalIp)), calling [\(newAddr.asStringUriOnly())]")
		return newAddr
	}

	/// MundoPhone: las llamadas a la centralita (@voip.mundosms.es) salen por el dominio de la cuenta (@push.mundosms.es).
	/// La centralita llama desde @voip, así que las llamadas recibidas de compañeros se guardan en el historial con ese
	/// dominio («"5 Ana ::: Empresa" <sip:ana_empresa@voip.mundosms.es>»). Sin ruta en la cuenta, liblinphone solo manda la
	/// llamada por el proxy (push.mundosms.es:6060, TCP) si el dominio del destino es el de la identidad
	/// (make_routes_for_account); con @voip saldría directa a voip.mundosms.es por UDP 5060, el borde pediría autenticación
	/// de otro dominio y la llamada acabaría en Error al momento: las llamadas internas no funcionarían. Es lo que hace
	/// MundoSmsDomain en Android. Solo con cuentas de push.mundosms.es: una cuenta que sea de verdad de @voip no se toca.
	static func addressForPbxDomain(core: Core, addr: Address) -> Address? {
		guard let domain = addr.domain?.lowercased(), domain == "voip.mundosms.es",
			  let identityDomain = core.defaultAccount?.params?.identityAddress?.domain,
			  identityDomain.lowercased() == "push.mundosms.es",
			  let newAddr = addr.clone() else {
			return nil
		}
		do {
			try newAddr.setDomain(newValue: identityDomain)
			try newAddr.setPort(newValue: 0)
		} catch {
			Log.error("[TelecomManager] MundoPhone: could not move \(addr.asStringUriOnly()) to the account domain: \(error)")
			return nil
		}
		Log.info("[TelecomManager] MundoPhone: [\(addr.asStringUriOnly())] is a PBX address, calling [\(newAddr.asStringUriOnly())]")
		return newAddr
	}

	static func isIpAddress(_ host: String) -> Bool {
		let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
		var v4 = in_addr()
		var v6 = in6_addr()
		return inet_pton(AF_INET, h, &v4) == 1 || inet_pton(AF_INET6, h, &v6) == 1
	}

	/// MundoPhone: IP que el móvil no puede usar para llegar a la centralita (loopback, privada, de enlace local).
	static func isLocalOrPrivateIp(_ host: String) -> Bool {
		let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
		var v4 = in_addr()
		if inet_pton(AF_INET, h, &v4) == 1 {
			let b = withUnsafeBytes(of: v4) { Array($0) } // orden de red: b[0] es el primer octeto
			return b[0] == 127 || b[0] == 10 || b[0] == 0 || (b[0] == 172 && (b[1] & 0xf0) == 16) ||
				(b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
		}
		var v6 = in6_addr()
		if inet_pton(AF_INET6, h, &v6) == 1 {
			let b = withUnsafeBytes(of: v6) { Array($0) }
			let allZeroButLast = b[0..<15].allSatisfy { $0 == 0 }
			return (allZeroButLast && (b[15] == 1 || b[15] == 0)) || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || (b[0] & 0xfe) == 0xfc
		}
		return false
	}

	func doCall(core: Core, addr: Address, isSas: Bool, isVideo: Bool, isConference: Bool = false) throws {
		// let displayName = FastAddressBook.displayName(for: addr.getCobject)
		
		let lcallParams = try core.createCallParams(call: nil)
		/*
		 if ConfigManager.instance().lpConfigBoolForKey(key: "edge_opt_preference") && AppManager.network() == .network_2g {
		 Log.directLog(BCTBX_LOG_MESSAGE, text: "Enabling low bandwidth mode")
		 lcallParams.lowBandwidthEnabled = true
		 }
		 
		 if (displayName != nil) {
		 try addr.setDisplayname(newValue: displayName!)
		 }
		 
		 if(ConfigManager.instance().lpConfigBoolForKey(key: "override_domain_with_default_one")) {
		 try addr.setDomain(newValue: ConfigManager.instance().lpConfigStringForKey(key: "domain", section: "assistant"))
		 }
		 */
		
		let callAddr = TelecomManager.addressForOutgoingCall(core: core, addr: addr)
		
		if nextCallIsTransfer {
			let call = core.currentCall
			try call?.transferTo(referTo: callAddr)
			nextCallIsTransfer = false
		} else {
			// We set the record file name here because we can't do it after the call is started.
			// let writablePath = AppManager.recordingFilePathFromCall(address: addr.username! )
			// Log.directLog(BCTBX_LOG_DEBUG, text: "record file path: \(writablePath)")
			// lcallParams.recordFile = writablePath
			
			lcallParams.recordFile = makeRecordFilePath()
			
			if isSas {
				lcallParams.mediaEncryption = .ZRTP
			}
			
			if isConference {
				lcallParams.videoEnabled = true
				lcallParams.videoDirection = isVideo && core.videoPreviewEnabled ? MediaDirection.SendRecv : MediaDirection.RecvOnly
				/*		if (ConferenceWaitingRoomViewModel.sharedModel.joinLayout.value! != .AudioOnly) {
				 lcallParams.videoEnabled = true
				 lcallParams.videoDirection = ConferenceWaitingRoomViewModel.sharedModel.isVideoEnabled.value == true ? .SendRecv : .RecvOnly
				 lcallParams.conferenceVideoLayout = ConferenceWaitingRoomViewModel.sharedModel.joinLayout.value! == .Grid ? .Grid : .ActiveSpeaker
				 } else {
				 lcallParams.videoEnabled = false
				 }*/
			} else {
				if isVideo {
					lcallParams.videoEnabled = true
					lcallParams.videoDirection = MediaDirection.SendRecv
				} else {
					lcallParams.videoEnabled = false
				}
			}
			
			if let call = core.inviteAddressWithParams(addr: callAddr, params: lcallParams) {
				// The LinphoneCallAppData object should be set on call creation with callback
				// - (void)onCall:StateChanged:withMessage:. If not, we are in big trouble and expect it to crash
				// We are NOT responsible for creating the AppData.
				if let data = TelecomManager.getAppData(sCall: call) {
					data.isConference = isConference
					data.videoRequested = lcallParams.videoEnabled
					TelecomManager.setAppData(sCall: call, appData: data)
				} else {
					Log.error("New call instanciated but app data was not set. Expect it to crash.")
					/* will be used later to notify user if video was not activated because of the linphone core*/
				}
			}
			
			DispatchQueue.main.async {
				self.outgoingCallStarted = true
				self.callStarted = true
				if self.callInProgress == false {
					withAnimation {
						self.callInProgress = true
						self.callDisplayed = true
					}
				}
			}
		}
	}
	
	func acceptCall(core: Core, call: Call, hasVideo: Bool) {
		do {
			let callParams = try core.createCallParams(call: call)
			callParams.recordFile = makeRecordFilePath()
			callParams.videoEnabled = hasVideo
			/*if (ConfigManager.instance().lpConfigBoolForKey(key: "edge_opt_preference")) {
			 let low_bandwidth = (AppManager.network() == .network_2g)
			 if (low_bandwidth) {
			 Log.directLog(BCTBX_LOG_MESSAGE, text: "Low bandwidth mode")
			 }
			 callParams.lowBandwidthEnabled = low_bandwidth
			 }*/
			
			// We set the record file name here because we can't do it after the call is started.
			// let address = call.callLog?.fromAddress
			// let writablePath = AppManager.recordingFilePathFromCall(address: address?.username ?? "")
			// Log.directLog(BCTBX_LOG_MESSAGE, text: "Record file path: \(String(describing: writablePath))")
			// callParams.recordFile = writablePath
			
			/*
			 if let chatView : ChatConversationView = PhoneMainView.instance().VIEW(ChatConversationView.compositeViewDescription()), chatView.isVoiceRecording {
			 Log.directLog(BCTBX_LOG_MESSAGE, text: "Voice recording in progress, stopping it befoce accepting the call.")
			 chatView.stopVoiceRecording()
			 }*/
			
			if call.callLog?.wasConference() == true {
				// Prevent incoming group call to start in audio only layout
				// Do the same as the conference waiting room
				callParams.videoEnabled = true
				callParams.videoDirection = core.videoActivationPolicy?.automaticallyInitiate == true ? .SendRecv : .RecvOnly
				Log.info("[Context] Enabling video on call params to prevent audio-only layout when answering")
			}
			
			try call.acceptWithParams(params: callParams)
			
			DispatchQueue.main.async {
				self.callStarted = true
				if self.callDisplayed {
					self.callDisplayed = core.calls.count <= 1
				}
			}
			
			if core.calls.count > 1 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
					self.callDisplayed = true
				}
			}
		} catch {
			Log.error("accept call failed \(error)")
		}
	}
	
	func terminateCall(call: Call) {
		CoreContext.shared.doOnCoreQueue { _ in
			do {
				try call.terminate()
				Log.info("Call terminated")
			} catch {
				Log.error("Failed to terminate call failed because \(error)")
			}
		}
	}
	
	/**
	 * MundoPhone: el INVITE que llega tras el push puede traer otro Call-ID que el push. Pasa cuando el número tiene dos
	 * contactos con el mismo token de push: por ejemplo, uno por UDP y otro por TCP 6060 tras cambiar de transporte (el
	 * token no cambia). El borde reparte la llamada en patas, el push trae el Call-ID de una y el INVITE es el de otra.
	 * Sin esto habría dos llamadas en CallKit: al descolgar, iOS colgaría la de verdad (603 Decline) y descolgaría la del
	 * push, que nunca tendrá INVITE.
	 * Si hay UNA sola provisional de push esperando su INVITE, esta llamada es la suya: se queda con su entrada de CallKit
	 * (y con el «descolgar», si ya se pulsó) y la provisional se suelta en local, sin mandar nada. Con dos o más no se
	 * adivina: cada una sigue con lo suyo. Cola del Core.
	 */
	private func adoptPushCall(core: Core, callId: String) -> UUID? {
		let waiting = providerDelegate.callInfos.filter { _, info in
			!info.isOutgoing && !info.callId.isEmpty && info.callId != callId
				&& core.getCallByCallid(callId: info.callId)?.state == .PushIncomingReceived
		}
		guard waiting.count == 1, let entry = waiting.first else { return nil }
		let uuid = entry.key
		let info = entry.value
		let pushCallId = info.callId
		let placeholder = core.getCallByCallid(callId: pushCallId)
		info.callId = callId
		providerDelegate.callInfos.updateValue(info, forKey: uuid)
		providerDelegate.uuids.removeValue(forKey: pushCallId)
		providerDelegate.uuids.updateValue(uuid, forKey: callId)
		adoptedPushCallIds.insert(pushCallId)
		Log.info("CallKit: MundoPhone: INVITE call-id [\(callId)] takes the CallKit call of push call-id [\(pushCallId)] (UUID [\(uuid)], answered [\(info.answered)])")
		// Sin INVITE (sin op), decline solo la termina en local: no sale nada por la red
		try? placeholder?.decline(reason: .NotAnswered)
		return uuid
	}
	
	func displayIncomingCall(call: Call?, handle: String, hasVideo: Bool, callId: String, displayName: String) {
		let uuid = UUID()
		let callInfo = CallInfo.newIncomingCallInfo(callId: callId)
		
		providerDelegate.callInfos.updateValue(callInfo, forKey: uuid)
		providerDelegate.uuids.updateValue(uuid, forKey: callId)
		providerDelegate.reportIncomingCall(call: call, uuid: uuid, handle: handle, hasVideo: hasVideo, displayName: displayName)
	}
	
	private func isPhoneNumber(_ value: String) -> Bool {
		return LinphoneUtils.isPhoneNumber(value)
	}

	private func isValidSenderDisplayName(_ value: String) -> Bool {
		let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
		return !trimmed.isEmpty && !isPhoneNumber(trimmed)
	}

	func incomingDisplayName(call: Call, completion: @escaping (String) -> Void) {
		CoreContext.shared.doOnCoreQueue { _ in
			guard let remoteAddress = call.remoteAddress else {
				completion("IncomingDisplayName")
				return
			}

			if call.callLog?.wasConference() == true {
				completion(call.callLog?.conferenceInfo?.subject ?? "Error Conference Name")
				return
			}

			self.nombreDelLlamante(direccion: remoteAddress, completion: completion)
		}
	}

	/**
	 * MundoPhone: el push de una llamada ya dice quién llama, pero la pantalla de CallKit se abre en PushIncomingReceived
	 * con un texto provisional, porque aún no hay INVITE ni dirección. Con «from-uri» y «display-name» del push se pone el
	 * nombre desde el primer momento, con la misma búsqueda que para el INVITE (contacto, nombre del remitente o número).
	 * Si el INVITE ya ha llegado, manda el suyo y esto no toca nada. Y si el push es para una cuenta que no se está
	 * registrando, se dice en el registro: el borde todavía tiene este aparato y la llamada no va a llegar. Cola del Core.
	 */
	func onPushNotificationReceived(core: Core, payload: String) {
		guard let push = MundoPhonePushLlamada.leer(payload) else { return }
		avisarSiCuentaDesconectada(core: core, push: push)
		guard TelecomManager.callKitEnabled(core: core),
			  let desde = push.desde,
			  core.getCallByCallid(callId: push.callId)?.state == .PushIncomingReceived,
			  providerDelegate.uuids[push.callId] != nil,
			  let direccion = try? Factory.Instance.createAddress(addr: desde) else {
			return
		}
		if let nombre = push.nombre {
			try? direccion.setDisplayname(newValue: nombre)
		}
		nombreDelLlamante(direccion: direccion) { nombre in
			// La búsqueda en contactos puede terminar después del INVITE: entonces ya manda el dato del INVITE
			guard core.getCallByCallid(callId: push.callId)?.state == .PushIncomingReceived,
				  let uuid = self.providerDelegate.uuids[push.callId] else {
				return
			}
			Log.info("CallKit: MundoPhone: push call-id [\(push.callId)] shown as [\(nombre)] until its INVITE arrives")
			self.providerDelegate.updateCall(uuid: uuid, handle: direccion.asStringUriOnly(), hasVideo: false, displayName: nombre)
		}
	}

	/// MundoPhone: un push de llamada para una extensión que en esta app no está o tiene la cuenta desconectada solo puede
	/// venir de un borde que todavía guarda este aparato; la llamada no llegará. Se dice claro en el registro.
	private func avisarSiCuentaDesconectada(core: Core, push: MundoPhonePushLlamada) {
		guard let para = push.para else { return }
		let cuentas = core.accountList.filter { $0.params?.identityAddress?.username?.lowercased() == para }
		if cuentas.isEmpty {
			Log.warn("[MundoPhone Push] Call push (call-id [\(push.callId)]) for [\(para)], which is not an account in this app: a border still has this device and the call can't reach it")
		} else if !cuentas.contains(where: { $0.params?.registerEnabled == true }) {
			Log.warn("[MundoPhone Push] Call push (call-id [\(push.callId)]) for [\(para)], whose account is disconnected in the app: a border still has this device and the call can't reach it")
		}
	}

	/// El nombre que se enseña para quien llama: el del contacto, el que manda el remitente o su número. Cola del Core.
	private func nombreDelLlamante(direccion remoteAddress: Address, completion: @escaping (String) -> Void) {
		ContactsManager.shared.getFriendWithAddressInCoreQueue(address: remoteAddress) { friendResult in
			let username = LinphoneUtils.cleanedSipLocalPart(from: remoteAddress)
			let senderDisplayNameRaw = remoteAddress.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			let senderDisplayName = LinphoneUtils.normalizeUserOrPhone(senderDisplayNameRaw)
			let shouldUseSenderName = CorePreferences.prioridadRemitenteTexto && self.isValidSenderDisplayName(senderDisplayNameRaw)

			if let addressFriend = friendResult,
			   let friendName = addressFriend.name?.trimmingCharacters(in: .whitespacesAndNewlines),
			   !friendName.isEmpty {
				completion(shouldUseSenderName ? senderDisplayName : LinphoneUtils.normalizeUserOrPhone(friendName))
				return
			}

			if self.isValidSenderDisplayName(senderDisplayNameRaw) {
				completion(senderDisplayName)
			} else if !username.isEmpty {
				completion(username)
			} else {
				completion(LinphoneUtils.cleanedSipLocalPart(from: remoteAddress))
			}
		}
	}
	
	static func callKitEnabled(core: Core) -> Bool {
#if !targetEnvironment(simulator)
		return core.callkitEnabled
#else
		return false
#endif
	}
	
	/// MundoPhone: deja en el registro si CallKit no ha activado el audio de una llamada ya en curso (va muda en los dos sentidos).
	private func checkAudioSession(callId: String) {
		guard callkitAudioSessionActivated != true else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
			CoreContext.shared.doOnCoreQueue { core in
				guard self.callkitAudioSessionActivated != true, core.getCallByCallid(callId: callId)?.state == .StreamsRunning else { return }
				Log.error("[MundoPhone audio] CallKit has not activated the audio session 3 s into call [\(callId)]: no sound either way")
			}
		}
	}
	
	func requestTransaction(_ transaction: CXTransaction, action: String) {
		callController.request(transaction) { error in
			if let error = error {
				Log.error("CallKit: Requested transaction \(action) failed because: \(error)")
			} else {
				Log.info("CallKit: Requested transaction \(action) successfully")
			}
		}
	}
	
	func onAccountRegistrationStateChanged(core: Core, account: Account, state: RegistrationState, message: String) {
		if core.accountList.count == 1 && (state == .Failed || state == .Cleared) {
			// terminate callkit immediately when registration failed or cleared, supporting single account configuration
			for call in providerDelegate.uuids {
				let callId = providerDelegate.callInfos[call.value]?.callId
				if callId != nil {
					let call = core.getCallByCallid(callId: callId!)
					if call != nil && call?.state != .PushIncomingReceived {
						// sometimes (for example) due to network, registration failed, in this case, keep the call
						continue
					}
				}
				providerDelegate.endCall(uuid: call.value)
			}
			endCallkit = true
		} else {
			endCallkit = false
		}
	}
	
	func updateRemoteConfVideo(remConfVideoEnabled: Bool) {
		if self.remoteConfVideo != remConfVideoEnabled {
			DispatchQueue.main.async {
				self.remoteConfVideo.toggle()
				Log.info("[Call] Remote video is \(remConfVideoEnabled ? "activated" : "not activated")")
			}
		}
	}
	
	func onCallStateChanged(core: Core, call: Call, state cstate: Call.State, message: String) {
		// MundoPhone: con una llamada, la memoria y la CPU al registro (ver MundoPhoneCierres)
		MundoPhoneCierres.shared.llamadas(core.callsNb)
		let callLog = call.callLog
		let callId = callLog?.callId ?? ""
		if !callInProgress && participantsInvited {
			if let remoteAddress = call.remoteAddress {
				let uuid = UUID()
				let name = remoteAddress.asStringUriOnly()
				let handle = CXHandle(type: .generic, value: remoteAddress.asStringUriOnly())
				let startCallAction = CXStartCallAction(call: uuid, handle: handle)
				let transaction = CXTransaction(action: startCallAction)
				
				let callInfo = CallInfo.newOutgoingCallInfo(addr: remoteAddress, isSas: false, displayName: name, isVideo: true, isConference: true)
				providerDelegate.callInfos.updateValue(callInfo, forKey: uuid)
				providerDelegate.uuids.updateValue(uuid, forKey: callId)
				
				setHeldOtherCalls(core: core, exceptCallid: callId)
				providerDelegate.refreshConfiguration()
				requestTransaction(transaction, action: "startCall")
				DispatchQueue.main.async {
					self.participantsInvited = false
					withAnimation {
						self.callDisplayed = true
					}
				}
			}
		}
		
		if cstate == .PushIncomingReceived {
			Log.info("PushIncomingReceived in core delegate, display callkit call")
			TelecomManager.shared.displayIncomingCall(call: call, handle: "Llamada entrante", hasVideo: false, callId: callId, displayName: "Llamada entrante")
		} else {
			// let oldRemoteConfVideo = self.remoteConfVideo
			
			if call.conference != nil {
				if call.conference!.activeSpeakerParticipantDevice != nil {
					let direction = call.conference?.activeSpeakerParticipantDevice!.getStreamCapability(streamType: StreamType.Video)
					updateRemoteConfVideo(remConfVideoEnabled: direction == .SendRecv || direction == .SendOnly)
				} else if call.conference!.participantList.first != nil && call.conference!.participantDeviceList.first != nil
							&& call.conference!.participantList.first?.address != nil
							&& call.conference!.participantList.first!.address!.clone()!.equal(address2: (call.conference!.me?.address)!) {
					let direction = call.conference!.participantDeviceList.first!.getStreamCapability(streamType: StreamType.Video)
					updateRemoteConfVideo(remConfVideoEnabled: direction == .SendRecv || direction == .SendOnly)
				} else if call.conference!.participantList.last != nil && call.conference!.participantDeviceList.last != nil
							&& call.conference!.participantList.last?.address != nil {
					let direction = call.conference!.participantDeviceList.last!.getStreamCapability(streamType: StreamType.Video)
					updateRemoteConfVideo(remConfVideoEnabled: direction == .SendRecv || direction == .SendOnly)
				} else {
					updateRemoteConfVideo(remConfVideoEnabled: false)
				}
			} else {
				var remConfVideoEnabled = false
				if call.currentParams != nil {
					remConfVideoEnabled = call.currentParams!.videoEnabled && call.currentParams!.videoDirection == .SendRecv || call.currentParams!.videoDirection == .RecvOnly
				}
				updateRemoteConfVideo(remConfVideoEnabled: remConfVideoEnabled)
			}
						
			if self.remoteConfVideo {
				Log.info("[Call] Remote video is activated")
			}
			
			let isRecordingByRemoteTmp = call.remoteParams?.isRecording ?? false
			
			if isRecordingByRemoteTmp && ToastViewModel.shared.toastMessage.isEmpty {
				
				var displayName = ""
				let friend = ContactsManager.shared.getFriendWithAddress(address: call.remoteAddress!)
				if friend != nil && friend!.address != nil && friend!.address!.displayName != nil {
					displayName = friend!.address!.displayName!
				} else {
					if call.remoteAddress!.displayName != nil {
						displayName = call.remoteAddress!.displayName!
					} else if call.remoteAddress!.username != nil {
						displayName = call.remoteAddress!.username!
					} else {
						displayName = String(call.remoteAddress!.asStringUriOnly().dropFirst(4))
					}
				}
				
				DispatchQueue.main.async {
					self.isRecordingByRemote = isRecordingByRemoteTmp
					ToastViewModel.shared.toastMessage = "\(displayName) is recording"
					ToastViewModel.shared.displayToast = true
				}
				
				Log.info("[Call] Call is recording by \(call.remoteAddress!.asStringUriOnly())")
			}
			
			if !isRecordingByRemoteTmp && ToastViewModel.shared.toastMessage.contains("is recording") {
				DispatchQueue.main.async {
					self.isRecordingByRemote = isRecordingByRemoteTmp
					ToastViewModel.shared.toastMessage = ""
					ToastViewModel.shared.displayToast = false
				}
				Log.info("[Call] Recording is stopped by \(call.remoteAddress!.asStringUriOnly())")
			}
			
			if cstate == Call.State.PausedByRemote {
				DispatchQueue.main.async {
					self.isPausedByRemote = true
				}
			} else {
				DispatchQueue.main.async {
					self.isPausedByRemote = false
				}
			}
			
			if cstate == Call.State.Connected {
				DispatchQueue.main.async {
					self.callConnected = true
					self.meetingWaitingRoomSelected = nil
					self.meetingWaitingRoomDisplayed = false
				}
			}
			
			if call.userData == nil {
				let appData = CallAppData()
				TelecomManager.setAppData(sCall: call, appData: appData)
			}
			
			switch cstate {
			case .IncomingReceived:
				let addr = call.remoteAddress
				incomingDisplayName(call: call) { displayNameResult in
					let displayName = displayNameResult
	#if targetEnvironment(simulator)
					DispatchQueue.main.async {
						self.outgoingCallStarted = false
						self.callStarted = false
						if self.callInProgress == false {
							withAnimation {
								self.callInProgress = true
								self.callDisplayed = true
							}
						}
					}
	#endif
					if TelecomManager.callKitEnabled(core: core) {
						let uuid = self.providerDelegate.uuids["\(callId)"]
						TelecomManager.uuidReplacedCall = callId
						
						if uuid != nil {
							// Tha app is now registered, updated the call already existed.
							self.providerDelegate.updateCall(uuid: uuid!, handle: addr!.asStringUriOnly(), hasVideo: self.remoteConfVideo, displayName: displayName)
						} else if let adoptedUuid = self.adoptPushCall(core: core, callId: callId) {
							self.providerDelegate.updateCall(uuid: adoptedUuid, handle: addr!.asStringUriOnly(), hasVideo: self.remoteConfVideo, displayName: displayName)
							if self.providerDelegate.callInfos[adoptedUuid]?.answered == true {
								// Ya se descolgó en CallKit cuando solo existía la provisional: se acepta la de verdad
								Log.info("CallKit: MundoPhone: call [\(callId)] was already answered in CallKit, accepting it")
								self.acceptCall(core: core, call: call, hasVideo: call.params?.videoEnabled ?? false)
							}
						} else {
							let videoEnabled = call.remoteParams?.videoEnabled ?? false
							let isConference = call.callLog?.wasConference() ?? false
							let videoDir = call.remoteParams?.videoDirection != MediaDirection.Inactive
							self.displayIncomingCall(call: call, handle: addr!.asStringUriOnly(), hasVideo: videoEnabled && videoDir && !isConference, callId: callId, displayName: displayName)
						}
					}
				}
				// MundoPhone: en iOS el SDK solo puede tener abierto un altavoz; si lo pide otra vez, aborta y se cierra la app. Pasaba
				// cuando el INVITE llega con otro Call-ID que el push (adoptPushCall): la provisional cuenta como otra llamada, así que
				// el SDK toca el tono de llamada en espera y, al soltarla, el de fin, y deja el altavoz abierto alrededor de un segundo.
				// Se suelta aquí, antes de que el SDK prepare el audio de esta llamada. Con CallKit el SDK no toca el timbre, y durante
				// una conversación los tonos van por el audio de la llamada: no se corta nada.
				if TelecomManager.callKitEnabled(core: core) {
					core.stopRinging()
				}
			case .StreamsRunning:
				if TelecomManager.callKitEnabled(core: core) {
					
					DispatchQueue.main.async {
						self.outgoingCallStarted = false
					}
					
					let uuid = providerDelegate.uuids["\(callId)"]
					if uuid != nil {
						let callInfo = providerDelegate.callInfos[uuid!]
						if callInfo != nil && callInfo!.isOutgoing && !callInfo!.connected {
							Log.info("CallKit: outgoing call connected with uuid \(uuid!) and callId \(callId)")
							providerDelegate.reportOutgoingCallConnected(uuid: uuid!)
							callInfo!.connected = true
							providerDelegate.callInfos.updateValue(callInfo!, forKey: uuid!)
						}
					}
					checkAudioSession(callId: callId)
				}
				
				actionToFulFill?.fulfill()
				actionToFulFill = nil
			case .Paused:
				actionToFulFill?.fulfill()
				actionToFulFill = nil
			case .OutgoingInit,
					.OutgoingProgress,
					.OutgoingRinging,
					.OutgoingEarlyMedia:
				
				if TelecomManager.callKitEnabled(core: core) {
					let uuid = providerDelegate.uuids[""]
					if  uuid != nil {
						let callInfo = providerDelegate.callInfos[uuid!]
						callInfo!.callId = callId
						providerDelegate.callInfos.updateValue(callInfo!, forKey: uuid!)
						providerDelegate.uuids.removeValue(forKey: "")
						providerDelegate.uuids.updateValue(uuid!, forKey: callId)
						
						Log.info("CallKit: outgoing call started connecting with uuid \(uuid!) and callId \(callId)")
						providerDelegate.reportOutgoingCallStartedConnecting(uuid: uuid!)
					} else {
						referedToCall = callId
					}
				}
			case .End,
					.Error:
				
				// MundoPhone: la provisional del push cuyo INVITE llegó con otro Call-ID no es una llamada para el usuario: su
				// entrada de CallKit ya es de la llamada de verdad y su fin no debe tocar la pantalla, el audio ni CallKit
				if adoptedPushCallIds.remove(callId) != nil {
					Log.info("CallKit: MundoPhone: push placeholder [\(callId)] released (its INVITE came with another call-id)")
					break
				}
				
				UIDevice.current.isProximityMonitoringEnabled = false
				if core.callsNb == 0 {
					core.outputAudioDevice = core.defaultOutputAudioDevice
				}
				
				// if core.callsNb == 0 {
				self.incomingDisplayName(call: call) { displayNameResult in
					var displayName = "Unknown"
					if call.dir == .Incoming {
						displayName = displayNameResult
					} else { // if let addr = call.remoteAddress, let contactName = FastAddressBook.displayName(for: addr.getCobject) {
						displayName = "TODOContactName"
					}
					DispatchQueue.main.async {
						if core.callsNb == 0 {
							do {
								try core.setVideodevice(newValue: "AV Capture: com.apple.avfoundation.avcapturedevice.built-in_video:1")
							} catch _ {
								
							}
							withAnimation {
								self.outgoingCallStarted = false
								self.callInProgress = false
								self.callDisplayed = false
								self.callStarted = false
								self.callConnected = false
							}
						} else {
							if core.calls.last != nil {
								self.setHeld(call: core.calls.last!, hold: false)
								
								DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
									self.remainingCall = true
									DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
										self.remainingCall = false
									}
								}
							}
						}
						
						if UIApplication.shared.applicationState != .active && (callLog == nil || callLog?.status == .Missed || callLog?.status == .Aborted || callLog?.status == .EarlyAborted) {
							// Configure the notification's payload.
							let content = UNMutableNotificationContent()
							content.title = NSString.localizedUserNotificationString(forKey: NSLocalizedString("notification_missed_call_title", comment: ""), arguments: nil)
							content.body = NSString.localizedUserNotificationString(forKey: displayName, arguments: nil)
							
							// Deliver the notification.
							let request = UNNotificationRequest(identifier: TelecomManager.notificacionPerdidaId, content: content, trigger: nil) // Schedule the notification.
							let center = UNUserNotificationCenter.current()
							center.add(request) { (error: Error?) in
								if error != nil {
									Log.info("Error while adding notification request : \(error!.localizedDescription)")
								}
							}
						}
					}
				}
				// }
				
				if TelecomManager.callKitEnabled(core: core) {
					var uuid = providerDelegate.uuids["\(callId)"]
					if callId == referedToCall {
						// refered call ended before connecting
						Log.info("Callkit: end refered to call: \(String(describing: referedToCall))")
						referedFromCall = nil
						referedToCall = nil
					}
					if uuid == nil {
						// the call not yet connected
						uuid = providerDelegate.uuids[""]
					}
					if uuid != nil {
						if callId == referedFromCall {
							Log.info("Callkit: end refered from call: \(String(describing: referedFromCall))")
							referedFromCall = nil
							let callInfo = providerDelegate.callInfos[uuid!]
							callInfo!.callId = referedToCall ?? ""
							providerDelegate.callInfos.updateValue(callInfo!, forKey: uuid!)
							providerDelegate.uuids.removeValue(forKey: callId)
							providerDelegate.uuids.updateValue(uuid!, forKey: callInfo!.callId)
							referedToCall = nil
							break
						}
						if endCallKitReplacedCall {
							let transaction = CXTransaction(action: CXEndCallAction(call: uuid!))
							requestTransaction(transaction, action: "endCall")
						} else {
							endCallKitReplacedCall = true
						}
						
					}
				}
			case .Released:
				TelecomManager.setAppData(sCall: call, appData: nil)
			case .Referred:
				referedFromCall = call.callLog?.callId
			default:
				break
			}
		}
		// post Notification kLinphoneCallUpdate
		NotificationCenter.default.post(name: Notification.Name("LinphoneCallUpdate"), object: self, userInfo: [
			AnyHashable("call"): NSValue.init(pointer: UnsafeRawPointer(call.getCobject)),
			AnyHashable("state"): NSNumber(value: cstate.rawValue),
			AnyHashable("message"): message
		])
	}
}

// swiftlint:enable type_body_length
// swiftlint:enable cyclomatic_complexity
// swiftlint:enable line_length
