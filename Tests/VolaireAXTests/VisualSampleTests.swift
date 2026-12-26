import CoreGraphics
import Foundation
import Testing
@testable import VolaireAX

struct VisualSampleTests {
    private let rect = CGRect(x: -500, y: 100, width: 480, height: 500)
    private let button = CGRect(x: -475, y: 150, width: 220, height: 60)
    private let content = CGRect(x: -450, y: 240, width: 170, height: 20)

    private func report(_ others: [ObservedElement] = []) -> WindowReport {
        let root = ObservedElement(id: 0, role: "AXWindow", label: "", value: "", enabled: true,
                                   actions: [], frame: rect)
        return .init(appName: "Sample", windowTitle: "", elements: [root] + others, truncated: false)
    }
    private var action: ObservedElement {
        .init(id: 1, role: "AXButton", label: "", value: "", enabled: true, actions: ["AXPress"], frame: button)
    }

    @Test func coordinatesStayInWindowPointsOnScaledDisplays() {
        let scope = SurfaceScope(pid: 11, bounds: rect, title: "Summary")
        let size = CGSize(width: 960, height: 1000)
        #expect(scope.pixels(content, in: size) == CGRect(x: 100, y: 280, width: 340, height: 40))
        #expect(scope.points(scope.pixels(button, in: size), in: size) == button)
        #expect(scope.matches(pid: 11, bounds: rect, title: "Summary"))
        #expect(!scope.matches(pid: 11, bounds: rect, title: nil))
        #expect(!scope.matches(pid: 12, bounds: rect, title: "Summary"))
        #expect(!scope.matches(pid: 11, bounds: rect.offsetBy(dx: 10, dy: 0), title: "Summary"))
    }

    @Test func incompleteAndUnboundedFieldsFailClosed() throws {
        #expect(throws: SightError.withheld) { try VisualSample.masks(for: report()) }
        let field = ObservedElement(id: 2, role: "AXTextField", label: "", value: "", enabled: true, actions: [])
        #expect(throws: SightError.withheld) { try VisualSample.masks(for: report([action, field])) }
        let editor = ObservedElement(id: 2, role: "AXTextArea", label: "", value: "", enabled: true,
                                     actions: [], editable: true, frame: content)
        let masks = try VisualSample.masks(for: report([action, editor]))
        #expect(masks.contains { $0.contains(content) })
        #expect(masks.allSatisfy { !$0.intersects(button) })
    }

    @Test func changingLabelsDoNotProveAnEffect() throws {
        let tree = report([action])
        let text = "Museum admission costs twelve crowns."
        let previous = VisualSample(number: 1, words: [.init(text: "Updated 3 seconds ago", bounds: content, confidence: 1)])
        let next = content.offsetBy(dx: 0, dy: 60)
        func sample(_ line: String, _ frame: CGRect) -> VisualSample {
            .init(number: 2, words: [.init(text: line, bounds: frame, confidence: 1)])
        }
        for line in ["Loading your schedule…", "Updated 4 seconds ago", "An error occurred", "Please wait for details"] {
            #expect(sample(line, next).excerpt(nil, report: tree, excluding: previous) == nil)
        }
        #expect(sample(text, button).excerpt(nil, report: tree, excluding: previous) == nil)
        #expect(sample(text, content).excerpt(nil, report: tree, excluding: previous) == nil)
        #expect(sample(text, next).excerpt(nil, report: tree, excluding: previous) == text)
        let admission = try PageTopic("museum admission")
        #expect(sample(text, content).excerpt(admission, report: tree, excluding: previous) == text)
        let prior = sample("Museum admission costs twenty crowns.", content)
        #expect(sample(text, content).excerpt(admission, report: tree, excluding: prior) == nil)
        let topic = try PageTopic("ferry departures")
        #expect(sample(text, next).excerpt(topic, report: tree, excluding: previous) == nil)
    }

    @Test func firstUseWaitsForRecognitionAndStopDoesNotDisableTheNextTask() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let preparation = ScreenPreparation {
            for await _ in gate { return }
        }
        let cancelled = Task {
            try await preparation.wait(until: .now.advanced(by: .seconds(5))) { message in
                #expect(message.contains("Preparing"))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await #expect(throws: SightError.preparing) {
            try await preparation.wait(until: .now.advanced(by: .milliseconds(15))) { _ in }
        }
        release.yield()
        try await preparation.wait(until: .now.advanced(by: .seconds(1))) { _ in }
        try await preparation.wait(until: .now.advanced(by: .seconds(1))) { _ in
            Issue.record("A warmed reader should not show a startup message.")
        }
    }

    @Test func lateScreenWorkCannotSupplyAResult() async throws {
        await #expect(throws: SightError.unstable) {
            try await ScreenWork.run(until: .now.advanced(by: .milliseconds(35))) {
                try await Task.sleep(for: .seconds(5))
                return 42
            }
        }
        let task = Task {
            try await ScreenWork.run(until: .now.advanced(by: .seconds(10))) {
                try await Task.sleep(for: .seconds(3))
                return 20
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
