/// Reads a FLAC file's length off its first bytes: `fLaC`, then the STREAMINFO block every FLAC
/// begins with, which states the sample rate and the total number of samples.
enum FlacOpening {
    private static let marker: [UInt8] = [0x66, 0x4C, 0x61, 0x43]
    /// How many bytes it takes: the marker, the block's header, and STREAMINFO through its sample count.
    static let length = 26

    /// Whether `head`, the bytes so far, can still be a FLAC's.
    static func couldBe(_ head: [UInt8]) -> Bool {
        zip(head, marker).allSatisfy { $0 == $1 }
    }

    /// Whole seconds, or nil when `head` isn't a FLAC's opening or the file doesn't state its length.
    static func seconds(_ head: [UInt8]) -> Int? {
        // Block type 0 is STREAMINFO; the top bit only says whether it is the last block.
        guard head.count >= length, couldBe(head), head[4] & 0x7F == 0 else { return nil }
        // Ten bytes of block and frame sizes, then 20 bits of sample rate, 3 of channels, 5 of depth,
        // and 36 of samples.
        let packed: UInt64 = head[18..<26].reduce(0) { value, byte in value << 8 | UInt64(byte) }
        let rate: UInt64 = packed >> 44
        let samples: UInt64 = packed & 0xF_FFFF_FFFF
        guard rate > 0, samples > 0 else { return nil }
        return Int((Double(samples) / Double(rate)).rounded())
    }
}
