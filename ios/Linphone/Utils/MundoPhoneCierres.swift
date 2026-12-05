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
import MetricKit
import UIKit
import os
import linphonesw

/**
 * MundoPhone: por qué se cerró la app, al registro que se envía a soporte (como hace Android con los motivos de salida).
 * Cuando iOS cierra la app (memoria, CPU, vigilante, fichero bloqueado al suspenderla…) el registro se corta sin decir nada
 * y Crashlytics no lo ve. Aquí quedan tres cosas:
 *  - lo que cuenta MetricKit: los cierres (con la pila y el motivo del sistema, en el siguiente arranque) y, una vez al día,
 *    cuántas veces y por qué cerró iOS la app en primer y en segundo plano;
 *  - si el proceso anterior murió con una llamada en curso, y cuándo dio la última señal;
 *  - con una llamada en curso, cada pocos segundos, la memoria usada y la que queda antes del límite de iOS, la CPU y si
 *    la app está en segundo plano.
 * No lleva números, direcciones ni nombres. Se guarda en los ajustes de la app y se vuelve a escribir justo antes de subir el
 * registro, para que vaya en todos los envíos aunque el fichero haya dado la vuelta.
 */
final class MundoPhoneCierres: NSObject, MXMetricManagerSubscriber {
	static let shared = MundoPhoneCierres()

	private static let etiqueta = "[MundoPhone Exits]"
	private static let claveHistoria = "mundophone_exit_history"
	private static let claveLlamada = "mundophone_exit_call_alive"
	private static let maximoHistoria = 20
	private static let cadaCuanto: TimeInterval = 10

	// Todo lo de abajo, solo en esta cola
	private let cola = DispatchQueue(label: "es.mundosms.phone.exits")
	private var temporizador: DispatchSourceTimer?
	private var arranquesDelCore = 0
	private var estadoDeLaApp = "unknown"
	private var ultimaLectura: (cpu: TimeInterval, reloj: TimeInterval)?

	/// Al arrancar la app, cuanto antes: MetricKit entrega lo del proceso anterior a quien ya esté apuntado.
	func empezar() {
		cola.async {
			if let ultima = UserDefaults.standard.string(forKey: Self.claveLlamada) {
				UserDefaults.standard.removeObject(forKey: Self.claveLlamada)
				self.guardar(["Previous process ended with a call in progress, last sign of life: \(ultima)"])
			}
		}
		MXMetricManager.shared.add(self)
	}

	/// El Core acaba de arrancar. La primera vez en este proceso se escribe la historia. Cualquier cola.
	func coreArrancado() {
		cola.async {
			self.arranquesDelCore += 1
			if self.arranquesDelCore == 1 {
				self.escribirHistoria()
			}
		}
	}

	/// Escribe lo que se sabe de los cierres anteriores y el estado de ahora. Cualquier cola.
	func registrar() {
		cola.async {
			self.escribirHistoria()
			self.escribirEstado(motivo: "Now")
		}
	}

	/// Cuántas llamadas hay. Con alguna, se vigila la app hasta que no quede ninguna. Cualquier cola.
	func llamadas(_ cuantas: Int) {
		cola.async {
			if cuantas > 0, self.temporizador == nil {
				self.ultimaLectura = nil
				self.leerEstadoDeLaApp()
				let nuevo = DispatchSource.makeTimerSource(queue: self.cola)
				nuevo.schedule(deadline: .now() + 1, repeating: Self.cadaCuanto)
				nuevo.setEventHandler { [weak self] in self?.vigilar() }
				self.temporizador = nuevo
				nuevo.resume()
			} else if cuantas == 0, let actual = self.temporizador {
				actual.cancel()
				self.temporizador = nil
				UserDefaults.standard.removeObject(forKey: Self.claveLlamada)
			}
		}
	}

	private func vigilar() {
		let estado = escribirEstado(motivo: "Call in progress")
		UserDefaults.standard.set("[\(Self.fecha(Date()))] \(estado)", forKey: Self.claveLlamada)
		leerEstadoDeLaApp()
		// Por si el último aviso de una llamada llegó cuando todavía contaba: sin llamadas, se deja de vigilar
		CoreContext.shared.doOnCoreQueue { core in
			if core.callsNb == 0 { self.llamadas(0) }
		}
	}

	/// Para la próxima línea: se lee en el hilo principal, y si ese hilo está parado la memoria y la CPU salen igual.
	private func leerEstadoDeLaApp() {
		DispatchQueue.main.async {
			let estado = Self.nombre(UIApplication.shared.applicationState)
			self.cola.async { self.estadoDeLaApp = estado }
		}
	}

	@discardableResult
	private func escribirEstado(motivo: String) -> String {
		let memoria = Self.memoria()
		let lectura = (cpu: Self.tiempoDeCPU(), reloj: Date().timeIntervalSinceReferenceDate)
		var cpu = "-"
		if let antes = ultimaLectura,
		   let tanto = MundoPhoneCierresTexto.porcentajeCPU(antes: antes.cpu, ahora: lectura.cpu, transcurrido: lectura.reloj - antes.reloj) {
			cpu = "\(tanto) %"
		}
		ultimaLectura = lectura
		let texto = "memory [\(memoria.usada) MB], left before the iOS limit [\(memoria.queda) MB], CPU [\(cpu)], "
			+ "app [\(estadoDeLaApp)], thermal [\(Self.nombre(ProcessInfo.processInfo.thermalState))], Core starts in this process [\(arranquesDelCore)]"
		Log.info("\(Self.etiqueta) \(motivo): \(texto)")
		return texto
	}

	private func escribirHistoria() {
		let historia = UserDefaults.standard.stringArray(forKey: Self.claveHistoria) ?? []
		if historia.isEmpty {
			Log.info("\(Self.etiqueta) No previous exits reported by iOS")
		}
		for linea in historia {
			Log.info("\(Self.etiqueta) \(linea)")
		}
	}

	private func guardar(_ lineas: [String]) {
		guard !lineas.isEmpty else { return }
		let limpias = lineas.map { MundoPhoneCierresTexto.enUnaLinea($0) }
		let historia = UserDefaults.standard.stringArray(forKey: Self.claveHistoria) ?? []
		UserDefaults.standard.set(MundoPhoneCierresTexto.anadir(limpias, a: historia, maximo: Self.maximoHistoria),
								  forKey: Self.claveHistoria)
		for linea in limpias {
			Log.info("\(Self.etiqueta) \(linea)")
		}
	}

	// MARK: MetricKit

	/// Una vez al día: cuántas veces y por qué terminó la app en ese intervalo.
	func didReceive(_ payloads: [MXMetricPayload]) {
		let lineas = payloads.compactMap { Self.linea($0) }
		cola.async { self.guardar(lineas) }
	}

	/// En el siguiente arranque: cada cierre, con el motivo del sistema y la pila.
	func didReceive(_ payloads: [MXDiagnosticPayload]) {
		let lineas = payloads.flatMap { Self.lineas($0) }
		cola.async { self.guardar(lineas) }
	}

	private static func linea(_ payload: MXMetricPayload) -> String? {
		guard let salidas = payload.applicationExitMetrics else { return nil }
		let segundo = salidas.backgroundExitData
		let primero = salidas.foregroundExitData
		let enSegundo = MundoPhoneCierresTexto.resumen([
			("memory limit", segundo.cumulativeMemoryResourceLimitExitCount),
			("memory pressure", segundo.cumulativeMemoryPressureExitCount),
			("CPU limit", segundo.cumulativeCPUResourceLimitExitCount),
			("watchdog", segundo.cumulativeAppWatchdogExitCount),
			("suspended with locked file", segundo.cumulativeSuspendedWithLockedFileExitCount),
			("background task timeout", segundo.cumulativeBackgroundTaskAssertionTimeoutExitCount),
			("bad access", segundo.cumulativeBadAccessExitCount),
			("illegal instruction", segundo.cumulativeIllegalInstructionExitCount),
			("abnormal exit", segundo.cumulativeAbnormalExitCount),
			("normal", segundo.cumulativeNormalAppExitCount)
		])
		let enPrimero = MundoPhoneCierresTexto.resumen([
			("memory limit", primero.cumulativeMemoryResourceLimitExitCount),
			("watchdog", primero.cumulativeAppWatchdogExitCount),
			("bad access", primero.cumulativeBadAccessExitCount),
			("illegal instruction", primero.cumulativeIllegalInstructionExitCount),
			("abnormal exit", primero.cumulativeAbnormalExitCount),
			("normal", primero.cumulativeNormalAppExitCount)
		])
		guard enSegundo != nil || enPrimero != nil else { return nil }
		let pico = payload.memoryMetrics.map { "\(Int($0.peakMemoryUsage.converted(to: .megabytes).value)) MB" } ?? "-"
		return "Exits between [\(fecha(payload.timeStampBegin))] and [\(fecha(payload.timeStampEnd))], app [\(payload.latestApplicationVersion)]: "
			+ "in background [\(enSegundo ?? "none")], in foreground [\(enPrimero ?? "none")], peak memory [\(pico)]"
	}

	private static func lineas(_ payload: MXDiagnosticPayload) -> [String] {
		let cuando = "between [\(fecha(payload.timeStampBegin))] and [\(fecha(payload.timeStampEnd))]"
		var lineas: [String] = []
		for cierre in payload.crashDiagnostics ?? [] {
			let tipo = "\(cierre.exceptionType?.stringValue ?? "-")/\(cierre.exceptionCode?.stringValue ?? "-")"
			lineas.append("Crash \(cuando), \(version(cierre)): signal [\(cierre.signal?.stringValue ?? "-")], exception [\(tipo)], "
				+ "termination [\(cierre.terminationReason ?? "-")], stack [\(pila(cierre.callStackTree))]")
		}
		for exceso in payload.cpuExceptionDiagnostics ?? [] {
			lineas.append("Too much CPU \(cuando), \(version(exceso)): [\(Int(exceso.totalCPUTime.converted(to: .seconds).value)) s] "
				+ "of CPU in [\(Int(exceso.totalSampledTime.converted(to: .seconds).value)) s], stack [\(pila(exceso.callStackTree))]")
		}
		for exceso in payload.diskWriteExceptionDiagnostics ?? [] {
			lineas.append("Too much disk writing \(cuando), \(version(exceso)): "
				+ "[\(Int(exceso.totalWritesCaused.converted(to: .megabytes).value)) MB], stack [\(pila(exceso.callStackTree))]")
		}
		return lineas
	}

	private static func version(_ diagnostico: MXDiagnostic) -> String {
		return "app [\(diagnostico.applicationVersion) (\(diagnostico.metaData.applicationBuildVersion))], \(diagnostico.metaData.osVersion)"
	}

	private static func pila(_ arbol: MXCallStackTree) -> String {
		return MundoPhoneCierresTexto.pila(arbol.jsonRepresentation()) ?? "-"
	}

	// MARK: Lecturas del proceso

	private static func memoria() -> (usada: Int, queda: Int) {
		var info = task_vm_info_data_t()
		var tamano = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
		let resultado = withUnsafeMutablePointer(to: &info) { puntero in
			puntero.withMemoryRebound(to: integer_t.self, capacity: Int(tamano)) {
				task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &tamano)
			}
		}
		let usada = resultado == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
		return (usada, Int(os_proc_available_memory() / 1_048_576))
	}

	private static func tiempoDeCPU() -> TimeInterval {
		var uso = rusage()
		guard getrusage(RUSAGE_SELF, &uso) == 0 else { return 0 }
		let usuario = TimeInterval(uso.ru_utime.tv_sec) + TimeInterval(uso.ru_utime.tv_usec) / 1_000_000
		let sistema = TimeInterval(uso.ru_stime.tv_sec) + TimeInterval(uso.ru_stime.tv_usec) / 1_000_000
		return usuario + sistema
	}

	private static func fecha(_ fecha: Date) -> String {
		let formato = DateFormatter()
		formato.locale = Locale(identifier: "en_US_POSIX")
		formato.dateFormat = "yyyy-MM-dd HH:mm:ss"
		return formato.string(from: fecha)
	}

	private static func nombre(_ estado: UIApplication.State) -> String {
		switch estado {
		case .active: return "active"
		case .inactive: return "inactive"
		case .background: return "background"
		@unknown default: return "unknown"
		}
	}

	private static func nombre(_ estado: ProcessInfo.ThermalState) -> String {
		switch estado {
		case .nominal: return "nominal"
		case .fair: return "fair"
		case .serious: return "serious"
		case .critical: return "critical"
		@unknown default: return "unknown"
		}
	}
}
