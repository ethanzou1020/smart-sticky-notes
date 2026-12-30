import Foundation

/// Closures handed to every note view. AppDelegate owns the actual actions so
/// SwiftUI views never talk to AppKit panels directly.
struct NoteActions {
    let tear: (UUID) -> Void
    let reloadExcelFromClipboard: (UUID) -> Void
    let bindExcelFile: (UUID) -> Void
    let refreshExcelFile: (UUID) -> Void
    let bindExcelLive: (UUID) -> Void
}
