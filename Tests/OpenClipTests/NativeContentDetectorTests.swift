import XCTest
@testable import Core

final class NativeContentDetectorTests: XCTestCase {
    func testURLsAreCollectedThroughoutTextInOccurrenceOrder() {
        let text = "😀 Read https://example.com/docs, then www.github.com; repeat https://example.com/docs."
        XCTAssertEqual(NativeContentDetector.detect(text, type: .url).urls,
                       ["https://example.com/docs", "https://www.github.com", "https://example.com/docs"])
    }

    func testURLsBeyondFormerScanLimitAreIncluded() {
        let text = String(repeating: "words ", count: 800) + "https://example.com/end"
        XCTAssertEqual(NativeContentDetector.urls(in: text).map(\.absoluteString), ["https://example.com/end"])
    }

    func testLocalEndpointsAndOverlappingDetectors() {
        let text = "Visit localhost:3000/api and 192.168.1.1:8080/docs then https://example.com."
        XCTAssertEqual(NativeContentDetector.urls(in: text).map(\.absoluteString),
                       ["http://localhost:3000/api", "http://192.168.1.1:8080/docs", "https://example.com"])
        XCTAssertEqual(NativeContentDetector.urls(in: "localhost").map(\.absoluteString), ["http://localhost"])
    }

    func testBareDomainsPunctuationAndAllowedSchemes() {
        XCTAssertEqual(NativeContentDetector.urls(in: "Read <https://example.com/a(b)> and github.com/docs.").map(\.absoluteString),
                       ["https://example.com/a(b)", "https://github.com/docs"])
        XCTAssertTrue(NativeContentDetector.urls(in: "mailto:user@example.com ftp://example.com file:///tmp/a tel:12345").isEmpty)
    }

    func testEmailsDoNotBecomeWebURLs() {
        let cache = ContentDetectionCache(text: "Contact first@example.com and second@example.org; see https://example.com.")
        XCTAssertEqual(cache.detect([.email]).emails, ["first@example.com", "second@example.org"])
        XCTAssertTrue(cache.detect([.email]).urls.isEmpty)
        XCTAssertEqual(cache.detect([.url]).urls, ["https://example.com"])
        XCTAssertTrue(cache.detect([.url]).emails.isEmpty)
    }

    func testPhonesAndAddressesAreDetectedInProse() {
        let phones = NativeContentDetector.detect("Call +1 415-555-2671 or +1 650-555-0100 today.", type: .phone).phones
        XCTAssertEqual(phones.count, 2)
        guard phones.count == 2 else { return }
        XCTAssertTrue(phones[0].contains("415"))
        XCTAssertTrue(phones[1].contains("650"))
        let addresses = NativeContentDetector.detect("Meet at 1 Infinite Loop, Cupertino, CA 95014 tomorrow.", type: .address).addresses
        XCTAssertEqual(addresses.count, 1)
        guard addresses.count == 1 else { return }
        XCTAssertTrue(addresses[0].text.contains("Infinite Loop"))
        XCTAssertEqual(addresses[0].components["city"], "Cupertino")
    }

    func testMultipleDatesHaveStructuredNativeValues() {
        let dates = NativeContentDetector.detect("Meet on December 12, 2030 at 10am, then December 15, 2030 at 2pm.", type: .date).dates
        XCTAssertEqual(dates.count, 2)
        guard dates.count == 2 else { return }
        XCTAssertLessThan(dates[0].date, dates[1].date)
        XCTAssertTrue(dates[0].text.contains("December 12"))
    }

    func testPathsIncludeQuotedSpacesTildeAndFileURLsWithoutFilesystemProbes() {
        let text = #"Read \"/tmp/first file.txt\" then ~/second.txt and file:///tmp/third%20file.txt."#
            .replacingOccurrences(of: #"\""#, with: "\"")
        XCTAssertEqual(NativeContentDetector.paths(in: text),
                       ["/tmp/first file.txt", ("~/second.txt" as NSString).expandingTildeInPath, "/tmp/third file.txt"])
        XCTAssertEqual(NativeContentDetector.paths(in: "Error in /tmp/source.swift:12:3 and /tmp/other.swift:5"),
                       ["/tmp/source.swift", "/tmp/other.swift"])
        XCTAssertEqual(NativeContentDetector.paths(in: #"Open /tmp/escaped\ file.txt then /tmp/plain"#),
                       ["/tmp/escaped file.txt", "/tmp/plain"])
        XCTAssertTrue(NativeContentDetector.paths(in: "https://example.com/path ordinary text").isEmpty)
    }

    func testEmptyInputAndCacheReuseAcrossSelectionCopies() {
        let empty = ContentDetectionCache(text: "").detect(ContentType.allCases)
        XCTAssertTrue(ContentType.allCases.allSatisfy { !empty.hasItems($0) })
        let selection = SelectionContext(text: "Tomorrow at 10am", cursorPosition: .zero, timestamp: Date(), appPolicy: .default)
        let detected = selection.detectedContent(for: [.date])
        XCTAssertFalse(detected.dates.isEmpty)
        XCTAssertEqual(selection.with(cursorPosition: CGPoint(x: 10, y: 20)).detectedContent(for: [.date]), detected)
        XCTAssertEqual(selection.with(isEditable: true).detectedContent(for: [.date]), detected)
    }

    func testWithRichContentPreservesContentDetectionCacheAndClipboardFallback() {
        let suppliedCache = ContentDetectionCache(text: "https://example.com/from-supplied-cache")
        let selection = SelectionContext(
            text: "Tomorrow at 10am",
            cursorPosition: .zero,
            timestamp: Date(),
            appPolicy: .default,
            isClipboardFallback: true,
            contentDetection: suppliedCache
        )
        let detected = selection.detectedContent(for: [.url, .date])
        XCTAssertEqual(detected.urls, ["https://example.com/from-supplied-cache"])
        XCTAssertTrue(detected.dates.isEmpty)
        XCTAssertFalse(
            SelectionContext(
                text: "Tomorrow at 10am",
                cursorPosition: .zero,
                timestamp: Date(),
                appPolicy: .default
            ).detectedContent(for: [.url, .date]).dates.isEmpty
        )

        let enriched = selection.withRichContent(
            html: "<b>Tomorrow</b>",
            rtf: "{\\rtf1 Tomorrow}",
            flavors: []
        )
        XCTAssertEqual(enriched.detectedContent(for: [.url, .date]), detected)
        XCTAssertEqual(enriched.html, "<b>Tomorrow</b>")
        XCTAssertEqual(enriched.rtf, "{\\rtf1 Tomorrow}")
        XCTAssertTrue(enriched.isClipboardFallback)
        XCTAssertEqual(enriched.source, .clipboard)
    }

    func testOversizedInputsRespectScanBound() {
        let filler = String(repeating: "lorem ipsum dolor sit amet ", count: 4_000)
        let text = filler + " https://example.com/tail 2030-12-12 /tmp/tail.txt"
        XCTAssertGreaterThan(text.utf16.count, NativeContentDetector.maxScanUTF16Length * 2)

        XCTAssertTrue(NativeContentDetector.urls(in: text).isEmpty)
        XCTAssertTrue(NativeContentDetector.detect(text, type: .date).dates.isEmpty)
        XCTAssertTrue(NativeContentDetector.paths(in: text).isEmpty)
    }

    func testOversizedInputAtMultibyteBoundariesDoesNotSplitCharacters() {
        for boundaryCharacter in ["😀", "e\u{301}"] {
            let prefix = String(
                repeating: "a",
                count: NativeContentDetector.maxScanUTF16Length - 1
            )
            let text = prefix + boundaryCharacter + " https://example.com/tail 2030-12-12 /tmp/tail.txt"
            XCTAssertGreaterThan(text.utf16.count, NativeContentDetector.maxScanUTF16Length)

            XCTAssertTrue(NativeContentDetector.urls(in: text).isEmpty)
            XCTAssertTrue(NativeContentDetector.detect(text, type: .date).dates.isEmpty)
            XCTAssertTrue(NativeContentDetector.paths(in: text).isEmpty)

            let withLeadingURL = "https://example.com/start " + text
            XCTAssertEqual(
                NativeContentDetector.urls(in: withLeadingURL).map(\.absoluteString),
                ["https://example.com/start"]
            )
        }
    }

    func testPathsShortCircuitPlainProseAndStillMatchSlashTildeAndFileURLs() {
        XCTAssertTrue(NativeContentDetector.paths(in: "Just some plain prose without path markers.").isEmpty)
        XCTAssertEqual(
            NativeContentDetector.paths(in: "Open /tmp/alpha.txt now"),
            ["/tmp/alpha.txt"]
        )
        XCTAssertEqual(
            NativeContentDetector.paths(in: "Open ~/beta.txt now"),
            [("~/beta.txt" as NSString).expandingTildeInPath]
        )
        XCTAssertEqual(
            NativeContentDetector.paths(in: "file:///tmp/gamma%20file.txt"),
            ["/tmp/gamma file.txt"]
        )
    }

    func testTokensCrossingScanBoundaryAreDiscarded() {
        func textStraddlingBoundary(_ token: String, visiblePrefix: String) -> String {
            let fillerCount = NativeContentDetector.maxScanUTF16Length - visiblePrefix.utf16.count - 1
            return String(repeating: "a", count: fillerCount) + " " + token
        }

        let urlText = textStraddlingBoundary("https://example.com/api/v2", visiblePrefix: "https://example.com/api")
        XCTAssertTrue(NativeContentDetector.urls(in: urlText).isEmpty)

        let localURLText = textStraddlingBoundary("localhost:3000/api/v2", visiblePrefix: "localhost:3000/api")
        XCTAssertTrue(NativeContentDetector.urls(in: localURLText).isEmpty)

        let ipText = textStraddlingBoundary("192.168.1.1:8080/docs/v2", visiblePrefix: "192.168.1.1:8080/docs")
        XCTAssertTrue(NativeContentDetector.urls(in: ipText).isEmpty)

        let emailText = textStraddlingBoundary("person@example.com", visiblePrefix: "person@example.co")
        XCTAssertTrue(NativeContentDetector.detect(emailText, type: .email).emails.isEmpty)

        let dateText = textStraddlingBoundary("December 12, 2030 at 10am", visiblePrefix: "December 12, 2030")
        XCTAssertTrue(NativeContentDetector.detect(dateText, type: .date).dates.isEmpty)

        let pathText = textStraddlingBoundary("/tmp/report.old", visiblePrefix: "/tmp/report")
        XCTAssertTrue(NativeContentDetector.paths(in: pathText).isEmpty)

        let tildeText = textStraddlingBoundary("~/report.old", visiblePrefix: "~/report")
        XCTAssertTrue(NativeContentDetector.paths(in: tildeText).isEmpty)
    }

    func testTokensFullyInsideScanPrefixStillMatch() {
        let tail = String(repeating: " a", count: NativeContentDetector.maxScanUTF16Length)
        let text = "Visit https://example.com/inside and localhost:3000/api; open /tmp/inside.txt; meet December 12, 2030; email person@example.com."
            + tail
        XCTAssertEqual(NativeContentDetector.urls(in: text).map(\.absoluteString),
                       ["https://example.com/inside", "http://localhost:3000/api"])
        XCTAssertEqual(NativeContentDetector.paths(in: text), ["/tmp/inside.txt"])
        XCTAssertEqual(NativeContentDetector.detect(text, type: .date).dates.count, 1)
        XCTAssertEqual(NativeContentDetector.detect(text, type: .email).emails, ["person@example.com"])
    }

    func testPathsMarkerCheckUsesBoundedPrefix() {
        let prose = String(repeating: "plain prose ", count: 4_000)
        XCTAssertGreaterThan(prose.utf16.count, NativeContentDetector.maxScanUTF16Length)
        XCTAssertTrue(NativeContentDetector.paths(in: prose).isEmpty)
        XCTAssertTrue(NativeContentDetector.paths(in: prose + " /tmp/tail.txt").isEmpty)
        XCTAssertEqual(NativeContentDetector.paths(in: "Open /tmp/prefix.txt " + prose), ["/tmp/prefix.txt"])
    }
}
