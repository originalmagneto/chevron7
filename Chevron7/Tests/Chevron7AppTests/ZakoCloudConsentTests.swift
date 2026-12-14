// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import PDFKit
import Chevron7Kit
@testable import Chevron7App

/// Pages of a client's document leave this Mac only after the person agreed for that
/// document, with the server named.
@MainActor
final class ZakoCloudConsentTests: XCTestCase {
    private actor Calls {
        var count = 0
        func record() { count += 1 }
    }

    private struct RecordingDetector: SecurityElementsProviding {
        let calls: Calls
        var providerName: String { "recording" }
        func detect(in document: PDFDocument, pageAnalyses: [PageAnalysis]) async -> [SecurityElement] {
            await calls.record()
            return []
        }
    }

    private func settings(_ mode: AppSettings.AIMode, url: String = "") -> AppSettings {
        var settings = makeSettingsStore().settings
        settings.aiMode = mode
        settings.ollamaURL = url
        settings.ollamaModel = "llava"
        settings.omlxURL = url
        settings.omlxModel = "qwen"
        return settings
    }

    private func makeStore(serverURL: String) throws -> (ZakoSessionStore, builtin: Calls, server: Calls) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zako-cloud-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let settingsStore = makeSettingsStore()
        settingsStore.settings.aiMode = .ollamaLocal
        settingsStore.settings.ollamaURL = serverURL
        settingsStore.settings.ollamaModel = "llava"
        settingsStore.settings.learnFromReviews = false
        let store = ZakoSessionStore(settingsStore: settingsStore, exampleBank: ExampleBank(directory: dir))
        let builtin = Calls()
        let server = Calls()
        store.detectionPipelineFactory = { _, _ in
            DetectionPipeline(builtin: RecordingDetector(calls: builtin), llmProvider: RecordingDetector(calls: server))
        }
        try load(store)
        return (store, builtin, server)
    }

    private func load(_ store: ZakoSessionStore) throws {
        let data = TestPDFBuilderApp.typicalContractPDF()
        store.document = try XCTUnwrap(PDFDocument(data: data))
        store.documentData = data
    }

    // MARK: - Which settings send pages away

    func testOnlyAServerOutsideThisMacIsADestination() {
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.builtInOnDevice)))
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.disabled)))
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.ollamaLocal, url: "http://localhost:11434")))
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.omlxLocal, url: "http://127.0.0.1:8000/v1")))
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.ollamaLocal, url: "http://[::1]:11434")))
        XCTAssertEqual(ZakoSessionStore.remoteAIDestination(for: settings(.ollamaLocal, url: "http://192.168.1.20:11434")),
                       "192.168.1.20")
        XCTAssertEqual(ZakoSessionStore.remoteAIDestination(for: settings(.omlxLocal, url: "https://GPU.example.com/v1")),
                       "gpu.example.com")
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: settings(.ollamaLocal, url: "http://127.0.5.1:11434")))
        // A name that merely starts like a loopback address is someone else's server.
        XCTAssertEqual(ZakoSessionStore.remoteAIDestination(for: settings(.ollamaLocal, url: "http://127.example.com")),
                       "127.example.com")
    }

    func testAModeThatIsNotReadySendsNothing() {
        var incomplete = settings(.ollamaLocal, url: "http://gpu.example.com:11434")
        incomplete.ollamaModel = ""
        XCTAssertNil(ZakoSessionStore.remoteAIDestination(for: incomplete))
    }

    // MARK: - The question

    func testAnalysisAsksBeforeAnyPageLeavesTheMac() async throws {
        let (store, builtin, server) = try makeStore(serverURL: "http://gpu.example.com:11434")

        await store.runAnalysis()

        XCTAssertEqual(store.cloudConsentRequest?.host, "gpu.example.com")
        let builtinCalls = await builtin.count
        let serverCalls = await server.count
        XCTAssertEqual(builtinCalls, 0)
        XCTAssertEqual(serverCalls, 0)
        XCTAssertFalse(store.isAnalyzing)
    }

    func testARefusalDetectsOnThisMacOnly() async throws {
        let (store, builtin, server) = try makeStore(serverURL: "http://gpu.example.com:11434")
        await store.runAnalysis()

        await store.answerCloudConsent(allow: false)?.value

        XCTAssertNil(store.cloudConsentRequest)
        let builtinCalls = await builtin.count
        let serverCalls = await server.count
        XCTAssertEqual(builtinCalls, 1)
        XCTAssertEqual(serverCalls, 0)
    }

    func testConsentHoldsForThisDocumentOnly() async throws {
        let (store, _, server) = try makeStore(serverURL: "http://gpu.example.com:11434")
        await store.runAnalysis()
        await store.answerCloudConsent(allow: true)?.value

        // "Znova analyzovať AI" on the same document does not ask again.
        await store.runAnalysis()
        XCTAssertNil(store.cloudConsentRequest)
        let serverCalls = await server.count
        XCTAssertEqual(serverCalls, 2)

        // The next document asks again.
        store.resetSession(keepingProfile: true)
        try load(store)
        await store.runAnalysis()
        XCTAssertEqual(store.cloudConsentRequest?.host, "gpu.example.com")
    }

    func testAModelOnThisMacNeedsNoQuestion() async throws {
        let (store, builtin, server) = try makeStore(serverURL: "http://localhost:11434")

        await store.runAnalysis()

        XCTAssertNil(store.cloudConsentRequest)
        let builtinCalls = await builtin.count
        let serverCalls = await server.count
        XCTAssertEqual(builtinCalls, 1)
        XCTAssertEqual(serverCalls, 1)
    }
}
