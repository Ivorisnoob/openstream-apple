import SwiftUI

/// A 270-degree dial from 20 minutes to four hours, ticking every five. It says when you'd be done.
struct TimeDial: View {
    @Binding var minutes: Int
    /// The time in words, as the app around it writes lengths.
    let length: String
    let accent: Color

    static let range = 20...240
    private var fraction: Double { Double(minutes - 20) / 220 }

    #if os(macOS)
    private static let timeFont = Font.system(size: 34, weight: .bold, design: .rounded)
    private static let noteFont = Font.callout
    #else
    private static let timeFont = Font.system(.largeTitle, design: .rounded, weight: .bold)
    private static let noteFont = Font.footnote
    #endif

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height), radius = side / 2 - 16
            ZStack {
                ticks(radius: radius - 24)
                Circle().inset(by: 16).trim(from: 0, to: 0.75)
                    .stroke(.primary.opacity(0.1), style: StrokeStyle(lineWidth: 24, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().inset(by: 16).trim(from: 0, to: max(0.001, 0.75 * fraction))
                    .stroke(AngularGradient(colors: [accent.opacity(0.35), accent], center: .center, startAngle: .zero, endAngle: .degrees(270 * max(0.05, fraction))),
                            style: StrokeStyle(lineWidth: 24, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(.white).frame(width: 34, height: 34)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                    .offset(x: radius)
                    .rotationEffect(.degrees(135 + 270 * fraction))
                VStack(spacing: 2) {
                    Text("I have").font(Self.noteFont).foregroundStyle(.secondary)
                    Text(length)
                        .font(Self.timeFont)
                        .contentTransition(.numericText(value: Double(minutes)))
                        .minimumScaleFactor(0.6)
                    // The end moves with the clock even when the dial doesn't.
                    TimelineView(.everyMinute) { context in
                        Text("done by \(context.date.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened))")
                            .font(Self.noteFont).foregroundStyle(.secondary)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .lineLimit(1)
                .frame(width: side * 0.58)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Circle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { turn($0.location, in: proxy.size) })
        }
        .animation(.snappy(duration: 0.2), value: minutes)
        .sensoryFeedback(.selection, trigger: minutes)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time you have")
        .accessibilityValue(length)
        .accessibilityAdjustableAction { direction in
            minutes = Self.clamped(minutes + (direction == .increment ? 10 : -10))
        }
    }

    static func clamped(_ minutes: Int) -> Int { min(range.upperBound, max(range.lowerBound, minutes)) }

    private func ticks(radius: CGFloat) -> some View {
        ForEach(0..<45, id: \.self) { index in
            let isHour = (20 + index * 5) % 60 == 0
            Capsule()
                .fill(Double(index) / 44 <= fraction ? AnyShapeStyle(accent) : AnyShapeStyle(.primary.opacity(0.2)))
                .frame(width: isHour ? 10 : 5, height: 2)
                .offset(x: radius)
                .rotationEffect(.degrees(135 + 270 * Double(index) / 44))
        }
    }

    private func turn(_ point: CGPoint, in size: CGSize) {
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        guard hypot(dx, dy) > 34 else { return }
        var degrees = atan2(dy, dx) * 180 / .pi - 135
        while degrees < 0 { degrees += 360 }
        // In the gap at the foot, the nearer end is meant.
        let share = degrees > 270 ? (degrees > 315 ? 0 : 1) : degrees / 270
        let value = 20 + Int((share * 44).rounded()) * 5
        // Crossing the gap would leap from four hours to twenty minutes under the finger.
        guard abs(value - minutes) < 150 else { return }
        if value != minutes { minutes = value }
    }
}
