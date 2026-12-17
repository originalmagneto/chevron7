// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Foundation
import UniformTypeIdentifiers

/// The summary Quick Look shows before the pages of a signed file, as blocks of Slovak text.
/// `ContainerPreview` decides what it says; `PreviewSummaryRenderer` only draws it.
public struct PreviewSummary: Sendable, Equatable {
    public struct Header: Sendable, Equatable {
        public var badges: [String]
        public var title: String
        public var subtitle: String
        /// SF Symbol of the document tile.
        public var symbol: String
        /// Adds a calm "Neoverené" pill to the badges.
        public var showsUnverified: Bool
    }

    public struct Row: Sendable, Equatable {
        public var label: String
        public var value: String
    }

    public struct Card: Sendable, Equatable {
        /// SF Symbol in the avatar circle when there are no initials.
        public var symbol: String?
        public var initials: String?
        public var title: String
        public var subtitle: String?
        public var chips: [String]
        public var rows: [Row]
    }

    public struct FileRow: Sendable, Equatable {
        public var name: String
        public var detail: String
        public var pathExtension: String
    }

    public enum Block: Sendable, Equatable {
        case header(Header)
        case notice(title: String, body: String)
        case section(title: String, count: Int?)
        case card(Card)
        case file(FileRow)
        case note(String)
        case footer(String)
    }

    public var blocks: [Block]

    public static let unverifiedBadge = "Neoverené"

    /// The text of the summary, one entry per drawn line or row.
    public var lines: [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .header(let header):
                let badges = header.badges + (header.showsUnverified ? [Self.unverifiedBadge] : [])
                return [badges.joined(separator: " · "), header.title, header.subtitle]
            case .notice(let title, let body):
                return [title, body]
            case .section(let title, let count):
                return [count.map { "\(title) (\($0))" } ?? title]
            case .card(let card):
                return [card.title] + [card.subtitle].compactMap { $0 }
                    + (card.chips.isEmpty ? [] : [card.chips.joined(separator: " · ")])
                    + card.rows.map { "\($0.label): \($0.value)" }
            case .file(let file):
                return ["\(file.name) · \(file.detail)"]
            case .note(let text), .footer(let text):
                return [text]
            }
        }
    }
}

/// Draws a `PreviewSummary` as A4 PDF pages in the style of a macOS document inspector.
///
/// The page is paper: it stays light in both appearances, like the document pages that follow
/// it, so every colour is fixed rather than dynamic (a dynamic colour would resolve against the
/// extension's appearance and could put white text on the white page). The status is a calm
/// grey note, never green, a seal or a shield: the preview does not validate.
public enum PreviewSummaryRenderer {
    public static let pageSize = CGSize(width: 595, height: 842)

    static let margin: CGFloat = 44
    static let top: CGFloat = 48
    static let bottom: CGFloat = 56
    static var contentWidth: CGFloat { pageSize.width - 2 * margin }

    enum Palette {
        static let ink = NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1)
        static let secondary = NSColor(srgbRed: 0.431, green: 0.431, blue: 0.451, alpha: 1)
        static let tertiary = NSColor(srgbRed: 0.557, green: 0.557, blue: 0.576, alpha: 1)
        static let hairline = NSColor(srgbRed: 0.878, green: 0.878, blue: 0.898, alpha: 1)
        static let card = NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1)
        static let accent = NSColor(srgbRed: 0.0, green: 0.400, blue: 0.851, alpha: 1)
        static let accentDeep = NSColor(srgbRed: 0.0, green: 0.282, blue: 0.682, alpha: 1)
        static let accentSoft = NSColor(srgbRed: 0.902, green: 0.941, blue: 0.992, alpha: 1)
        static let notice = NSColor(srgbRed: 0.945, green: 0.953, blue: 0.965, alpha: 1)
        static let noticeBorder = NSColor(srgbRed: 0.851, green: 0.863, blue: 0.886, alpha: 1)
        static let slate = NSColor(srgbRed: 0.380, green: 0.420, blue: 0.490, alpha: 1)
        static let neutralPill = NSColor(srgbRed: 0.918, green: 0.922, blue: 0.933, alpha: 1)
    }

    // MARK: - Pages

    public static func render(_ summary: PreviewSummary) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        let pages = paginate(summary.blocks)
        let previous = NSGraphicsContext.current
        for (index, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            for placed in page {
                draw(placed.block, in: CGRect(x: margin, y: placed.y, width: contentWidth, height: placed.height))
            }
            drawPageMark(pageCount: pages.count, index: index)
            NSGraphicsContext.current = previous
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    struct Placed: Equatable {
        var block: PreviewSummary.Block
        var y: CGFloat
        var height: CGFloat
    }

    static func paginate(_ blocks: [PreviewSummary.Block]) -> [[Placed]] {
        var pages: [[Placed]] = [[]]
        var y = top
        let limit = pageSize.height - bottom
        for (index, block) in blocks.enumerated() {
            let height = self.height(of: block)
            var gap = index == 0 ? 0 : spacing(before: block, after: blocks[index - 1])
            // A section title stays with the block that follows it.
            var needed = height
            if case .section = block, index + 1 < blocks.count {
                needed += spacing(before: blocks[index + 1], after: block) + self.height(of: blocks[index + 1])
            }
            if y + gap + needed > limit, !(pages[pages.count - 1].isEmpty) {
                pages.append([])
                y = top
                gap = 0
            }
            pages[pages.count - 1].append(Placed(block: block, y: y + gap, height: height))
            y += gap + height
        }
        return pages
    }

    static func spacing(before block: PreviewSummary.Block, after previous: PreviewSummary.Block) -> CGFloat {
        switch (previous, block) {
        case (.header, _): return 22
        case (_, .section): return 26
        case (.section, _): return 10
        case (.card, .card): return 10
        case (.file, .file): return 0
        case (_, .footer): return 22
        default: return 12
        }
    }

    // MARK: - Measuring and drawing blocks

    static func height(of block: PreviewSummary.Block) -> CGFloat {
        switch block {
        case .header(let header): return headerLayout(header).height
        case .notice(let title, let body): return noticeHeight(title: title, body: body)
        case .section: return 14
        case .card(let card): return cardLayout(card).height
        case .file: return 46
        case .note(let note): return measure(text(note, size: 10.5, color: Palette.secondary), width: contentWidth)
        case .footer(let footer): return measure(footerText(footer), width: contentWidth - 20)
        }
    }

    static func draw(_ block: PreviewSummary.Block, in rect: CGRect) {
        switch block {
        case .header(let header): drawHeader(header, in: rect)
        case .notice(let title, let body): drawNotice(title: title, body: body, in: rect)
        case .section(let title, let count): drawSection(title: title, count: count, in: rect)
        case .card(let card): drawCard(card, in: rect)
        case .file(let file): drawFile(file, in: rect)
        case .note(let note):
            text(note, size: 10.5, color: Palette.secondary).draw(with: rect, options: drawingOptions)
        case .footer(let footer):
            drawSymbol("arrow.down.doc", size: 11, color: Palette.tertiary, in: CGRect(x: rect.minX, y: rect.minY, width: 14, height: 14))
            footerText(footer).draw(with: CGRect(x: rect.minX + 20, y: rect.minY, width: rect.width - 20, height: rect.height),
                                    options: drawingOptions)
        }
    }

    // Header: a tile with the document symbol, badges, the file name and a one-line summary.

    static let tileSize: CGFloat = 64

    struct HeaderLayout {
        var title: NSAttributedString
        var subtitle: NSAttributedString
        var titleHeight: CGFloat
        var subtitleHeight: CGFloat
        var height: CGFloat
    }

    static func headerLayout(_ header: PreviewSummary.Header) -> HeaderLayout {
        let width = contentWidth - tileSize - 18
        let title = text(header.title, size: 19, weight: .bold, color: Palette.ink, lineBreak: .byCharWrapping)
        let subtitle = text(header.subtitle, size: 12, color: Palette.secondary)
        let titleHeight = measure(title, width: width)
        let subtitleHeight = measure(subtitle, width: width)
        let column = pillHeight + 8 + titleHeight + 3 + subtitleHeight
        return HeaderLayout(title: title, subtitle: subtitle, titleHeight: titleHeight, subtitleHeight: subtitleHeight,
                            height: max(tileSize, column))
    }

    static func drawHeader(_ header: PreviewSummary.Header, in rect: CGRect) {
        let layout = headerLayout(header)
        let tile = CGRect(x: rect.minX, y: rect.minY, width: tileSize, height: tileSize)
        let path = NSBezierPath(roundedRect: tile, xRadius: 15, yRadius: 15)
        NSGradient(starting: Palette.accent, ending: Palette.accentDeep)?.draw(in: path, angle: 90)
        drawSymbol(header.symbol, size: 28, weight: .medium, color: .white, in: tile.insetBy(dx: 14, dy: 14))

        let x = tile.maxX + 18
        var pillX = x
        for badge in header.badges {
            pillX += drawPill(badge, at: CGPoint(x: pillX, y: rect.minY), fill: Palette.accentSoft,
                              color: Palette.accentDeep, weight: .semibold) + 6
        }
        if header.showsUnverified {
            drawPill(PreviewSummary.unverifiedBadge, at: CGPoint(x: pillX, y: rect.minY), fill: Palette.neutralPill,
                     color: Palette.secondary, weight: .semibold, symbol: "info.circle")
        }
        let width = rect.maxX - x
        var y = rect.minY + pillHeight + 8
        layout.title.draw(with: CGRect(x: x, y: y, width: width, height: layout.titleHeight), options: drawingOptions)
        y += layout.titleHeight + 3
        layout.subtitle.draw(with: CGRect(x: x, y: y, width: width, height: layout.subtitleHeight), options: drawingOptions)
    }

    // Notice: the calm status that says what the preview did not do.

    static func noticeHeight(title: String, body: String) -> CGFloat {
        let width = contentWidth - 48
        return 12 + measure(noticeTitle(title), width: width) + 2 + measure(noticeBody(body), width: width) + 12
    }

    static func drawNotice(title: String, body: String, in rect: CGRect) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 10, yRadius: 10)
        Palette.notice.setFill()
        path.fill()
        Palette.noticeBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()
        drawSymbol("info.circle", size: 15, color: Palette.slate, in: CGRect(x: rect.minX + 14, y: rect.minY + 12, width: 18, height: 18))
        let x = rect.minX + 40
        let width = contentWidth - 48
        let titleText = noticeTitle(title)
        let titleHeight = measure(titleText, width: width)
        titleText.draw(with: CGRect(x: x, y: rect.minY + 12, width: width, height: titleHeight), options: drawingOptions)
        let bodyText = noticeBody(body)
        bodyText.draw(with: CGRect(x: x, y: rect.minY + 14 + titleHeight, width: width, height: measure(bodyText, width: width)),
                      options: drawingOptions)
    }

    static func noticeTitle(_ title: String) -> NSAttributedString {
        text(title, size: 12, weight: .semibold, color: Palette.ink)
    }

    static func noticeBody(_ body: String) -> NSAttributedString {
        text(body, size: 11, color: Palette.secondary, lineSpacing: 1.5)
    }

    // Section title: small caps label with a count.

    static func drawSection(title: String, count: Int?, in rect: CGRect) {
        let label = NSMutableAttributedString(attributedString: text(title.uppercased(), size: 10, weight: .semibold,
                                                                     color: Palette.secondary, kern: 0.8))
        if let count {
            label.append(text("  \(count)", size: 10, weight: .semibold, color: Palette.tertiary, kern: 0.8))
        }
        label.draw(with: rect, options: drawingOptions)
        let width = measure(width: label)
        Palette.hairline.setFill()
        CGRect(x: rect.minX + width + 10, y: rect.midY, width: max(0, rect.width - width - 10), height: 0.5).fill()
    }

    // Signature card: avatar, name, chips, then labelled rows.

    static let avatarSize: CGFloat = 40
    static let cardPadding: CGFloat = 16
    static let labelWidth: CGFloat = 104

    struct CardLayout {
        var titleHeight: CGFloat
        var subtitleHeight: CGFloat
        var chipRows: [[(String, CGFloat)]]
        var rowHeights: [CGFloat]
        var height: CGFloat
    }

    static var cardTextWidth: CGFloat { contentWidth - 2 * cardPadding - avatarSize - 14 }

    static func cardLayout(_ card: PreviewSummary.Card) -> CardLayout {
        let width = cardTextWidth
        let titleHeight = measure(cardTitle(card.title), width: width)
        let subtitleHeight = card.subtitle.map { measure(cardSubtitle($0), width: width) + 2 } ?? 0
        var chipRows: [[(String, CGFloat)]] = []
        var lineWidth: CGFloat = .greatestFiniteMagnitude
        for chip in card.chips {
            let chipWidth = pillWidth(chip, weight: .medium)
            if lineWidth + 6 + chipWidth > width {
                chipRows.append([])
                lineWidth = -6
            }
            chipRows[chipRows.count - 1].append((chip, chipWidth))
            lineWidth += 6 + chipWidth
        }
        let rowHeights = card.rows.map { row in
            max(measure(rowLabel(row.label), width: labelWidth), measure(rowValue(row.value), width: width - labelWidth))
        }
        var height = cardPadding + titleHeight + subtitleHeight
        if !chipRows.isEmpty { height += 8 + CGFloat(chipRows.count) * pillHeight + CGFloat(chipRows.count - 1) * 5 }
        if !rowHeights.isEmpty { height += 12 + 1 + 10 + rowHeights.reduce(0, +) + CGFloat(rowHeights.count - 1) * 5 }
        height += cardPadding
        return CardLayout(titleHeight: titleHeight, subtitleHeight: subtitleHeight, chipRows: chipRows,
                          rowHeights: rowHeights, height: max(height, avatarSize + 2 * cardPadding))
    }

    static func drawCard(_ card: PreviewSummary.Card, in rect: CGRect) {
        let layout = cardLayout(card)
        let background = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        Palette.card.setFill()
        background.fill()

        let avatar = CGRect(x: rect.minX + cardPadding, y: rect.minY + cardPadding, width: avatarSize, height: avatarSize)
        Palette.accentSoft.setFill()
        NSBezierPath(ovalIn: avatar).fill()
        if let initials = card.initials {
            let label = text(initials, size: 15, weight: .semibold, color: Palette.accentDeep, alignment: .center)
            let height = measure(label, width: avatarSize)
            label.draw(with: CGRect(x: avatar.minX, y: avatar.midY - height / 2, width: avatarSize, height: height),
                       options: drawingOptions)
        } else {
            drawSymbol(card.symbol ?? "person.fill", size: 17, color: Palette.accentDeep, in: avatar.insetBy(dx: 10, dy: 10))
        }

        let x = avatar.maxX + 14
        let width = cardTextWidth
        var y = rect.minY + cardPadding
        cardTitle(card.title).draw(with: CGRect(x: x, y: y, width: width, height: layout.titleHeight), options: drawingOptions)
        y += layout.titleHeight
        if let subtitle = card.subtitle {
            y += 2
            cardSubtitle(subtitle).draw(with: CGRect(x: x, y: y, width: width, height: layout.subtitleHeight), options: drawingOptions)
            y += layout.subtitleHeight - 2
        }
        if !layout.chipRows.isEmpty {
            y += 8
            for (index, row) in layout.chipRows.enumerated() {
                var chipX = x
                for (chip, _) in row {
                    chipX += drawPill(chip, at: CGPoint(x: chipX, y: y), fill: .white, color: Palette.ink,
                                      weight: .medium, stroke: Palette.hairline) + 6
                }
                y += pillHeight + (index < layout.chipRows.count - 1 ? 5 : 0)
            }
        }
        if !layout.rowHeights.isEmpty {
            y += 12
            Palette.hairline.setFill()
            CGRect(x: x, y: y, width: width, height: 0.5).fill()
            y += 11
            for (row, height) in zip(card.rows, layout.rowHeights) {
                rowLabel(row.label).draw(with: CGRect(x: x, y: y, width: labelWidth, height: height), options: drawingOptions)
                rowValue(row.value).draw(with: CGRect(x: x + labelWidth, y: y, width: width - labelWidth, height: height),
                                         options: drawingOptions)
                y += height + 5
            }
        }
    }

    static func cardTitle(_ title: String) -> NSAttributedString {
        text(title, size: 13.5, weight: .semibold, color: Palette.ink)
    }

    static func cardSubtitle(_ subtitle: String) -> NSAttributedString {
        text(subtitle, size: 11, color: Palette.secondary)
    }

    static func rowLabel(_ label: String) -> NSAttributedString {
        text(label, size: 10.5, color: Palette.secondary)
    }

    static func rowValue(_ value: String) -> NSAttributedString {
        text(value, size: 10.5, color: Palette.ink, lineBreak: .byCharWrapping)
    }

    // File row: the type's icon, the name and a detail line.

    static func drawFile(_ file: PreviewSummary.FileRow, in rect: CGRect) {
        let type = UTType(filenameExtension: file.pathExtension) ?? .data
        let icon = NSWorkspace.shared.icon(for: type)
        icon.draw(in: CGRect(x: rect.minX, y: rect.minY + 7, width: 32, height: 32), from: .zero, operation: .sourceOver,
                  fraction: 1, respectFlipped: true, hints: nil)
        let x = rect.minX + 44
        let width = rect.width - 44
        let name = text(file.name, size: 12, weight: .medium, color: Palette.ink, lineBreak: .byTruncatingMiddle)
        name.draw(with: CGRect(x: x, y: rect.minY + 8, width: width, height: 16), options: drawingOptions)
        text(file.detail, size: 10.5, color: Palette.secondary, lineBreak: .byTruncatingTail)
            .draw(with: CGRect(x: x, y: rect.minY + 25, width: width, height: 14), options: drawingOptions)
        Palette.hairline.setFill()
        CGRect(x: x, y: rect.maxY - 0.5, width: width, height: 0.5).fill()
    }

    static func footerText(_ footer: String) -> NSAttributedString {
        text(footer, size: 10.5, color: Palette.tertiary)
    }

    static func drawPageMark(pageCount: Int, index: Int) {
        var mark = "Prehľad Chevron7"
        if pageCount > 1 { mark += " · \(index + 1)/\(pageCount)" }
        let label = text(mark, size: 8.5, color: Palette.tertiary)
        label.draw(with: CGRect(x: margin, y: pageSize.height - 34, width: contentWidth, height: 12), options: drawingOptions)
    }

    // MARK: - Pills

    static let pillHeight: CGFloat = 19

    static func pillWidth(_ label: String, weight: NSFont.Weight, symbol: String? = nil) -> CGFloat {
        ceil(measure(width: pillText(label, weight: weight, color: Palette.ink))) + 18 + (symbol == nil ? 0 : 14)
    }

    /// Draws a capsule label and returns its width.
    @discardableResult
    static func drawPill(_ label: String, at origin: CGPoint, fill: NSColor, color: NSColor, weight: NSFont.Weight,
                         stroke: NSColor? = nil, symbol: String? = nil) -> CGFloat {
        let width = pillWidth(label, weight: weight, symbol: symbol)
        let rect = CGRect(x: origin.x, y: origin.y, width: width, height: pillHeight)
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: pillHeight / 2, yRadius: pillHeight / 2)
        fill.setFill()
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
        var textX = rect.minX + 9
        if let symbol {
            drawSymbol(symbol, size: 9.5, weight: .semibold, color: color, in: CGRect(x: textX - 1, y: rect.minY + 4, width: 11, height: 11))
            textX += 14
        }
        let label = pillText(label, weight: weight, color: color)
        let height = measure(label, width: .greatestFiniteMagnitude)
        label.draw(with: CGRect(x: textX, y: rect.midY - height / 2, width: width, height: height), options: drawingOptions)
        return width
    }

    static func pillText(_ label: String, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        text(label, size: 9.5, weight: weight, color: color)
    }

    // MARK: - Primitives

    static let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                     lineBreak: NSLineBreakMode = .byWordWrapping, alignment: NSTextAlignment = .natural,
                     kern: CGFloat = 0, lineSpacing: CGFloat = 0) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = lineBreak
        paragraph.alignment = alignment
        paragraph.lineSpacing = lineSpacing
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        if kern != 0 { attributes[.kern] = kern }
        return NSAttributedString(string: string, attributes: attributes)
    }

    static func measure(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(string.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: drawingOptions).height)
    }

    static func measure(width string: NSAttributedString) -> CGFloat {
        ceil(string.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                 options: drawingOptions).width)
    }

    static func drawSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, in box: CGRect) {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            // A hierarchical colour draws the symbol's paths in a PDF context; a palette or
            // the plain template fills the whole image rectangle there (macOS 27.3).
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
        let image = base.withSymbolConfiguration(configuration) ?? base
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height, 1)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let rect = CGRect(x: box.midX - drawn.width / 2, y: box.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
