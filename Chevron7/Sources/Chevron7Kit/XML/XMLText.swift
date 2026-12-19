// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// The one XML text and attribute escape in Chevron7Kit. Escapes `& < > "`.
/// Single quotes stay literal, which is valid in element text and in
/// double-quoted attributes, and keeps signed XML (XAdES) equal to its
/// canonical form. `scripts/lint-single-xml-escape.sh` rejects a second copy.
enum XMLText {
    static func escape(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for character in value {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.append(character)
            }
        }
        return result
    }
}
