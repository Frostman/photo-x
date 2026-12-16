import CoreGraphics
import SwiftUI
import Testing
@testable import PhotoXMobile

struct ColumnBarTests {
    let size = CGSize(width: 382, height: 644)

    @Test func noRegionsNoRoom() {
        #expect(Occlusions.insets([], in: size) == EdgeInsets())
    }

    @Test func aRegionOutsideTheViewTakesNoRoom() {
        // The outer screen's camera, in the column beside the view.
        let camera = CGRect(x: 399.7, y: 29.3, width: 37, height: 37)
        #expect(Occlusions.insets([camera], in: size) == EdgeInsets())
    }

    @Test func aCameraInACornerPushesFromItsNearestEdge() {
        let topRight = CGRect(x: 340, y: 10, width: 37, height: 37)
        #expect(Occlusions.insets([topRight], in: size) == EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 42))
        let top = CGRect(x: 150, y: 0, width: 80, height: 30)
        #expect(Occlusions.insets([top], in: size) == EdgeInsets(top: 30, leading: 0, bottom: 0, trailing: 0))
        let bottomLeft = CGRect(x: 0, y: 620, width: 60, height: 24)
        #expect(Occlusions.insets([bottomLeft], in: size) == EdgeInsets(top: 0, leading: 0, bottom: 24, trailing: 0))
    }
}
