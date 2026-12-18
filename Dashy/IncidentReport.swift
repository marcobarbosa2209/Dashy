import SwiftUI
import UIKit
import MapKit
import AVFoundation
import CoreLocation

/// Builds a one-tap incident report PDF for a moment of a drive. Pro feature.
enum IncidentReport {
    static let window: TimeInterval = 30   // seconds either side of the moment for the speed chart

    /// Creates the PDF, saves it next to the clip (or in Documents/Reports), and marks the clip as saved.
    @MainActor
    static func create(moment: Date, clip: Clip?, trip: Trip?, store: ClipStore) async -> URL? {
        let point = trip?.point(at: moment)
        async let address = reverseGeocode(point)
        async let mapImage = mapSnapshot(trip: trip, point: point)
        async let road = frames(clip: clip, variant: .back, moment: moment, offsets: [-3, -1, 1, 3])
        async let cabin = frames(clip: clip, variant: .front, moment: moment, offsets: [-1, 1])
        let content = Content(moment: moment, point: point, trip: trip,
                              address: await address, map: await mapImage,
                              road: await road, cabin: await cabin)
        let dir = clip?.folder ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = DateFormatter.localizedString(from: moment, dateStyle: .short, timeStyle: .medium)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: " ", with: "_")
        let url = dir.appendingPathComponent("incident-\(name).pdf")
        do { try render(content).write(to: url, options: .atomic) } catch { return nil }
        if let clip, !clip.meta.saved { store.setSaved(clip, true) }
        return url
    }

    struct Content {
        var moment: Date
        var point: TrackPoint?
        var trip: Trip?
        var address: String?
        var map: UIImage?
        var road: [UIImage]
        var cabin: [UIImage]
    }

    // MARK: Data

    static func reverseGeocode(_ p: TrackPoint?) async -> String? {
        guard let p else { return nil }
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: p.lat, longitude: p.lon))
        guard let m = marks?.first else { return nil }
        let parts = [m.thoroughfare.map { t in m.subThoroughfare.map { "\(t) \($0)" } ?? t }, m.locality, m.administrativeArea, m.country]
        let s = parts.compactMap { $0 }.joined(separator: ", ")
        return s.isEmpty ? nil : s
    }

    static func mapSnapshot(trip: Trip?, point: TrackPoint?) async -> UIImage? {
        guard let trip, trip.points.count >= 2 else { return nil }
        var rect = MKMapRect.null
        for p in trip.points { rect = rect.union(MKMapRect(origin: MKMapPoint(p.coordinate), size: MKMapSize(width: 0, height: 0))) }
        let pad = max(rect.width, rect.height, 1500) * 0.25
        rect = rect.insetBy(dx: -pad, dy: -pad)
        let o = MKMapSnapshotter.Options()
        o.mapRect = rect
        o.size = CGSize(width: 520, height: 280)
        o.pointOfInterestFilter = .excludingAll
        guard let snap = try? await MKMapSnapshotter(options: o).start() else { return nil }
        return UIGraphicsImageRenderer(size: snap.image.size).image { ctx in
            snap.image.draw(at: .zero)
            let path = UIBezierPath()
            for (i, p) in trip.points.enumerated() {
                let pt = snap.point(for: p.coordinate)
                i == 0 ? path.move(to: pt) : path.addLine(to: pt)
            }
            path.lineWidth = 4; path.lineJoinStyle = .round; path.lineCapStyle = .round
            UIColor(red: 1, green: 0.25, blue: 0.22, alpha: 1).setStroke(); path.stroke()
            if let point {
                let c = snap.point(for: point.coordinate)
                let r = CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)
                UIColor.white.setFill(); ctx.cgContext.fillEllipse(in: r.insetBy(dx: -3, dy: -3))
                UIColor.systemBlue.setFill(); ctx.cgContext.fillEllipse(in: r)
            }
        }
    }

    static func frames(clip: Clip?, variant: Clip.Variant, moment: Date, offsets: [Double]) async -> [UIImage] {
        guard let clip, clip.has(variant) else { return [] }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url(variant)))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 640, height: 640)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.3, preferredTimescale: 600)
        let base = moment.timeIntervalSince(clip.meta.start)
        var out: [UIImage] = []
        for off in offsets {
            let t = min(max(base + off, 0), max(clip.meta.duration - 0.2, 0))
            if let r = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) { out.append(UIImage(cgImage: r.image)) }
        }
        return out
    }

    // MARK: PDF

    private static let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    private static let margin: CGFloat = 36
    private static let red = UIColor(red: 1, green: 0.25, blue: 0.22, alpha: 1)

    static func render(_ c: Content) -> Data {
        let r = UIGraphicsPDFRenderer(bounds: page, format: {
            let f = UIGraphicsPDFRendererFormat()
            f.documentInfo = [kCGPDFContextTitle as String: "Dashy incident report", kCGPDFContextCreator as String: "Dashy"]
            return f
        }())
        return r.pdfData { ctx in
            ctx.beginPage()
            var y = header()
            y = info(c, y: y + 18)
            y = mapBlock(c, y: y + 14)
            y = chart(c, y: y + 14)
            footer(1)
            if !c.road.isEmpty || !c.cabin.isEmpty {
                ctx.beginPage()
                var y2 = header()
                y2 = frameRow("ROAD CAMERA", c.road, y: y2 + 18)
                if !c.cabin.isEmpty { y2 = frameRow("CABIN CAMERA", c.cabin, y: y2 + 18) }
                footer(2)
            }
        }
    }

    private static func text(_ s: String, at p: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular,
                             color: UIColor = .black, width: CGFloat? = nil) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        let w = width ?? (page.width - 2 * margin - (p.x - margin))
        let rect = CGRect(x: p.x, y: p.y, width: w, height: 400)
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let h = (s as NSString).boundingRect(with: CGSize(width: w, height: 400), options: .usesLineFragmentOrigin, attributes: a, context: nil).height
        (s as NSString).draw(in: rect, withAttributes: a)
        return ceil(h)
    }

    private static func header() -> CGFloat {
        // Black wordmark and a hairline. Red appears only on the route and the moment marker.
        _ = text("Dashy", at: CGPoint(x: margin, y: 30), size: 22, weight: .semibold, color: .black)
        _ = text("Incident report", at: CGPoint(x: page.width - margin - 200, y: 34), size: 13, weight: .regular, color: .darkGray, width: 200)
        UIColor(white: 0, alpha: 0.2).setFill()
        UIRectFill(CGRect(x: margin, y: 64, width: page.width - 2 * margin, height: 0.5))
        return 64
    }

    private static func info(_ c: Content, y: CGFloat) -> CGFloat {
        var y = y
        let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .medium
        func row(_ k: String, _ v: String) {
            _ = text(k, at: CGPoint(x: margin, y: y + 2), size: 9, weight: .regular, color: .gray, width: 90)
            y += max(text(v, at: CGPoint(x: margin + 100, y: y), size: 12), 14) + 6
        }
        row("Date & time", f.string(from: c.moment))
        row("Address", c.address ?? (c.point == nil ? "No GPS data for this moment" : "Address unavailable"))
        if let p = c.point {
            row("GPS", String(format: "%.5f, %.5f", p.lat, p.lon))
            var s = Units.text(p.kmh)
            if let l = p.limit { s += "   ·   speed limit \(Units.speed(Double(l))) \(Units.label)" + (p.speeding ? "   (over the limit)" : "") }
            row("Speed", s)
        }
        return y
    }

    private static func mapBlock(_ c: Content, y: CGFloat) -> CGFloat {
        guard let img = c.map else { return y }
        let w = page.width - 2 * margin
        let h = w * img.size.height / img.size.width
        UIColor.lightGray.setStroke()
        img.draw(in: CGRect(x: margin, y: y, width: w, height: h))
        UIBezierPath(rect: CGRect(x: margin, y: y, width: w, height: h)).stroke()
        _ = text("Route (red) and the moment (blue dot)", at: CGPoint(x: margin, y: y + h + 3), size: 8.5, color: .gray)
        return y + h + 16
    }

    private static func chart(_ c: Content, y: CGFloat) -> CGFloat {
        guard let trip = c.trip else { return y }
        let pts = trip.points.filter { abs($0.t.timeIntervalSince(c.moment)) <= window }
        guard pts.count >= 2 else { return y }
        _ = text("SPEED, ±30 SECONDS (\(Units.label))", at: CGPoint(x: margin, y: y), size: 8.5, weight: .bold, color: .gray)
        let box = CGRect(x: margin, y: y + 16, width: page.width - 2 * margin, height: 110)
        let maxV = max(pts.map { Units.speed($0.kmh) }.max() ?? 10, pts.compactMap { $0.limit }.map { Units.speed(Double($0)) }.max() ?? 0, 10)
        func xy(_ t: Date, _ v: Int) -> CGPoint {
            CGPoint(x: box.minX + box.width * CGFloat((t.timeIntervalSince(c.moment) + window) / (2 * window)),
                    y: box.maxY - box.height * CGFloat(v) / CGFloat(maxV))
        }
        UIColor(white: 0.96, alpha: 1).setFill(); UIRectFill(box)
        // limit steps
        let lim = UIBezierPath()
        var started = false
        for p in pts { if let l = p.limit { let pt = xy(p.t, Units.speed(Double(l))); started ? lim.addLine(to: pt) : lim.move(to: pt); started = true } }
        UIColor.systemOrange.setStroke(); lim.lineWidth = 1.5; lim.setLineDash([4, 3], count: 2, phase: 0); lim.stroke()
        // speed line
        let line = UIBezierPath()
        for (i, p) in pts.enumerated() { let pt = xy(p.t, Units.speed(p.kmh)); i == 0 ? line.move(to: pt) : line.addLine(to: pt) }
        red.setStroke(); line.lineWidth = 2; line.stroke()
        // moment marker
        let mx = box.minX + box.width / 2
        UIColor.systemBlue.setStroke()
        let m = UIBezierPath(); m.move(to: CGPoint(x: mx, y: box.minY)); m.addLine(to: CGPoint(x: mx, y: box.maxY)); m.lineWidth = 1; m.stroke()
        _ = text("\(maxV)", at: CGPoint(x: box.minX + 3, y: box.minY + 2), size: 8, color: .gray, width: 40)
        _ = text("−30 s", at: CGPoint(x: box.minX, y: box.maxY + 3), size: 8, color: .gray, width: 60)
        _ = text("+30 s", at: CGPoint(x: box.maxX - 40, y: box.maxY + 3), size: 8, color: .gray, width: 40)
        _ = text("red = speed · dashed orange = speed limit · blue line = the moment", at: CGPoint(x: box.minX + 110, y: box.maxY + 3), size: 8, color: .gray)
        return box.maxY + 18
    }

    private static func frameRow(_ title: String, _ imgs: [UIImage], y: CGFloat) -> CGFloat {
        _ = text(title, at: CGPoint(x: margin, y: y), size: 8.5, weight: .bold, color: .gray)
        let n = CGFloat(max(imgs.count, 1)), gap: CGFloat = 8
        let w = (page.width - 2 * margin - gap * (n - 1)) / n
        let maxH: CGFloat = 230
        var rowH: CGFloat = 0
        for (i, img) in imgs.enumerated() {
            let h = min(w * img.size.height / img.size.width, maxH)
            let drawW = h * img.size.width / img.size.height
            img.draw(in: CGRect(x: margin + CGFloat(i) * (w + gap) + (w - drawW) / 2, y: y + 16, width: drawW, height: h))
            rowH = max(rowH, h)
        }
        return y + 16 + rowH
    }

    private static func footer(_ n: Int) {
        _ = text("Generated by Dashy · page \(n) · Timestamps come from the iPhone clock and GPS.",
                 at: CGPoint(x: margin, y: page.height - 28), size: 8, color: .gray)
    }
}

// MARK: - Share sheet

struct ReportFile: Identifiable { let url: URL; var id: URL { url } }

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
