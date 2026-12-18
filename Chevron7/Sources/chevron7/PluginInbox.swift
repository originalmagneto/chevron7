// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Integration
import UniformTypeIdentifiers

/// The host can request a picker, but cannot supply a path to import.
struct PluginInbox: Sendable {
    let directory: URL
    static let extensions = ["pdf", "asice", "sce", "asics", "scs"]

    init(home: URL) {
        // Never resolve the final component into a different grant.
        directory = home.resolvingSymlinksInPath().appendingPathComponent("Chevron7-MCP", isDirectory: true)
    }

    func check(allowMissing: Bool = false) throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, allowMissing, errno == ENOENT { return }
        guard fd >= 0 else { throw CLIOptions.invalid("Cannot open ~/Chevron7-MCP. Symlinks are not allowed.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700,
              !Self.hasAdditionalAccess(fd) else {
            throw CLIOptions.invalid("~/Chevron7-MCP must be your private directory (mode 700, no additional ACL grants).")
        }
    }

    // macOS may inherit access grants even when the POSIX mode is 0700.
    private static func hasAdditionalAccess(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var position = ACL_FIRST_ENTRY
        while acl_get_entry(acl, Int32(position.rawValue), &entry) == 0 {
            var tag = ACL_UNDEFINED_TAG
            guard let entry, acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else { return true }
            position = ACL_NEXT_ENTRY
        }
        return errno != EINVAL
    }

    func importSelection(_ selection: URL?) throws -> JSONValue {
        guard let selection else { throw IntegrationError(code: "USER_CANCELLED", message: "Document selection cancelled.") }
        guard selection.isFileURL, Self.extensions.contains(selection.pathExtension.lowercased()) else {
            throw CLIOptions.invalid("Select a local PDF or ASiC file.")
        }
        try Task.checkCancellation()
        let source = selection.deletingLastPathComponent().resolvingSymlinksInPath()
        let input = try IntegrationFileScope(roots: [source]).read(path: selection.path)
        try Task.checkCancellation()
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST {
            throw IntegrationError(code: "FILE_ACCESS", message: "Cannot create ~/Chevron7-MCP.")
        }
        try check()
        let scope = try IntegrationFileScope(roots: [directory])
        let target: URL
        if scope.contains(source) {
            target = source.appendingPathComponent(selection.lastPathComponent)
        } else {
            let name = IntegrationFileScope.sanitizedName(selection.lastPathComponent)
            let reservation: IntegrationOutputReservation
            do {
                reservation = try scope.reserveOutput(path: directory.appendingPathComponent(name).path)
            } catch let error as IntegrationError where error.code == "OUTPUT_EXISTS" {
                let unique = String(UUID().uuidString.prefix(8)) + "-" + name
                reservation = try scope.reserveOutput(path: directory.appendingPathComponent(unique).path)
            }
            defer { reservation.discard() }
            try reservation.write(input)
            try Task.checkCancellation()
            target = try reservation.publish().url
        }
        return .object(["file": .string(target.path), "byteCount": .number(Double(input.count)),
                        "copied": .bool(!scope.contains(source))])
    }
}

@MainActor
enum PluginDocumentPicker {
    static let childArgument = "--choose-document-panel"
    private static var busy = false

    // AppKit can end a command-line process when the last modal window closes.
    // Keep that lifecycle out of the long-running MCP server and its XPC session.
    static func choose() async throws -> URL? {
        guard !busy else { throw IntegrationError(code: "BUSY", message: "A document picker is already open.") }
        try Task.checkCancellation()
        busy = true
        defer { busy = false }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [childArgument]
        child.standardOutput = pipe
        child.standardInput = FileHandle.nullDevice
        let unavailable = IntegrationError(code: "UNAVAILABLE", message: "Could not open the macOS document picker.")
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                child.terminationHandler = { process in
                    continuation.resume(returning: process.terminationStatus)
                }
                do {
                    try child.run()
                    if Task.isCancelled, child.isRunning { child.terminate() }
                } catch {
                    continuation.resume(throwing: unavailable)
                }
            }
        } onCancel: {
            if child.isRunning { child.terminate() }
        }
        try Task.checkCancellation()
        if status == 5 { return nil }
        guard status == 0, let data = try pipe.fileHandleForReading.readToEnd(),
              let path = String(data: data, encoding: .utf8), path.hasPrefix("/"),
              !path.utf8.contains(0) else { throw unavailable }
        return URL(fileURLWithPath: path)
    }

    /// The child has a private pipe, never the MCP standard streams.
    static func runPanel() -> Never {
        signal(SIGTERM, SIG_DFL)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = NSOpenPanel()
        panel.title = "Chevron7"
        panel.message = "Vyberte PDF alebo ASiC pre asistenta. Kópia zostane v priečinku Chevron7-MCP v domovskom priečinku. Výberom nič nepodpíšete."
        panel.prompt = "Vybrať pre asistenta"
        panel.allowedContentTypes = PluginInbox.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        app.activate()
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else { exit(5) }
        FileHandle.standardOutput.write(Data(url.path.utf8))
        exit(0)
    }
}
