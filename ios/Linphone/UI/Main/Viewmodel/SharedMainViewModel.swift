/*
 * Copyright (c) 2010-2023 Belledonne Communications SARL.
 *
 * This file is part of Linphone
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

import linphonesw
import SwiftUI
import UserNotifications

class SharedMainViewModel: ObservableObject {
	
	static let shared = SharedMainViewModel()
	
	@Published var welcomeViewDisplayed = false
	@Published var generalTermsAccepted = true
	@Published var displayProfileMode = false
	@Published var defaultAvatar: URL?
	@Published var indexView: Int = 0
	
	@Published var displayedFriend: ContactAvatarModel?
	@Published var displayedCall: HistoryModel?
	@Published var displayedConversation: ConversationModel?
	@Published var displayedMeeting: MeetingModel?
	
	@Published var dialPlansList: [DialPlan?] = []
	@Published var dialPlansLabelList: [String] = []
	@Published var dialPlansShortLabelList: [String] = []
	
	@Published var fileUrlsToShare: [String] = []
	
	@Published var operationInProgress = false
    
    @Published var unreadMessages: Int = 0
    @Published var missedCallsCount: Int = 0
	
	@Published var disableChatFeature: Bool = false
	@Published var disableMeetingFeature: Bool = false
	
	let welcomeViewKey = "welcome_view"
	let generalTermsKey = "general_terms"
	let displayProfileModeKey = "display_profile_mode"
	let defaultAvatarKey = "default_avatar"
	let indexViewKey = "index_view"
	
	var maxWidth = 600.0
	
	private init() {
		let preferences = UserDefaults.standard
		
		if preferences.object(forKey: indexViewKey) == nil {
			preferences.set(indexView, forKey: indexViewKey)
		} else {
			indexView = preferences.integer(forKey: indexViewKey)
		}
		
		if preferences.object(forKey: welcomeViewKey) == nil {
			preferences.set(welcomeViewDisplayed, forKey: welcomeViewKey)
		} else {
			welcomeViewDisplayed = preferences.bool(forKey: welcomeViewKey)
		}
		
		if preferences.object(forKey: generalTermsKey) == nil {
			preferences.set(generalTermsAccepted, forKey: generalTermsKey)
		} else {
			generalTermsAccepted = preferences.bool(forKey: generalTermsKey)
		}
		
		if preferences.object(forKey: displayProfileModeKey) == nil {
			preferences.set(displayProfileMode, forKey: displayProfileModeKey)
		} else {
			displayProfileMode = preferences.bool(forKey: displayProfileModeKey)
		}
		
		if preferences.object(forKey: defaultAvatarKey) == nil {
			preferences.set(defaultAvatar, forKey: defaultAvatarKey)
		} else {
			if let defaultAvatarTmp = preferences.url(forKey: defaultAvatarKey) {
				defaultAvatar = defaultAvatarTmp
			}
		}
        
        updateMissedCallsCount()
        updateUnreadMessagesCount()
		updateDisableChatFeature()
		updateDisableMeetingFeature()
	}
	
	func changeWelcomeView() {
		let preferences = UserDefaults.standard
		
		welcomeViewDisplayed = true
		preferences.set(welcomeViewDisplayed, forKey: welcomeViewKey)
	}
	
	func changeGeneralTerms() {
		let preferences = UserDefaults.standard
		
		generalTermsAccepted = true
		preferences.set(generalTermsAccepted, forKey: generalTermsKey)
	}
	
	func changeDisplayProfileMode() {
		let preferences = UserDefaults.standard
		
		displayProfileMode = false
		preferences.set(displayProfileMode, forKey: displayProfileModeKey)
	}
	
	func changeHideProfileMode() {
		let preferences = UserDefaults.standard
		
		displayProfileMode = false
		preferences.set(displayProfileMode, forKey: displayProfileModeKey)
	}
	
	func changeDefaultAvatar(defaultAvatarURL: URL) {
		let preferences = UserDefaults.standard
		
		defaultAvatar = defaultAvatarURL
		preferences.set(defaultAvatar, forKey: defaultAvatarKey)
	}
	
	func changeIndexView(indexViewInt: Int) {
		let preferences = UserDefaults.standard
		
		indexView = indexViewInt
		preferences.set(indexView, forKey: indexViewKey)
	}
	
	func getDialPlansList() {
		CoreContext.shared.doOnCoreQueue { _ in
			let dialPlans = Factory.Instance.dialPlans
			var dialPlansListTmp: [DialPlan?] = []
			var dialPlansLabelListTmp: [String] = []
			var dialPlansShortLabelListTmp: [String] = []
			
			dialPlansListTmp.append(nil)
			dialPlansLabelListTmp.append("No country code")
			dialPlansShortLabelListTmp.append("---")
			
			dialPlans.forEach { dialPlan in
				dialPlansListTmp.append(dialPlan)
				dialPlansLabelListTmp.append(
					"\(dialPlan.flag) \(dialPlan.country) | +\(dialPlan.countryCallingCode)"
				)
				dialPlansShortLabelListTmp.append(
					"\(dialPlan.flag) +\(dialPlan.countryCallingCode)"
				)
			}
			
			DispatchQueue.main.async {
				self.dialPlansList = dialPlansListTmp
				self.dialPlansLabelList = dialPlansLabelListTmp
				self.dialPlansShortLabelList = dialPlansShortLabelListTmp
			}
		}
	}
    
	/// MundoPhone: el historial enseña las llamadas de todas las cuentas (lo normal) o solo las de la cuenta en uso
	/// («Esta cuenta» en el filtro). Lo fija HistoryListViewModel; decide qué perdidas se dan por vistas y cuáles cuenta
	/// el globo de Llamadas. Con una sola cuenta las dos cosas son lo mismo.
	var historialTodasLasCuentas = true

	/// MundoPhone: el historial está a la vista (pestaña Llamadas, al volver a primer plano o al tocar la notificación de
	/// perdida). No cuenta si la app se ha despertado en segundo plano (push de una llamada): nadie ha visto nada.
	/// Llamar desde el hilo principal.
	func perdidasVistasEnHistorial() {
		guard Thread.isMainThread else {
			DispatchQueue.main.async { self.perdidasVistasEnHistorial() }
			return
		}
		guard indexView == 1, UIApplication.shared.applicationState != .background else { return }
		resetMissedCallsCount()
	}

    func resetMissedCallsCount() {
		let todas = historialTodasLasCuentas
        CoreContext.shared.doOnCoreQueue { core in
			// MundoPhone: se dan por vistas las perdidas de las cuentas que enseña el historial (antes solo la cuenta por
			// defecto, aunque la lista enseñara todas), y se recalcula el número de cada cuenta del menú lateral, que solo
			// se recalculaba al cambiar una llamada o llegar un mensaje: se quedaba el «1».
			let soloLaEnUso = !todas && core.accountList.count > 1 && core.defaultAccount != nil
			if soloLaEnUso {
				core.defaultAccount?.resetMissedCallsCount()
			} else {
				core.resetMissedCallsCount()
				core.accountList.forEach { $0.resetMissedCallsCount() }
				// Y la notificación de perdida: lo que avisaba ya está en el historial (como Recientes del Teléfono). Con
				// «Esta cuenta» y varias cuentas se deja: puede ser de otra cuenta, que no se está viendo.
				UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [TelecomManager.notificacionPerdidaId])
			}
			Log.info("[SharedMainViewModel] Missed calls seen in history (\(soloLaEnUso ? "default account" : "all accounts"))")
			DispatchQueue.main.async {
				self.missedCallsCount = 0
				CoreContext.shared.accounts.forEach { $0.computeNotificationsCount() }
			}
        }
    }
    
    func updateMissedCallsCount() {
		let todas = historialTodasLasCuentas
        CoreContext.shared.doOnCoreQueue { core in
            let account = core.defaultAccount
            if account != nil {
				// MundoPhone: el globo de Llamadas cuenta las perdidas que enseña el historial (todas las cuentas o la en uso)
				let count = todas ? core.accountList.reduce(0) { $0 + $1.missedCallsCount } : account!.missedCallsCount
                
                DispatchQueue.main.async {
                    self.missedCallsCount = count
                }
            } else {
                DispatchQueue.main.async {
                    self.missedCallsCount = 0
                }
            }
        }
    }
    
    func updateUnreadMessagesCount() {
        CoreContext.shared.doOnCoreQueue { core in
            let account = core.defaultAccount
            if account != nil {
                let count = account?.unreadChatMessageCount != nil ? account!.unreadChatMessageCount : core.unreadChatMessageCount
                
                DispatchQueue.main.async {
                    self.unreadMessages = count
                    UIApplication.shared.applicationIconBadgeNumber = count
                }
            } else {
                DispatchQueue.main.async {
                    self.unreadMessages = 0
                    UIApplication.shared.applicationIconBadgeNumber = 0
                }
            }
        }
    }
	
	func updateDisableChatFeature() {
		CoreContext.shared.doOnCoreQueue { core in
			let disableChatFeatureTmp = CorePreferences.disableChatFeature
			
			DispatchQueue.main.async {
				self.disableChatFeature = disableChatFeatureTmp
			}
		}
	}
	
	func updateDisableMeetingFeature() {
		CoreContext.shared.doOnCoreQueue { core in
			let disableMeetingFeatureTmp = CorePreferences.disableMeetings ||
			!LinphoneUtils.isRemoteConferencingAvailable(core: core)
			DispatchQueue.main.async {
				self.disableMeetingFeature = disableMeetingFeatureTmp
			}
		}
	}
}
