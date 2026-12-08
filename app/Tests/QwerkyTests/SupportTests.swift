import AppKit
import CoreImage
import XCTest
@testable import Qwerky

/// Intent: Support Qwerky offers GitHub Sponsors and the Ko-fi page the captain created, a static Pix BR Code only for a Brazil region, and one reminder after 14 days.
/// The Pix payload and its CRC were worked out from the EMV field rules and CRC-16/CCITT-FALSE, not from PixCode.
final class SupportTests: XCTestCase {
    /// Worked out independently: static code, no amount, key fef93b35-3484-42a4-ad4a-1e6c669568b6, name JEFERSON KOSLOWSKI, city SAO PAULO, CRC 4724.
    private let payload = "00020101021126580014br.gov.bcb.pix0136fef93b35-3484-42a4-ad4a-1e6c669568b65204000053039865802BR5918JEFERSON KOSLOWSKI6009SAO PAULO62070503***63044724"

    func testKoFiAndSponsorsUseTheGivenAddresses() {
        XCTAssertEqual(SupportOffer.kofi.absoluteString, "https://ko-fi.com/jefkoslowski")
        XCTAssertEqual(SupportOffer.sponsors.absoluteString, "https://github.com/sponsors/jefkoslowski")
    }

    func testPixSectionOnlyWhenTheRegionIsBrazilAndTheKeyIsSet() {
        XCTAssertTrue(SupportPix.shows(region: "BR", key: SupportOffer.pixKey))
        XCTAssertFalse(SupportPix.shows(region: "US", key: SupportOffer.pixKey))
        XCTAssertFalse(SupportPix.shows(region: "PT", key: SupportOffer.pixKey))
        XCTAssertFalse(SupportPix.shows(region: "BR", key: ""))
        XCTAssertFalse(SupportPix.shows(region: "BR", key: "   "))
    }

    func testStaticPixPayloadMatchesTheWorkedOutCode() {
        XCTAssertEqual(PixCode.payload(key: SupportOffer.pixKey, name: SupportOffer.pixName, city: SupportOffer.pixCity), payload)
        XCTAssertFalse(payload.contains("540"))
        XCTAssertTrue(payload.hasPrefix("000201010211"))
        XCTAssertTrue(payload.hasSuffix("63044724"))
    }

    func testQRDecodesToThatPayload() throws {
        let image = try XCTUnwrap(PixCode.image(payload: payload, points: 180, scale: 2))
        let decoded = try XCTUnwrap(decode(image))
        XCTAssertEqual(decoded, payload)
    }

    /// Intent: the captain's pixel-perfect rule, applied to the design's 150-point QR. This payload makes a version 7 code,
    /// 45 modules, and CoreImage adds a one-module margin: 47. Whole pixels give 3 per module at 1x (141 pixels) and
    /// 6 at 2x (282 pixels), both 141 points. 150 pixels would make some modules 3 pixels wide and others 4.
    func testQRModulesAreWholePixels() throws {
        for (scale, pixels) in [(1.0, 141), (2.0, 282)] {
            let image = try XCTUnwrap(PixCode.image(payload: payload, points: 150, scale: scale))
            let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep ?? NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
            XCTAssertEqual(rep.pixelsWide, pixels, "scale \(scale)")
            XCTAssertEqual(rep.pixelsHigh, pixels, "scale \(scale)")
            XCTAssertEqual(image.size, NSSize(width: 141, height: 141), "scale \(scale)")
        }
    }

    func testReminderIsDueOnceAfterFourteenDays() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let wait = SupportReminderClock.wait
        XCTAssertEqual(wait, 1_209_600)
        XCTAssertFalse(SupportReminderClock.due(firstUsed: start, now: start.addingTimeInterval(wait - 1), shown: false))
        XCTAssertTrue(SupportReminderClock.due(firstUsed: start, now: start.addingTimeInterval(wait), shown: false))
        XCTAssertFalse(SupportReminderClock.due(firstUsed: start, now: start.addingTimeInterval(wait + 86_400), shown: true))
    }

    func testReminderRecordRoundTripsAndADamagedFileStartsOver() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-support-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(SupportReminderStore.save(SupportReminderRecord(firstUsed: start, shown: true), dir: dir))
        XCTAssertEqual(SupportReminderStore.load(dir: dir, now: Date()), SupportReminderRecord(firstUsed: start, shown: true))
        try Data("nope".utf8).write(to: SupportReminderStore.url(in: dir))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = SupportReminderStore.load(dir: dir, now: now)
        XCTAssertEqual(fresh.firstUsed, now)
        XCTAssertFalse(fresh.shown)
    }

    func testNoticeSitsClearOfThePanel() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 360, height: 160)
        let panel = NSRect(x: 520, y: 300, width: 400, height: 280)
        let placed = SupportPlacement.frame(size: size, screen: screen, menuBar: 24, anchor: NSRect(x: 1280, y: 876, width: 24, height: 24), avoid: panel)
        XCTAssertFalse(placed.intersects(panel))
        XCTAssertGreaterThanOrEqual(placed.minX, screen.minX)
        XCTAssertLessThanOrEqual(placed.maxX, screen.maxX)
        XCTAssertLessThanOrEqual(placed.maxY, screen.maxY - 24)
    }

    private func decode(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cg = rep.cgImage else { return nil }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: cg)) as? [CIQRCodeFeature]
        return features?.first?.messageString
    }
}
