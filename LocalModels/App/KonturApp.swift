import SwiftUI

@main
struct KonturApp: App {
    @UIApplicationDelegateAdaptor(ModelDownloadAppDelegate.self) private var modelDownloadAppDelegate
    @StateObject private var library = ModelLibrary.shared
    @StateObject private var chat = ChatStore()
    @ObservedObject private var telegram = TelegramService.shared

    var body: some Scene {
        WindowGroup {
            KonturRootView(chat: chat, library: library)
                .preferredColorScheme(.dark)
                .sheet(item: Binding(
                    get: { telegram.confirmation },
                    set: { if $0 == nil { telegram.cancelConfirmation() } }
                )) { draft in
                    TelegramSendView(draft: draft)
                }
                .onChange(of: library.installed.map(\.id), initial: true) {
                    KonturShortcuts.updateAppShortcutParameters()
                }
        }
    }
}
