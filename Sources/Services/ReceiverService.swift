import AppKit

@MainActor
enum ReceiverService {
    static func stopImmediately() {
        for bundleID in [RoutingRules.receiverID, RoutingRules.batchReceiverID] {
            for process in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                process.terminate()
                if !process.isTerminated { process.forceTerminate() }
            }
        }
    }
}
