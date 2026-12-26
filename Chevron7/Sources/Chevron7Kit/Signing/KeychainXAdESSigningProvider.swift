// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation
import Security
import CryptoKit

public final class KeychainXAdESSigningProvider: QualifiedSigningProviding, @unchecked Sendable {
    public init() {}

    public func availableIdentities() async -> [SigningIdentityInfo] {
        KeychainIdentityScanner.scanAll()
    }

    public func resolveIdentities(pin: String) async -> [SigningIdentityInfo]? {
        let identities = await availableIdentities()
        return identities.isEmpty ? nil : identities
    }

    public func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        switch Self.priorFieldStatus(in: request) {
        case .clear:
            break
        case .incomplete:
            throw SigningError.signingFailed(
                "V PDF sa nepodarilo skontrolovať všetky podpisové polia. Skontrolujte dokument a použite úplnú verziu Chevron7 s podpisovým modulom.")
        case .existingForm:
            throw SigningError.signingFailed(
                "PDF obsahuje formulár. Pri podpise cez Kľúčenku by sa mohli stratiť jeho polia alebo nastavenia. Použite úplnú verziu Chevron7 s podpisovým modulom.")
        case .filledForm:
            throw SigningError.signingFailed(
                "PDF obsahuje vyplnený formulár. Pri podpise cez Kľúčenku by sa vyplnené polia mohli prestať zobrazovať. Použite úplnú verziu Chevron7 s podpisovým modulom.")
        case .populated:
            throw SigningError.signingFailed(
                "PDF už obsahuje podpis. Ďalší podpis pridajte v úplnej verzii Chevron7 s podpisovým modulom, aby sa zachovali všetky podpisy.")
        }

        let identities = await availableIdentities()
        guard let identity = identities.first(where: { $0.id == request.identityID }) else {
            throw SigningError.identityUnavailable
        }

        var tsaURL: URL?
        if request.includeTimestamp,
           let urlString = request.tsaURL, !urlString.isEmpty {
            tsaURL = URL(string: urlString)
            if tsaURL?.scheme == nil { throw SigningError.timestampFailed }
        }

        let signer: RawSigner
        let certificateDER: Data
        let summary = identity.label

        if let certHex = identity.pkcs11CertSHA256Hex {
            let pin = request.pin ?? ""
            guard !pin.isEmpty else { throw PKCS11Error.loginFailed(0xA0) }
            guard let remote = PKCS11BridgeClient.listIdentities().first(where: { $0.certSHA256Hex == certHex }) else {
                throw SigningError.identityUnavailable
            }
            guard let cert = SecCertificateCreateWithData(nil, remote.certificateDER as CFData) else {
                throw XAdESError.certificateUnavailable
            }
            certificateDER = remote.certificateDER
            signer = .pkcs11(certSHA256Hex: certHex,
                             isRSA: remote.isRSA,
                             pin: pin)
            _ = identity.pkcs11IsRSA
        } else {
            guard let resolved = KeychainIdentityScanner.resolveIdentityPair(id: request.identityID) else {
                throw SigningError.identityUnavailable
            }
            certificateDER = Data(SecCertificateCopyData(resolved.certificate) as Data)
            signer = .secKey(resolved.privateKey)
        }

        switch request.outputFormat {
        case .embeddedPAdES:
            let signedPDF = try await PAdESSigner().sign(
                pdf: request.pdfData,
                certificateDER: certificateDER,
                signer: signer,
                includeTimestamp: request.includeTimestamp,
                tsaURL: tsaURL,
                timestampFallbacks: request.timestampFallbacks(signsXAdES: false),
                stamp: request.visualStamp)
            return SignedConversionResult(
                pdfData: signedPDF,
                asicData: nil,
                signedAt: Date(),
                signatureLabel: "PAdES-B/T: \(summary)",
                isLegallyBinding: true)
        case .attachedASIC:
            return try await signASIC(request: request,
                                      certificate: certificateDER,
                                      signer: signer,
                                      summary: summary,
                                      tsaURL: tsaURL)
        }
    }

    private func signASIC(request: SigningRequest, certificate: Data, signer: RawSigner,
                          summary: String, tsaURL: URL?) async throws -> SignedConversionResult {
        var payload = request.extraFiles
            .filter { $0.path != "mimetype" && !$0.path.hasPrefix("META-INF/") }
            .sorted { $0.path < $1.path }
        if payload.isEmpty, !request.pdfData.isEmpty {
            payload = [ASiCEPackager.Entry(path: "dokument.pdf", data: request.pdfData)]
        }

        let dataObjects = payload.map { entry in
            XAdESSigner.DataObject(uri: entry.path,
                                   mimeType: ASiCEPackager.mediaType(forPath: entry.path),
                                   data: entry.data)
        }
        guard !dataObjects.isEmpty else {
            throw SigningError.signingFailed("Kontajner neobsahuje žiadne dáta na podpis.")
        }

        guard let certificate = SecCertificateCreateWithData(nil, certificate as CFData) else {
            throw XAdESError.certificateUnavailable
        }

        let result = try await XAdESSigner().sign(dataObjects: dataObjects,
                                                  certificate: certificate,
                                                  signer: signer,
                                                  includeTimestamp: request.includeTimestamp,
                                                  tsaURL: tsaURL,
                                                  timestampFallbacks: request.timestampFallbacks(signsXAdES: true))

        var files: [ASiCEPackager.Entry] = [
            ASiCEPackager.Entry(path: "mimetype",
                                data: Data(ASiCEPackager.asicMimeType.utf8),
                                storeUncompressed: true)
        ]
        files.append(contentsOf: payload)
        let manifestEntries = payload.map { (path: $0.path, mediaType: ASiCEPackager.mediaType(forPath: $0.path)) }
        files.append(ASiCEPackager.Entry(path: "META-INF/manifest.xml",
                                         data: Data(ASiCEPackager.manifestXML(entries: manifestEntries).utf8)))
        files.append(ASiCEPackager.Entry(path: "META-INF/signatures001.xml",
                                         data: Data(result.signatureXML.utf8)))

        let asic = try ASiCEPackager().package(files: files)

        return SignedConversionResult(
            pdfData: request.pdfData,
            asicData: asic,
            signedAt: Date(),
            signatureLabel: "KEP XAdES-B/T: \(summary)",
            isLegallyBinding: true,
            timestampGenTime: result.timestampGenTime,
            timestampToken: nil)
    }

    enum PriorFieldStatus { case clear, populated, filledForm, existingForm, incomplete }

    // The local writer replaces AcroForm.Fields. Inspect the active form tree rather
    // than matching a /ByteRange token in page text or an empty signature widget.
    static func priorFieldStatus(in request: SigningRequest) -> PriorFieldStatus {
        guard request.outputFormat == .embeddedPAdES else { return .clear }
        guard let source = CGDataProvider(data: request.pdfData as CFData),
              let document = CGPDFDocument(source), document.isUnlocked else { return .incomplete }
        return withExtendedLifetime(document) {
            guard let catalog = document.catalog else { return .incomplete }
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form else {
                return CGPDFDictionaryGetObject(catalog, "AcroForm", nil) ? .incomplete : .clear
            }
            guard CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return .incomplete }
            return inspect(fields, byteCount: request.pdfData.count)
        }
    }

    private static func inspect(_ fields: CGPDFArrayRef, byteCount: Int) -> PriorFieldStatus {
        // Field type and value are inheritable. Keep the dictionary owning /V so the
        // value is read with the resolved type, even if they occur at different levels.
        var pending: [(CGPDFArrayRef, String?, CGPDFDictionaryRef?)] = [(fields, nil, nil)]
        var visited = Set<CGPDFDictionaryRef>()
        var remaining = 100_000
        // The writer appends a second AcroForm even when Fields is empty. Keep
        // inspecting so filled forms and prior signatures get specific guidance.
        var result = PriorFieldStatus.existingForm
        while let (nodes, inheritedType, inheritedValue) = pending.popLast() {
            for index in 0..<CGPDFArrayGetCount(nodes) {
                guard remaining > 0 else { return .incomplete }
                remaining -= 1
                var field: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(nodes, index, &field), let field else { return .incomplete }
                guard visited.insert(field).inserted else { continue }
                var type: UnsafePointer<CChar>?
                let kind: String?
                if CGPDFDictionaryGetName(field, "FT", &type), let type {
                    kind = String(cString: type)
                } else {
                    kind = inheritedType
                }
                let owner = CGPDFDictionaryGetObject(field, "V", nil) ? field : inheritedValue
                // A widget inheriting both properties has already been checked with its parent.
                if let owner, owner == field || kind != inheritedType {
                    if kind == "Sig", hasSignatureValue(owner, byteCount: byteCount) { return .populated }
                    // Continue looking for an existing signature, which takes precedence.
                    if hasFormValue(owner, kind: kind) { result = .filledForm }
                }
                var kids: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids {
                    pending.append((kids, kind, owner))
                } else if CGPDFDictionaryGetObject(field, "Kids", nil) {
                    return .incomplete
                }
            }
        }
        return result
    }

    private static func hasFormValue(_ field: CGPDFDictionaryRef, kind: String?) -> Bool {
        switch kind {
        case "Tx", "Ch":
            var text: CGPDFStringRef?
            if CGPDFDictionaryGetString(field, "V", &text), let text {
                return hasText(text)
            }
            var options: CGPDFArrayRef?
            guard kind == "Ch", CGPDFDictionaryGetArray(field, "V", &options), let options else { return false }
            for index in 0..<CGPDFArrayGetCount(options) {
                if CGPDFArrayGetString(options, index, &text), let text, hasText(text) {
                    return true
                }
            }
            return false
        case "Btn":
            var selection: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(field, "V", &selection), let selection else { return false }
            return String(cString: selection) != "Off"
        default:
            return false
        }
    }

    private static func hasText(_ text: CGPDFStringRef) -> Bool {
        let count = CGPDFStringGetLength(text)
        guard count > 0 else { return false }
        // A byte order mark alone is an empty field. Avoid decoding the full contents of long fields.
        guard count <= 3, let decoded = CGPDFStringCopyTextString(text) else { return true }
        return CFStringGetLength(decoded) > 0
    }

    // Structural presence only. Verification and trust decisions belong to the validator.
    private static func hasSignatureValue(_ field: CGPDFDictionaryRef, byteCount: Int) -> Bool {
        var value: CGPDFDictionaryRef?
        var range: CGPDFArrayRef?
        var contents: CGPDFStringRef?
        guard CGPDFDictionaryGetDictionary(field, "V", &value), let value,
              CGPDFDictionaryGetArray(value, "ByteRange", &range), let range,
              CGPDFDictionaryGetString(value, "Contents", &contents), let contents,
              let bytes = CGPDFStringGetBytePtr(contents) else { return false }

        let count = CGPDFArrayGetCount(range)
        guard count >= 4, count.isMultiple(of: 2) else { return false }
        var end = 0
        for index in stride(from: 0, to: count, by: 2) {
            var start = 0, length = 0
            guard CGPDFArrayGetInteger(range, index, &start), start <= byteCount,
                  index == 0 ? start == 0 : start > end,
                  CGPDFArrayGetInteger(range, index + 1, &length),
                  length > 0, length <= byteCount - start else { return false }
            end = start + length
        }
        return UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(contents)).contains { $0 != 0 }
    }
}
