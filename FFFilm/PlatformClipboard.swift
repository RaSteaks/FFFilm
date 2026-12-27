#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum PlatformClipboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        // The desktop UI test owns a private pasteboard, so exercising the
        // actual toolbar shortcut leaves the operator's clipboard intact.
        #if DEBUG
        let board = ProcessInfo.processInfo.environment["FFFILM_UI_CLIPBOARD"].map {
            NSPasteboard(name: NSPasteboard.Name($0))
        } ?? .general
        #else
        let board = NSPasteboard.general
        #endif
        board.clearContents()
        board.setString(text, forType: .string)
        #endif
    }
}
