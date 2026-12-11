import CoreGraphics
import Foundation

/// Small RGBA copy of a camera frame, upright (portrait), for quick analysis.
struct Pixels {
    let w: Int, h: Int
    var data: [UInt8]

    init?(_ image: CGImage, maxSide: Int) {
        let s = Double(maxSide) / Double(max(image.width, image.height))
        w = max(1, Int(Double(image.width) * min(1, s)))
        h = max(1, Int(Double(image.height) * min(1, s)))
        data = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = data.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return nil }
    }

    @inline(__always) func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let i = (y * w + x) * 4
        return (Double(data[i]) / 255, Double(data[i + 1]) / 255, Double(data[i + 2]) / 255)
    }
    @inline(__always) func luma(_ x: Int, _ y: Int) -> Double {
        let (r, g, b) = rgb(x, y); return 0.299 * r + 0.587 * g + 0.114 * b
    }
}

// MARK: - Pedestrian signal

enum SignalKind: String { case walk, dontWalk }

struct SignalBlob {
    var kind: SignalKind
    /// Normalized box, origin top left.
    var box: CGRect
    var score: Double
}

enum SignalDetector {
    /// Looks for small lit shapes in a dark housing: white (walk) or orange (hand).
    /// horizonY: normalized row of the horizon, when known. Signals sit above it; headlights and tail lights sit below.
    static func detect(_ p: Pixels, horizonY: Double?) -> [SignalBlob] {
        let n = p.w * p.h
        var cls = [UInt8](repeating: 0, count: n)   // 1 white, 2 orange
        var value = [Double](repeating: 0, count: n)
        for y in 0..<p.h {
            for x in 0..<p.w {
                let (r, g, b) = p.rgb(x, y)
                let mx = max(r, g, b), mn = min(r, g, b)
                let s = mx > 0 ? (mx - mn) / mx : 0
                value[y * p.w + x] = mx
                if mx > 0.62 && s > 0.35 && r == mx {
                    let hue = 60 * (g - b) / max(mx - mn, 0.001)  // red is 0, yellow 60
                    if hue >= 5 && hue <= 50 { cls[y * p.w + x] = 2 }
                } else if mx > 0.78 && s < 0.35 && b >= r - 0.08 {
                    cls[y * p.w + x] = 1
                }
            }
        }
        var seen = [Bool](repeating: false, count: n)
        var out: [SignalBlob] = []
        let maxArea = Double(n) * 0.02
        var stack: [Int] = []
        for start in 0..<n where cls[start] != 0 && !seen[start] {
            let c = cls[start]
            var area = 0, x0 = p.w, x1 = 0, y0 = p.h, y1 = 0
            stack.append(start); seen[start] = true
            while let i = stack.popLast() {
                area += 1
                let x = i % p.w, y = i / p.w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for j in [x > 0 ? i - 1 : -1, x < p.w - 1 ? i + 1 : -1, y > 0 ? i - p.w : -1, y < p.h - 1 ? i + p.w : -1]
                where j >= 0 && !seen[j] && cls[j] == c {
                    seen[j] = true; stack.append(j)
                }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            guard area >= 4, Double(area) <= maxArea else { continue }
            let aspect = Double(bw) / Double(bh)
            guard aspect > 0.3, aspect < 3, Double(area) / Double(bw * bh) > 0.15 else { continue }
            let cy = (Double(y0 + y1) / 2 + 0.5) / Double(p.h)
            if let hz = horizonY, cy > hz { continue }
            // The lit symbol must stand out from a darker housing around it.
            let ex = max(2, Int(Double(bw) * 0.35)), ey = max(2, Int(Double(bh) * 0.35))
            let sx0 = max(0, x0 - ex), sx1 = min(p.w - 1, x1 + ex), sy0 = max(0, y0 - ey), sy1 = min(p.h - 1, y1 + ey)
            var sum = 0.0, cnt = 0, orangeRing = 0, inner = 0.0
            for y in sy0...sy1 {
                for x in sx0...sx1 {
                    let i = y * p.w + x
                    if cls[i] == c && x >= x0 && x <= x1 && y >= y0 && y <= y1 { inner += value[i]; continue }
                    if x >= x0 && x <= x1 && y >= y0 && y <= y1 { continue }
                    sum += value[i]; cnt += 1
                    if cls[i] == 2 { orangeRing += 1 }
                }
            }
            guard cnt > 0 else { continue }
            let surround = sum / Double(cnt)
            let blobMean = inner / Double(area)
            var kind: SignalKind = c == 1 ? .walk : .dontWalk
            // A bright orange LED can burn out to white in the middle; the orange halo gives it away.
            if kind == .walk && Double(orangeRing) / Double(cnt) > 0.2 { kind = .dontWalk }
            let contrast = blobMean - surround
            guard contrast > 0.35, surround < (kind == .walk ? 0.5 : 0.58) else { continue }
            let box = CGRect(x: Double(x0) / Double(p.w), y: Double(y0) / Double(p.h), width: Double(bw) / Double(p.w), height: Double(bh) / Double(p.h))
            let score = contrast * min(1, Double(area) / 30)
            out.append(SignalBlob(kind: kind, box: box, score: score))
        }
        return out.sorted { $0.score > $1.score }
    }
}

// MARK: - Crosswalk stripes

struct CrosswalkResult {
    /// Center of the striped area, 0 left to 1 right.
    var centerX: Double
    /// Share of the image width with stripes.
    var coverage: Double
    /// Stripe tilt in degrees, image coordinates (y down). Negative = right side higher.
    var angle: Double?
}

enum CrosswalkDetector {
    /// Finds bands of bright stripes running left to right in the lower part of the frame.
    static func detect(_ p: Pixels, topY: Double = 0.35) -> CrosswalkResult? {
        let yStart = Int(Double(p.h) * min(max(topY, 0.05), 0.85))
        let rows = p.h - yStart
        guard rows > 20 else { return nil }
        var edgesByColumn = [[Double]](repeating: [], count: p.w)
        var striped = [Bool](repeating: false, count: p.w)
        var col = [Double](repeating: 0, count: rows)
        for x in 0..<p.w {
            for r in 0..<rows { col[r] = p.luma(x, yStart + r) }
            // Local mean over a window, then count bright runs that stand out.
            let win = max(6, rows / 8)
            var prefix = [Double](repeating: 0, count: rows + 1)
            for r in 0..<rows { prefix[r + 1] = prefix[r] + col[r] }
            var bright = [Bool](repeating: false, count: rows)
            for r in 0..<rows {
                let a = max(0, r - win), b = min(rows, r + win + 1)
                let m = (prefix[b] - prefix[a]) / Double(b - a)
                bright[r] = col[r] > m + 0.08
            }
            var r = 0
            var found: [(start: Int, len: Int)] = []
            while r < rows {
                if bright[r] {
                    let s = r
                    while r < rows && bright[r] { r += 1 }
                    let len = r - s
                    if len >= 2 && len <= rows / 3 {
                        // Painted stripes are much brighter than the asphalt just above and below.
                        let above = s >= 2 ? (col[s - 1] + col[s - 2]) / 2 : nil
                        let below = r + 1 < rows ? (col[r] + col[r + 1]) / 2 : nil
                        var mean = 0.0; for k in s..<r { mean += col[k] }; mean /= Double(len)
                        let dark = [above, below].compactMap { $0 }.max() ?? 0
                        if mean - dark > 0.2 && mean > 0.45 && dark < 0.5 { found.append((s, len)) }
                    }
                } else { r += 1 }
            }
            // Crosswalk bars and the gaps between them are similar widths.
            // Sidewalk slabs are wide with thin dark joints, so they fail this.
            var balanced = 0
            var edges: [Double] = []
            if found.count >= 2 {
                for i in 0..<(found.count - 1) {
                    let a = found[i], b = found[i + 1]
                    let gapLen = Double(b.start - (a.start + a.len))
                    let avg = Double(a.len + b.len) / 2
                    let ratio = gapLen / avg
                    if ratio > 0.45 && ratio < 2.2 && Double(max(a.len, b.len)) / Double(min(a.len, b.len)) < 2.5 {
                        balanced += 1
                        if edges.last != Double(a.start) { edges.append(Double(a.start)) }
                        edges.append(Double(b.start))
                    }
                }
            }
            if balanced >= 2 { striped[x] = true; edgesByColumn[x] = edges }
        }
        // Longest stretch of striped columns, allowing small gaps.
        var bestStart = 0, bestLen = 0, curStart = -1, gap = 0
        for x in 0...p.w {
            if x < p.w && striped[x] {
                if curStart < 0 { curStart = x }
                gap = 0
            } else if curStart >= 0 {
                gap += 1
                if gap > 3 || x == p.w {
                    let end = x - gap
                    if end - curStart + 1 > bestLen { bestLen = end - curStart + 1; bestStart = curStart }
                    curStart = -1; gap = 0
                }
            }
        }
        let coverage = Double(bestLen) / Double(p.w)
        guard coverage >= 0.15 else { return nil }
        // Tilt: chain each stripe edge from column to column, then fit a line to each chain.
        var tracks: [[(Double, Double)]] = []
        for x in bestStart..<(bestStart + bestLen) {
            for e in edgesByColumn[x] {
                var best = -1, bestD = 3.0
                for (i, t) in tracks.enumerated() {
                    let last = t[t.count - 1]
                    let dx = Double(x) - last.0
                    if dx >= 1 && dx <= 3 && abs(e - last.1) < bestD { bestD = abs(e - last.1); best = i }
                }
                if best >= 0 { tracks[best].append((Double(x), e)) } else { tracks.append([(Double(x), e)]) }
            }
        }
        var slopes: [Double] = []
        for t in tracks where t.count >= 10 {
            let n = Double(t.count)
            let mx = t.reduce(0) { $0 + $1.0 } / n, my = t.reduce(0) { $0 + $1.1 } / n
            var sxy = 0.0, sxx = 0.0
            for (x, y) in t { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx) }
            if sxx > 0 { slopes.append(sxy / sxx) }
        }
        var angle: Double?
        if slopes.count >= 2 {
            slopes.sort()
            angle = atan(slopes[slopes.count / 2]) * 180 / .pi
        }
        let center = (Double(bestStart) + Double(bestLen) / 2) / Double(p.w)
        return CrosswalkResult(centerX: center, coverage: coverage, angle: angle)
    }
}

// MARK: - Tactile warning mat (the bumpy panel at a curb ramp)

struct TactileResult {
    var centerX: Double     // 0 left, 1 right
    var share: Double       // part of the picture it covers
}

enum TactileDetector {
    static var debug: ((String) -> Void)?

    /// Looks on the ground for a reddish, bumpy panel set into plainer pavement.
    /// Sun can wash the color out, so the hue and the bumpy texture matter more than how red it is.
    static func detect(_ p: Pixels, groundTop: Double = 0.45) -> TactileResult? {
        let y0 = Int(Double(p.h) * min(max(groundTop, 0.2), 0.8))
        let n = p.w * p.h
        var mask = [Bool](repeating: false, count: n)
        for y in y0..<p.h {
            for x in 0..<p.w {
                let (r, g, b) = p.rgb(x, y)
                let mx = max(r, g, b), mn = min(r, g, b)
                let s = mx > 0 ? (mx - mn) / mx : 0
                guard s >= 0.1, s <= 0.62, mx >= 0.28, mx <= 0.92 else { continue }
                var hue = 0.0
                if r == mx { hue = 60 * (g - b) / max(mx - mn, 0.001) }
                else if g == mx { hue = 60 * (2 + (b - r) / max(mx - mn, 0.001)) }
                else { hue = 60 * (4 + (r - g) / max(mx - mn, 0.001)) }
                if hue < 0 { hue += 360 }
                if hue <= 26 || hue >= 335 || (hue >= 44 && hue <= 62 && s > 0.5) { mask[y * p.w + x] = true }
            }
        }
        // Fill the small dark dome shadows.
        var closed = mask
        for _ in 0..<2 {
            let m = closed
            for y in max(y0, 1)..<(p.h - 1) { for x in 1..<(p.w - 1) {
                let i = y * p.w + x
                if !m[i] {
                    let k = (m[i - 1] ? 1 : 0) + (m[i + 1] ? 1 : 0) + (m[i - p.w] ? 1 : 0) + (m[i + p.w] ? 1 : 0)
                    if k >= 2 { closed[i] = true }
                }
            } }
        }
        func grad(_ x: Int, _ y: Int) -> Double {
            guard x + 1 < p.w, y + 1 < p.h else { return 0 }
            let l = p.luma(x, y); return abs(l - p.luma(x + 1, y)) + abs(l - p.luma(x, y + 1))
        }
        var seen = [Bool](repeating: false, count: n)
        var best: TactileResult?
        var bestArea = 0
        var stack: [Int] = []
        for start in (y0 * p.w)..<n where closed[start] && !seen[start] {
            var area = 0, x0 = p.w, x1 = 0, ya = p.h, yb = 0
            var tex = 0.0
            stack.append(start); seen[start] = true
            while let i = stack.popLast() {
                area += 1
                let x = i % p.w, y = i / p.w
                tex += grad(x, y)
                x0 = min(x0, x); x1 = max(x1, x); ya = min(ya, y); yb = max(yb, y)
                for j in [x > 0 ? i - 1 : -1, x < p.w - 1 ? i + 1 : -1, y > y0 ? i - p.w : -1, y < p.h - 1 ? i + p.w : -1]
                where j >= 0 && !seen[j] && closed[j] { seen[j] = true; stack.append(j) }
            }
            let share = Double(area) / Double(n)
            guard share >= 0.004 else { continue }
            let bw = x1 - x0 + 1, bh = yb - ya + 1
            let aspect = Double(bw) / Double(bh)
            let fill = Double(area) / Double(bw * bh)
            // Pavement around it: little of the ring is the same reddish color.
            let ex = max(2, bw / 6), ey = max(2, bh / 3)
            var ring = 0, redRing = 0, ringTex = 0.0
            for y in max(y0, ya - ey)...min(p.h - 1, yb + ey) {
                for x in max(0, x0 - ex)...min(p.w - 1, x1 + ex) where x < x0 || x > x1 || y < ya || y > yb {
                    ring += 1; if mask[y * p.w + x] { redRing += 1 }; ringTex += grad(x, y)
                }
            }
            let inTex = tex / Double(area), outTex = ring > 0 ? ringTex / Double(ring) : 1
            let redShare = ring > 0 ? Double(redRing) / Double(ring) : 1
            debug?(String(format: "cand x %.2f y %.2f share %.3f aspect %.1f fill %.2f ringRed %.2f tex %.3f/%.3f", (Double(x0 + x1) / 2) / Double(p.w), (Double(ya + yb) / 2) / Double(p.h), share, aspect, fill, redShare, inTex, outTex))
            guard share <= 0.25, aspect >= 1.8, aspect <= 9, fill >= 0.45, redShare <= 0.35, inTex > outTex * 1.15 else { continue }
            if area > bestArea { bestArea = area; best = TactileResult(centerX: (Double(x0 + x1) / 2 + 0.5) / Double(p.w), share: share) }
        }
        return best
    }
}

// MARK: - Something covering the lens

enum LensCheck {
    /// Finds a dark, blurry patch touching the edge of the picture: usually a finger.
    /// Returns where it is ("top right", "left side"...) or nil.
    static func blocked(_ p: Pixels) -> String? {
        let gx = 12, gy = 16
        let cw = p.w / gx, ch = p.h / gy
        guard cw >= 3, ch >= 3 else { return nil }
        var dark = [Bool](repeating: false, count: gx * gy)
        var total = 0.0
        for cy in 0..<gy { for cx in 0..<gx {
            var sum = 0.0, grad = 0.0, cnt = 0
            for y in (cy * ch)..<((cy + 1) * ch - 1) { for x in (cx * cw)..<((cx + 1) * cw - 1) {
                let l = p.luma(x, y)
                sum += l; grad += abs(l - p.luma(x + 1, y)) + abs(l - p.luma(x, y + 1)); cnt += 1
            } }
            let mean = sum / Double(cnt), g = grad / Double(cnt)
            total += mean
            dark[cy * gx + cx] = mean < 0.35 && g < 0.022
        } }
        // Too dark overall (night): can't tell.
        guard total / Double(gx * gy) > 0.25 else { return nil }
        // Keep only dark cells connected to the border.
        var keep = [Bool](repeating: false, count: gx * gy)
        var stack: [Int] = []
        for i in 0..<(gx * gy) where dark[i] {
            let x = i % gx, y = i / gx
            if x == 0 || y == 0 || x == gx - 1 || y == gy - 1 { keep[i] = true; stack.append(i) }
        }
        while let i = stack.popLast() {
            let x = i % gx, y = i / gx
            for j in [x > 0 ? i - 1 : -1, x < gx - 1 ? i + 1 : -1, y > 0 ? i - gx : -1, y < gy - 1 ? i + gx : -1]
            where j >= 0 && dark[j] && !keep[j] { keep[j] = true; stack.append(j) }
        }
        let cells = keep.enumerated().filter(\.element).map(\.offset)
        guard cells.count >= 3 else { return nil }
        let mx = cells.map { Double($0 % gx) + 0.5 }.reduce(0, +) / Double(cells.count) / Double(gx)
        let my = cells.map { Double($0 / gx) + 0.5 }.reduce(0, +) / Double(cells.count) / Double(gy)
        let v = my < 0.35 ? "top" : my > 0.65 ? "bottom" : ""
        let h = mx < 0.35 ? "left" : mx > 0.65 ? "right" : ""
        switch (v.isEmpty, h.isEmpty) {
        case (false, false): return "\(v) \(h)"
        case (false, true): return v
        case (true, false): return "\(h) side"
        default: return "middle"
        }
    }
}
