import Foundation
import Testing
@testable import SelfUpdate

struct GitHubReleaseChannelTests {
    @Test func decodesTheReleaseAndItsArchive() throws {
        let json = """
        {"tag_name":"v0.2.0","name":"Kōbō 0.2.0","assets":[{"name":"Kobo-0.2.0.zip","browser_download_url":"https://github.com/o/r/releases/download/v0.2.0/Kobo-0.2.0.zip"}]}
        """
        let release = try GitHubReleaseChannel.decode(Data(json.utf8))
        #expect(release.tagName == "v0.2.0")
        #expect(release.assets.first?.name == "Kobo-0.2.0.zip")
    }

    @Test func refusesAnErrorBody() {
        #expect(throws: UpdateFailure.self) {
            try GitHubReleaseChannel.decode(Data(#"{"message":"Not Found"}"#.utf8))
        }
    }
}
