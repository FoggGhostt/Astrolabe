import Foundation

enum ReasoningPreferences {
    static let expandWhileGenerating = "reasoning.expandWhileGenerating"
    static let collapseAfterReply = "reasoning.collapseAfterReply"

    static var opensByDefault: Bool {
        UserDefaults.standard.object(forKey: expandWhileGenerating) as? Bool ?? true
    }
}
