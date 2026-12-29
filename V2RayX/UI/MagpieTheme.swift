import SwiftUI
import AppKit

// MARK: - Magpie-Inspired Design Tokens

enum MagpiePalette {
    static let bg = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.067, green: 0.067, blue: 0.075, alpha: 1.0) // #111113
            : NSColor(srgbRed: 0.969, green: 0.969, blue: 0.973, alpha: 1.0) // #F7F7F8
    })

    static let card = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.094, green: 0.094, blue: 0.106, alpha: 1.0) // #18181B
            : NSColor.white
    })

    static let subtle = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.141, green: 0.141, blue: 0.157, alpha: 1.0) // #242428
            : NSColor(srgbRed: 0.945, green: 0.945, blue: 0.953, alpha: 1.0) // #F1F1F3
    })

    static let line = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.10)
            : NSColor(white: 0.0, alpha: 0.09)
    })

    static let fg = Color.primary
    static let fgSecondary = Color.secondary
    static let fgMuted = Color(nsColor: .tertiaryLabelColor)

    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1.0) // #818CF8
            : NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 1.0) // #4F46E5
    })

    static let emerald = Color(.sRGB, red: 0.063, green: 0.725, blue: 0.506) // #10B981
    static let amber = Color(.sRGB, red: 0.961, green: 0.620, blue: 0.043)   // #F59E0B
    static let rose = Color(.sRGB, red: 0.937, green: 0.267, blue: 0.267)    // #EF4444
}

// MARK: - Reusable Magpie Components

struct MagpieCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(MagpiePalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(MagpiePalette.line, lineWidth: 1)
        )
    }
}

struct MagpieSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MagpiePalette.fgSecondary)
                    .textCase(.uppercase)
                    .tracking(0.5)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(MagpiePalette.fgMuted)
                }
            }
            Spacer()
            if let trailing = trailing {
                trailing
            }
        }
    }
}

struct MagpieBadge: View {
    let text: String
    var tint: Color = MagpiePalette.fgSecondary
    var monospaced: Bool = true
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: monospaced ? .monospaced : .default))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(filled ? Color.white : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(filled ? tint : tint.opacity(0.11))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct StatusIndicatorDot: View {
    let isActive: Bool
    var isWarning: Bool = false
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(isWarning ? MagpiePalette.amber : (isActive ? MagpiePalette.emerald : MagpiePalette.fgMuted))
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .stroke((isWarning ? MagpiePalette.amber : (isActive ? MagpiePalette.emerald : Color.clear)).opacity(0.28), lineWidth: isActive ? 3 : 0)
            )
    }
}

struct LatencyBadge: View {
    let latencyMs: Int?

    private var color: Color {
        guard let ms = latencyMs else { return MagpiePalette.fgMuted }
        if ms < 180 { return MagpiePalette.emerald }
        if ms < 400 { return MagpiePalette.amber }
        return MagpiePalette.rose
    }

    var body: some View {
        MagpieBadge(
            text: latencyMs.map { "\($0)ms" } ?? "—",
            tint: color,
            monospaced: true
        )
    }
}

struct MagpiePillTabs<Item: Identifiable & Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let active = selection == item
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selection = item
                    }
                } label: {
                    Text(title(item))
                        .font(.system(size: compact ? 11 : 12, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                        .foregroundStyle(active ? MagpiePalette.fg : MagpiePalette.fgSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 4 : 6)
                        .padding(.horizontal, compact ? 6 : 10)
                        .background(
                            Group {
                                if active {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(MagpiePalette.card)
                                        .shadow(color: Color.black.opacity(0.06), radius: 1.5, x: 0, y: 1)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(MagpiePalette.line, lineWidth: 0.8)
                                        )
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(MagpiePalette.subtle)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(MagpiePalette.line, lineWidth: 1)
        )
    }
}

struct InlineMappingRow<Control: View>: View {
    let icon: String
    let label: String
    let hint: String?
    @ViewBuilder var control: () -> Control

    init(icon: String, label: String, hint: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.icon = icon
        self.label = label
        self.hint = hint
        self.control = control
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MagpiePalette.accent)
                .frame(width: 24, height: 24)
                .background(MagpiePalette.accent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                if let hint = hint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(MagpiePalette.fgMuted)
                }
            }

            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 8)
    }
}

struct MagpieBannerView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isError ? MagpiePalette.rose : MagpiePalette.emerald)
            Text(message)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MagpiePalette.fgSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((isError ? MagpiePalette.rose : MagpiePalette.emerald).opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke((isError ? MagpiePalette.rose : MagpiePalette.emerald).opacity(0.28), lineWidth: 1)
        )
    }
}

func shortCoreVersion(from versionLine: String) -> String {
    let parts = versionLine.split(separator: " ")
    if parts.count >= 2 && parts[0].lowercased() == "xray" {
        return "Xray \(parts[1])"
    }
    return versionLine.isEmpty ? "Xray" : versionLine
}
