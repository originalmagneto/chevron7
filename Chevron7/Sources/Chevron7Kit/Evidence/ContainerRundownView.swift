// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// The summary of a signed file for the narrow column Finder shows beside a selected file:
/// what it is, who signed it and when, and the files inside. The same text as the summary
/// page (`PreviewSummary`), laid out to be read at 250 points instead of on an A4 page. Like
/// that page it never claims validity: no green, no seal, no shield.
public struct ContainerRundownView: View {
    /// Below this width the pages of the documents would be unreadable, so only this is shown.
    public static let widestColumn: CGFloat = 460

    private let summary: PreviewSummary

    public init(summary: PreviewSummary) {
        self.summary = summary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(summary.blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, previous: index > 0 ? summary.blocks[index - 1] : nil)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: PreviewSummary.Block, previous: PreviewSummary.Block?) -> some View {
        switch block {
        case .header(let header):
            VStack(spacing: 8) {
                Image(systemName: header.symbol)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .accessibilityHidden(true)
                Text(header.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.middle)
                Text(header.subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text((header.badges + (header.showsUnverified ? [PreviewSummary.unverifiedBadge] : []))
                    .joined(separator: " · "))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        case .notice(let title, let body):
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: "info.circle")
                    .font(.callout.weight(.semibold))
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        case .section(let title, let count):
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let count {
                    Text("\(count)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
        case .card(let card):
            self.card(card)
        case .file(let file):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: Self.symbol(for: file.pathExtension))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name)
                        .font(.callout)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(file.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        case .note(let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        case .footer:
            // "The pages follow" belongs to the page layout; here nothing follows.
            EmptyView()
        }
    }

    private func card(_ card: PreviewSummary.Card) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                Group {
                    if let initials = card.initials {
                        Text(initials).font(.caption.weight(.semibold))
                    } else {
                        Image(systemName: card.symbol ?? "person.fill").font(.caption)
                    }
                }
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title)
                        .font(.callout.weight(.semibold))
                    if let subtitle = card.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !card.chips.isEmpty {
                        Text(card.chips.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(Array(card.rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(row.value)
                        .font(.caption)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    static func symbol(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "pdf": "doc.richtext"
        case "xml", "xdcf": "list.bullet.rectangle"
        case "png", "jpg", "jpeg", "tif", "tiff", "heic": "photo"
        case "asice", "sce", "zip": "shippingbox"
        default: "doc.text"
        }
    }
}
