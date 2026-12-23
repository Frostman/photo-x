import Testing
@testable import PhotoXMobile

struct BuildInfoTests {
    /// The start screen's footer shows the version without its commit.
    @Test func theShortVersionDropsTheCommit() {
        #expect(BuildInfo.short("v0.732.0-09527d2a2") == "v0.732.0")
        #expect(BuildInfo.short("v0.732.0-09527d2a2-dirty") == "v0.732.0")
        #expect(BuildInfo.short("v0.732.0") == "v0.732.0")
        #expect(BuildInfo.short("?") == "?")
    }
}
