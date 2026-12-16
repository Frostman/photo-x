import Foundation
import Photos
import Testing
@testable import PhotoXMobile

/// Which PhotoKit errors mean nothing reached Photos (the photo isn't
/// "maybe there"): only refusals before or of the whole change.
struct PhotosLibraryTests {
    @Test func onlyRefusalsMeanNothingWasAdded() {
        let library = PhotoKitLibrary()
        #expect(library.addedNothing(PhotoKitLibrary.AlbumGone()))
        for code: PHPhotosError.Code in [.accessRestricted, .accessUserDenied, .changeNotSupported, .requestNotSupportedForAsset,
                                         .invalidResource, .notEnoughSpace] {
            #expect(library.addedNothing(PHPhotosError(code)), "\(code.rawValue)")
        }
        // The change may have gone through: maybe there.
        #expect(!library.addedNothing(PhotoKitLibrary.NotCreated()))
        #expect(!library.addedNothing(PHPhotosError(.operationInterrupted)))
        #expect(!library.addedNothing(PHPhotosError(.internalError)))
        #expect(!library.addedNothing(NSError(domain: NSCocoaErrorDomain, code: 4097)), "the Photos service's connection dropped")
        #expect(!library.addedNothing(CancellationError()))
    }
}
