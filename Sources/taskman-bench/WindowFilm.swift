// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import TaskManKit

/// `taskman-bench film`: times an app's launch from outside, the same way for every app (scripts/compare.sh). TaskMan's
/// own signposts (P6) say more, but no other app writes them.
///
/// It waits for the first window of `owner` that is large enough to be the main one, then takes a picture of it every
/// few milliseconds. The text of the window's middle is what fills in when the data arrives: the first picture with at
/// least half as many edges there as the window has at the end is the first with data.
@MainActor
enum WindowFilm {
    /// Seconds after the window's first appearance.
    private static let length = 3.0

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    static func run(owner: String, folder: String?) -> Never {
        // macOS 26's SDK no longer declares it, and ScreenCaptureKit is too slow to start.
        guard CGPreflightScreenCaptureAccess(),
            let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        else { fail("film: needs Screen Recording permission for this terminal") }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)

        let deadline = Date().addingTimeInterval(20)
        var found: (window: UInt32, pid: pid_t)?
        while found == nil {
            guard Date() < deadline else { fail("film: \(owner) showed no window within 20 s") }
            found = mainWindow(of: owner)
            if found == nil { usleep(2_000) }
        }
        let shown = BenchClock.now()
        guard let (window, pid) = found, let start = BenchClock.processStart(pid) else { fail("film: \(owner) exited") }

        // Pictures are kept only to save them, and only of the first second: they are large.
        var frames: [(time: UInt64, edges: Int, image: CGImage?)] = []
        while Double(BenchClock.now() - shown) / 1e9 < length {
            let time = BenchClock.now()
            // Of this window only (1 << 3), without its shadow (1 << 0), a pixel per point (1 << 4).
            if let image = createImage(.null, 1 << 3, window, 1 << 0 | 1 << 4)?.takeRetainedValue() {
                let keeps = folder != nil && Double(time - shown) / 1e9 < 1
                frames.append((time, edges(image), keeps ? image : nil))
            }
            usleep(4_000)
        }
        guard let last = frames.last?.edges, last > 0, let data = frames.firstIndex(where: { $0.edges * 2 >= last })
        else {
            fail("film: the window stayed empty")
        }
        if let folder {
            for (i, frame) in frames.enumerated() where i <= data + 2 {
                let ms = Int(Double(frame.time - start) / 1e6)
                guard let image = frame.image else { continue }
                save(image, to: "\(folder)/\(String(format: "%05d", ms))\(i == data ? "-data" : "").png")
            }
        }
        func ms(_ time: UInt64) -> Double { (Double(time - start) / 1e5).rounded() / 10 }
        print(
            "{\"pid\":\(pid),\"window\":\(ms(shown)),\"data\":\(ms(frames[data].time)),\"before\":\(ms(frames[max(0, data - 1)].time))}"
        )
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    private static func mainWindow(of owner: String) -> (window: UInt32, pid: pid_t)? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        for window in list as? [[CFString: Any]] ?? [] {
            guard window[kCGWindowOwnerName] as? String == owner, window[kCGWindowLayer] as? Int == 0,
                window[kCGWindowAlpha] as? Double ?? 0 > 0,
                let bounds = window[kCGWindowBounds] as? [String: Double],
                bounds["Width"] ?? 0 > 400, bounds["Height"] ?? 0 > 300,
                let number = window[kCGWindowNumber] as? UInt32, let pid = window[kCGWindowOwnerPID] as? pid_t
            else { continue }
            return (number, pid)
        }
        return nil
    }

    /// Neighbouring pixels that differ clearly, in the middle of the window: text and lines, not a background's shades.
    private static func edges(_ image: CGImage) -> Int {
        let width = image.width, height = image.height
        var gray = [UInt8](repeating: 0, count: width * height)
        guard
            let context = CGContext(
                data: &gray, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for y in height * 3 / 10..<height * 8 / 10 {
            for x in width * 3 / 10..<width * 9 / 10
            where abs(Int(gray[y * width + x]) - Int(gray[y * width + x + 1])) > 40 { count += 1 }
        }
        return count
    }

    private static func save(_ image: CGImage, to path: String) {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let file = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
}
