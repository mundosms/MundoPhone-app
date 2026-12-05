/*
 * Copyright (c) 2026 MundoSMS.
 *
 * This file is part of MundoPhone (fork of linphone-iphone).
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

import Foundation

/// MundoPhone: lo que trae el push de una llamada, leído del JSON que el SDK pasa a CoreDelegate.onPushNotificationReceived.
/// El borde pone quién llama («from-uri» y «display-name») y para qué extensión es («to-user»); el Call-ID va dentro de «aps».
/// Sin nada del SDK, para poder probarlo con swiftc fuera del proyecto.
struct MundoPhonePushLlamada: Equatable {
	/// El Call-ID de la llamada, el mismo con el que se abrió la pantalla de CallKit
	let callId: String
	/// La dirección SIP de quien llama («sip:34946370404@push.mundosms.es»); nil si el push no trae una
	let desde: String?
	/// El nombre que manda el borde, tal cual (la búsqueda del nombre decide si se usa, igual que con el INVITE)
	let nombre: String?
	/// La extensión a la que va la llamada, en minúsculas
	let para: String?

	/// nil si no es un push de llamada: sin JSON o sin Call-ID (un push de mensajes, o «<no payload>» si el SDK no pudo
	/// convertirlo a JSON).
	static func leer(_ payload: String) -> MundoPhonePushLlamada? {
		guard let datos = payload.data(using: .utf8),
			  let json = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] else {
			return nil
		}
		let aps = json["aps"] as? [String: Any]
		guard let callId = texto(aps?["call-id"]) ?? texto(json["call-id"]) else { return nil }
		let desde = texto(json["from-uri"]).flatMap { uri -> String? in
			let minusculas = uri.lowercased()
			return minusculas.hasPrefix("sip:") || minusculas.hasPrefix("sips:") ? uri : nil
		}
		return MundoPhonePushLlamada(
			callId: callId,
			desde: desde,
			nombre: texto(json["display-name"]),
			para: texto(json["to-user"])?.lowercased()
		)
	}

	private static func texto(_ valor: Any?) -> String? {
		guard let limpio = (valor as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !limpio.isEmpty else {
			return nil
		}
		return limpio
	}
}
