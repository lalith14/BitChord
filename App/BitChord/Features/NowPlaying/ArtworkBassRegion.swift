// Ported from ACOPS1206's BitChord-iOS fork (branch claude/feat-player-backdrop-drift), adapted from LiquidTune.
import SwiftUI
import UIKit

// Which part of the cover swells on the bass beat. The growth stages and the mask drawing are
// adapted from LiquidTune (ACOPS1206/LiquidTune, App/ArtworkViews.swift); choosing the region is
// BitChord's own.
//
// The cover is shrunk to 20×20 and its pixels are sorted into twenty-four colours (twelve hues,
// each muted or vivid, so a dusty beige and a strong yellow are two; a pixel must be saturated and
// bright enough to tell a hue) and one more, black (the very dark pixels). The two with the widest
// areas are chosen, so a cover that is half shadow swells its shadow along with its widest colour;
// and a cover with a tenth or more of it black swells that black whatever the colours' areas, in
// place of the second colour.
// A cover with fewer than two (black and white, say) swells its darker parts alone, at a lower
// strength: the dark of a white cover breathes, the white does not. Of each chosen colour only its
// one long stretch is kept (the connected part that is biggest and most drawn out, so a band beats
// a blob), which the player swells in its biggest layer alone.
//
// The beat paints no colour of its own: the player draws the cover's own pixels again, over the
// backdrop that already shows them, enlarged about the region's centre, so a colour that is already
// there grows rather than a new one appearing. For each of five growth stages the region becomes a
// soft grayscale mask — white on its pixels, fading out with distance — that the enlarged copy is
// drawn through, growing from one stage to the next as the beat's strength rises and shrinking again
// as it fades.

struct ArtworkBassRegion {
    /// Where the region is in the cover, as fractions of its width and height.
    let centroid: CGPoint
    /// How much of the full swell this region gets: 1 for a colour, less for the dark fallback.
    var weight: CGFloat = 1
    /// More swell for a dark cover, whose own colours add next to no light: 1 for a bright one (a
    /// mean brightness of `brightEnough` or more), rising to `maximumGain` for a near-black one.
    var gain: CGFloat = 1
    /// The region's mask at each growth stage, smallest first. Square, whatever the cover's shape.
    let masks: [UIImage]
    /// The black part of a cover that also has a colour, swelled on its own and harder than the
    /// colours: the colour copy lifts light, and a black one grown that way hardly shows. Nil for a
    /// cover without a black part, or with nothing else.
    var dark: Part?

    static let side = 20
    /// How far past the region's own pixels (in 20×20 pixels) each stage reaches.
    static let radii: [Double] = [0, 0.425, 0.85, 1.275, 1.7]
    /// Hues of fewer pixels than this are noise at the cover's edge, not regions. Two: hardly any
    /// cover is one colour through and through, and a streak of red on a black one is the second.
    static let minimumPixels = 2

    /// The region of `image`, or nil when it has no pixels to group.
    static func make(from image: UIImage) -> ArtworkBassRegion? {
        guard let fine = rgba(of: image, side: side * fineFactor),
              let analysis = analyse(rgba: coarsen(fine: fine, side: side), side: side) else { return nil }
        // One part of each chosen colour only: its long stretch, not every patch of it. Both parts
        // are then one region, marked 0.
        var keys = [Int](repeating: -1, count: analysis.keys.count)
        var darkKeys = [Int](repeating: -1, count: analysis.keys.count)
        // A cover that is mostly black does not grow its black: that is the screen going dark with
        // each beat. Its colours swell if it has any, and it does not pulse if it has none.
        let groups = analysis.blackShare >= maximumBlackShare ? analysis.groups.filter { $0 != darkKey } : analysis.groups
        guard !groups.isEmpty else { return nil }
        for group in groups {
            let part = dominantPart(keys: analysis.keys, matching: group, side: side)
            // The black part of a cover that has a colour as well swells on its own (see `dark`);
            // a cover with nothing but black swells it as the one region.
            for (index, key) in part.enumerated() where key >= 0 {
                if group == darkKey, groups.count > 1 {
                    darkKeys[index] = 0
                } else {
                    keys[index] = 0
                }
            }
        }
        let colour = Self.part(of: keys), dark = Self.part(of: darkKeys)
        guard let main = colour ?? dark else { return nil }
        return ArtworkBassRegion(centroid: main.centroid, weight: analysis.weight,
                                 gain: gain(for: fine, side: side * fineFactor), masks: main.masks,
                                 dark: colour == nil ? nil : dark)
    }

    /// A chosen part of the cover: where it is and its masks at each growth stage.
    struct Part {
        let centroid: CGPoint
        let masks: [UIImage]
        /// The part's share of the cover's cells, 0…1.
        let share: CGFloat
    }

    /// The part marked 0 in `keys`, or nil when nothing is.
    private static func part(of keys: [Int]) -> Part? {
        guard keys.contains(0) else { return nil }
        let distances = distances(keys: keys, matching: 0, side: side)
        let masks = radii.compactMap { maskImage(bytes: maskBytes(distances: distances, radius: $0), side: side) }
        guard masks.count == radii.count else { return nil }
        let share = CGFloat(keys.filter { $0 == 0 }.count) / CGFloat(max(keys.count, 1))
        return Part(centroid: centroid(keys: keys, matching: 0, side: side), masks: masks, share: share)
    }

    static let brightEnough = 0.35
    static let maximumGain: CGFloat = 2.2

    /// How much stronger the swell is for a cover this dark (see `ArtworkBassRegion.gain`).
    static func gain(for pixels: [UInt8], side: Int) -> CGFloat {
        var total = 0.0, seen = 0.0
        for pixel in 0..<(side * side) where pixel * 4 + 3 < pixels.count && pixels[pixel * 4 + 3] >= 192 {
            let alpha = Int(pixels[pixel * 4 + 3])
            let red = min(255, Int(pixels[pixel * 4]) * 255 / alpha)
            let green = min(255, Int(pixels[pixel * 4 + 1]) * 255 / alpha)
            let blue = min(255, Int(pixels[pixel * 4 + 2]) * 255 / alpha)
            total += Double(max(red, green, blue)) / 255
            seen += 1
        }
        guard seen > 0 else { return 1 }
        return min(maximumGain, max(1, CGFloat(brightEnough / max(total / seen, 0.05))))
    }

    // MARK: Pixels

    /// What `analyse` found: each pixel's group (-1 for one that is not in the region), the chosen
    /// groups (two, or fewer when the cover has so few), the widest one's pixel count and summed
    /// channels (0…255 each), and the share of the full swell the region gets.
    struct Analysis: Equatable {
        var keys: [Int]
        var groups: [Int]
        var count: Int
        var red: Int
        var green: Int
        var blue: Int
        /// 1 for colours, `extremesWeight` for the dark and light parts of a cover without two.
        var weight: CGFloat = 1
        /// The share of the cover's cells that are black, chosen or not, 0…1.
        var blackShare: Double = 0
        /// The widest chosen group.
        var key: Int { groups[0] }
    }

    /// Premultiplied RGBA of `image` drawn into a `side`×`side` square.
    private static func rgba(of image: UIImage, side: Int) -> [UInt8]? {
        guard let source = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Hue (0…1), saturation and brightness (0…1) of an sRGB colour.
    static func hsb(red: Int, green: Int, blue: Int) -> (hue: Double, saturation: Double, brightness: Double) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let high = max(r, g, b), low = min(r, g, b)
        let delta = high - low
        guard delta > 0, high > 0 else { return (0, 0, high) }
        var hue: Double
        if high == r {
            hue = (g - b) / delta
        } else if high == g {
            hue = 2 + (b - r) / delta
        } else {
            hue = 4 + (r - g) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, delta / high, high)
    }

    /// A pixel is colour, for choosing, when it is saturated enough to tell its hue and bright
    /// enough to be seen.
    static let minimumSaturation = 0.20
    static let minimumBrightness = 0.15
    /// From this saturation up a colour is vivid, below it muted: another colour of the same hue.
    static let vividSaturation = 0.5
    /// Colours: twelve hues, muted (0…11) and vivid (12…23).
    static let colourCount = 24
    /// Black (group 24): a pixel darker than this, whatever its hue, competes with the colours by area.
    static let blackBrightness = 0.15

    /// Which colour a pixel is: 0…23 for a hue, `darkKey` for black, nil for a grey or a pale one.
    static func group(red: Int, green: Int, blue: Int) -> Int? {
        let value = hsb(red: red, green: green, blue: blue)
        if value.brightness < blackBrightness { return darkKey }
        guard value.saturation >= minimumSaturation, value.brightness >= minimumBrightness else { return nil }
        // Centred on zero, so the reds either side of the wrap are one hue.
        return Int(value.hue * 12 + 0.5) % 12 + (value.saturation >= vividSaturation ? 12 : 0)
    }

    /// The cover is looked at four times finer than it is grouped, and each cell of the 20×20 takes
    /// the colour a few of its fine pixels agree on. Plain averaging lost a thin streak of red on a
    /// black cover into the black around it; this keeps it as a cell of red.
    static let fineFactor = 4
    /// Fine pixels of one colour (of 16 to a cell) that make a cell that colour, even among black.
    static let cellVotes = 3

    /// `fine` (RGBA, `side * fineFactor` square) reduced to `side` square by the vote above: a cell
    /// is the colour with at least `cellVotes` of its pixels (the most of them), else black where
    /// half are black, else the plain average of its pixels. Mostly see-through cells stay clear.
    static func coarsen(fine: [UInt8], side: Int) -> [UInt8] {
        let factor = fineFactor, wide = side * factor
        var out = [UInt8](repeating: 0, count: side * side * 4)
        guard fine.count >= wide * wide * 4 else { return out }
        for cy in 0..<side {
            for cx in 0..<side {
                var counts = [Int](repeating: 0, count: colourCount + 1)
                var sums = [[Int]](repeating: [0, 0, 0], count: colourCount + 1)
                var total = [0, 0, 0]
                var opaque = 0
                for j in 0..<factor {
                    for i in 0..<factor {
                        let offset = ((cy * factor + j) * wide + cx * factor + i) * 4
                        let alpha = Int(fine[offset + 3])
                        guard alpha >= 192 else { continue }
                        let channels = [min(255, Int(fine[offset]) * 255 / alpha),
                                        min(255, Int(fine[offset + 1]) * 255 / alpha),
                                        min(255, Int(fine[offset + 2]) * 255 / alpha)]
                        opaque += 1
                        for k in 0..<3 { total[k] += channels[k] }
                        if let colour = group(red: channels[0], green: channels[1], blue: channels[2]) {
                            counts[colour] += 1
                            for k in 0..<3 { sums[colour][k] += channels[k] }
                        }
                    }
                }
                guard opaque * 2 >= factor * factor else { continue }
                var pick: Int?
                var most = cellVotes - 1
                for colour in 0..<colourCount where counts[colour] > most {
                    most = counts[colour]
                    pick = colour
                }
                if pick == nil, counts[darkKey] * 2 >= factor * factor { pick = darkKey }
                let (members, channels) = pick.map { (counts[$0], sums[$0]) } ?? (opaque, total)
                let offset = (cy * side + cx) * 4
                for k in 0..<3 { out[offset + k] = UInt8(channels[k] / max(members, 1)) }
                out[offset + 3] = 255
            }
        }
        return out
    }

    /// Sorts the pixels into colours and picks the region (see the header). Nil when there is
    /// nothing to look at.
    static func analyse(rgba pixels: [UInt8], side: Int) -> Analysis? {
        guard pixels.count >= side * side * 4 else { return nil }
        struct Colour { var count = 0, red = 0, green = 0, blue = 0 }
        var colours = [Colour](repeating: Colour(), count: colourCount + 1)
        var groups = [Int](repeating: -1, count: side * side)
        var opaque = 0
        for pixel in 0..<(side * side) {
            let offset = pixel * 4
            let alpha = Int(pixels[offset + 3])
            guard alpha >= 192 else { continue }
            opaque += 1
            let red = min(255, Int(pixels[offset]) * 255 / alpha)
            let green = min(255, Int(pixels[offset + 1]) * 255 / alpha)
            let blue = min(255, Int(pixels[offset + 2]) * 255 / alpha)
            guard let colour = group(red: red, green: green, blue: blue) else { continue }
            groups[pixel] = colour
            colours[colour].count += 1
            colours[colour].red += red
            colours[colour].green += green
            colours[colour].blue += blue
        }
        guard opaque > 0 else { return nil }

        // The two widest colours (black among them), whatever their shares. A cover with fewer than
        // two swells its dark parts alone.
        let ranked = colours.enumerated()
            .filter { $0.element.count >= ($0.offset == darkKey ? minimumExtremePixels : minimumPixels) }
            .sorted { $0.element.count > $1.element.count }
        let blackShare = Double(colours[darkKey].count) / Double(opaque)
        guard ranked.count >= 2 else {
            var fallback = extremes(rgba: pixels, side: side)
            fallback?.blackShare = blackShare
            return fallback
        }
        var chosen = [ranked[0].offset, ranked[1].offset]
        // A cover with a real black part (a skyline, a night sky) swells it even when two colours
        // are wider: black takes the second place, so the dark part of the cover grows with the
        // beat instead of only the lit colours around it.
        if !chosen.contains(darkKey), colours[darkKey].count * guaranteedBlackShare >= opaque,
           colours[darkKey].count >= minimumExtremePixels {
            chosen[1] = darkKey
        }
        let keys = groups.map { chosen.contains($0) ? $0 : -1 }
        let widest = ranked[0]
        return Analysis(keys: keys, groups: chosen, count: widest.element.count,
                        red: widest.element.red, green: widest.element.green, blue: widest.element.blue,
                        blackShare: blackShare)
    }

    /// Black with at least one in this many of the cover's pixels always swells, even when two
    /// colours are wider (one in ten: 40 of the 400).
    static let guaranteedBlackShare = 10

    /// A cover with this share of black or more has its black left alone (see `make`).
    static let maximumBlackShare = 0.5

    /// The group number of black, and of the dark fallback region (the colours are 0…23).
    static let darkKey = 24
    /// The fallback swells at this share of a colour's strength.
    static let extremesWeight: CGFloat = 0.7
    /// A black or dark part must have at least this many pixels.
    static let minimumExtremePixels = 8
    /// And the cover must have at least this spread of brightness, or it is flat and has no dark part.
    static let minimumContrast = 0.15

    /// For a cover with fewer than two colours: its darkest pixels (the darkest third, no brighter
    /// than a mid grey), alone, so the dark of a white cover swells and the white does not. Nil when
    /// the cover is flat or has too few of them.
    static func extremes(rgba pixels: [UInt8], side: Int) -> Analysis? {
        var brightness = [Double?](repeating: nil, count: side * side)
        for pixel in 0..<(side * side) {
            let offset = pixel * 4
            let alpha = Int(pixels[offset + 3])
            guard alpha >= 192 else { continue }
            let red = min(255, Int(pixels[offset]) * 255 / alpha)
            let green = min(255, Int(pixels[offset + 1]) * 255 / alpha)
            let blue = min(255, Int(pixels[offset + 2]) * 255 / alpha)
            brightness[pixel] = hsb(red: red, green: green, blue: blue).brightness
        }
        let seen = brightness.compactMap { $0 }.sorted()
        guard let lowest = seen.first, let highest = seen.last, highest - lowest >= minimumContrast else { return nil }
        let limit = min(0.5, seen[seen.count * 3 / 10] + 0.04)
        var keys = [Int](repeating: -1, count: side * side)
        var count = 0
        for pixel in 0..<(side * side) {
            guard let value = brightness[pixel], value <= limit else { continue }
            keys[pixel] = darkKey
            count += 1
        }
        guard count >= minimumExtremePixels else { return nil }
        return Analysis(keys: keys, groups: [darkKey], count: count, red: 0, green: 0, blue: 0, weight: extremesWeight)
    }

    /// Where the region sits in the cover, as fractions (0…1) of its width and height: the mean of
    /// its pixels' centres. The beat swells the cover's own colours about this point.
    static func centroid(keys: [Int], matching key: Int, side: Int) -> CGPoint {
        let matches = keys.indices.filter { keys[$0] == key }
        guard !matches.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        let x = matches.reduce(0.0) { $0 + Double($1 % side) + 0.5 }
        let y = matches.reduce(0.0) { $0 + Double($1 / side) + 0.5 }
        let count = Double(matches.count) * Double(side)
        return CGPoint(x: x / count, y: y / count)
    }

    /// `keys` with only one connected part of group `key` kept: the one that is both big and long,
    /// size times how stretched it is (the ratio of its spread along its long axis to across it,
    /// from 1 for a round patch to 4 for a streak), so a band across the cover beats a blob of the
    /// same size. The rest is set to -1.
    static func dominantPart(keys: [Int], matching key: Int, side: Int) -> [Int] {
        var seen = [Bool](repeating: false, count: keys.count)
        var best: (pixels: [Int], score: Double)?
        for start in keys.indices where keys[start] == key && !seen[start] {
            var part: [Int] = []
            var stack = [start]
            seen[start] = true
            while let index = stack.popLast() {
                part.append(index)
                let x = index % side, y = index / side
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < side, ny >= 0, ny < side else { continue }
                    let next = ny * side + nx
                    if keys[next] == key, !seen[next] { seen[next] = true; stack.append(next) }
                }
            }
            let score = Double(part.count) * stretch(of: part, side: side)
            if score > (best?.score ?? 0) { best = (part, score) }
        }
        guard let best else { return keys }
        var kept = [Int](repeating: -1, count: keys.count)
        for index in best.pixels { kept[index] = key }
        return kept
    }

    /// How stretched a set of pixels is: 1 (round) to 4 (a streak).
    static func stretch(of pixels: [Int], side: Int) -> Double {
        let n = Double(pixels.count)
        guard n > 1 else { return 1 }
        let xs = pixels.map { Double($0 % side) }, ys = pixels.map { Double($0 / side) }
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        // A pixel is a unit square: 1/12 of spread of its own, so a single row is not infinitely thin.
        let vxx = zip(xs, xs).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mx) } / n + 1.0 / 12
        let vyy = zip(ys, ys).reduce(0) { $0 + ($1.0 - my) * ($1.1 - my) } / n + 1.0 / 12
        let vxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / n
        let mean = (vxx + vyy) / 2
        let spread = ((vxx - vyy) * (vxx - vyy) / 4 + vxy * vxy).squareRoot()
        let ratio = ((mean + spread) / max(mean - spread, 1e-9)).squareRoot()
        return min(max(ratio, 1), 4)
    }

    /// Each pixel's distance, in pixels, to the nearest pixel of group `key`.
    static func distances(keys: [Int], matching key: Int, side: Int) -> [Double] {
        let matches = keys.indices.filter { keys[$0] == key }
        guard !matches.isEmpty else { return [Double](repeating: .infinity, count: keys.count) }
        return keys.indices.map { index in
            let x = index % side
            let y = index / side
            var nearest = Int.max
            for match in matches {
                let dx = x - match % side
                let dy = y - match / side
                nearest = min(nearest, dx * dx + dy * dy)
            }
            return Double(nearest).squareRoot()
        }
    }

    /// The mask at one growth stage: 255 on the region, falling to 0 over a pixel beyond `radius`.
    static func maskBytes(distances: [Double], radius: Double) -> [UInt8] {
        distances.map { UInt8(min(1, max(0, radius + 0.85 - $0)) * 255) }
    }

    private static func maskImage(bytes: [UInt8], side: Int) -> UIImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// When a bass beat is worth drawing, and how it swells and fades.
enum ArtworkBassPulse {
    /// A beat older than this has already gone by; drawing it late would look like lag.
    static let freshMilliseconds: UInt64 = 150
    /// How often the player asks whether a beat has come.
    static let pollInterval = Duration.milliseconds(28)
    static let riseSeconds = 0.18
    static let fallSeconds = 1.12
    /// How much brighter the enlarged copy is than the layers under it at the most gain
    /// (the layers themselves are drawn at -0.12): near-black covers need the copy lit to show at all.
    static let darkCoverBrightness = 0.08
    static let layerBrightness = -0.12

    /// The copy's brightness for a `gain` of 1 (a bright cover: as the layers) up to the cap.
    static func brightness(gain: CGFloat) -> Double {
        let share = Double(min(1, max(0, (gain - 1) / (ArtworkBassRegion.maximumGain - 1))))
        return layerBrightness + (darkCoverBrightness - layerBrightness) * share
    }

    /// The enlarged copy's opacity at full swell, over the backdrop's own 0.34.
    static let peakOpacity = 0.42
    /// How much bigger the region's colours grow at full swell (1 + this).
    static let growth: CGFloat = 0.24
    /// The black part's own swell: grown further than the colours, drawn darker and more opaque
    /// (a black patch that grows must read as black growing), with no spread beyond its own area.
    static let darkGrowth: CGFloat = 0.4
    static let darkBrightness = -0.3
    /// At most this opaque, for a black part that is a sliver of the cover.
    static let darkOpacity = 0.5
    /// The least the black swell keeps, however much of the cover is black.
    static let darkOpacityFloor = 0.1

    /// The black swell's opacity for a black part covering `share` of the cover. The wider the
    /// black, the more of the screen one beat would darken, and a cover that is mostly black had
    /// the whole backdrop dip with every beat: the swell fades out as the black takes over.
    static func darkOpacity(share: CGFloat) -> Double {
        let open = 1 - Double(min(max(share, 0), 1))
        return max(darkOpacityFloor * open, darkOpacity * open * open)
    }

    /// How much of the swell reaches parts of the backdrop away from the region (0…1).
    static let spreadFloor = 0.5

    /// Whether `event` is a beat not yet drawn (`drawn` is the one that was) and still fresh.
    static func isNew(_ event: UInt64, after drawn: UInt64, nowMs: UInt64) -> Bool {
        event != 0 && event != drawn && nowMs - min(nowMs, event >> 8) <= freshMilliseconds
    }

    /// The beat's strength, 0…1.
    static func strength(of event: UInt64) -> CGFloat {
        CGFloat(event & 0xff) / 255
    }

    /// How far the swell rises: a beat at the detector's floor (strength 82, 0.32) draws next to
    /// nothing, so a faint bass note under a quiet passage is not a thump; a hard one fills the region.
    static func peak(strength: CGFloat) -> CGFloat {
        min(1, max(0, (strength - 0.3) / 0.7))
    }

    /// The two mask stages to blend at `intensity` (0…1) and how much of the second.
    static func stages(intensity: CGFloat, count: Int) -> (lower: Int, upper: Int, blend: CGFloat) {
        guard count > 1 else { return (0, 0, 0) }
        let position = min(1, max(0, intensity)) * CGFloat(count - 1)
        let lower = min(Int(position), count - 1)
        return (lower, min(lower + 1, count - 1), position - CGFloat(lower))
    }
}
