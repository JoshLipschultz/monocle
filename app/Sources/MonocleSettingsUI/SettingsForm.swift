import AppKit
import SwiftUI
import MonocleCore
import MonocleUI

// The pieces every Settings page is made of (DESIGN 6.4, SPEC 18): a SwiftUI `Form` in the
// grouped style hosted in AppKit, sentence-case labels on the left, standard controls on the
// right, footnotes under the sections, every change applied at once.

/// Widths of the Settings window's panes. One width for every tab, as in the system's own
/// toolbar Settings: moving between tabs animates the height only, and the window never jumps
/// sideways. The height is what the pane's content needs.
enum PaneMetrics {
    /// Every tab: General, Features, File Search.
    static let formWidth: CGFloat = 680
    /// Features: the list of features beside the selected one's form.
    static let featuresSize = CGSize(width: formWidth, height: 540)
    static let featureListWidth: CGFloat = 180
    /// The About window (its own small window, not a tab).
    static let aboutWidth: CGFloat = 440
    /// The first-run window (DESIGN 6.5).
    static let welcomeWidth: CGFloat = 520
}

extension View {
    /// A grouped form that is as tall as its content (the window takes that height) and never scrolls.
    func paneForm(width: CGFloat) -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The on/off control of a settings row: the form's own switch at the trailing edge
    /// (DESIGN 6.4), the same size on every page of both windows.
    func settingsSwitch() -> some View {
        toggleStyle(.switch)
    }
}

/// The footnote under a section that explains or warns: secondary, or red for a problem.
struct NoteText: View {
    var text: String
    var isProblem = false
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(isProblem ? AnyShapeStyle(Color(nsColor: .systemRed)) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row's label with an optional second line under it, as System Settings draws one.
struct RowLabel: View {
    var title: String
    var detail: String = ""
    /// The second line says what went wrong: red.
    var isProblem = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(isProblem ? AnyShapeStyle(Color(nsColor: .systemRed)) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The AppKit hotkey recorder inside a SwiftUI row. The control belongs to the page's model, so
/// recording, the hotkey's suspension and the tests do not depend on SwiftUI's view lifetime.
struct RecorderField: NSViewRepresentable {
    let control: HotkeyRecorderControl

    func makeNSView(context: Context) -> HotkeyRecorderControl { control }
    func updateNSView(_ nsView: HotkeyRecorderControl, context: Context) { nsView.needsDisplay = true }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HotkeyRecorderControl, context: Context) -> CGSize? {
        HotkeyRecorderControl.size
    }
}

/// A coloured rounded-square tile with a white symbol, as System Settings marks its pages.
struct SymbolTile: View {
    var symbol: String
    var color: Color
    var side: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.25, style: .continuous)
            .fill(color.gradient)
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.55, weight: .medium))
                    .foregroundStyle(.white)
            }
    }
}

/// The app's icon, or the menu-bar glyph when the icon is not known (a test without a bundle).
struct AppIconImage: View {
    var icon: NSImage?
    var side: CGFloat

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
        } else {
            Image(nsImage: StatusMenuController.glyph())
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.secondary)
                .frame(width: side * 0.75, height: side * 0.75)
                .frame(width: side, height: side)
        }
    }
}

/// The hosting controller of a Settings tab: it reports the height its SwiftUI content needs,
/// and tells its model when it comes and goes.
@MainActor
class PaneHostingController<Content: View>: NSHostingController<Content> {
    var onAppear: () -> Void = {}
    var onDisappear: () -> Void = {}

    init(rootView: Content, title: String, sizing: NSHostingSizingOptions = [.preferredContentSize]) {
        super.init(rootView: rootView)
        self.title = title
        sizingOptions = sizing
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }

    override func viewWillAppear() {
        super.viewWillAppear()
        onAppear()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        onDisappear()
    }
}

// MARK: Themes

/// The theme chooser (DESIGN 6.4): a grid of thumbnails, each a picture of the launcher drawn in
/// that theme by the launcher's own code, as Appearance in System Settings shows its choices.
struct ThemeGrid: View {
    var names: [String]
    var selected: String
    var thumbnail: (String) -> NSImage?
    var select: (String) -> Void
    var columns = 4
    var tileSize = ThemeGrid.defaultTileSize

    static let defaultTileSize = CGSize(width: 120, height: 76)

    var body: some View {
        // Centred in the row, so the margins either side match (the grid is narrower than the form).
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(tileSize.width + 6), spacing: 10), count: columns),
                  alignment: .leading, spacing: 12) {
            ForEach(names, id: \.self) { name in
                ThemeTile(name: name, isSelected: name.caseInsensitiveCompare(selected) == .orderedSame,
                          image: thumbnail(name), splitImage: ThemeGrid.splitImages(name, thumbnail), size: tileSize)
                    .onTapGesture { select(name) }
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 4)
    }

    /// "System" follows the Mac's appearance: its tile shows the light and dark versions side by
    /// side, as the Auto choice in System Settings does.
    static func splitImages(_ name: String, _ thumbnail: (String) -> NSImage?) -> (NSImage, NSImage)? {
        guard name.caseInsensitiveCompare(ThemeStore.automaticName) == .orderedSame,
              let light = thumbnail("System Light"), let dark = thumbnail("System Dark") else { return nil }
        return (light, dark)
    }

    /// The System themes first (the default and its two fixed forms), then the others as the catalog lists them.
    static func ordered(_ names: [String]) -> [String] {
        let system = ExtraSettings.systemThemeNames.compactMap { s in names.first { $0.caseInsensitiveCompare(s) == .orderedSame } }
        return system + names.filter { n in !system.contains(n) }
    }
}

struct ThemeTile: View {
    var name: String
    var isSelected: Bool
    var image: NSImage?
    var splitImage: (NSImage, NSImage)?
    var size = ThemeGrid.defaultTileSize

    private static let radius: CGFloat = 8

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                ThemeBackdrop()
                if let (light, dark) = splitImage {
                    ZStack {
                        panel(light)
                        // Split on the diagonal, as Appearance's Auto tile is: a vertical cut went
                        // through the middle of the rows' names.
                        panel(dark).mask { DiagonalHalf() }
                    }
                } else if let image {
                    panel(image)
                } else {
                    Text(name).font(.caption).foregroundStyle(.white.opacity(0.9))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: ThemeTile.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTile.radius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .padding(3)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: ThemeTile.radius + 3, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            // Every name in the label colour (grey read as disabled); the chosen one in semibold,
            // as Appearance in System Settings marks it.
            Text(name)
                .font(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// The launcher, scaled to sit inside the tile with a margin of desktop around it.
    private func panel(_ image: NSImage) -> some View {
        let width = size.width - 20
        let height = image.size.width > 0 ? width * image.size.height / image.size.width : 0
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .frame(width: size.width, height: size.height, alignment: .top)
            .offset(y: (size.height * 0.12).rounded())
    }
}

/// The lower-right half of a rectangle, cut corner to corner (the dark side of the System tile).
struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// A plain desktop behind a thumbnail, so light and dark panels both stand out from it.
struct ThemeBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(colors: scheme == .dark
                       ? [Color(red: 0.20, green: 0.27, blue: 0.42), Color(red: 0.35, green: 0.25, blue: 0.40)]
                       : [Color(red: 0.55, green: 0.71, blue: 0.90), Color(red: 0.78, green: 0.66, blue: 0.86)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
