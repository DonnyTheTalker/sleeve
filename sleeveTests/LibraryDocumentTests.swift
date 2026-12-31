import Foundation
import Testing

struct LibraryDocumentTests {
    @Test
    func appRegistersOnlyTheLibraryPackage() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let identifier = "app.sleeve.sleeve.library"
        let documents = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
        try #require(documents.count == 1)
        let document = documents[0]
        #expect(document["LSItemContentTypes"] as? [String] == [identifier])
        #expect(document["CFBundleTypeRole"] as? String == "Editor")
        #expect(document["LSHandlerRank"] as? String == "Owner")

        let exports = try #require(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        try #require(exports.count == 1)
        let library = exports[0]
        #expect(library["UTTypeIdentifier"] as? String == identifier)
        let conformances = try #require(library["UTTypeConformsTo"] as? [String])
        #expect(Set(conformances) == ["com.apple.package", "public.content"])
        let tags = try #require(library["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == ["library"])
    }
}
