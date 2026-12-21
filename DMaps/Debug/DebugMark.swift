import Foundation

/// A note for debug recordings: where the app is in a flow, against the frame clock (see DebugHUD).
/// Does nothing in release builds, and nothing in debug builds unless DMAPS_HUD=1.
@MainActor @inline(__always)
func debugMark(_ text: @autoclosure () -> String) {
    #if DEBUG
    if DebugHUD.enabled { DebugHUD.shared.mark(text()) }
    #endif
}
