import Foundation
import Chevron7Integration

/// Verification is separate from delivery. Never turn a failed check into another signature.
actor OutputVerification {
    private var reports = [String: JSONValue]()

    func checked(_ response: IntegrationResponse,
                 validate: @Sendable (String) async throws -> IntegrationResponse) async -> IntegrationResponse {
        guard response.ok, var job = response.result?.object, job["state"]?.string == "completed",
              var signed = job["result"]?.object, signed["signed"]?.bool == true,
              let path = signed["output"]?["path"]?.string,
              let digest = signed["output"]?["sha256"]?.string, !digest.isEmpty else { return response }
        let report: JSONValue
        if let saved = reports[digest] {
            report = saved
        } else if let answer = try? await validate(path), answer.ok,
                  let facts = answer.result, facts["input"]?["sha256"]?.string == digest {
            report = facts
            if reports.count >= IntegrationLimits.maximumJobs { reports.removeAll() }
            reports[digest] = facts
        } else {
            report = .object(["validationState": .string("indeterminate"),
                              "validationPerformed": .bool(false),
                              "validationError": .string("OUTPUT_CHANGED_OR_UNAVAILABLE")])
        }
        signed["verification"] = report
        signed["validation"] = report["validationState"] ?? .string("indeterminate")
        job["result"] = .object(signed)
        return IntegrationResponse(requestId: response.requestId, result: .object(job))
    }
}
