import Foundation
import Testing
@testable import InspoCore

@Suite("InspoCore Tests")
struct InspoCoreTests {

    // MARK: - ImageURLUpgrader

    @Test("Pinterest URL upgrades 236x jpg to originals jpg, originals png, 736x, then original")
    func pinterestUpgrader() {
        let url = URL(string: "https://i.pinimg.com/236x/aa/bb/cc/deadbeef.jpg")!
        let cands = ImageURLUpgrader.candidates(for: url).map(\.absoluteString)
        #expect(cands.count == 4)
        #expect(cands[0] == "https://i.pinimg.com/originals/aa/bb/cc/deadbeef.jpg")
        #expect(cands[1] == "https://i.pinimg.com/originals/aa/bb/cc/deadbeef.png")
        #expect(cands[2] == "https://i.pinimg.com/736x/aa/bb/cc/deadbeef.jpg")
        #expect(cands[3] == "https://i.pinimg.com/236x/aa/bb/cc/deadbeef.jpg")
    }

    @Test("Pinterest URL with RS segment and png skips duplicate png")
    func pinterestRSUpgrader() {
        let url = URL(string: "https://i.pinimg.com/474x300_RS/12/34/56/pic.png")!
        let cands = ImageURLUpgrader.candidates(for: url).map(\.absoluteString)
        #expect(cands[0] == "https://i.pinimg.com/originals/12/34/56/pic.png")
        #expect(cands[1] == "https://i.pinimg.com/736x/12/34/56/pic.png")
        #expect(cands.last == url.absoluteString)
    }

    @Test("Behance project_modules and projects upgrade order")
    func behanceUpgrader() {
        let url = URL(string: "https://mir-s3-cdn-cf.behance.net/project_modules/max_1200/abc123.jpg")!
        let cands = ImageURLUpgrader.candidates(for: url).map(\.absoluteString)
        #expect(cands == [
            "https://mir-s3-cdn-cf.behance.net/project_modules/source/abc123.jpg",
            "https://mir-s3-cdn-cf.behance.net/project_modules/max_3840/abc123.jpg",
            "https://mir-s3-cdn-cf.behance.net/project_modules/fs/abc123.jpg",
            "https://mir-s3-cdn-cf.behance.net/project_modules/1400/abc123.jpg",
            "https://mir-s3-cdn-cf.behance.net/project_modules/max_1200/abc123.jpg"
        ])

        let projURL = URL(string: "https://mir-s3-cdn-cf.behance.net/projects/404/xyz999.png")!
        let projCands = ImageURLUpgrader.candidates(for: projURL).map(\.absoluteString)
        #expect(projCands == [
            "https://mir-s3-cdn-cf.behance.net/projects/max_808/xyz999.png",
            "https://mir-s3-cdn-cf.behance.net/projects/404/xyz999.png"
        ])
    }

    @Test("Dribbble strips resize and vertical query params")
    func dribbbleUpgrader() {
        let url = URL(string: "https://cdn.dribbble.com/userupload/1234/file.png?resize=400x300&vertical=center")!
        let cands = ImageURLUpgrader.candidates(for: url).map(\.absoluteString)
        #expect(cands.count == 2)
        #expect(cands[0] == "https://cdn.dribbble.com/userupload/1234/file.png")
        #expect(cands[1] == url.absoluteString)
    }

    @Test("Twitter pbs.twimg.com upgrades to name=orig and generic passes through")
    func twitterAndGenericUpgrader() {
        let tw = URL(string: "https://pbs.twimg.com/media/ABC123?format=jpg&name=small")!
        let twCands = ImageURLUpgrader.candidates(for: tw).map(\.absoluteString)
        #expect(twCands[0].contains("name=orig"))
        #expect(twCands.last == tw.absoluteString)

        let generic = URL(string: "https://example.com/photo.jpg")!
        #expect(ImageURLUpgrader.candidates(for: generic) == [generic])
    }

    // MARK: - SrcsetParser & HTMLImageExtractor

    @Test("SrcsetParser picks largest w and x descriptors and handles relative URLs")
    func srcsetParser() {
        let base = URL(string: "https://example.com/gallery/index.html")!
        let wSet = "small.jpg 320w, /img/large.jpg 1920w, medium.jpg 800w"
        #expect(SrcsetParser.best(srcset: wSet, base: base)?.absoluteString == "https://example.com/img/large.jpg")

        let xSet = "https://cdn.example.com/a.png 1x, https://cdn.example.com/a@3x.png 3x, https://cdn.example.com/a@2x.png 2x"
        #expect(SrcsetParser.best(srcset: xSet)?.absoluteString == "https://cdn.example.com/a@3x.png")
    }

    @Test("HTMLImageExtractor extracts img, srcset, alt, and enclosing link with relative URLs")
    func htmlImageExtractor() {
        let html = """
        <div class="card">
          <a href="/pin/987654/">
            <span><img src="/thumb/1.jpg" srcset="/thumb/1.jpg 236w, //i.pinimg.com/736x/a.jpg 736w" alt="Poster &amp; Art"></span>
          </a>
          <img src="plain.png" alt="Plain">
        </div>
        """
        let base = URL(string: "https://www.pinterest.com/ideas/")!
        let images = HTMLImageExtractor.images(fromHTML: html, baseURL: base)
        #expect(images.count == 2)
        #expect(images[0].url.absoluteString == "https://i.pinimg.com/736x/a.jpg")
        #expect(images[0].alt == "Poster & Art")
        #expect(images[0].linkURL?.absoluteString == "https://www.pinterest.com/pin/987654/")
        #expect(images[1].url.absoluteString == "https://www.pinterest.com/ideas/plain.png")
        #expect(images[1].linkURL == nil)
    }

    // MARK: - MediaSite

    @Test("MediaSite detects creative platforms accurately")
    func mediaSiteDetection() {
        let cases: [(String, MediaSite)] = [
            ("https://www.pinterest.com/pin/123456789/", .pinterest),
            ("https://www.pinterest.jp/pin/123456789/", .pinterest),
            ("https://www.behance.net/gallery/123/Test", .behance),
            ("https://dribbble.com/shots/123", .dribbble),
            ("https://unsplash.com/photos/abc", .unsplash),
            ("https://example.com/page", .other)
        ]
        for (raw, expectedSite) in cases {
            #expect(MediaSite.detect(URL(string: raw)!) == expectedSite)
        }
        #expect(MediaSite.behance.displayName == "Behance")
        #expect(!MediaSite.pinterest.symbolName.isEmpty)
    }

    // MARK: - EagleLibrary

    @Test("EagleLibrary parses nested folders, palettes, files, and deleted flag")
    func eagleLibraryParsing() throws {
        guard let fixtureURL = Bundle.module.url(forResource: "Sample", withExtension: "library", subdirectory: "Fixtures") else {
            Issue.record("Missing Sample.library fixture")
            return
        }
        let parsed = try EagleLibrary.parse(at: fixtureURL)
        #expect(parsed.folders.count == 1)
        #expect(parsed.folders[0].id == "FOLDER_ROOT")
        #expect(parsed.folders[0].children.count == 1)
        #expect(parsed.folders[0].children[0].name == "Swiss Typography")

        #expect(parsed.items.count == 3)
        let item1 = try #require(parsed.items.first(where: { $0.id == "ITEM001" }))
        #expect(item1.name == "Swiss Grid Poster")
        #expect(item1.star == 5)
        #expect(item1.tags == ["poster", "grid"])
        #expect(item1.dominantColors == ["#FF0080", "#102040"])
        #expect(item1.fileURL?.lastPathComponent == "Swiss Grid Poster.png")
        #expect(item1.isDeleted == false)

        let item3 = try #require(parsed.items.first(where: { $0.id == "ITEM003" }))
        #expect(item3.isDeleted == true)
    }

    // MARK: - FileNamer

    @Test("FileNamer strips unsafe chars, preserves Chinese, caps at UTF-8 byte limit")
    func fileNamerSanitization() {
        #expect(FileNamer.sanitize("海报/设计:2026\u{0000}版") == "海报设计2026版")
        #expect(FileNamer.sanitize("   ...  ") == "Untitled")
        let longChinese = String(repeating: "设计灵感", count: 30) // 360 UTF-8 bytes
        let capped = FileNamer.sanitize(longChinese, maxBytes: 120)
        #expect(capped.utf8.count <= 120)
        #expect(capped.utf8.count >= 117)
        #expect(capped.hasPrefix("设计灵感"))
    }

    // MARK: - WebDropResolver

    @Test("WebDropResolver follows exact 7-step pasteboard priority")
    func webDropResolverPriority() {
        let localFile = URL(fileURLWithPath: "/tmp/a.png")
        let imgURL = URL(string: "https://i.pinimg.com/236x/aa/bb/cc.jpg")!
        let linkURL = URL(string: "https://developer.apple.com/")!

        #expect(WebDropResolver.resolve(PasteboardSnapshot(fileURLs: [localFile], webURL: linkURL)) == [.importFiles([localFile])])

        let htmlSnap = PasteboardSnapshot(
            html: #"<a href="https://www.pinterest.com/pin/123/"><img src="https://i.pinimg.com/236x/aa/bb/cc.jpg" alt="Pin"></a>"#,
            webURL: URL(string: "https://www.pinterest.com/")
        )
        #expect(WebDropResolver.resolve(htmlSnap) == [
            .collectImage(url: imgURL, srcset: nil, alt: "Pin", linkURL: URL(string: "https://www.pinterest.com/pin/123/"))
        ])

        #expect(WebDropResolver.resolve(PasteboardSnapshot(webURL: imgURL)) == [
            .collectImage(url: imgURL, srcset: nil, alt: "", linkURL: nil)
        ])
        #expect(WebDropResolver.resolve(PasteboardSnapshot(hasFilePromises: true)) == [.receiveFilePromises])
        #expect(WebDropResolver.resolve(PasteboardSnapshot(hasRawImageData: true)) == [.importImageData])
        #expect(WebDropResolver.resolve(PasteboardSnapshot(webURL: linkURL)) == [.addLink(linkURL)])
    }
}
