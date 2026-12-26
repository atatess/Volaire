import Foundation

/// OCR boxes have already been mapped into global AX points. Keep the
/// evidence local and require both the pixels and the control to agree.
struct VisualSample: Sendable {
    let number: Int
    let words: [ScreenWord]

    static func hasContentButton(_ report: WindowReport) -> Bool {
        guard let window = report.elements.first?.frame else { return false }
        return report.elements.contains {
            $0.role == "AXButton" && $0.subrole.isEmpty && $0.actions.contains("AXPress")
                && ($0.frame?.minY ?? 0) >= window.minY + 32
        }
    }

    static func masks(for report: WindowReport) throws -> [CGRect] {
        guard let window = report.elements.first?.frame, !report.truncated, !report.webContentMissing
        else { throw SightError.withheld }
        // The 0.8 loader can also describe an otherwise complete custom
        // canvas with unlabelled buttons. Title bar buttons alone are not
        // enough evidence that the tree has loaded.
        if report.awaitingContent && !hasContentButton(report) { throw SightError.withheld }
        var masks: [CGRect] = []
        let pages = report.elements.filter { $0.role == "AXWebArea" }
        if !pages.isEmpty {
            guard pages.count == 1, let bounds = pages.first?.frame, bounds.intersects(window)
            else { throw SightError.withheld }
            let box = window.intersection(bounds)
            masks += [CGRect(x: window.minX, y: window.minY, width: window.width, height: box.minY - window.minY),
                      CGRect(x: window.minX, y: box.maxY, width: window.width, height: window.maxY - box.maxY),
                      CGRect(x: window.minX, y: window.minY, width: box.minX - window.minX, height: window.height),
                      CGRect(x: box.maxX, y: window.minY, width: window.maxX - box.maxX, height: window.height)]
        }
        // Exclude window chrome and fields even when a field's value is empty.
        masks.append(CGRect(x: window.minX, y: window.minY, width: window.width, height: 32))
        for row in report.elements where row.editable || row.redacted || Redaction.textRoles.contains(row.role)
            || row.role == "AXToolbar" || row.role == "AXMenuBar" || row.subrole == "AXSecureTextField" {
            guard let rect = row.frame, !rect.isEmpty else { throw SightError.withheld }
            masks.append(rect.insetBy(dx: -6, dy: -6))
        }
        return masks.filter { !$0.isEmpty }
    }

    func button(_ label: String, in report: WindowReport) throws -> Int {
        let key = SequencePrompt.key(label)
        let matches = words.filter { SequencePrompt.key($0.text) == key }
        guard matches.count < 2 else { throw SightError.ambiguous }
        guard let match = matches.first, match.confidence >= 0.85,
              let window = report.elements.first?.frame, window.contains(match.bounds),
              !report.truncated, !report.elements.contains(where: { $0.role == "AXWebArea" })
        else { throw SightError.noTarget }
        let buttons = report.elements.filter {
            $0.role == "AXButton" && $0.frame?.intersects(match.bounds) == true
        }
        guard buttons.count < 2 else { throw SightError.ambiguous }
        guard let button = buttons.first, button.enabled, button.subrole.isEmpty,
              button.actions.contains("AXPress"), !button.redacted, !button.editable,
              let rect = button.frame, window.contains(rect), rect.contains(match.bounds),
              button.label.isEmpty || SequencePrompt.key(button.label) == key,
              button.value.isEmpty || SequencePrompt.key(button.value) == key,
              !words.contains(where: { $0 != match && rect.intersects($0.bounds) }),
              report.rows(named: label).allSatisfy({ $0.id == button.id })
        else { throw SightError.noTarget }
        return button.id
    }

    /// A verified excerpt must satisfy the entire topic within one OCR
    /// line. A control label alone cannot answer a question.
    func excerpt(_ matcher: PageTopic?, report: WindowReport, excluding previous: VisualSample? = nil) -> String? {
        let old = previous?.words ?? []
        let seen = Set(old.map { SequencePrompt.key($0.text) })
        // A named topic can replace unrelated text in the same pane.
        // Do not count an OCR variation of a prior answer as a new one.
        let blocked = old.filter { word in
            guard let matcher else { return true }
            return matcher.matchesContent(.init(text: word.text, isWeb: false, partial: false))
        }
        let controls = report.elements.filter { $0.actions.contains("AXPress") }.compactMap(\.frame)
        return words.first { word in
            guard word.confidence >= 0.8, word.text.count <= 500,
                  !seen.contains(SequencePrompt.key(word.text)),
                  !blocked.contains(where: { $0.bounds.intersects(word.bounds) }),
                  !controls.contains(where: { $0.intersects(word.bounds) }) else { return false }
            if previous != nil, word.text.range(
                of: #"(?i)\b(?:loading|updating|refreshing|please wait|just now|seconds? ago|minutes? ago|error|failed|try again)\b"#,
                options: .regularExpression) != nil { return false }
            if let matcher {
                return matcher.matchesContent(.init(text: word.text, isWeb: false, partial: false))
            }
            return previous != nil && word.text.split(separator: " ").count >= 3
        }?.text
    }
}

/// One cache per stream. Frame callbacks continue during OCR and while the
/// driver awaits app reactions. The newest frame always wins over a backlog.
struct VisualReader {
    let stream: SurfaceStream
    let observer: ScreenObserver
    private(set) var text = ScreenText()

    mutating func sample(_ report: WindowReport, after: Int = 0,
                         until deadline: ContinuousClock.Instant) async throws -> VisualSample {
        let masks = try VisualSample.masks(for: report)
        var previous = after
        while true {
            let (number, image) = try await stream.next(after: previous, until: deadline)
            let size = CGSize(width: image.width, height: image.height)
            let scope = stream.scope
            let (updated, words) = try await ScreenWork.run(until: deadline, timeout: .recognitionTimeout) { [text] in
                var next = text
                let lines = try next.read(image, excluding: masks.map { scope.pixels($0, in: size) })
                return (next, lines)
            }
            text = updated
            await observer(.init(app: report.appName, frames: stream.count, recognizedRegions: text.regionsRead,
                                 reusedRegions: text.regionsReused))
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw SightError.unstable }
            if stream.current(number) {
                return VisualSample(number: number, words: words.map {
                    ScreenWord(text: $0.text, bounds: scope.points($0.bounds, in: size), confidence: $0.confidence)
                })
            }
            previous = number
        }
    }
}
