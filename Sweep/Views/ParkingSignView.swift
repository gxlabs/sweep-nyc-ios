import SwiftUI

extension CleaningRule {
    /// Days the way the street sign prints them, one line each: ["Tuesday", "Friday"].
    var signDayLines: [String] {
        let full = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let short = ["", "Sun", "Mon", "Tues", "Wed", "Thurs", "Fri", "Sat"]
        let sorted = weekdays.sorted()
        if sorted == [2, 3, 4, 5, 6, 7] { return ["Except Sunday"] }
        if sorted == [2, 3, 4, 5, 6] { return ["Mon - Fri"] }
        if sorted == [1, 2, 3, 4, 5, 6, 7] { return ["Every Day"] }
        if sorted.count <= 2 { return sorted.map { full[$0] } }
        return [sorted.map { short[$0] }.joined(separator: " ")]
    }

    /// Hours the way the street sign prints them: "9am - 10:30am", "Midnight - 3am".
    var signHours: String {
        func clock(_ minute: Int) -> String {
            let m = ((minute % 1440) + 1440) % 1440
            if m == 0 { return "Midnight" }
            if m == 720 { return "Noon" }
            let h24 = m / 60, mm = m % 60, h = h24 % 12 == 0 ? 12 : h24 % 12
            return (mm == 0 ? "\(h)" : String(format: "%d:%02d", h, mm)) + (h24 < 12 ? "am" : "pm")
        }
        return "\(clock(startMinute)) - \(clock(endMinute))"
    }
}

/// A street cleaning rule drawn like the NYC DOT sign on the pole: a red corner block with
/// the P-and-broom symbol, the days and hours in red, and the double-headed arrow.
struct ParkingSignView: View {
    let rule: CleaningRule
    var width: CGFloat = 210

    /// Height ÷ width of the real sign.
    private static let aspect: CGFloat = 0.70
    private static let red = Color(red: 0.84, green: 0.13, blue: 0.17)

    var body: some View {
        Canvas { context, size in
            draw(in: &context, w: size.width, h: size.height)
        }
        .frame(width: width, height: width * Self.aspect)
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        .accessibilityElement()
        .accessibilityLabel("No parking, street cleaning, \(rule.text)")
    }

    private func draw(in context: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let red = Self.red
        let plate = Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: w * 0.035)
        context.fill(plate, with: .color(.white))

        // Everything else stays inside the plate's rounded corners.
        context.clip(to: plate)

        // Red border, set in from the edge.
        let inset = w * 0.024, line = w * 0.028
        context.stroke(
            Path(roundedRect: CGRect(x: inset, y: inset, width: w - inset * 2, height: h - inset * 2), cornerRadius: w * 0.02),
            with: .color(red), lineWidth: line)

        // Red corner block with the symbol.
        let block = CGRect(x: inset - line / 2, y: inset - line / 2, width: w * 0.318, height: w * 0.318)
        context.fill(Path(roundedRect: block, cornerRadius: w * 0.012), with: .color(red))
        drawSymbol(in: &context, center: CGPoint(x: block.midX, y: block.midY), w: w)

        // Days, then hours, beside the block.
        let lines = rule.signDayLines + [rule.signHours]
        let fontSize = lines.count <= 2 ? w * 0.104 : w * 0.090
        let lineHeight = fontSize * 1.14
        let textX = block.maxX + w * 0.035
        let available = w - textX - inset - line
        var y = lines.count <= 2 ? w * 0.090 : w * 0.050
        for text in lines {
            var resolved = context.resolve(
                Text(text).font(.system(size: fontSize, weight: .regular).width(.condensed)).foregroundStyle(red))
            // Long lines ("Except Sunday", "11:30am - 12:30pm") shrink to stay on the sign.
            let natural = resolved.measure(in: CGSize(width: 2000, height: 200)).width
            if natural > available {
                resolved = context.resolve(
                    Text(text).font(.system(size: fontSize * available / natural, weight: .regular).width(.condensed))
                        .foregroundStyle(red))
            }
            context.draw(resolved, at: CGPoint(x: textX, y: y), anchor: .topLeading)
            y += lineHeight
        }

        // Double-headed arrow.
        let arrowY = h * 0.735, left = w * 0.092, right = w * 0.728
        let head = w * 0.070, half = w * 0.048
        var shaft = Path()
        shaft.move(to: CGPoint(x: left + head * 0.8, y: arrowY))
        shaft.addLine(to: CGPoint(x: right - head * 0.8, y: arrowY))
        context.stroke(shaft, with: .color(red), lineWidth: w * 0.024)
        var heads = Path()
        heads.move(to: CGPoint(x: left, y: arrowY))
        heads.addLine(to: CGPoint(x: left + head, y: arrowY - half))
        heads.addLine(to: CGPoint(x: left + head, y: arrowY + half))
        heads.closeSubpath()
        heads.move(to: CGPoint(x: right, y: arrowY))
        heads.addLine(to: CGPoint(x: right - head, y: arrowY - half))
        heads.addLine(to: CGPoint(x: right - head, y: arrowY + half))
        heads.closeSubpath()
        context.fill(heads, with: .color(red))
    }

    /// White ring, white "P", and a white broom laid across it as the slash.
    private func drawSymbol(in context: inout GraphicsContext, center c: CGPoint, w: CGFloat) {
        let radius = w * 0.108
        context.stroke(
            Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(.white), lineWidth: w * 0.016)

        context.draw(
            Text("P").font(.system(size: w * 0.150, weight: .bold)).foregroundStyle(.white),
            at: CGPoint(x: c.x + w * 0.006, y: c.y - w * 0.004), anchor: .center)

        // Broom: handle from upper left to lower right, brush head across the lower end.
        var broom = context
        broom.translateBy(x: c.x, y: c.y)
        broom.rotate(by: .degrees(40))
        // A red gap either side keeps the handle readable where it crosses the P.
        var handle = Path()
        handle.move(to: CGPoint(x: -radius * 0.98, y: 0))
        handle.addLine(to: CGPoint(x: radius * 0.52, y: 0))
        broom.stroke(handle, with: .color(Self.red), style: StrokeStyle(lineWidth: w * 0.034, lineCap: .butt))
        broom.stroke(handle, with: .color(.white), style: StrokeStyle(lineWidth: w * 0.015, lineCap: .round))
        let headRect = CGRect(x: radius * 0.46, y: -w * 0.038, width: w * 0.030, height: w * 0.076)
        broom.stroke(Path(roundedRect: headRect, cornerRadius: w * 0.004), with: .color(Self.red), lineWidth: w * 0.012)
        broom.fill(Path(roundedRect: headRect, cornerRadius: w * 0.004), with: .color(.white))
        // Bristles.
        let bristles = CGRect(x: headRect.maxX, y: headRect.minY + w * 0.004, width: w * 0.020, height: headRect.height - w * 0.008)
        var strands = Path()
        for i in 0..<5 {
            let y = bristles.minY + bristles.height * (CGFloat(i) + 0.5) / 5
            strands.move(to: CGPoint(x: bristles.minX, y: y))
            strands.addLine(to: CGPoint(x: bristles.maxX, y: y))
        }
        broom.stroke(strands, with: .color(.white), lineWidth: w * 0.008)
    }
}

#Preview {
    VStack(spacing: 16) {
        ParkingSignView(rule: CleaningRule(weekdays: [3], startMinute: 480, endMinute: 660), width: 300)
        ParkingSignView(rule: CleaningRule(weekdays: [3, 6], startMinute: 540, endMinute: 630), width: 300)
        ParkingSignView(rule: CleaningRule(weekdays: [2, 3, 4, 5, 6, 7], startMinute: 450, endMinute: 480))
    }
    .padding()
    .background(.gray)
}
