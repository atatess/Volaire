import SwiftUI
import VolaireCore

/// Native, editable-by-field visual preview. The curves are decorative, never data.
struct SlideView: View {
    let snapshot: Snapshot
    private var split: Bool { snapshot.value("layout") == "split" }
    private let ice = Color(red: 0.61, green: 1, blue: 0.88)

    var body: some View {
        Color.clear.aspectRatio(16/9, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    let w = bounds.size.width
                    let h = bounds.size.height
                    ZStack(alignment: .topLeading) {
                        backdrop
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text(snapshot.value("credit")).tracking(1.6).lineLimit(1).minimumScaleFactor(0.45)
                                Spacer()
                                Text("01").monospacedDigit()
                            }.font(.system(size: w * 0.017, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                            Spacer()
                            if split {
                                HStack(spacing: w * 0.06) {
                                    metric(w * 0.13).frame(width: w * 0.37)
                                    VStack(alignment: .leading, spacing: h * 0.04) {
                                        headline(w * 0.042)
                                        detail(w * 0.025)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            } else {
                                headline(w * 0.054)
                                metric(w * 0.158)
                                detail(w * 0.029).frame(maxWidth: w * 0.72, alignment: .leading)
                            }
                            Spacer()
                        }
                        .frame(width: w * 0.86, height: h * 0.78, alignment: .leading)
                        .padding(.horizontal, w * 0.07).padding(.vertical, h * 0.11)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 13))
            .shadow(color: .black.opacity(0.14), radius: 12, y: 6)
    }

    private func headline(_ size: CGFloat) -> some View {
        Text(snapshot.value("title")).font(.system(size: size, weight: .medium))
            .foregroundStyle(.white).lineLimit(split ? 3 : 2).minimumScaleFactor(0.52)
    }

    private func metric(_ size: CGFloat) -> some View {
        Text(snapshot.value("metric")).font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundStyle(ice).lineLimit(1).minimumScaleFactor(0.3)
    }

    private func detail(_ size: CGFloat) -> some View {
        Text(snapshot.value("detail")).font(.system(size: size))
            .foregroundStyle(.white.opacity(0.88)).lineLimit(4).minimumScaleFactor(0.55)
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.055, green: 0.07, blue: 0.17),
                                    Color(red: 0.12, green: 0.14, blue: 0.34),
                                    Color(red: 0.32, green: 0.30, blue: 0.78)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                let w = size.width, h = size.height
                for i in 0..<36 {
                    let t = CGFloat(i) / 35
                    var wave = Path()
                    wave.move(to: CGPoint(x: w * (0.1 + t * 0.57), y: h * 1.1))
                    wave.addCurve(to: CGPoint(x: w * 1.12, y: h * (0.36 - t * 0.68)),
                                  control1: CGPoint(x: w * (1.09 - 0.48 * t), y: h * (1.06 - 0.2 * t)),
                                  control2: CGPoint(x: w * (0.61 + 0.38 * t), y: h * 0.18))
                    context.stroke(wave, with: .color(ice.opacity(0.13 + 0.20 * t)), lineWidth: w * 0.001)
                }
            }.opacity(split ? 0.38 : 1)
        }.accessibilityHidden(true)
    }
}
