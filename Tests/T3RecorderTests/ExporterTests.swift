import AVFoundation
import RecorderCore
import XCTest
@testable import T3Recorder

final class ExporterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("exporter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var movie: URL { dir.appendingPathComponent("out/recording.mp4") }

    /// Dark, then bright from halfway on, ten frames a second.
    private func project(frames: Int = 40, compression: [String: Any] = [:]) async throws -> Project {
        let writer = try AVAssetWriter(outputURL: dir.appendingPathComponent("a.mov"), fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
                                                                           AVVideoCompressionPropertiesKey: compression])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { await Task.yield() }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &made)
            let buffer = try XCTUnwrap(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), i < frames / 2 ? 30 : 220, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        var p = Project(id: "r", createdAt: Date(timeIntervalSince1970: 0))
        p.append(Clip(id: "a", videoFile: "a.mov", audioFile: nil, duration: Double(frames) / 10, audioOffset: 0, screen: ScreenInfo(name: "Test", width: 640, height: 360)), events: [])
        return p
    }

    func testScreenshotsNeedNoRenderedVideo() async throws {
        let result = try await Exporter.run(try await project(), in: dir) { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(result.files.map(\.lastPathComponent).first, "report.txt")
        XCTAssertGreaterThanOrEqual(result.files.count, 3, "the start and the change to bright")
    }

    func testVideoIsRenderedWhenAskedForAndPicksTheSameScreenshots() async throws {
        let p = try await project()
        let without = try await Exporter.run(p, in: dir) { _ in }.files.map(\.lastPathComponent)
        let with = try await Exporter.run(p, in: dir, includeVideo: true) { _ in }.files.map(\.lastPathComponent)
        XCTAssertEqual(with, without + ["recording.mp4"])
    }

    func testAClipWithFewCompleteFramesIsRenderedInsteadOfJumpingAroundInIt() async throws {
        let p = try await project(frames: 200, compression: [AVVideoMaxKeyFrameIntervalKey: 100_000])
        let result = try await Exporter.run(p, in: dir) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(result.video, .leftOut)
        XCTAssertGreaterThanOrEqual(result.files.count, 3)
    }

    func testADamagedClipFailsInsteadOfGivingBlackScreenshots() async throws {
        let p = try await project()
        let clip = dir.appendingPathComponent("a.mov")
        var data = try Data(contentsOf: clip)
        let media = try XCTUnwrap(data.range(of: Data("mdat".utf8))), index = try XCTUnwrap(data.range(of: Data("moov".utf8)))
        XCTAssertLessThan(media.upperBound, index.lowerBound)
        data.resetBytes(in: media.upperBound + 8..<index.lowerBound - 4)
        try data.write(to: clip)
        do {
            _ = try await Exporter.run(p, in: dir) { _ in }
            XCTFail("a clip that can't be decoded was delivered")
        } catch {}
    }

    func testShapesAreStillBurnedIn() async throws {
        var p = try await project()
        p.overlays = [Overlay(clipID: "a", t: 1, shape: .rectangle, rect: NormRect(x: 0.2, y: 0.2, w: 0.5, h: 0.5))]
        let result = try await Exporter.run(p, in: dir) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(result.video, .leftOut)
    }
}
