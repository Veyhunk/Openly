import AppKit

extension NSPanel {
    func showAcrossSpaces() {
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
    }
}
