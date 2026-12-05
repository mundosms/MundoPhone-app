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

/// MundoPhone: los textos del registro de cierres. Sin MetricKit, para poder probarlo con swiftc fuera del proyecto.
enum MundoPhoneCierresTexto {
	/// «CPU limit 2, watchdog 1», solo con lo que ha pasado alguna vez; nil si no hay nada.
	static func resumen(_ cuentas: [(nombre: String, veces: Int)]) -> String? {
		let hay = cuentas.filter { $0.veces > 0 }
		return hay.isEmpty ? nil : hay.map { "\($0.nombre) \($0.veces)" }.joined(separator: ", ")
	}

	/// La pila del hilo señalado, «biblioteca+desplazamiento» por marco, en el orden en que la da MetricKit. Los desplazamientos
	/// se traducen con los dSYM de esa compilación. Si no hay hilo señalado, el primero.
	static func pila(_ json: Data, maximo: Int = 24) -> String? {
		guard let raiz = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
		let arbol = raiz["callStackTree"] as? [String: Any] ?? raiz
		guard let hilos = arbol["callStacks"] as? [[String: Any]],
			  let hilo = hilos.first(where: { $0["threadAttributed"] as? Bool == true }) ?? hilos.first else { return nil }
		var marco = (hilo["callStackRootFrames"] as? [[String: Any]])?.first
		var marcos: [String] = []
		while let actual = marco, marcos.count < maximo {
			let biblioteca = actual["binaryName"] as? String ?? "?"
			let desplazamiento = (actual["offsetIntoBinaryTextSegment"] as? NSNumber)?.int64Value
			marcos.append(desplazamiento.map { "\(biblioteca)+\($0)" } ?? biblioteca)
			marco = (actual["subFrames"] as? [[String: Any]])?.first
		}
		return marcos.isEmpty ? nil : marcos.joined(separator: " ")
	}

	/// En una línea y sin pasar del máximo: va al registro, que se lee línea a línea.
	static func enUnaLinea(_ texto: String, maximo: Int = 1800) -> String {
		let linea = texto.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
			.filter { !$0.isEmpty }.joined(separator: " / ")
		return linea.count <= maximo ? linea : String(linea.prefix(maximo)) + "…"
	}

	/// La historia con lo nuevo al final, sin repetir líneas (iOS puede entregar dos veces el mismo informe) y sin pasar del máximo.
	static func anadir(_ nuevas: [String], a historia: [String], maximo: Int) -> [String] {
		var todas = historia
		for nueva in nuevas where !todas.contains(nueva) {
			todas.append(nueva)
		}
		return Array(todas.suffix(maximo))
	}

	/// Porcentaje de un núcleo entre dos lecturas del tiempo de CPU del proceso; nil si no ha pasado tiempo.
	static func porcentajeCPU(antes: TimeInterval, ahora: TimeInterval, transcurrido: TimeInterval) -> Int? {
		guard transcurrido > 0.5, ahora >= antes else { return nil }
		return Int(((ahora - antes) / transcurrido * 100).rounded())
	}
}
