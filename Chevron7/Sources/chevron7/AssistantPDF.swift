import Foundation
import Chevron7Integration

/// Only the helper's sibling runtime can process scoped snapshots. Never send a document to a chat.
actor AssistantPDF {
    func run(file: String, output: String?, roots: [String]) throws -> JSONValue {
        guard [file, output].compactMap({ $0 }).allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 4096 }),
              !roots.isEmpty, file.lowercased().hasSuffix(".pdf"), output?.lowercased().hasSuffix(".pdf") != false,
              let helper = Bundle.main.executableURL else {
            throw IntegrationError(code: "INVALID_ARGUMENTS", message: "Expected PDF paths in a permitted folder.")
        }
        try Task.checkCancellation()
        let scope = try IntegrationFileScope(roots: roots.map { URL(fileURLWithPath: $0) })
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let input = try scope.snapshot(path: file, in: work)
        let reservation = try output.map { try scope.reserveOutput(path: $0) }
        defer { reservation?.discard() }
        let staged = work.appendingPathComponent("converted.pdf")
        let contents = helper.deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = contents.appendingPathComponent("runtime/bin/java")
        process.currentDirectoryURL = work
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": work.path, "TMPDIR": work.path]
        let app = contents.appendingPathComponent("app").path
        process.arguments = ["-Xmx512m", "-Djava.awt.headless=true", "-Duser.home=" + work.path, "-Djava.io.tmpdir=" + work.path,
                             "-cp", app + "/autogram.jar:" + app + "/dependency-jars/*",
                             "digital.slovensko.autogram.core.AssistantPdfa", input.url.path]
            + (output == nil ? [] : [staged.path, "/System/Library/ColorSync/Profiles/sRGB Profile.icc"])
        let report = work.appendingPathComponent("facts.json")
        try Data().write(to: report)
        let handle = try FileHandle(forWritingTo: report)
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            throw IntegrationError(code: "ENGINE_UNAVAILABLE", message: "Use the helper bundled with Chevron7 1.36 or later.")
        }
        let deadline = ContinuousClock.now + .seconds(90)
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline {
                process.terminate()
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                try Task.checkCancellation()
                throw IntegrationError(code: "TIMEOUT", message: "PDF/A processing timed out.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        switch process.terminationStatus {
        case 0: break
        case 4: throw IntegrationError(code: "REVIEW_REQUIRED", message: "Protected PDF, signature, form or attachment. Keep the original and review in Chevron7.")
        case 3: throw IntegrationError(code: "PDFA_FAILED", message: "The copy failed PDF/A-2b or page count checks. No file published.")
        default: throw IntegrationError(code: "PDF_UNREADABLE", message: "Cannot check this PDF with the installed engine.")
        }
        var result = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: report))
        result["input"] = input.json
        if let reservation {
            guard result["matches2b"]?.bool == true else {
                throw IntegrationError(code: "PDFA_FAILED", message: "Missing validation result.")
            }
            try reservation.write(IntegrationFileScope(roots: [work.resolvingSymlinksInPath()]).read(path: staged.path, maxBytes: IntegrationLimits.maximumOutputBytes))
            try Task.checkCancellation()
            result["output"] = try reservation.publish().json
        }
        return .object(result)
    }
}
