import AppKit
import CoreImage

/// Addresses and the Pix key the Support window offers. Opening one goes to the browser; this file never requests a URL.
enum SupportOffer {
    static let sponsors = URL(string: "https://github.com/sponsors/jefkoslowski")!
    /// The Ko-fi page created for one-off gifts. The window opens this exact address.
    static let kofi = URL(string: "https://ko-fi.com/jefkoslowski")!
    /// Random Pix key (EVP). It is a public receiving key, so it lives in the app rather than a secret store.
    static let pixKey = "fef93b35-3484-42a4-ad4a-1e6c669568b6"
    /// EMV merchant name: ASCII, 25 characters at most. The bank shows it before the payer confirms.
    static let pixName = "JEFERSON KOSLOWSKI"
    /// EMV merchant city: ASCII, 15 characters at most. Sao Paulo is the city the Pix account is used from.
    static let pixCity = "SAO PAULO"
    /// Replaced by a proof so a click is recorded and the browser stays closed. The app and the proof both call it on the main thread, before any other use.
    nonisolated(unsafe) static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    static func content(region: String) -> SupportContent {
        SupportContent(
            sponsors: sponsors,
            kofi: kofi,
            pix: SupportPix.shows(region: region, key: pixKey)
                ? PixOffer(key: pixKey, name: pixName, city: pixCity)
                : nil
        )
    }
}

struct SupportContent: Equatable {
    var sponsors: URL
    var kofi: URL
    var pix: PixOffer?
}

struct PixOffer: Equatable {
    var key: String
    var name: String
    var city: String
    var payload: String { PixCode.payload(key: key, name: name, city: city) }
}

/// Pix is offered only on a Mac whose region is Brazil, and only once a key is set. The words stay English either way.
enum SupportPix {
    static func shows(region: String, key: String) -> Bool {
        region == "BR" && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A static Pix BR Code (EMV merchant-presented) and the QR drawn from it on this Mac.
enum PixCode {
    /// No amount field: the bank app asks the payer. Field 01 is 11, which marks the code static.
    /// The CRC covers every byte before it, including the "6304" that introduces the CRC (EMVCo).
    static func payload(key: String, name: String, city: String) -> String {
        let account = field("00", "br.gov.bcb.pix") + field("01", key)
        let body = field("00", "01")
            + field("01", "11")
            + field("26", account)
            + field("52", "0000")
            + field("53", "986")
            + field("58", "BR")
            + field("59", name)
            + field("60", city)
            + field("62", field("05", "***"))
            + "6304"
        return body + String(format: "%04X", crc16(Array(body.utf8)))
    }

    /// The largest QR that fits in `points` with every module the same whole number of pixels at `scale`, so it may be a little
    /// smaller than `points`. A fractional module would be drawn 3 pixels wide in one place and 4 in the next.
    static func image(payload: String, points: CGFloat, scale: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let pixelScale = max(scale, 1)
        let factor = max(1, floor(points * pixelScale / extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent.integral) else { return nil }
        let side = extent.width * factor / pixelScale
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }

    private static func field(_ id: String, _ value: String) -> String {
        String(format: "%@%02d%@", id, value.utf8.count, value)
    }

    /// CRC-16/CCITT-FALSE: polynomial 0x1021, initial 0xFFFF, no reflection. The value Pix and EMVCo require.
    private static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in bytes {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                if crc & 0x8000 != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc = crc << 1
                }
            }
        }
        return crc
    }
}

/// Fourteen days after the first launch, one notice, then never again.
enum SupportReminderClock {
    static let wait: TimeInterval = 14 * 24 * 60 * 60

    static func due(firstUsed: Date, now: Date, shown: Bool) -> Bool {
        !shown && now.timeIntervalSince(firstUsed) >= wait
    }
}

struct SupportReminderRecord: Codable, Equatable {
    var firstUsed: Date
    var shown: Bool
}

/// Kept beside config.toml, not in it: Reset and Import must not bring the notice back, and Delete all data removes this file with the rest.
enum SupportReminderStore {
    static let fileName = "support-reminder.json"

    static func url(in dir: String) -> URL {
        URL(fileURLWithPath: dir).appendingPathComponent(fileName)
    }

    /// A missing or unreadable file starts the fourteen days now. Showing at once on a damaged file would nag on every launch.
    static func load(dir: String, now: Date) -> SupportReminderRecord {
        let url = url(in: dir)
        if let data = try? Data(contentsOf: url),
           let rec = try? decoder.decode(SupportReminderRecord.self, from: data) {
            return rec
        }
        let rec = SupportReminderRecord(firstUsed: now, shown: false)
        _ = save(rec, dir: dir)
        return rec
    }

    @discardableResult
    static func save(_ rec: SupportReminderRecord, dir: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try encoder.encode(rec).write(to: url(in: dir), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Where the reminder sits: under the menu bar, beside the status item when its frame is known, and never over `avoid`.
enum SupportPlacement {
    static func frame(size: NSSize, screen: NSRect, menuBar: CGFloat, anchor: NSRect?, avoid: NSRect?) -> NSRect {
        let margin: CGFloat = 12
        let top = screen.maxY - menuBar - margin - size.height
        let trailing = (anchor?.maxX ?? screen.maxX) - margin
        var rect = NSRect(x: trailing - size.width, y: top, width: size.width, height: size.height)
        rect.origin.x = min(max(rect.minX, screen.minX + margin), screen.maxX - margin - size.width)
        guard let avoid, rect.intersects(avoid) else { return rect }
        let left = NSRect(x: screen.minX + margin, y: top, width: size.width, height: size.height)
        if !left.intersects(avoid) { return left }
        let below = NSRect(x: rect.minX, y: avoid.minY - margin - size.height, width: size.width, height: size.height)
        if below.minY >= screen.minY + margin && !below.intersects(avoid) { return below }
        return rect
    }
}
