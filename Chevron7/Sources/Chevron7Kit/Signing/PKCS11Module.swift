// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Security
import CryptoKit

public enum PKCS11Error: LocalizedError, Sendable {
    case moduleNotFound
    case initializeFailed(UInt64)
    case sessionFailed(UInt64)
    case loginFailed(UInt64)
    case signFailed(UInt64)
    case attributeFailed(UInt64)
    case unsupportedMechanism

    public var errorDescription: String? {
        switch self {
        case .moduleNotFound: return "PKCS#11 modul eID nebol nájdený — nainštaluj eID middleware."
        case .initializeFailed(let rv): return "Inicializácia PKCS#11 zlyhala (0x\(String(rv, radix: 16)))."
        case .sessionFailed(let rv): return "Nepodarilo sa otvoriť session ku karte (0x\(String(rv, radix: 16)))."
        case .loginFailed(let rv): return "Prihlásenie na kartu zlyhalo (0x\(String(rv, radix: 16))) — skontroluj PIN."
        case .signFailed(let rv): return "Podpisovanie na karte zlyhalo (0x\(String(rv, radix: 16)))."
        case .attributeFailed(let rv): return "Čítanie objektu z karty zlyhalo (0x\(String(rv, radix: 16)))."
        case .unsupportedMechanism: return "Karta nepodporuje požadovaný podpisový mechanizmus."
        }
    }
}

public struct PKCS11Identity: Sendable {
    public var modulePath: String
    public var slotID: UInt64
    public var tokenLabel: String
    public var certificateDER: Data
    public var privateKeyHandle: UInt64
    public var isRSA: Bool
    public var subjectSummary: String
    public var issuerSummary: String
    public var isMandateCertificate: Bool
    public var isQualified: Bool
}

public final class PKCS11Module: @unchecked Sendable {
    public let path: String
    private let handle: UnsafeMutableRawPointer
    // Object handles belong to the session that found them. Keep one per reader.
    private var sessions: [UInt64: UInt64] = [:]
    private var loggedInSessions: Set<UInt64> = []
    private let lock = NSLock()

    public static let candidatePaths = [
        CardDriver.eIDKlient.libraryPath,
        "/opt/homebrew/lib/opensc-pkcs11.so",
        "/opt/homebrew/lib/onepin-opensc-pkcs11.so",
        "/Library/AWP/lib/libOcsCryptoki.dylib",
        "/Library/AWP/lib/libOcsPKCS11Wrapper.dylib",
        "/Library/Frameworks/GemaltoIDGo800PKCS11.framework/GemaltoIDGo800PKCS11",
        "/usr/local/lib/libidemiapkcs11.dylib",
        "/Library/OpenSC/lib/onepin-opensc-pkcs11.so",
        "/usr/local/lib/onepin-opensc-pkcs11.so",
        "/usr/lib/softhsm/libsofthsm2.so"
    ]

    // Use the CryptoTokenKit class ID for driver order only, never as an identity.
    static func discoveryPaths(tokenIDs: [String]) -> [String] {
        let ica = "cz.ica.securestore.ICATokenApp.ICAToken:"
        guard !tokenIDs.isEmpty, tokenIDs.allSatisfy({ $0.hasPrefix(ica) }) else {
            return candidatePaths
        }
        return [CardDriver.icaSecureStore.libraryPath]
            + candidatePaths.filter { $0 != CardDriver.eIDKlient.libraryPath }
    }

    public static func available() -> PKCS11Module? {
        if let override = ProcessInfo.processInfo.environment["PKCS11_MODULE_PATH"],
           FileManager.default.fileExists(atPath: override) {
            return PKCS11Module(path: override)
        }
        var fallback: PKCS11Module?
        let paths = discoveryPaths(tokenIDs: KeychainIdentityScanner.connectedTokenIDs())
        for path in paths where FileManager.default.fileExists(atPath: path) {
            guard let module = PKCS11Module(path: path) else { continue }
            if !module.slotsWithTokens().isEmpty { return module }
            if fallback == nil { fallback = module }
        }
        return fallback
    }

    public init?(path: String) {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(handle, "C_GetFunctionList") else { return nil }
        let getFunctionList = unsafeBitCast(symbol,
            to: (@convention(c)(UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> UInt64).self)
        var listPtr: UnsafeMutableRawPointer?
        guard getFunctionList(&listPtr) == 0, listPtr != nil else {
            dlclose(handle); return nil
        }
        self.path = path
        self.handle = handle

        let initialize: (@convention(c)(UnsafeMutableRawPointer?) -> UInt64) =
            unsafeBitCast(dlsym(handle, "C_Initialize"), to: (@convention(c)(UnsafeMutableRawPointer?) -> UInt64).self)

        var initArgs = CKInitializeArgs(
            createMutex: nil, destroyMutex: nil, lockMutex: nil, unlockMutex: nil,
            flags: 0x2, reserved: nil)
        let rvNoArgs = initialize(nil)
        var rv = rvNoArgs
        if rvNoArgs != 0 {
            rv = withUnsafeMutableBytes(of: &initArgs) { raw in
                initialize(UnsafeMutableRawPointer(mutating: raw.baseAddress!))
            }
        }
        guard rv == 0 || rv == 0x191 else { dlclose(handle); return nil }
        Thread.sleep(forTimeInterval: 0.3)
    }

    deinit {
        typealias SessionCall = @convention(c) (UInt64) -> UInt64
        for session in sessions.values {
            if loggedInSessions.contains(session) {
                _ = cfunc("C_Logout", as: SessionCall.self)(session)
            }
            _ = cfunc("C_CloseSession", as: SessionCall.self)(session)
        }
        dlclose(handle)
    }

    private func cfunc<T>(_ name: String, as: T.Type) -> T {
        guard let symbol = dlsym(handle, name) else {
            fatalError("PKCS#11 modul neexportuje \(name)")
        }
        return unsafeBitCast(symbol, to: T.self)
    }

    // MARK: - Slots & tokens

    public func slotsWithTokens() -> [UInt64] {
        typealias GetSlotList = @convention(c)(UInt8, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>) -> UInt64
        let getSlotList: GetSlotList = cfunc("C_GetSlotList", as: GetSlotList.self)
        var count: UInt64 = 0
        if ProcessInfo.processInfo.environment["PKCS11_DEBUG"] != nil { fputs("PKCS11: C_GetSlotList count\n", stderr) }
        guard getSlotList(1, nil, &count) == 0, count > 0 else { return [] }
        if ProcessInfo.processInfo.environment["PKCS11_DEBUG"] != nil { fputs("PKCS11: slotov: \(count)\n", stderr) }
        var slots = [UInt64](repeating: 0, count: Int(count))
        guard getSlotList(1, &slots, &count) == 0 else { return [] }
        return Array(slots[0..<Int(count)])
    }

    // C_OpenSession takes both an application context and a notification callback
    // before the output handle. Leaving out either argument corrupts the call.
    private typealias OpenSession = @convention(c) (
        UInt64, UInt64, UnsafeMutableRawPointer?, UnsafeRawPointer?, UnsafeMutablePointer<UInt64>
    ) -> UInt64

    public func debugSlotReport() -> String {
        typealias GetSlotList = @convention(c)(UInt8, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>) -> UInt64
        typealias GetTokenInfo = @convention(c)(UInt64, UnsafeMutableRawPointer) -> UInt64
        let getSlotList: GetSlotList = cfunc("C_GetSlotList", as: GetSlotList.self)
        let getTokenInfo: GetTokenInfo = cfunc("C_GetTokenInfo", as: GetTokenInfo.self)
        let openSession: OpenSession = cfunc("C_OpenSession", as: OpenSession.self)

        var out: [String] = []
        for present in [UInt8(0), UInt8(1)] {
            var count: UInt64 = 0
            guard getSlotList(present, nil, &count) == 0 else { out.append("slotList(\(present)) FAIL"); continue }
            var ids = [UInt64](repeating: 0, count: Int(count))
            _ = getSlotList(present, &ids, &count)
            out.append("slotList(present=\(present)): \(Array(ids[0..<Int(count)]))")
            for id in ids.prefix(Int(count)) {
                var buffer = [UInt8](repeating: 0, count: 512)
                let rv = getTokenInfo(id, &buffer)
                let label = rv == 0 ? String(decoding: Data(buffer[0..<32]).prefix { $0 != 0 }, as: UTF8.self) : ""
                var session: UInt64 = 0
                let osRV = openSession(id, 0x4, nil, nil, &session)
                out.append("  slot \(id): tokenRV=0x\(String(rv, radix: 16)) label='\(label)' openRV=0x\(String(osRV, radix: 16))")
                if osRV == 0 {
                    let closeSession: (@convention(c)(UInt64) -> UInt64) = cfunc("C_CloseSession", as: (@convention(c)(UInt64) -> UInt64).self)
                    _ = closeSession(session)
                }
            }
        }
        return out.joined(separator: "\n")
    }

    public func tokenLabel(slotID: UInt64) -> String {
        typealias GetTokenInfo = @convention(c)(UInt64, UnsafeMutableRawPointer) -> UInt64
        let getTokenInfo: GetTokenInfo = cfunc("C_GetTokenInfo", as: GetTokenInfo.self)
        var buffer = [UInt8](repeating: 0, count: 512)
        guard getTokenInfo(slotID, &buffer) == 0 else { return "" }
        let label = Data(buffer[0..<32]).prefix { $0 != 0 }
        return String(decoding: label, as: UTF8.self)
    }

    // MARK: - Session & login

    private func session(for slotID: UInt64) throws -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let existing = sessions[slotID] { return existing }
        let openSession: OpenSession = cfunc("C_OpenSession", as: OpenSession.self)
        var newSession: UInt64 = 0
        let status = openSession(slotID, 0x4, nil, nil, &newSession)
        guard status == 0 else { throw PKCS11Error.sessionFailed(status) }
        sessions[slotID] = newSession
        return newSession
    }

    public func login(slotID: UInt64, pin: String) throws {
        let session = try session(for: slotID)
        lock.lock(); defer { lock.unlock() }
        guard !loggedInSessions.contains(session) else { return }
        typealias Login = @convention(c)(UInt64, UInt64, UnsafePointer<UInt8>?, UInt64) -> UInt64
        let login: Login = cfunc("C_Login", as: Login.self)
        let pinBytes = Array(pin.utf8)
        let rv = login(session, 1, pinBytes.isEmpty ? nil : pinBytes, UInt64(pinBytes.count))
        guard rv == 0 else { throw PKCS11Error.loginFailed(rv) }
        loggedInSessions.insert(session)
    }

    // MARK: - Objects

    private func findObjects(session: UInt64, objectClass: UInt64) throws -> [UInt64] {
        typealias FindObjectsInit = @convention(c)(UInt64, UnsafeRawPointer, UInt64) -> UInt64
        let findInit: FindObjectsInit = cfunc("C_FindObjectsInit", as: FindObjectsInit.self)

        var classValue = objectClass
        let initRV = withUnsafeMutableBytes(of: &classValue) { raw in
            var attribute = CKAttribute(type: 0, pValue: raw.baseAddress, valueLen: UInt64(raw.count))
            return findInit(session, &attribute, 1)
        }
        guard initRV == 0 else { throw PKCS11Error.attributeFailed(initRV) }
        typealias FindFinal = @convention(c) (UInt64) -> UInt64
        defer { _ = cfunc("C_FindObjectsFinal", as: FindFinal.self)(session) }

        typealias FindObjects = @convention(c) (
            UInt64, UnsafeMutablePointer<UInt64>, UInt64, UnsafeMutablePointer<UInt64>
        ) -> UInt64
        let findObjects: FindObjects = cfunc("C_FindObjects", as: FindObjects.self)

        var handles: [UInt64] = []
        var batch = [UInt64](repeating: 0, count: 32)
        while true {
            var count: UInt64 = 0
            let status = findObjects(session, &batch, 32, &count)
            guard status == 0, count <= 32 else { throw PKCS11Error.attributeFailed(status) }
            if count == 0 { return handles }
            handles.append(contentsOf: batch.prefix(Int(count)))
        }
    }

    private func attribute(_ object: UInt64, session: UInt64, type: UInt64) throws -> Data {
        typealias GetAttributeValue = @convention(c)(UInt64, UInt64, UnsafeMutableRawPointer, UInt64) -> UInt64
        let getAttribute: GetAttributeValue = cfunc("C_GetAttributeValue", as: GetAttributeValue.self)

        var sizeAttribute = CKAttribute(type: type, pValue: nil, valueLen: 0)
        let status = getAttribute(session, object, &sizeAttribute, 1)
        // Unavailable attributes use CK_UNAVAILABLE_INFORMATION (all bits set).
        guard status == 0, let length = Int(exactly: sizeAttribute.valueLen) else {
            throw PKCS11Error.attributeFailed(status)
        }
        guard length > 0 else { return Data() }

        var value = Data(count: length)
        let rv = value.withUnsafeMutableBytes { raw -> UInt64 in
            var valueAttribute = CKAttribute(type: type, pValue: raw.baseAddress, valueLen: UInt64(length))
            return getAttribute(session, object, &valueAttribute, 1)
        }
        guard rv == 0 else { throw PKCS11Error.attributeFailed(rv) }
        return value
    }

    public func identities(slotID: UInt64) throws -> [PKCS11Identity] {
        let session = try session(for: slotID)
        let certHandles = try findObjects(session: session, objectClass: 0x00000001) // CKO_CERTIFICATE
        let keyHandles = try findObjects(session: session, objectClass: 0x00000003) // CKO_PRIVATE_KEY

        var keyByID: [Data: (handle: UInt64, isRSA: Bool)] = [:]
        for key in keyHandles {
            let ckaIDOpt = try? attribute(key, session: session, type: 0x00000102)
            guard let ckaID = ckaIDOpt, !ckaID.isEmpty else { continue }
            let keyType = (try? attribute(key, session: session, type: 0x00000100)) ?? Data()
            let isRSA = keyType.first == 0
            keyByID[ckaID] = (key, isRSA)
        }

        var result: [PKCS11Identity] = []
        for certHandle in certHandles {
            guard let der = try? attribute(certHandle, session: session, type: 0x00000011), der.count > 100,
                  let facts = X509Inspector.facts(certificateData: der),
                  !KeychainIdentityScanner.isJunk(facts.subjectRFC2253),
                  !KeychainIdentityScanner.looksLikeRootCA(facts.subjectRFC2253) else { continue }
            let ckaID = (try? attribute(certHandle, session: session, type: 0x00000102)) ?? Data()
            guard let key = keyByID[ckaID] else { continue }

            let subjectSummary: String
            if let cfCert = SecCertificateCreateWithData(nil, der as CFData),
               let summary = SecCertificateCopySubjectSummary(cfCert) as String? {
                subjectSummary = summary
            } else {
                subjectSummary = facts.subjectRFC2253
            }
            let issuerCN = PKCS11Module.firstCN(facts.issuerRFC2253)
            let searchable = subjectSummary + " " + facts.issuerRFC2253

            result.append(PKCS11Identity(
                modulePath: path,
                slotID: slotID,
                tokenLabel: tokenLabel(slotID: slotID),
                certificateDER: der,
                privateKeyHandle: key.handle,
                isRSA: key.isRSA,
                subjectSummary: subjectSummary,
                issuerSummary: issuerCN ?? "PKCS#11",
                isMandateCertificate: KeychainIdentityScanner.looksMandate(searchable),
                isQualified: KeychainIdentityScanner.looksQualified(searchable) || issuerCN != nil))
        }
        return result
    }

    public func discoverIdentities() -> [PKCS11Identity] {
        slotsWithTokens().flatMap { (try? identities(slotID: $0)) ?? [] }
    }

    // MARK: - Signing

    public func sign(slotID: UInt64, privateKeyHandle: UInt64, isRSA: Bool,
                     digest: Data, pin: String) throws -> Data {
        try login(slotID: slotID, pin: pin)
        let session = try session(for: slotID)
        lock.lock(); defer { lock.unlock() }

        typealias SignInit = @convention(c)(UInt64, UnsafeMutableRawPointer, UInt64) -> UInt64
        typealias Sign = @convention(c)(UInt64, UnsafePointer<UInt8>, UInt64, UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt64>) -> UInt64
        let signInit: SignInit = cfunc("C_SignInit", as: SignInit.self)
        let sign: Sign = cfunc("C_Sign", as: Sign.self)

        var mechanism = CKMechanism(type: isRSA ? 0x00000001 : 0x00001041,
                                    pParameter: nil, parameterLen: 0)
        let rvInit = withUnsafeMutableBytes(of: &mechanism) { raw in
            signInit(session, UnsafeMutableRawPointer(mutating: raw.baseAddress!), privateKeyHandle)
        }
        guard rvInit == 0 else {
            if rvInit == 0x70 { throw PKCS11Error.unsupportedMechanism }
            throw PKCS11Error.signFailed(rvInit)
        }

        let payload = isRSA ? Self.rsaDigestInfoSHA256(digest) : digest
        var signature = Data(count: isRSA ? 1024 : 256)
        var signatureLength: UInt64 = UInt64(signature.count)
        let rv = payload.withUnsafeBytes { raw in
            signature.withUnsafeMutableBytes { sigRaw in
                sign(session, raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                     UInt64(payload.count),
                     sigRaw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                     &signatureLength)
            }
        }
        guard rv == 0 else { throw PKCS11Error.signFailed(rv) }
        return signature.prefix(Int(signatureLength))
    }

    static func rsaDigestInfoSHA256(_ digest: Data) -> Data {
        DER.sequence([
            DER.sequence([DER.oid("2.16.840.1.101.3.4.2.1")]),
            DER.octetString(digest)
        ])
    }

    static func firstCN(_ rfc2253: String) -> String? {
        for part in rfc2253.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("CN=") { return String(trimmed.dropFirst(3)) }
        }
        return nil
    }
}

struct CKInitializeArgs {
    var createMutex: UnsafeRawPointer?
    var destroyMutex: UnsafeRawPointer?
    var lockMutex: UnsafeRawPointer?
    var unlockMutex: UnsafeRawPointer?
    var flags: UInt64
    var reserved: UnsafeRawPointer?
}

struct CKAttribute {
    var type: UInt64
    var pValue: UnsafeMutableRawPointer?
    var valueLen: UInt64
}

struct CKMechanism {
    var type: UInt64
    var pParameter: UnsafeMutableRawPointer?
    var parameterLen: UInt64
}
