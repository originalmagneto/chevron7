// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Canonicalizácia ciest pre Java validátor (strict real-path kontrola).
/// Foundation API (resolvingSymlinksInPath / standardizingPath) NEriešia /var → /private/var.
public enum EnginePaths {
    /// Reálny canonical path cez realpath(3) – resolveuje všetky symlinky.
    public static func canonical(_ url: URL) -> URL {
        let path = url.path
        guard !path.isEmpty else { return url }
        if let resolved = resolveExisting(path) {
            return URL(fileURLWithPath: resolved, isDirectory: url.hasDirectoryPath)
        }
        // Neexistujúci cieľ: resolve parent + pripoj posledný komponent.
        let lastComponent = url.lastPathComponent
        let parent = url.deletingLastPathComponent()
        guard let resolvedParent = resolveExisting(parent.path) else { return url }
        var standardized = resolvedParent
        if !standardized.hasSuffix("/") { standardized += "/" }
        return URL(fileURLWithPath: standardized + lastComponent)
    }

    /// The canonical path as the engine receives it, precomposed (NFC). The engine
    /// names a data object after its path, and realpath(3) and `URL.path` both hand
    /// back the name decomposed (NFD) as Foundation stored it, so a ZaKo PDF/A called
    /// "zálož.pdf" went into the ASiC-E as NFD while the clause's NewDocumentName
    /// stayed NFC (2026-12-10). APFS and HFS+ look names up
    /// normalization-insensitively, so the precomposed path opens the same file.
    /// Only a String keeps it: a file URL built from it decomposes the name again.
    public static func canonicalPath(_ url: URL) -> String {
        canonical(url).path.precomposedStringWithCanonicalMapping
    }

    private static func resolveExisting(_ path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buffer) != nil else { return nil }
        let resolved = String(cString: buffer)
        var isDirectory = ObjCBool(false)
        if FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory),
           isDirectory.boolValue, !path.hasSuffix("/"), !resolved.hasSuffix("/") {
            return resolved
        }
        return resolved
    }
}
