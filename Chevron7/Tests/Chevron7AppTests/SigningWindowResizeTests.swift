// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import SwiftUI
import XCTest
import Chevron7Kit
import Chevron7TestSupport
@testable import Chevron7App

/// 1.4.3 crashed when the signing window with the inspector was resized to 1200 x 788:
/// the main window's `.frame(minWidth: 760)` let it shrink below sidebar + content +
/// inspector, and AppKit threw "more Update Constraints in Window passes than there are
/// views". These tests host the signing screen in the main window's split view and resize it.
///
/// The same loop came back while the sidebar's collapse animation ran: the window's minimum
/// fell step by step while AppKit still laid the sidebar out, and a frame set below it before
/// the animation ended (at once, or at any time while the display slept, which stops the
/// animation) left the columns no room. The main window now hides the sidebar without
/// animation (`Binding.sidebarVisibility`); `docs/WINDOW-RESIZE-LOOP-FINDINGS-2026-10-16.md`.
@MainActor
final class SigningWindowResizeTests: XCTestCase {
    private var window: NSWindow?
    private let sidebarFlag = SidebarFlag()

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        try await super.tearDown()
    }

    func testFloorRaisesOnlyASmallerMinimum() {
        let floor = CGSize(width: 760, height: 640)
        XCTAssertEqual(MinimumSizeFloor.raise(CGSize(width: 300, height: 200), to: floor), floor)
        XCTAssertEqual(MinimumSizeFloor.raise(CGSize(width: 1064, height: 311), to: floor),
                       CGSize(width: 1064, height: 640))
        XCTAssertEqual(MinimumSizeFloor.raise(CGSize(width: 1200, height: 900), to: floor),
                       CGSize(width: 1200, height: 900))
    }

    func testSigningScreenWithSidebarAndInspectorSurvivesShrinkingTheWindow() async throws {
        let store = try await signingStore()
        let window = host(store: store)
        try await settle()

        for size in [(1200, 788), (1100, 760), (1060, 740), (1000, 700), (900, 680), (760, 640), (600, 500)] {
            try await resize(window, to: size)
        }
        XCTAssertGreaterThan(window.contentMinSize.width, MacOS27Layout.rootMinimumWidth,
                             "with the sidebar and the inspector the window needs more than the floor")
    }

    /// The sidebar hidden with the toolbar button collapses AppKit's split view item; the
    /// window may then shrink to the floor, also when the first resize comes at once, while
    /// an animated collapse would still be running (failed on every run with the display
    /// asleep, 2026-10-16).
    func testSigningScreenWithSidebarHiddenFromTheToolbarSurvivesShrinkingTheWindow() async throws {
        let store = try await signingStore()
        let window = host(store: store)
        try await settle()
        try await resize(window, to: (1200, 788))

        try pressSidebarButton(in: window)
        window.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 700), display: true)
        try await settle()
        assertFits(window)
        XCTAssertTrue(try sidebarItem(in: window).isCollapsed)

        for size in [(1000, 700), (900, 680), (800, 650), (760, 640), (600, 500)] {
            try await resize(window, to: size)
        }
    }

    /// Hiding the sidebar drops the window's minimum in one step. An animated collapse steps
    /// it down over a quarter second (1038, 1030, 788, 760 points), or not at all while the
    /// display sleeps, and a frame in between looped as in 1.4.3; this holds whatever the
    /// displays do.
    func testHidingTheSidebarDropsTheMinimumInOneStep() async throws {
        let store = try await signingStore()
        let window = host(store: store)
        try await settle()
        let expanded = window.contentMinSize.width
        XCTAssertGreaterThan(expanded, MacOS27Layout.rootMinimumWidth, "the sidebar needs room of its own")

        try pressSidebarButton(in: window)
        var widths = [expanded]
        let end = Date().addingTimeInterval(0.5)
        while Date() < end {
            try await Task.sleep(for: .milliseconds(4))
            widths.append(window.contentMinSize.width)
        }

        XCTAssertEqual(widths.last, MacOS27Layout.rootMinimumWidth)
        XCTAssertEqual(Set(widths), [expanded, MacOS27Layout.rootMinimumWidth], "the minimum went \(widths)")
    }

    /// The sidebar collapsed another way (dragging the divider shut, without animation)
    /// still sets the flag, so ⌃⌘S brings it back with one press.
    func testSidebarCollapsedByTheDividerSetsTheFlag() async throws {
        let store = try await signingStore()
        let window = host(store: store)
        try await settle()
        let item = try sidebarItem(in: window)

        item.isCollapsed = true
        try await settle()
        XCTAssertTrue(sidebarFlag.hidden)

        item.isCollapsed = false
        try await settle()
        XCTAssertFalse(sidebarFlag.hidden)
    }

    func testSidebarFlagMapsToTheColumnsAndBack() {
        var hidden = false
        let visibility = Binding(get: { hidden }, set: { hidden = $0 }).sidebarVisibility
        XCTAssertEqual(visibility.wrappedValue, .all)
        visibility.wrappedValue = .detailOnly
        XCTAssertTrue(hidden)
        XCTAssertEqual(visibility.wrappedValue, .detailOnly)
        visibility.wrappedValue = .doubleColumn
        XCTAssertFalse(hidden)
    }

    /// A document opened while the window is at the floor brings the inspector: the window
    /// has to grow to fit it rather than squeeze the content below its minimum.
    func testOpeningADocumentInANarrowWindowGrowsIt() async throws {
        let store = try await signingStore(openDocument: false)
        let window = host(store: store)
        try await settle()
        try await resize(window, to: (760, 640))

        try await open(document(), in: store)
        try await settle()

        assertFits(window)
        XCTAssertGreaterThan(window.frame.width, MacOS27Layout.rootMinimumWidth)
    }

    // MARK: - Helpers

    private func signingStore(openDocument: Bool = true) async throws -> SigningSessionStore {
        let settings = makeSettingsStore()
        settings.useRealSigningProvider(DemoSigningProvider())
        let recent = RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults())
        let store = SigningSessionStore(signingProvider: settings.signingProvider, settingsStore: settings,
                                        recentDocumentStore: recent)
        if openDocument { try await open(document(), in: store) }
        return store
    }

    private func document() throws -> URL {
        let url = makeTemporaryDirectory("resize").appendingPathComponent("zmluva.pdf")
        try TestPDFBuilderApp.typicalContractPDF().write(to: url)
        return url
    }

    /// The document as the crash had it: on the signing screen with a validated tree of two
    /// existing signatures in the inspector.
    private func open(_ url: URL, in store: SigningSessionStore) async throws {
        await store.addDocuments(at: [url])
        XCTAssertEqual(store.step, .prepare)
        store.existingSignatureState = SignatureTreeState(
            tree: SignatureTree(signatures: [
                DocumentSignatureInfo(id: "S-1", signerDisplayName: "Mgr. Ján Vzorový, advokát",
                                      format: "PAdES_BASELINE_T", signingTime: Date(),
                                      hasQualifiedTimestamp: true, state: .valid,
                                      certificateQualification: "QESIG"),
                DocumentSignatureInfo(id: "S-2", signerDisplayName: "Ing. Eva Vzorová",
                                      format: "PAdES_BASELINE_B", signingTime: Date(), state: .valid,
                                      certificateQualification: "QESIG"),
            ]),
            phase: .validated)
    }

    /// The main window's composition (`Chevron7App`, `RootView`) around the real signing
    /// screen.
    @Observable final class SidebarFlag {
        var hidden = false
    }

    private struct MainWindowComposition: View {
        let store: SigningSessionStore
        @Bindable var sidebar: SidebarFlag

        var body: some View {
            NavigationSplitView(columnVisibility: $sidebar.hidden.sidebarVisibility) {
                List { Text("Podpisovanie") }
                    .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
            } detail: {
                SigningFlowView(store: store, openFiles: {})
                    .navigationTitle("Podpisovanie")
                    .navigationSubtitle("nastavenie podpisu · demo")
            }
            .minimumSizeFloor(width: MacOS27Layout.rootMinimumWidth, height: MacOS27Layout.rootMinimumHeight)
            .frame(idealWidth: 1320, idealHeight: 860)
        }
    }

    /// The composition in a window, with the toolbar and title bridged into it as the
    /// scene does.
    private func host(store: SigningSessionStore) -> NSWindow {
        let controller = NSHostingController(rootView: MainWindowComposition(store: store, sidebar: sidebarFlag))
        controller.sceneBridgingOptions = .all
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1835, height: 1082),
                              styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1835, height: 1082))
        window.orderFront(nil)
        self.window = window
        return window
    }

    /// The sidebar button SwiftUI puts in the toolbar, pressed through its overflow menu
    /// item, which runs the button's action.
    private func pressSidebarButton(in window: NSWindow) throws {
        let item = try XCTUnwrap(window.toolbar?.items.first {
            $0.itemIdentifier.rawValue.hasSuffix("toggleSidebar")
        }, "toolbar: \(window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [])")
        let menuItem = try XCTUnwrap(item.menuFormRepresentation)
        NSApp.sendAction(try XCTUnwrap(menuItem.action), to: menuItem.target, from: menuItem)
    }

    private func sidebarItem(in window: NSWindow) throws -> NSSplitViewItem {
        try XCTUnwrap(splitViewControllers(in: window.contentView).flatMap(\.splitViewItems).first {
            $0.behavior == .sidebar
        })
    }

    private func splitViewControllers(in view: NSView?) -> [NSSplitViewController] {
        guard let view else { return [] }
        let own = ((view as? NSSplitView)?.delegate as? NSSplitViewController).map { [$0] } ?? []
        return own + view.subviews.flatMap { splitViewControllers(in: $0) }
    }

    private func resize(_ window: NSWindow, to size: (Int, Int)) async throws {
        window.setFrame(NSRect(x: 100, y: 100, width: size.0, height: size.1), display: true)
        try await settle()
        assertFits(window)
    }

    private func assertFits(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        let content = window.contentRect(forFrameRect: window.frame).size
        XCTAssertGreaterThanOrEqual(content.width, window.contentMinSize.width, file: file, line: line)
        XCTAssertGreaterThanOrEqual(content.height, window.contentMinSize.height, file: file, line: line)
    }

    /// A few display cycles: the crash came from AppKit's update-constraints pass.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(500))
    }
}
