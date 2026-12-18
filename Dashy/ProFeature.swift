import SwiftUI

/// Single source of truth for Pro features: used by the paywall, Settings badges and gates.
enum ProFeature: String, CaseIterable, Identifiable {
    case cabinCamera, speedLimit, incidentReport, iCloudBackup, quality, stats
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cabinCamera:    return "Cabin camera"
        case .speedLimit:     return "Speed limit & alerts"
        case .incidentReport: return "Incident report PDF"
        case .iCloudBackup:   return "iCloud backup"
        case .quality:        return "4K & longer loop"
        case .stats:          return "Driving stats"
        }
    }
    var icon: String {
        switch self {
        case .cabinCamera:    return "person.crop.square.filled.and.at.rectangle"
        case .speedLimit:     return "exclamationmark.triangle.fill"
        case .incidentReport: return "doc.richtext.fill"
        case .iCloudBackup:   return "icloud.and.arrow.up.fill"
        case .quality:        return "4k.tv.fill"
        case .stats:          return "chart.bar.xaxis"
        }
    }
    var detail: String {
        switch self {
        case .cabinCamera:    return "The cabin camera is always recorded. Pro lets you watch it, so you never miss what happened."
        case .speedLimit:     return "Road limit sign and a gentle alert when you speed."
        case .incidentReport: return "One-tap PDF with map, speed and photos."
        case .iCloudBackup:   return "Back up saved clips and restore them anywhere."
        case .quality:        return "High bitrate, 4K, and loops up to 3 hours."
        case .stats:          return "Full trip history, weekly km, top speed and your smoothest trips."
        }
    }
    var tint: Color {
        switch self {
        case .cabinCamera: return Theme.blue
        case .speedLimit: return Theme.amber
        case .incidentReport: return Theme.red
        case .iCloudBackup: return Theme.blue
        case .quality: return Theme.green
        case .stats: return Theme.amber
        }
    }
}

/// "Pro" label with a lock, secondary text. Used where a feature is locked.
struct ProBadge: View {
    var body: some View {
        Label("Pro", systemImage: "lock")
            .font(.footnote)
            .foregroundStyle(DashyColor.secondary)
            .accessibilityLabel("Pro feature")
    }
}
