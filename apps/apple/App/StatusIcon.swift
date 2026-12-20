import SwiftUI

struct StatusIcon: View {
    let status: RunRecord.Status?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch status {
            case .waiting:
                Image(systemName: "moon.zzz.fill")
            case .running:
                Image(systemName: "rays")
                    .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
            case .succeeded:
                Image(systemName: "sun.max.fill")
            case .failed:
                Image(systemName: "cloud.bolt.rain.fill")
            case .interrupted:
                Image(systemName: "cloud.fill")
            case .stopped:
                Image(systemName: "sun.haze.fill")
            case .skipped:
                Image(systemName: "sunset.fill")
            case nil:
                Image(systemName: "sun.horizon")
            }
        }
        .foregroundStyle(status?.tint ?? Solar.dusk)
        .symbolRenderingMode(.hierarchical)
        .frame(width: 18, height: 18)
        .accessibilityLabel(status?.title ?? "Never run")
    }
}
