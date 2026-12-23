import Foundation

/// Only a reviewed immutable snapshot can be passed to the signing flow.
struct PDFReview: Sendable {
    let inspection: SignatureInspection
    let restriction: String?
    static let empty = PDFReview(inspection: .init(entries: []), restriction: nil)

    var hasSignatures: Bool { !inspection.entries.isEmpty }
    var maySign: Bool { restriction == nil }

    static func prepare(_ data: Data) throws -> Self {
        // Fast path for a normal static document. No content is sent to a service.
        do {
            _ = try LocalPDF(source: data)
            return .empty
        } catch LocalPDF.Failure.signedOrForm {
            try LocalPDF.checkInspectionSafety(data)
        }
        let info = try SignatureInspection.read(data)
        guard !info.entries.isEmpty else { throw LocalPDF.Failure.signedOrForm }
        let restriction: String?
        if info.entries.contains(where: { $0.integrity == .mismatch }) {
            restriction = "Podpis alebo pečiatka v PDF nesedí s dokumentom. Môžete ho iba prezerať."
        } else if !info.canAppend {
            restriction = "Celistvosť všetkých podpisov a pečiatok sa nepodarilo skontrolovať. PDF môžete iba prezerať."
        } else {
            do {
                let plan = try LocalPDF(source: data, allowAdditionalSignature: true)
                guard plan.previousSignatureCount == info.entries.count else { throw LocalPDF.Failure.changed }
                restriction = nil
            } catch {
                restriction = "Štruktúra alebo obmedzenia tohto PDF neumožňujú pridať podpis v iPhone."
            }
        }
        return PDFReview(inspection: info, restriction: restriction)
    }

    func signingPDF(_ data: Data) throws -> LocalPDF {
        guard maySign else { throw LocalPDF.Failure.signedOrForm }
        let pdf = try LocalPDF(source: data, allowAdditionalSignature: hasSignatures)
        guard pdf.previousSignatureCount == inspection.entries.count else { throw LocalPDF.Failure.changed }
        return pdf
    }
}
