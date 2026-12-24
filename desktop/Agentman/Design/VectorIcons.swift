import AppKit
import SwiftUI

/// Optical weight variant for Phosphor vector template icons.
/// `.auto` uses Bold (24/256) below 22pt so strokes match 1.4-1.5pt UI borders
/// and medium typography, and Regular (16/256) at 22pt+ so large icons stay refined.
enum VectorWeight: Sendable {
    case auto
    case bold
    case regular
    case duotone
}

/// UI icon set backed by Phosphor Icons (`@phosphor-icons/core`, MIT), imported
/// as native vector template assets (`Assets.xcassets/UI-*.imageset`) via
/// `desktop/scripts/ui-icons.py`.
enum VectorGlyph: String, CaseIterable, Sendable {
    // Git & lineage
    case gitPullRequest
    case gitMerge
    case gitPullRequestClosed
    case gitBranch
    case gitFork
    case handoff

    // Preview & annotation
    case inspectElement
    case camera
    case externalLink
    case viewportFill
    case viewportDesktop
    case viewportTablet
    case viewportMobile
    case annotateRect
    case annotateArrow
    case annotatePen
    case undo
    case trash

    // Navigation & panels
    case search
    case panelLeft
    case panelRight
    case panelBottom
    case maximize
    case minimize
    case columns
    case rows
    case chevronsUpDown
    case chevronsDownUp
    case filter
    case layoutGrid
    case moreHorizontal
    case back
    case forward
    case reload
    case plus
    case close

    // Commands
    case play
    case stop
    case flask
    case hammer
    case database
    case package
    case rocket
    case broom

    // Messaging, files & tools
    case sideChat
    case newChat
    case reply
    case stash
    case quote
    case paperclip
    case mic
    case arrowUp
    case copy
    case check
    case globe
    case terminal
    case code
    case folder
    case fileText
    case history
    case barChart
    case settings
    case pin
    case bell
    case shieldCheck
    case book
    case key
    case braces
    case wrench
    case users
    case listChecks
    case sun
    case sparkles
    case layers
    case diff
    case wrapText
    case listTree
    case arrowUpRight
    case arrowRight
    case arrowDown
    case chevronDown
    case chevronUp
    case lock
    case unlock
    case eye
    case eyeOff
    case clock
    case upload
    case checkCircle
    case xCircle
    case alertTriangle
    case filePlus
    case folderPlus
    case link
    case pilcrow
    case palette
    case info
    case moon
    case image
    case alignLeft
    case returnKey
    case qrCode

    /// Asset catalog name for this glyph at the resolved optical weight.
    func assetName(for weight: VectorWeight, size: CGFloat) -> String {
        switch weight {
        case .auto:
            size >= 22 ? "UI-\(rawValue)-regular" : "UI-\(rawValue)"
        case .bold:
            "UI-\(rawValue)"
        case .regular:
            "UI-\(rawValue)-regular"
        case .duotone:
            "UI-\(rawValue)-duotone"
        }
    }

    /// Maps common SF Symbol names used across Agentman to our Phosphor icon set.
    static func from(sfSymbol name: String) -> VectorGlyph? {
        switch name {
        case "magnifyingglass", "text.magnifyingglass": .search
        case "sidebar.left": .panelLeft
        case "sidebar.right", "rectangle.righthalf.inset.filled": .panelRight
        case "rectangle.bottomhalf.inset.filled", "rectangle.bottomthird.inset.filled": .panelBottom
        case "arrow.up.left.and.arrow.down.right": .maximize
        case "arrow.down.right.and.arrow.up.left": .minimize
        case "square.split.2x1", "square.split.2x1.fill", "rectangle.split.2x1": .columns
        case "rectangle.split.1x2": .rows
        case "rectangle.expand.vertical", "arrow.up.and.down": .chevronsUpDown
        case "rectangle.compress.vertical": .chevronsDownUp
        case "line.3.horizontal.decrease": .filter
        case "square.grid.2x2": .layoutGrid
        case "ellipsis": .moreHorizontal
        case "chevron.left": .back
        case "chevron.right": .forward
        case "chevron.down": .chevronDown
        case "chevron.up": .chevronUp
        case "arrow.clockwise": .reload
        case "plus": .plus
        case "xmark": .close
        case "bubble.left.and.bubble.right", "text.bubble", "bubble.left.and.text.bubble.right", "bubble.left": .sideChat
        case "plus.bubble", "square.and.pencil": .newChat
        case "arrowshape.turn.up.left", "arrow.turn.up.left": .reply
        case "bookmark", "bookmark.fill": .stash
        case "paperclip": .paperclip
        case "mic": .mic
        case "arrow.up": .arrowUp
        case "arrow.down": .arrowDown
        case "arrow.right": .arrowRight
        case "arrow.up.right": .arrowUpRight
        case "doc.on.doc": .copy
        case "checkmark": .check
        case "globe": .globe
        case "terminal": .terminal
        case "chevron.left.forwardslash.chevron.right": .code
        case "folder", "folder.fill": .folder
        case "folder.badge.plus": .folderPlus
        case "doc", "doc.text": .fileText
        case "doc.badge.plus": .filePlus
        case "clock.arrow.circlepath": .history
        case "chart.xyaxis.line": .barChart
        case "gearshape": .settings
        case "pin.fill", "pin": .pin
        case "bell.badge", "bell": .bell
        case "checkmark.shield": .shieldCheck
        case "book": .book
        case "key": .key
        case "curlybraces": .braces
        case "wrench", "wrench.and.screwdriver": .wrench
        case "person.2": .users
        case "checklist", "list.bullet.clipboard": .listChecks
        case "sun.max": .sun
        case "sparkles", "sparkle": .sparkles
        case "square.on.square": .layers
        case "pencil": .annotatePen
        case "arrow.triangle.branch", "point.3.connected.trianglepath.dotted": .gitBranch
        case "tuningfork", "git.fork": .gitFork
        case "arrow.triangle.pull": .gitPullRequest
        case "arrow.uturn.backward": .undo
        case "archivebox", "archivebox.fill": .stash
        case "bell.slash": .bell
        case "power": .xCircle
        case "arrow.left.arrow.right": .handoff
        case "arrow.up.right.square", "arrow.up.forward.app": .externalLink
        case "macwindow": .viewportFill
        case "iphone": .viewportMobile
        case "ipad": .viewportTablet
        case "desktopcomputer": .viewportDesktop
        case "trash": .trash
        case "plusminus", "plus.forwardslash.minus": .diff
        case "arrow.turn.down.left": .wrapText
        case "list.bullet.indent": .listTree
        case "lock", "lock.fill": .lock
        case "lock.open": .unlock
        case "eye": .eye
        case "eye.slash": .eyeOff
        case "clock": .clock
        case "arrow.up.circle": .upload
        case "checkmark.circle", "checkmark.circle.fill": .checkCircle
        case "xmark.circle", "xmark.circle.fill": .xCircle
        case "exclamationmark.triangle", "exclamationmark.triangle.fill": .alertTriangle
        case "link": .link
        case "paragraphsign": .pilcrow
        case "paintpalette", "paintpalette.fill": .palette
        case "info.circle": .info
        case "moon", "moon.zzz": .moon
        case "photo": .image
        case "text.alignleft": .alignLeft
        case "return": .returnKey
        case "qrcode": .qrCode
        default: nil
        }
    }

    /// Subtle semantic accent used where icons benefit from colour differentiation
    /// (settings nav, command rows, quick chips, tool runs) without overpowering chrome.
    static func accent(for symbol: String) -> Color? {
        switch symbol {
        case "globe": Palette.ok
        case "plusminus", "plus.forwardslash.minus": Palette.gitModified
        case "chevron.left.forwardslash.chevron.right", "curlybraces": Palette.codeType
        case "arrow.triangle.branch", "point.3.connected.trianglepath.dotted": Palette.skillTag
        case "arrow.left.arrow.right": Palette.skillTag
        case "arrow.up.right", "arrow.up.right.square", "arrow.up.forward.app": Palette.working
        case "bubble.left.and.bubble.right", "text.bubble", "plus.bubble": Palette.prompt
        case "bell.badge", "bell": Palette.needsYou
        case "checkmark.shield": Palette.ok
        case "book": Palette.mention
        case "key": Palette.gitModified
        case "iphone": Palette.working
        case "chart.xyaxis.line": Palette.working
        case "bookmark", "bookmark.fill": Palette.gitModified
        case "pin.fill", "pin": Palette.gitModified
        default: nil
        }
    }

    /// Renders this Phosphor glyph into a tinted Retina `NSImage` for AppKit cells (e.g. `ReferenceChip`).
    @MainActor func nsImage(size: CGFloat, color: NSColor, strokeWidth: CGFloat? = nil) -> NSImage {
        let target = NSSize(width: size, height: size)
        guard let source = NSImage(named: assetName(for: .bold, size: size)) else {
            return NSImage(size: target)
        }
        return NSImage(size: target, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

/// SwiftUI view for a Phosphor vector template icon from `Assets.xcassets`.
struct VectorIcon: View {
    let glyph: VectorGlyph
    var size: CGFloat = 15
    var weight: VectorWeight = .auto
    var lineWidth: CGFloat? = nil

    var body: some View {
        Image(glyph.assetName(for: weight, size: size))
            .resizable()
            .renderingMode(.template)
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

/// Renders a Phosphor `VectorIcon` for any mapped SF Symbol name across the app,
/// falling back gracefully to `Image(systemName:)` when unmapped.
struct AppIcon: View {
    let symbol: String
    var size: CGFloat = 15
    var weight: VectorWeight = .auto
    var lineWidth: CGFloat? = nil

    var body: some View {
        if let glyph = VectorGlyph.from(sfSymbol: symbol) {
            VectorIcon(glyph: glyph, size: size, weight: weight, lineWidth: lineWidth)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.88, weight: .medium))
        }
    }
}
