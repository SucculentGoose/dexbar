import SwiftUI
import Charts

struct GlucoseChartView: View {
    @Environment(GlucoseMonitor.self) private var monitor
    @State private var hoveredReading: GlucoseReading?

    var body: some View {
        @Bindable var monitor = monitor
        VStack(alignment: .leading, spacing: 6) {
            Picker("Range", selection: $monitor.selectedTimeRange) {
                ForEach(TimeRange.allCases, id: \.self) { range in
                    Text(range.rawValue).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            let readings = monitor.chartReadings
            if readings.isEmpty {
                Text("No readings for this period")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 130)
                    .multilineTextAlignment(.center)
            } else {
                chart(readings: readings)
                    .frame(height: 130)
                    .padding(.horizontal, 8)
            }
        }
    }

    // MARK: - Chart

    private func chart(readings: [GlucoseReading]) -> some View {
        Chart {
            // In-range shaded band
            RectangleMark(
                xStart: nil, xEnd: nil,
                yStart: .value("Low", threshold(monitor.alertLowThresholdMgdL)),
                yEnd: .value("High", threshold(monitor.alertHighThresholdMgdL))
            )
            .foregroundStyle(monitor.colorInRange.opacity(0.08))

            // Threshold reference lines
            if monitor.alertHighEnabled {
                RuleMark(y: .value("High", threshold(monitor.alertHighThresholdMgdL)))
                    .foregroundStyle(.red.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if monitor.alertLowEnabled {
                RuleMark(y: .value("Low", threshold(monitor.alertLowThresholdMgdL)))
                    .foregroundStyle(.orange.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }

            // Glucose line, one series per run of readings without a gap
            ForEach(lineSegments(readings), id: \.reading.id) { item in
                LineMark(
                    x: .value("Time", item.reading.date),
                    y: .value("Glucose", displayValue(item.reading)),
                    series: .value("Segment", item.segment)
                )
                .foregroundStyle(Color.accentColor.opacity(0.8))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2))
            }

            // Data points
            ForEach(readings) { reading in
                PointMark(
                    x: .value("Time", reading.date),
                    y: .value("Glucose", displayValue(reading))
                )
                .symbolSize(18)
                .foregroundStyle(colorFor(reading))
            }

            // Hover callout
            if let hovered = hoveredReading {
                PointMark(
                    x: .value("Time", hovered.date),
                    y: .value("Glucose", displayValue(hovered))
                )
                .symbolSize(55)
                .foregroundStyle(.white.opacity(0.9))
                .annotation(position: .top, spacing: 4) {
                    hoverLabel(hovered, readings: readings)
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: xAxisStride)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(monitor.unit == .mmolL ? String(format: "%.1f", v) : "\(Int(v))")
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYScale(domain: yDomain(readings: readings))
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else {
                                hoveredReading = nil
                                return
                            }
                            let adjustedX = location.x - geo[plotFrame].origin.x
                            guard let date: Date = proxy.value(atX: adjustedX) else {
                                hoveredReading = nil
                                return
                            }
                            hoveredReading = readings.min {
                                abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                            }
                        case .ended:
                            hoveredReading = nil
                        }
                    }
            }
        }
    }

    // MARK: - Helpers

    private func hoverLabel(_ reading: GlucoseReading, readings: [GlucoseReading]) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 4) {
                Text("\(reading.displayValue(unit: monitor.unit)) \(reading.trend.arrow)")
                    .font(.caption2.bold())
                if let d = deltaFromPrevious(for: reading, in: readings) {
                    Text(d)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(reading.date, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
    }

    /// Change between this reading and the one immediately before it (older).
    /// `readings` is the chart's newest-first window.
    private func deltaFromPrevious(for reading: GlucoseReading, in readings: [GlucoseReading]) -> String? {
        guard let idx = readings.firstIndex(where: { $0.id == reading.id }),
              idx + 1 < readings.count,
              let diff = ReadingHistory.delta(from: readings[idx + 1], to: reading) else { return nil }
        return ReadingHistory.formatDelta(diff, unit: monitor.unit)
    }

    /// Numbers each reading with its line segment; a gap starts a new one.
    private func lineSegments(_ readings: [GlucoseReading]) -> [(reading: GlucoseReading, segment: Int)] {
        var result: [(reading: GlucoseReading, segment: Int)] = []
        var segment = 0
        for reading in readings {
            if let previous = result.last?.reading,
               abs(previous.date.timeIntervalSince(reading.date)) > ReadingHistory.maxDeltaGap {
                segment += 1
            }
            result.append((reading: reading, segment: segment))
        }
        return result
    }

    private func displayValue(_ reading: GlucoseReading) -> Double {
        monitor.unit == .mgdL ? Double(reading.value) : reading.mmolL
    }

    private func threshold(_ mgdL: Double) -> Double {
        monitor.unit == .mgdL ? mgdL : mgdL / 18.0
    }

    private func colorFor(_ reading: GlucoseReading) -> Color {
        let v = Double(reading.value)
        if v < monitor.alertUrgentLowThresholdMgdL  { return monitor.colorUrgentLow  }
        if v < monitor.alertLowThresholdMgdL         { return monitor.colorLow         }
        if v > monitor.alertUrgentHighThresholdMgdL { return monitor.colorUrgentHigh }
        if v > monitor.alertHighThresholdMgdL        { return monitor.colorHigh        }
        return monitor.colorInRange
    }

    private var xAxisStride: Int {
        switch monitor.selectedTimeRange {
        case .threeHours:  1
        case .sixHours:    2
        case .twelveHours: 3
        case .day:         6
        }
    }

    private func yDomain(readings: [GlucoseReading]) -> ClosedRange<Double> {
        let padding: Double = monitor.unit == .mgdL ? 15 : 0.8
        let lo = threshold(monitor.alertLowThresholdMgdL)
        let hi = threshold(monitor.alertHighThresholdMgdL)
        let values = readings.map { displayValue($0) }
        let minV = min(values.min() ?? lo, lo) - padding
        let maxV = max(values.max() ?? hi, hi) + padding
        return minV...maxV
    }
}
