import Charts
import SwiftUI

/// Live download/upload speeds. `compact` shows just the two speeds in one slim row; the default
/// adds the totals and a rolling one-minute chart.
struct TrafficCard: View {
    @ObservedObject var traffic: TrafficMonitor
    var compact = false

    var body: some View {
        if compact {
            compactBody
        } else {
            fullBody
        }
    }

    private var compactBody: some View {
        HStack(spacing: 10) {
            compactStat("arrow.down.circle.fill", traffic.downloadSpeedText)
            Divider().frame(height: 22)
            compactStat("arrow.up.circle.fill", traffic.uploadSpeedText)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private func compactStat(_ icon: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(Brand.gradient)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private var fullBody: some View {
        VStack(spacing: 14) {
            HStack {
                stat("Download", traffic.downloadSpeedText, total: traffic.downloadTotalText, icon: "arrow.down.circle.fill")
                Divider().frame(height: 44)
                stat("Upload", traffic.uploadSpeedText, total: traffic.uploadTotalText, icon: "arrow.up.circle.fill")
            }
            chart
        }
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private var chart: some View {
        Chart {
            ForEach(traffic.history) { sample in
                AreaMark(
                    x: .value("Time", sample.id),
                    y: .value("Speed", sample.down),
                    series: .value("Direction", "Download")
                )
                .foregroundStyle(Brand.gold.opacity(0.22))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Time", sample.id),
                    y: .value("Speed", sample.down),
                    series: .value("Direction", "Download")
                )
                .foregroundStyle(Brand.gold)
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Time", sample.id),
                    y: .value("Speed", sample.up),
                    series: .value("Direction", "Upload")
                )
                .foregroundStyle(Brand.orange)
                .interpolationMethod(.catmullRom)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: 90)
    }

    private func stat(_ title: String, _ value: String, total: String, icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Brand.gradient)
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(total)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }
}
