import AppKit
import SwiftUI

enum LumaGlass {
    // The lighter mint used on dark glass needs a deeper teal on light surfaces.
    static let appearanceAccent = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.52, green: 0.94, blue: 0.83, alpha: 1)
        }
        return NSColor(srgbRed: 0.03, green: 0.39, blue: 0.34, alpha: 1)
    }
    static let accent = Color(nsColor: appearanceAccent)

    @MainActor static func configure(_ window: NSWindow, fullSize: Bool = false) {
        if fullSize { window.styleMask.insert(.fullSizeContentView) }
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
    }
}

extension View {
    func lumaGlassSurface(selected: Bool = false, interactive: Bool = false, radius: CGFloat = 16) -> some View {
        modifier(LumaGlassSurface(selected: selected, interactive: interactive, radius: radius))
    }

    func lumaGlassButton(prominent: Bool = false) -> some View {
        modifier(LumaGlassButton(prominent: prominent))
    }

    func lumaWindowBackdrop() -> some View {
        background { LumaWindowBackdrop().ignoresSafeArea() }
    }
}

private struct LumaGlassSurface: ViewModifier {
    let selected: Bool
    let interactive: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let tint = selected ? LumaGlass.accent.opacity(0.27) : nil
        Group {
            if solid {
                content.background {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    if let tint { shape.fill(tint) }
                }
            } else if #available(macOS 26, *) {
                content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
            } else {
                content.background {
                    shape.fill(.regularMaterial)
                    if let tint { shape.fill(tint) }
                }
            }
        }
        .overlay {
            if contrast == .increased || selected {
                shape.strokeBorder(selected ? LumaGlass.accent : .primary.opacity(0.45),
                                   lineWidth: contrast == .increased ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct LumaGlassButton: ViewModifier {
    let prominent: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid

    @ViewBuilder func body(content: Content) -> some View {
        if !solid, #available(macOS 26, *) {
            if prominent {
                content.buttonStyle(.glassProminent).tint(LumaGlass.accent)
            } else {
                content.buttonStyle(.glass).tint(nil as Color?)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent).tint(LumaGlass.accent)
        } else {
            content.buttonStyle(.bordered).tint(nil as Color?)
        }
    }
}

private struct LumaWindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if solid {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                WindowMaterial()
                LinearGradient(colors: [LumaGlass.accent.opacity(scheme == .dark ? 0.13 : 0.08), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .allowsHitTesting(false)
        }
    }
}

private struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
