import SwiftUI

/// The look the screens share. Everything here is flat colours and plain gradients: no blurs
/// or materials, which older Apple TVs redraw on every step of a scroll.
enum Theme {
    static let blue = Color(hex: 0x3B5BFF)
    static let violet = Color(hex: 0x8B3DFF)
    static let magenta = Color(hex: 0xE0249A)
    static let live = Color(hex: 0xFF2D55)
    static let card = Color.white.opacity(0.08)
    static let brand = LinearGradient(colors: [blue, violet, magenta], startPoint: .leading, endPoint: .trailing)
    /// What marks something as switched on or chosen.
    static func accent(_ look: Look) -> AnyShapeStyle { look == .simple ? AnyShapeStyle(.white.opacity(0.38)) : AnyShapeStyle(brand) }
    /// Light enough for dark logos and dark enough for white ones.
    static let plate = LinearGradient(colors: [Color(hex: 0x5A6288), Color(hex: 0x383E5E)],
                                      startPoint: .top, endPoint: .bottom)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The app icon's colours glowing at the edges of a dark screen.
struct Backdrop: View {
    @AppStorage(Look.key) private var look = Look.classic

    var body: some View {
        if look == .simple { Color.black.ignoresSafeArea() } else { glow }
    }

    private var glow: some View {
        ZStack {
            Color(hex: 0x0B0D1C)
            RadialGradient(colors: [Theme.blue.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 1100)
            RadialGradient(colors: [Theme.magenta.opacity(0.22), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 1200)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: Buttons

/// Cards and rows: the highlighted one grows a little and gets a white edge.
struct CardStyle: ButtonStyle {
    var radius: CGFloat = 26
    var scale: CGFloat = 1.05

    func makeBody(configuration: Configuration) -> some View {
        Card(configuration: configuration, radius: radius, scale: scale)
    }

    private struct Card: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let radius: CGFloat
        let scale: CGFloat

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius)
            configuration.label
                .background(.white.opacity(focused ? 0.18 : 0.08))
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white, lineWidth: focused ? 5 : 0))
                .scaleEffect(focused ? (configuration.isPressed ? 1 : scale) : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: focused ? 24 : 0, y: focused ? 14 : 0)
                .animation(.easeOut(duration: 0.14), value: focused)
        }
    }
}

/// Small buttons. White when highlighted, brand colours when switched on.
struct ChipStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration, isOn: isOn) }

    private struct Chip: View {
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @AppStorage(Look.key) private var look = Look.classic
        let configuration: Configuration
        let isOn: Bool

        var body: some View {
            configuration.label
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(focused ? .black : .white)
                .padding(.horizontal, 28)
                .frame(minHeight: 66)
                .background {
                    if focused { Capsule().fill(.white) }
                    else if isOn { Capsule().fill(Theme.accent(look)) }
                    else { Capsule().fill(.white.opacity(0.12)) }
                }
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(focused && !configuration.isPressed ? 1.06 : 1)
                .animation(.easeOut(duration: 0.14), value: focused)
        }
    }
}

// MARK: Pieces

struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(.white).frame(width: 10, height: 10)
            Text("LIVE").font(.caption2.bold())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Theme.live, in: Capsule())
        .fixedSize()
    }
}

/// A channel's logo on a plate, or its name in large letters when it has none.
struct ChannelArt: View {
    let channel: Channel?
    let width: CGFloat
    let height: CGFloat
    var radius: CGFloat = 14

    var body: some View {
        LogoImage(url: channel?.logo, width: width * 0.74, height: height * 0.72,
                  placeholderFont: .system(size: height * 0.32, weight: .heavy, design: .rounded),
                  placeholder: channel.map { Self.letters($0.name) })
            .frame(width: width, height: height)
            .background(Theme.plate, in: RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
    }

    /// "UK: Sky Sports Main Event HD" → "SSM", "BBC One HD" → "BBC", "Channel 10" → "C10"
    static func letters(_ name: String) -> String {
        let bare = name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name
        let words = bare.split { !$0.isLetter && !$0.isNumber }
        guard let first = words.first else { return "TV" }
        if (3...4).contains(first.count), first == first.uppercased(), first.contains(where: \.isLetter) { return String(first) }
        return words.count == 1 ? first.prefix(3).uppercased()
            : words.prefix(3).map { $0.allSatisfy(\.isNumber) ? String($0) : String($0.prefix(1)) }.joined().uppercased()
    }
}

// MARK: Teams

/// Keep the club-coloured shield for teams without a downloaded crest.
struct TeamBadge: View {
    let team: String
    var size: CGFloat = 96

    var body: some View {
        ClubCrest(team: team, size: size) { shield }
    }

    private var shield: some View {
        let look = TeamLook.of(team)
        return Text(look.code)
            .font(.system(size: size * 0.3, weight: .heavy, design: .rounded))
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .foregroundStyle(look.ink)
            .padding(.horizontal, size * 0.1)
            .padding(.bottom, size * 0.08)
            .frame(width: size * 0.88, height: size)
            .background(look.fill.gradient, in: Shield())
            .overlay(Shield().stroke(look.ink.opacity(0.85), lineWidth: size * 0.035))
            .accessibilityHidden(true)
    }
}

private struct Shield: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.08))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.08),
                           control: CGPoint(x: r.midX, y: r.minY - r.height * 0.06))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.52))
            p.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY), control: CGPoint(x: r.maxX, y: r.minY + r.height * 0.84))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.52),
                           control: CGPoint(x: r.minX, y: r.minY + r.height * 0.84))
            p.closeSubpath()
        }
    }
}

struct TeamLook {
    let code: String
    let fill: Color
    let ink: Color
    /// For large areas under white text, where a white shirt would leave nothing readable.
    let glow: Color

    /// Comparing names folds accents and splits words, too slow to repeat for every redraw.
    @MainActor private static var found: [String: TeamLook] = [:]

    @MainActor static func of(_ team: String) -> TeamLook {
        if let look = found[team] { return look }
        let look = known[TeamNames.words(team)] ?? made(for: team)
        found[team] = look
        return look
    }

    /// Always the same colour for the same name. `hashValue` differs between launches.
    private static func made(for team: String) -> TeamLook {
        let words = team.split { !$0.isLetter && !$0.isNumber }
            .filter { !["FC", "AFC", "CF", "SC", "FK", "IF", "BK"].contains($0.uppercased()) }
        let code = words.count > 1 ? String(words.prefix(3).compactMap(\.first)) : String((words.first ?? "?").prefix(3))
        let sum = team.lowercased().unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        return TeamLook(code: code.uppercased(), fill: Color(hue: Double(sum % 360) / 360, saturation: 0.62, brightness: 0.62),
                        ink: .white,
                        glow: Color(hue: Double(sum % 360) / 360, saturation: 0.7, brightness: 0.5))
    }

    private static let known: [Set<String>: TeamLook] = {
        let clubs: [(String, UInt32, UInt32, [String])] = [
            ("ARS", 0xDB0007, 0xFFFFFF, ["Arsenal"]), ("AVL", 0x670E36, 0x95BFE5, ["Aston Villa"]),
            ("BOU", 0xB50E12, 0xFFFFFF, ["Bournemouth"]), ("BRE", 0xD20000, 0xFFFFFF, ["Brentford"]),
            ("BHA", 0x0057B8, 0xFFFFFF, ["Brighton", "Brighton Hove Albion"]), ("BUR", 0x6C1D45, 0x99D6EA, ["Burnley"]),
            ("CHE", 0x034694, 0xFFFFFF, ["Chelsea"]), ("CRY", 0x1B458F, 0xFF5A66, ["Crystal Palace"]),
            ("EVE", 0x003399, 0xFFFFFF, ["Everton"]), ("FUL", 0xF2F2F2, 0x111111, ["Fulham"]),
            ("LEE", 0xF5F5F5, 0x1D428A, ["Leeds", "Leeds United"]), ("LEI", 0x003090, 0xFDBE11, ["Leicester", "Leicester City"]),
            ("LIV", 0xC8102E, 0xF6EB61, ["Liverpool"]), ("MCI", 0x6CABDD, 0x1C2C5B, ["Manchester City"]),
            ("MUN", 0xDA291C, 0xFBE122, ["Manchester United"]), ("NEW", 0x241F20, 0xFFFFFF, ["Newcastle", "Newcastle United"]),
            ("NFO", 0xDD0000, 0xFFFFFF, ["Nottingham Forest"]), ("SUN", 0xEB172B, 0xFFFFFF, ["Sunderland"]),
            ("TOT", 0xF4F4F6, 0x132257, ["Tottenham", "Tottenham Hotspur"]), ("WHU", 0x7A263A, 0x9AD6F5, ["West Ham", "West Ham United"]),
            ("WOL", 0xFDB913, 0x231F20, ["Wolverhampton", "Wolverhampton Wanderers"]), ("CEL", 0x018749, 0xFFFFFF, ["Celtic"]),
            ("RAN", 0x1B458F, 0xFFFFFF, ["Rangers"]),
            ("BAR", 0xA50044, 0xEDBB00, ["Barcelona"]), ("RMA", 0xF7F7F7, 0x2B2F6B, ["Real Madrid"]),
            ("ATM", 0xCB3524, 0xFFFFFF, ["Atletico Madrid", "Atletico"]), ("SEV", 0xF4F4F4, 0xD4021D, ["Sevilla"]),
            ("BAY", 0xDC052D, 0xFFFFFF, ["Bayern Munich", "Bayern"]), ("BVB", 0xFDE100, 0x111111, ["Borussia Dortmund", "Dortmund"]),
            ("B04", 0xE32221, 0xFFFFFF, ["Bayer Leverkusen", "Leverkusen"]),
            ("JUV", 0x111111, 0xFFFFFF, ["Juventus"]), ("INT", 0x0068A8, 0xFFFFFF, ["Inter", "Inter Milan"]),
            ("MIL", 0xC8102E, 0xFFFFFF, ["AC Milan"]), ("NAP", 0x12A0D7, 0xFFFFFF, ["Napoli"]),
            ("ROM", 0x8E1F2F, 0xF0BC42, ["Roma"]), ("LAZ", 0x87D8F7, 0x15366F, ["Lazio"]),
            ("PSG", 0x004170, 0xFFFFFF, ["Paris Saint-Germain", "PSG"]), ("OM", 0x2FAEE0, 0xFFFFFF, ["Marseille", "Olympique Marseille"]),
            ("AJA", 0xD2122E, 0xFFFFFF, ["Ajax"]), ("PSV", 0xED1C24, 0xFFFFFF, ["PSV", "PSV Eindhoven"]),
            ("SLB", 0xE83030, 0xFFFFFF, ["Benfica"]), ("POR", 0x00428C, 0xFFFFFF, ["Porto"]),
            ("SCP", 0x008057, 0xFFFFFF, ["Sporting CP", "Sporting"]),
            ("FCK", 0xF4F4F4, 0x0B4EA2, ["Copenhagen"]), ("BIF", 0xFFE100, 0x005DAA, ["Brondby"]),
        ]
        var looks: [Set<String>: TeamLook] = [:]
        for (code, fill, ink, names) in clubs {
            let isPale = min(fill >> 16 & 0xFF, fill >> 8 & 0xFF, fill & 0xFF) > 0xE0
            let look = TeamLook(code: code, fill: Color(hex: fill), ink: Color(hex: ink), glow: Color(hex: isPale ? ink : fill))
            for name in names { looks[TeamNames.words(name)] = look }
        }
        return looks
    }()
}
