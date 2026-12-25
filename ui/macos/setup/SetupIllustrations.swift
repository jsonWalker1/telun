import SwiftUI

// Small looping illustrations for the setup guide (UX 2026-12-25): they show the thing instead of describing it.
// Drawn in code, no assets; each respects "Reduce Motion" by holding its end state.

struct SetupIllustration: View {
    let step: MacSetupStep

    var body: some View {
        Group {
            switch step {
            case .welcome: LinkDemo()
            case .notifications: SymbolDemo(name: "bell.badge.fill")
            case .bluetooth: SymbolDemo(name: "dot.radiowaves.left.and.right", variable: true)
            case .pair: ScanDemo()
            case .phone: SymbolDemo(name: "iphone.gen3", variable: false)
            case .accessibility: AccessibilityPaneDemo()
            case .notch: NotchDemo()
            case .done: DoneDemo()
            }
        }
        .frame(height: 150)
        .accessibilityHidden(true)
    }
}

/// A symbol that keeps moving gently.
private struct SymbolDemo: View {
    let name: String
    var variable = false
    var body: some View {
        if variable {
            Image(systemName: name).font(.system(size: 64)).foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, options: .repeating)
        } else {
            Image(systemName: name).font(.system(size: 64)).foregroundStyle(.tint)
                .symbolEffect(.bounce, options: .repeating)
        }
    }
}

/// Mac and phone with dots travelling between them.
private struct LinkDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 14) {
                Image(systemName: "laptopcomputer").font(.system(size: 54)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { i in
                        Circle().fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                            .opacity(reduceMotion ? 1 : max(0.2, 1 - abs((t * 2.2).truncatingRemainder(dividingBy: 5) - Double(i)) / 2))
                    }
                }
                Image(systemName: "iphone.gen3").font(.system(size: 54)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A code with a scan line moving over it.
private struct ScanDemo: View {
    @State private var down = false
    private let pattern: [[Bool]] = [
        [1,1,1,0,1,1,1],[1,0,1,1,1,0,1],[1,1,1,0,0,1,1],[0,1,0,1,1,0,0],[1,1,0,0,1,1,1],[1,0,1,1,0,0,1],[1,1,1,0,1,0,1],
    ].map { $0.map { $0 == 1 } }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.white).frame(width: 122, height: 122)
            VStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { r in
                    HStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { c in
                            RoundedRectangle(cornerRadius: 2).fill(pattern[r][c] ? Color.black : Color.clear).frame(width: 11, height: 11)
                        }
                    }
                }
            }
            Rectangle().fill(Color.accentColor.opacity(0.85)).frame(width: 130, height: 3)
                .offset(y: down ? 52 : -52)
        }
        .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { down = true } }
    }
}

/// A stylised look at Privacy & Security > Accessibility, with the switch beside Telun turning on.
private struct AccessibilityPaneDemo: View {
    @State private var on = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
                Text("Privacy & Security \u{203A} Accessibility").font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            row("Some other app", on: false, highlighted: false)
            Divider()
            row(ProductName.display, on: on, highlighted: true)
        }
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "cursorarrow").font(.title2).offset(x: on ? -10 : 10, y: on ? -2 : 14).opacity(0.85)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.3))
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { on = true }
                try? await Task.sleep(for: .seconds(2.2))
                withAnimation(.easeInOut(duration: 0.3)) { on = false }
            }
        }
    }

    private func row(_ name: String, on: Bool, highlighted: Bool) -> some View {
        HStack {
            Image(systemName: highlighted ? "link.circle.fill" : "app.fill")
                .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
            Text(name).font(.callout)
            Spacer()
            Capsule().fill(on ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: 38, height: 22)
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(Color.white).frame(width: 18, height: 18).padding(2) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

/// A monitor with a notch; it opens and closes by itself, and a click does it too.
private struct NotchDemo: View {
    @State private var open = false
    @State private var touched = false
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(LinearGradient(colors: [Color(red: 0.25, green: 0.35, blue: 0.85), Color(red: 0.6, green: 0.35, blue: 0.8)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 230, height: 128)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.55), lineWidth: 3))
                UnevenRoundedRectangle(bottomLeadingRadius: open ? 16 : 7, bottomTrailingRadius: open ? 16 : 7)
                    .fill(Color.black)
                    .frame(width: open ? 150 : 48, height: open ? 46 : 13)
                    .overlay {
                        if open {
                            HStack(spacing: 8) {
                                Image(systemName: "music.note").foregroundStyle(.white)
                                Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                                    .symbolEffect(.variableColor.iterative, options: .repeating)
                                Text("Now playing").font(.caption2).foregroundStyle(.white.opacity(0.85))
                            }
                            .transition(.opacity)
                        }
                    }
                    .onTapGesture { touched = true; withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { open.toggle() } }
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.5)).frame(width: 14, height: 14)
            Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 70, height: 5)
            Text("Click the notch").font(.caption2).foregroundStyle(.secondary).padding(.top, 2)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.2))
                if !touched { withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { open.toggle() } }
            }
        }
    }
}

private struct DoneDemo: View {
    @State private var shown = false
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 72))
            .foregroundStyle(.green)
            .scaleEffect(shown ? 1 : 0.4)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) { shown = true } }
    }
}
