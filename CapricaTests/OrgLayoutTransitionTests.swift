import XCTest
import UIKit
@testable import Caprica

@MainActor
final class OrgLayoutTransitionTests: XCTestCase {
    private let text = "* First\nBody\n* Second\n- [ ] Item\n** TODO Task\nNotes\n* Third\nEnd"

    func testAnimatedFoldCoversTheSameLayoutAnUnanimatedOneReaches() async throws {
        let (animated, animatedWindow) = try await makeEditor()
        let (plain, plainWindow) = try await makeEditor()
        defer {
            animatedWindow.isHidden = true
            plainWindow.isHidden = true
        }
        let location = (text as NSString).range(of: "* Second").location

        for expected in [OrgFolding.Visibility.folded, .children, .subtree] {
            XCTAssertEqual(animated.toggleFold(try heading(at: location, in: animated), animated: true), expected)
            XCTAssertEqual(plain.toggleFold(try heading(at: location, in: plain)), expected)
            XCTAssertEqual(animated.layoutTransition?.isRunning, true)
            XCTAssertEqual(plain.layoutTransition?.isRunning, false)

            animated.textView.layoutIfNeeded()
            plain.textView.layoutIfNeeded()
            XCTAssertEqual(animated.textView.contentOffset, plain.textView.contentOffset)
            XCTAssertEqual(animated.textView.contentSize.height, plain.textView.contentSize.height, accuracy: 0.5)
            XCTAssertEqual(animated.textView.selectedRange, plain.textView.selectedRange)
        }
        let finished = await eventually { animated.layoutTransition?.isRunning == false }
        XCTAssertTrue(finished)
        await close(animated, plain)
    }

    func testEditingEndsARunningTransition() async throws {
        let (controller, window) = try await makeEditor()
        defer { window.isHidden = true }
        let location = (text as NSString).range(of: "* Second").location
        controller.toggleFold(try heading(at: location, in: controller), animated: true)
        XCTAssertEqual(controller.layoutTransition?.isRunning, true)

        controller.textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")

        XCTAssertEqual(controller.layoutTransition?.isRunning, false)
        await close(controller)
    }

    func testAnimationsFeatureCanBeTurnedOff() async throws {
        let (controller, window) = try await makeEditor()
        defer { window.isHidden = true }
        controller.features.animations = false
        let location = (text as NSString).range(of: "* Second").location

        XCTAssertEqual(controller.toggleFold(try heading(at: location, in: controller), animated: true), .folded)

        XCTAssertEqual(controller.layoutTransition?.isRunning, false)
        await close(controller)
    }

    func testHeadingOffScreenFoldsWithoutPictures() async throws {
        let long = "* Heading\n" + String(repeating: "Body line\n", count: 120) + "* Peer\nEnd"
        let (controller, window) = try await makeEditor(text: long)
        defer { window.isHidden = true }
        let textView = controller.textView
        textView.setContentOffset(CGPoint(x: 0, y: 1500), animated: false)
        textView.layoutIfNeeded()

        XCTAssertEqual(controller.toggleFold(try heading(at: 0, in: controller), animated: true), .folded)

        XCTAssertEqual(controller.layoutTransition?.isRunning, false)
        await close(controller)
    }

    private func heading(at location: Int, in controller: FileViewController) throws -> OrgFolding.Heading {
        try XCTUnwrap(OrgFolding.State().heading(
            at: location,
            in: controller.textView.textStorage.mutableString,
            blockStateCache: OrgBlockParser.Cache()
        ))
    }

    private func makeEditor(text: String? = nil) async throws -> (FileViewController, UIWindow) {
        let text = text ?? self.text
        let url = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString)
            .appendingPathExtension("org")
        try Data(text.utf8).write(to: url, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let controller = FileViewController(file: .init(url: url))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let loaded = await eventually { controller.textView.text == text && controller.textView.isEditable }
        XCTAssertTrue(loaded)
        window.layoutIfNeeded()
        return (controller, window)
    }

    private func close(_ controllers: FileViewController...) async {
        for controller in controllers {
            if let document = controller.document {
                _ = await document.close()
            }
        }
    }

    private func eventually(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
