// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import SwiftUI

/// "Poslať" with the system's own menu. It sits in the window toolbar, because one more
/// button in a bottom bar would widen the smallest window.
struct SendToolbarItem: ToolbarContent {
    let files: [URL]

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            ShareLink(items: files) { Label("Poslať", systemImage: "square.and.arrow.up") }
                .help("Poslať cez Mail, AirDrop alebo inú aplikáciu")
                .disabled(files.isEmpty)
        }
    }
}

extension View {
    /// Drags the file out as a copy. A move would take the original out of its folder, and a drop
    /// back into Chevron7 would open the finished file and close its result.
    @ViewBuilder func fileDrag(_ file: URL?) -> some View {
        if let file {
            draggable(file).dragConfiguration(DragConfiguration(
                operationsWithinApp: .init(allowCopy: false),
                operationsOutsideApp: .init(allowCopy: true, allowMove: false)))
        } else {
            self
        }
    }
}
