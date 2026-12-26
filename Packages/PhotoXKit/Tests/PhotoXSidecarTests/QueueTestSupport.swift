import Foundation
import PhotoXFiles
@testable import PhotoXSidecar

extension SidecarWriteQueue {
    /// Tests: a tap on a photo the test doesn't need told apart from
    /// others (`JournalReplayTests.photo`: its capture time and size known).
    func enqueue(_ intent: SidecarIntent, at location: SidecarLocation, shownOnDisk: SidecarFields,
                 mainFile: MainFile = .unchecked) throws(PendingScoresJournal.Failure) {
        try enqueue(intent, at: location, shownOnDisk: shownOnDisk, photo: JournalReplayTests.photo, mainFile: mainFile)
    }
}
