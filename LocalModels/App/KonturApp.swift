import SwiftUI

@main
struct KonturApp: App {
    @UIApplicationDelegateAdaptor(ModelDownloadAppDelegate.self) private var modelDownloadAppDelegate
    @StateObject private var library = ModelLibrary.shared
    @StateObject private var chat = ChatStore()

    var body: some Scene {
        WindowGroup {
            KonturRootView(chat: chat, library: library)
                .preferredColorScheme(.dark)
                .onChange(of: library.installed.map(\.id), initial: true) {
                    KonturShortcuts.updateAppShortcutParameters()
                }
        }
    }
}
