import Foundation

enum DocumentInput {
    static let maxBytes = 32 * 1024 * 1024
    enum Failure: Error { case file, size, name, invalid }

    static func checkedName(_ name: String, extensions: [String] = ["pdf"]) throws -> String {
        let parts = name as NSString
        guard name.utf8.count <= 255, extensions.contains(parts.pathExtension.lowercased()),
              !parts.deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              }) else { throw Failure.name }
        return name
    }

    static func exportName(_ name: String, stamped: Bool) -> String { signedName(name, stamped: stamped, limit: 208) }

    /// AirDrop to a Mac can fail on an accented name that is already in Downloads, so the time makes it unique.
    static func sharedName(_ name: String, stamped: Bool, at date: Date) -> String {
        signedName(name, stamped: stamped, limit: 190, ending: time(date))
    }

    /// Follows a name, so it starts with a space.
    static func time(_ date: Date) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = " yyyy-MM-dd HH.mm"
        return time.string(from: date)
    }

    /// A file name without its extension, in at most `limit` bytes.
    static func shortened(_ stem: String, limit: Int) -> String {
        var stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.utf8.count > limit { stem.removeLast() }
        return stem.isEmpty || stem.hasPrefix(".") ? "Dokument" : stem
    }

    private static func signedName(_ name: String, stamped: Bool, limit: Int, ending: String = "") -> String {
        let parts = name as NSString
        return shortened(parts.deletingPathExtension, limit: limit) + (stamped ? " - podpísané" : " - podpísané bez pečiatky") + ending + "."
            + (parts.pathExtension.lowercased() == "pdf" ? "pdf" : "asice")
    }

    /// Take one bounded snapshot. Never retain a provider URL as the signing input.
    static func snapshot(_ url: URL, extensions: [String] = ["pdf"]) throws -> (String, Data) {
        guard url.isFileURL else { throw Failure.file }
        let name = try checkedName(url.lastPathComponent, extensions: extensions)
        let active = url.startAccessingSecurityScopedResource()
        defer { if active { url.stopAccessingSecurityScopedResource() } }
        var result: Result<Data, Error> = .failure(Failure.file)
        var problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &problem) { file in
            result = Result {
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.file }
                guard let size = info.fileSize, (1...maxBytes).contains(size) else { throw Failure.size }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var bytes = Data(capacity: size)
                while let chunk = try handle.read(upToCount: min(1_048_576, maxBytes + 1 - bytes.count)),
                      !chunk.isEmpty {
                    bytes.append(chunk)
                    guard bytes.count <= maxBytes else { throw Failure.size }
                }
                guard bytes.count == size else { throw Failure.file }
                return bytes
            }
        }
        guard problem == nil else { throw Failure.file }
        return try (name, result.get())
    }
}
