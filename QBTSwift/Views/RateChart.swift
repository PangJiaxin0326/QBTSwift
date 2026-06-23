import Charts
import SwiftUI

/// Beam-style live rate sparkline (guide §7): a gradient `AreaMark` under the
/// download series plus crisp `LineMark`s for download and upload. Renders the
/// session speed samples already collected by the view model.
struct RateChart: View {
    let samples: [SessionSpeedSampleState]

    private var indexed: [(offset: Int, element: SessionSpeedSampleState)] {
        Array(samples.enumerated())
    }

    var body: some View {
        Chart {
            ForEach(indexed, id: \.offset) { index, sample in
                AreaMark(
                    x: .value("Sample", index),
                    y: .value("Rate", Double(sample.downloadRateBytesPerSecond))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    .linearGradient(
                        colors: [Color.green.opacity(0.32), Color.green.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Sample", index),
                    y: .value("Rate", Double(sample.downloadRateBytesPerSecond)),
                    series: .value("Series", "Download")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(.green)
                .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))

                LineMark(
                    x: .value("Sample", index),
                    y: .value("Rate", Double(sample.uploadRateBytesPerSecond)),
                    series: .value("Series", "Upload")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(.blue)
                .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 64)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Transfer rate over time")
    }
}
