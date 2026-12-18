import XCTest
import AVFoundation
import CoreImage
@testable import Dashy

final class VideoWriterTests: XCTestCase {
    /// The segment writer must produce a playable HEVC file from CIImage frames (NV12 input, no B-frames) with the
    /// overlay compositing used by the recorder.
    func testWriterProducesPlayableFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("w-\(UUID().uuidString).mov")
        let size = CGSize(width: 1920, height: 1080)
        let w = try XCTUnwrap(VideoSegmentWriter(url: url, size: size, bitrate: 8_000_000), "writer must accept the settings")
        let ctx = CIContext()
        let overlay = OverlayRenderer()
        let bg = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6)).cropped(to: CGRect(origin: .zero, size: size))
        var written = 0
        for i in 0..<45 {
            let frame = overlay.composite(over: bg, size: size, speed: "\(40 + i % 5) km/h", time: "11/12/2026  12:00:0\(i % 10)", tag: "ROAD")
            // The adaptor pool only exists once startWriting ran; the first append starts the session.
            var tries = 0
            while tries < 200 {   // real-time input: wait until the encoder wants more
                if w.append(frame, at: CMTime(value: CMTimeValue(i), timescale: 30), context: ctx) != nil { written += 1; break }
                Thread.sleep(forTimeInterval: 0.01); tries += 1
            }
        }
        XCTAssertGreaterThan(written, 30, "frames must be accepted by the encoder")
        let done = expectation(description: "finish")
        w.finish { done.fulfill() }
        wait(for: [done], timeout: 20)
        let asset = AVURLAsset(url: url)
        let tracks = try awaitLoad(asset)
        XCTAssertEqual(tracks, 1)
        XCTAssertGreaterThan((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0, 10_000)
    }

    private func awaitLoad(_ a: AVURLAsset) throws -> Int {
        var n = -1
        let e = expectation(description: "tracks")
        Task { n = (try? await a.loadTracks(withMediaType: .video).count) ?? -1; e.fulfill() }
        wait(for: [e], timeout: 10)
        return n
    }
}
