import XCTest
@testable import AudioCache

/// A damaged or unusual WebM must be refused, or read as far as it goes: never stop the app.
final class DamagedWebMTests: XCTestCase {
    private func element(_ id: [UInt8], _ payload: [UInt8], claiming size: Int? = nil) -> [UInt8] {
        let size = size ?? payload.count
        return id + [0x10 | UInt8(size >> 24 & 0x0F), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)] + payload
    }
    private let cluster: [UInt8] = [0x1F, 0x43, 0xB6, 0x75]
    private let simpleBlock: [UInt8] = [0xA3]
    /// A 20 ms Opus packet's first byte, and some audio.
    private let packet: [UInt8] = [0x78, 1, 2, 3]

    private func frames(_ bytes: [UInt8]) throws -> [WebMParser.OpusFrame] {
        try WebMParser.parseClusterFrames(Data(bytes), opusTrackNumber: 1, timestampScaleNs: 1_000_000)
    }

    /// EBML lacing (flags 0x06) with a count of zero more frames: one frame, and no sizes before it.
    func testALacedBlockOfOneFrameIsThatFrame() throws {
        let block = element(simpleBlock, [0x81, 0, 0, 0x06, 0x00] + packet)
        XCTAssertEqual(try frames(element(cluster, block)).map(\.data), [Data(packet)])
    }

    /// A child whose header is cut off by the end of its parent.
    func testAChildThatStartsPastItsParentsEndIsSkipped() throws {
        let group = element([0xA0], [0xA1, 0x10, 0, 0], claiming: 4)
        XCTAssertNoThrow(try frames(element(cluster, group + element(simpleBlock, [0x81, 0, 0, 0] + packet))))
    }

    func testAnAbsurdBlockDurationIsClamped() throws {
        let block = element([0xA1], [0x81, 0, 0, 0] + packet)
        let duration = element([0x9B], [UInt8](repeating: 0xFF, count: 8))
        XCTAssertEqual(try frames(element(cluster, element([0xA0], block + duration))).map(\.sampleCount), [.max])
    }

    /// Every kind of damage a file can pick up, reproducibly: bytes changed, and the end cut off.
    func testMutatedFilesNeverTrap() async {
        let head: [UInt8] = Array("OpusHead".utf8) + [1, 2, 0x38, 1, 0x80, 0xBB, 0, 0, 0, 0, 0]
        let track = element([0xAE], element([0xD7], [1]) + element([0x86], Array("A_OPUS".utf8)) + element([0x63, 0xA2], head)
            + element([0x56, 0xAA], [0x63, 0x2E, 0xA0]) + element([0xE1], element([0x9F], [2])))
        let info = element([0x15, 0x49, 0xA9, 0x66], element([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40]) + element([0x44, 0x89], [0x46, 0x1C, 0x40, 0]))
        let seek = element([0x11, 0x4D, 0x9B, 0x74], element([0x4D, 0xBB], element([0x53, 0xAB], [0x1C, 0x53, 0xBB, 0x6B]) + element([0x53, 0xAC], [0, 0x80])))
        let cues = element([0x1C, 0x53, 0xBB, 0x6B], element([0xBB], element([0xB3], [0]) + element([0xB7], element([0xF7], [1]) + element([0xF1], [0, 0xC0]))))
        let blocks = [0x00, 0x02, 0x04, 0x06].flatMap { flags -> [UInt8] in
            element(simpleBlock, [0x81, 0, 0, UInt8(flags)] + (flags == 0 ? [] : [0x01, 0x84]) + packet + packet)
        }
        let sound = element(cluster, element([0xE7], [0]) + blocks + element([0xA0], element([0xA1], [0x81, 0, 0, 0] + packet) + element([0x9B], [20])))
        let file = element([0x1A, 0x45, 0xDF, 0xA3], []) + element([0x18, 0x53, 0x80, 0x67], seek + info + element([0x16, 0x54, 0xAE, 0x6B], track) + cues + sound)
        var seed: UInt64 = 42
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % bound
        }
        for _ in 0..<20_000 {
            var bytes = file
            for _ in 0..<(1 + random(5)) { bytes[random(bytes.count)] = [0, 1, 0x7F, 0x80, 0xFF, UInt8(random(256))][random(6)] }
            if random(3) == 0 { bytes = Array(bytes.prefix(random(bytes.count) + 1)) }
            let data = Data(bytes)
            if let metadata = try? await WebMParser.parseMetadata(opening: data, totalLength: Int64(data.count), readRange: { range in
                guard range.lowerBound >= 0, range.upperBound <= Int64(data.count) else { throw CocoaError(.fileReadUnknown) }
                return data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
            }) {
                _ = try? OpusFMP4Muxer.buildPlan(metadata: metadata, totalWebMLength: Int64(data.count))
            }
            let mutated = sound.enumerated().map { random(12) == 0 ? UInt8(random(256)) : $0.element }
            _ = try? WebMParser.parseClusterFrames(Data(cluster + mutated.dropFirst(4)), opusTrackNumber: 1, timestampScaleNs: 1_000_000)
        }
    }
}
