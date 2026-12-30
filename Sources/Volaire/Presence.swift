import AppKit
import Observation
import SwiftUI
import VolaireLive

/// How Volaire is there without a window: its pointer, its drawings and its bubble.
@MainActor
final class Presence {
    let stage: Stage
    let bubble = Bubble()
    /// Where the pill is, in global points from the top left. Nil while it is hidden.
    var pill: (() -> CGRect?)?
    /// Where the field opens on the display with this point, as soon as the user wants to write.
    var field: ((CGPoint) -> CGRect?)?
    /// Told when the pointer leaves the pill and comes back.
    var away: ((Bool) -> Void)? { didSet { stage.away = away } }
    /// The shortcut that says yes.
    var yesKey: (() -> String?)?
    /// Whoever types looks at the pill. Whoever speaks looks at their work.
    var isTyped = false
    private let live: LiveSession
    private var talk = Talk()
    /// Counts places that were looked for, so a late one is not used.
    private var search = 0
    /// How large the bubble is that a place is looked for right now.
    private var searched: CGSize?
    /// Where Volaire's pointer was when the bubble got its place.
    private var placedFor: CGPoint?
    /// How many places were drawn on by then.
    private var placedAmong = 0, placedIn = 0
    private var checking: Task<Void, Never>?, looking: Task<Void, Never>?
    private var resting: Task<Void, Never>?
    /// The last place of the pill, which hides when it is not needed.
    private var pillWas: CGRect?

    init(live: LiveSession, stage: Stage, place: PanelPlace) {
        (self.live, self.stage) = (live, stage)
        bubble.moved = { place.update(bubble: $0) }
        bubble.closed = { [weak self] in self?.talk.closed($0, byUser: $1) }
        bubble.isWatched = { Date().timeIntervalSince(live.lastSeen) < 20 }
        live.aimed = { [weak self] in self?.aim(at: $0) }
        stage.drew = { [weak self] in self?.drew() }
        live.wipe = { [weak self] in
            guard let stage = self?.stage, stage.count > 0 else { return false }
            stage.clear()
            return true
        }
        follow()
    }

    private func follow() {
        withObservationTracking { update() } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
    }

    // MARK: The pointer

    private func aim(at point: CGPoint) {
        resting?.cancel()
        stage.aim(at: point)
        // What happens there should be seen.
        if let wanted = talk.wanted, bubble.frame?.insetBy(dx: -12, dy: -12).contains(point) == true { open(wanted) }
    }

    /// Volaire has started or finished.
    func worked(_ on: Bool) {
        resting?.cancel()
        guard !on else { return }
        resting = Task { [weak self] in
            // Long enough to see where the work ended.
            try? await Task.sleep(for: .seconds(0.7))
            if !Task.isCancelled { self?.stage.rest() }
        }
    }

    /// Everything goes.
    func leave() {
        (search, searched) = (search + 1, nil)
        bubble.close(byUser: true)
        stage.clear()
        stage.rest()
    }

    // MARK: The bubble

    private var speech: Bubble.Speech? {
        let usage = live.meter.requests > 0 ? LivePanel.usage(live.meter, time: live.time) : ""
        return switch live.phase {
        case .idle, .stopped: nil
        case .working: live.message.isEmpty ? nil : .init(text: live.message, kind: .passing, number: live.ends)
        case .confirming(let question, let id, _): .init(text: question, kind: .confirm(id), note: live.hint, number: live.ends, key: yesKey?())
        case .asking: .init(text: live.message, kind: .question, number: live.ends)
        case .finished: .init(text: live.message, kind: .answer, note: usage, number: live.ends)
        case .failed: .init(text: live.message, kind: .problem, note: live.meter.actions > 0 ? usage : "", number: live.ends)
        }
    }

    private func update() {
        switch talk.next(speech, isHearing: live.isHearing) {
        case .nothing: break
        case .dismiss:
            (search, searched) = (search + 1, nil)
            bubble.dismiss()
        case .show(let speech):
            if speech.kind != .passing { AccessibilityNotification.Announcement(BubbleView.shown(speech)).post() }
            if bubble.isOpen, fits(speech) {
                bubble.update(speech)
                return look()
            }
            // While an answer is written, new words come faster than a place is found. The one that is being looked for has room for them.
            if speech.kind == .passing, let searched, bubble.size(for: speech).height <= searched.height { return }
            open(speech)
        }
    }

    /// Shows the newest answer once more.
    func showLast() {
        guard let last = bubble.last else { return }
        isTyped = true
        talk.again(last)
        open(last)
    }

    /// Another account comes next.
    func forget() {
        leave()
        bubble.forget()
    }

    /// A display came or went. What is still to be seen gets a new place.
    func rearrange() {
        stage.reset()
        if bubble.isOpen, let wanted = talk.wanted { open(wanted) }
    }

    /// The bubble makes room for a drawing. One of many parts is waited for.
    private func drew() {
        checking?.cancel()
        checking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let frame = bubble.frame, isDrawnOn(frame), let wanted = talk.wanted else { return }
            open(wanted)
        }
    }

    private func isDrawnOn(_ frame: CGRect) -> Bool {
        stage.taken.dropFirst(placedIn == stage.canvas ? placedAmong : 0).contains { $0.intersects(frame) }
    }

    /// Another app may be behind it by now.
    private func look() {
        looking?.cancel()
        looking = Task { [weak self] in
            // Words come faster than this is worth.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let frame = bubble.frame, let brightness = await live.world.brightness(in: frame), bubble.frame == frame else { return }
            bubble.look(over: brightness)
        }
    }

    /// Whether the open bubble can stay where it is.
    private func fits(_ speech: Bubble.Speech) -> Bool {
        guard let frame = bubble.frame(for: speech), !isDrawnOn(frame) else { return false }
        if case .confirm = speech.kind, frame.insetBy(dx: -30, dy: -30).contains(pointer) { return false }
        if comesLate(speech) { return Self.gap(frame, pointer) < Detail.reach }
        guard let spot = stage.spot, spot != placedFor else { return true }
        return !frame.insetBy(dx: -12, dy: -12).contains(spot) && Self.gap(frame, spot) < 500
    }

    /// Whoever had to wait has gone on with something else, and looks there and not at where the work ended.
    private func comesLate(_ speech: Bubble.Speech) -> Bool {
        guard stage.taken.isEmpty, live.time ?? 0 > 15 else { return false }
        return switch speech.kind { case .answer, .problem, .question: true; case .passing, .confirm: false }
    }

    static func gap(_ area: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(max(area.minX - point.x, 0, point.x - area.maxX), max(area.minY - point.y, 0, point.y - area.maxY))
    }

    private var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Finds a calm place near what it is about, and shows it there.
    private func open(_ speech: Bubble.Speech) {
        let size = bubble.size(for: speech), pointer = pointer, spot = stage.spot
        (search, searched) = (search + 1, size)
        let mine = search
        let pill = pill?()
        if let pill { pillWas = pill }
        // Whoever types has the field in front of them, and it may open again for the next question.
        let written = isTyped ? pillWas.map { pill in
            let under = CGPoint(x: pill.midX, y: pill.maxY)
            return field?(under).map { CGPoint(x: $0.midX, y: $0.maxY) } ?? under
        } : nil
        let anchor = comesLate(speech) ? pointer : spot ?? written ?? pointer
        guard let bounds = Self.free(around: anchor) else { return }
        (placedFor, placedAmong, placedIn) = (spot, stage.taken.count, stage.canvas)
        var avoiding = [CGRect(origin: pointer, size: .zero).insetBy(dx: -28, dy: -28)]
        if let pill { avoiding.append(pill.insetBy(dx: -8, dy: -8)) }
        // It must not cover what the user writes next. Words on the way turn into an answer or a question in the same place.
        if let field = field?(anchor) { avoiding.append(field) }
        // A picture has many parts, and they are all in one place.
        avoiding += stage.taken.count > 24 ? [stage.taken.reduce(.null) { $0.union($1) }] : stage.taken
        if let spot { avoiding.append(CGRect(x: spot.x - 6, y: spot.y - 6, width: 34, height: 34)) }
        if case .confirm = speech.kind {
            // Nothing the user is just clicking may land on a button here, and they have to see what it is about.
            avoiding[0] = avoiding[0].insetBy(dx: -30, dy: -30)
            if let spot { avoiding.append(CGRect(origin: spot, size: .zero).insetBy(dx: -110, dy: -34)) }
        }
        func land(_ place: CGRect, _ brightness: Double?) {
            guard mine == search, let wanted = talk.wanted else { return }
            (search, searched) = (search + 1, nil)
            // Volaire has gone on in the meantime, and what happens there should be seen.
            if let now = stage.spot, now != spot, place.insetBy(dx: -12, dy: -12).contains(now) { return open(wanted) }
            bubble.open(wanted, at: place, above: place.maxY <= anchor.y, over: brightness)
        }
        let (world, near) = (live.world, avoiding)
        Task {
            guard let place = await world.room(for: size, near: anchor, in: bounds, avoiding: near) else { return }
            land(place, await world.brightness(in: place))
        }
        Task {
            // The words matter more than the best place for them.
            try? await Task.sleep(for: .milliseconds(120))
            let place = Self.beside(anchor, size, in: bounds, avoiding: near)
            guard mine == search else { return }
            land(place, nil)
            if let brightness = await world.brightness(in: place), bubble.frame?.intersects(place) == true { bubble.look(over: brightness) }
        }
    }

    /// The part of a display that has neither the menu bar nor the Dock, in global points from the top left.
    private static func free(around point: CGPoint) -> CGRect? {
        let areas = NSScreen.screens.map { (Bubble.flipped($0.frame), Bubble.flipped($0.visibleFrame)) }
        return (areas.first { $0.0.contains(point) } ?? areas.first)?.1
    }

    /// Without a picture of the screen: next to the point, on the first side that is free.
    static func beside(_ anchor: CGPoint, _ size: CGSize, in bounds: CGRect, avoiding: [CGRect]) -> CGRect {
        let inside = bounds.insetBy(dx: 12, dy: 12)
        func place(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: max(inside.minX, min(x, inside.maxX - size.width)), y: max(inside.minY, min(y, inside.maxY - size.height)), width: size.width, height: size.height)
        }
        let below = anchor.y + 18, above = anchor.y - size.height - 18, right = anchor.x + 22, left = anchor.x - size.width - 22, middle = anchor.x - size.width / 2
        let all = [place(right, below), place(right, above), place(left, below), place(left, above), place(middle, below + 24), place(middle, above - 24), place(right + 60, anchor.y - size.height / 2)]
        func isFree(_ place: CGRect) -> Bool { !place.contains(anchor) && !avoiding.contains { $0.intersects(place) } }
        if let place = all.first(where: isFree) { return place }
        // In a corner, or in the middle of a drawing: past whatever is in the way.
        let level = anchor.y - size.height / 2
        let further = avoiding.filter { !$0.isNull }.flatMap { [place($0.maxX + 12, level), place($0.minX - size.width - 12, level), place(middle, $0.maxY + 12), place(middle, $0.minY - size.height - 12)] }
        return further.filter(isFree).min { gap($0, anchor) < gap($1, anchor) } ?? all.first { !$0.contains(anchor) } ?? all[0]
    }
}

/// Tells what is new to the user from what they have seen already.
struct Talk {
    enum Change: Equatable { case nothing, dismiss, show(Bubble.Speech) }
    /// What should be in the bubble now.
    private(set) var wanted: Bubble.Speech?
    /// What was closed last.
    private var last: (speech: Bubble.Speech, byUser: Bool)?

    mutating func closed(_ speech: Bubble.Speech, byUser: Bool) { last = (speech, byUser) }

    mutating func next(_ new: Bubble.Speech?, isHearing: Bool) -> Change {
        // Somebody nearby may only be talking. The last answer stays until it is clear that there is something new.
        if new == nil && isHearing || new == wanted { return .nothing }
        let isShowing = wanted != nil && last?.speech != wanted
        wanted = new
        guard let new else { return .dismiss }
        // Talk that came to nothing brings back the state before it, and with it an answer that was read already.
        if let last, last.speech == new || last.byUser && new.kind == .passing && last.speech.number == new.number {
            // An answered question still has to go.
            return isShowing ? .dismiss : .nothing
        }
        return .show(new)
    }

    /// The user wants to see it once more.
    mutating func again(_ speech: Bubble.Speech) { (wanted, last) = (speech, nil) }
}
