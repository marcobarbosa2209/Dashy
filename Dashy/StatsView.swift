import SwiftUI
import Charts

/// Numbers behind the stats screen. Speeds are km/h internally.
enum DrivingStats {
    struct Bucket: Identifiable {
        var id: Date { start }
        let start: Date
        var km = 0.0
        var speedingPoints = 0
        var points = 0
        var speedingPct: Double { points == 0 ? 0 : Double(speedingPoints) / Double(points) * 100 }
    }

    static func buckets(_ trips: [Trip], monthly: Bool, count: Int, now: Date = Date()) -> [Bucket] {
        let cal = Calendar.current
        let comp: Calendar.Component = monthly ? .month : .weekOfYear
        func start(_ d: Date) -> Date { cal.dateInterval(of: comp, for: d)?.start ?? d }
        var starts: [Date] = []
        var cursor = start(now)
        for _ in 0..<count { starts.insert(cursor, at: 0); cursor = start(cal.date(byAdding: comp, value: -1, to: cursor) ?? cursor) }
        var out = starts.map { Bucket(start: $0) }
        for t in trips {
            let s = start(t.start)
            guard let i = out.firstIndex(where: { $0.start == s }) else { continue }
            out[i].km += t.distanceKm
            out[i].points += t.points.count
            out[i].speedingPoints += t.points.filter(\.speeding).count
        }
        return out
    }

    /// 0...100. Penalises hard braking/acceleration (more than 10 km/h in a second) and time over the limit.
    static func smoothness(_ t: Trip) -> Int {
        guard t.points.count > 5 else { return 100 }
        var harsh = 0
        for (a, b) in zip(t.points, t.points.dropFirst()) {
            let dt = b.t.timeIntervalSince(a.t)
            guard dt >= 0.5, dt <= 3 else { continue }
            if abs(b.kmh - a.kmh) / dt > 10 { harsh += 1 }
        }
        let tenMin = max(t.duration / 600, 0.1)
        let speedingFraction = Double(t.points.filter(\.speeding).count) / Double(t.points.count)
        let score = 100 - 8 * Double(harsh) / tenMin - 60 * speedingFraction
        return Int(max(0, min(100, score)).rounded())
    }
}

struct StatsView: View {
    @EnvironmentObject var trips: TripStore
    @EnvironmentObject var ent: Entitlements
    @EnvironmentObject var settings: AppSettings
    @State private var monthly = false

    private var all: [Trip] { trips.trips }
    private var buckets: [DrivingStats.Bucket] { DrivingStats.buckets(all, monthly: monthly, count: monthly ? 6 : 8) }
    private var weekKm: Double { DrivingStats.buckets(all, monthly: false, count: 1).first?.km ?? 0 }
    private var monthKm: Double { DrivingStats.buckets(all, monthly: true, count: 1).first?.km ?? 0 }
    private var totalTime: TimeInterval { all.reduce(0) { $0 + $1.duration } }
    private var topSpeed: Double { all.map(\.maxKmh).max() ?? 0 }
    private var smoothest: [(Trip, Int)] {
        all.filter { $0.duration > 120 }.map { ($0, DrivingStats.smoothness($0)) }.sorted { $0.1 > $1.1 }.prefix(5).map { $0 }
    }
    private var currentStart: Date? { buckets.last?.start }

    var body: some View {
        ScrollView {
            content
                .blur(radius: ent.isPro ? 0 : 9)
                .allowsHitTesting(ent.isPro)
                .accessibilityHidden(!ent.isPro)
                .overlay { if !ent.isPro { lock } }
                .padding(16)
        }
        .background(DashyColor.background.ignoresSafeArea())
        .navigationTitle("Driving stats")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Solid panel over the blurred preview. The one red call to action on this screen.
    private var lock: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock").font(.title2).foregroundStyle(DashyColor.secondary)
            Text("Driving stats").font(.title3.weight(.semibold))
            Text("Weekly distance, top speed, your speeding trend and your smoothest trips.")
                .font(.subheadline).foregroundStyle(DashyColor.secondary).multilineTextAlignment(.center)
            Button("Unlock with Pro") { ent.present(.stats) }.buttonStyle(DashyButtonStyle(kind: .record))
        }
        .padding(24)
        .background(DashyColor.cell, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 4) {
                Text("This week").font(.footnote).foregroundStyle(DashyColor.secondary)
                Text(Units.distanceText(weekKm, decimals: 0)).font(.system(size: 48, weight: .semibold).width(.expanded)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1)
            }
            HStack(alignment: .top, spacing: 0) {
                figure("This month", Units.distanceText(monthKm, decimals: 0))
                figure("Driving time", durationText(totalTime))
                figure("Top speed", Units.text(topSpeed))
            }

            PillPicker(options: [false, true], selection: $monthly, label: { $0 ? "Months" : "Weeks" })

            VStack(alignment: .leading, spacing: 10) {
                Text("Distance (\(Units.distanceLabel))").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary)
                Chart(buckets) { b in
                    BarMark(x: .value("Period", b.start, unit: monthly ? .month : .weekOfYear), y: .value(Units.distanceLabel, Units.distance(b.km)))
                        .foregroundStyle(b.start == currentStart ? DashyColor.label : DashyColor.label.opacity(0.28))
                        .cornerRadius(4)
                }
                .chartXAxis { AxisMarks(values: .stride(by: monthly ? .month : .weekOfYear)) { _ in AxisValueLabel(format: monthly ? .dateTime.month(.abbreviated) : .dateTime.day().month(.defaultDigits)) } }
                .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(DashyColor.separator); AxisValueLabel() } }
                .frame(height: 180)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Time over the limit (%)").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary)
                Chart(buckets) { b in
                    LineMark(x: .value("Period", b.start, unit: monthly ? .month : .weekOfYear), y: .value("%", b.speedingPct))
                        .foregroundStyle(DashyColor.secondary).interpolationMethod(.monotone)
                    PointMark(x: .value("Period", b.start, unit: monthly ? .month : .weekOfYear), y: .value("%", b.speedingPct))
                        .foregroundStyle(DashyColor.label)
                }
                .chartYScale(domain: 0...max(10, (buckets.map(\.speedingPct).max() ?? 0) * 1.2))
                .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(DashyColor.separator); AxisValueLabel() } }
                .frame(height: 120)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text("Smoothest trips").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary).padding(.bottom, 8)
                if smoothest.isEmpty {
                    Text("Drive a few trips longer than two minutes and your smoothest ones show up here.")
                        .font(.subheadline).foregroundStyle(DashyColor.secondary)
                }
                ForEach(Array(smoothest.enumerated()), id: \.offset) { i, item in
                    HStack(spacing: 14) {
                        Text("\(i + 1)").font(.subheadline.monospacedDigit()).foregroundStyle(DashyColor.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Fmt.day.string(from: item.0.start).capitalized).font(.headline)
                            Text(Units.distanceText(item.0.distanceKm) + ", " + durationText(item.0.duration))
                                .font(.footnote).foregroundStyle(DashyColor.secondary)
                        }
                        Spacer()
                        Text("\(item.1)").font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    .padding(.vertical, 10)
                    .overlay(alignment: .bottom) { Rectangle().fill(DashyColor.separator).frame(height: 0.5) }
                    .accessibilityElement(children: .combine)
                }
            }
            Text("Score: 100 minus penalties for hard braking or acceleration (over 10 km/h per second) and for time over the speed limit.")
                .font(.footnote).foregroundStyle(DashyColor.tertiary)
        }
    }

    private func durationText(_ s: TimeInterval) -> String {
        let m = Int(s / 60); return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
            Text(title).font(.footnote).foregroundStyle(DashyColor.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
