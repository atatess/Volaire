import Foundation

/// Model choices are indices into one transient list. A reply cannot supply
/// a URL, name another app, change the goal or authorize a write.
public typealias RouteChooser = @Sendable (_ topic: String, _ labels: [String]) async throws -> Int?
public typealias JourneyProgress = @Sendable (String) async -> Void

public struct JourneyResult: Sendable {
    public let passage: VisiblePassage
    public let pageTitle: String
    public let pages: Int
    public let scrolls: Int
    public let requests: Int
    public let writtenField: String?
    public let destinationWindow: String?
    public let capturedAt: Date
    public internal(set) var optical = false
}

enum JourneyError: LocalizedError, Equatable {
    case noRoute, noPage, changed, ambiguous, stalled, budget, occupied, destination, unsafeTopic, unusable
    case form, windows, native

    var errorDescription: String? {
        switch self {
        case .native: "I couldn’t verify this topic in visible static text. For an editable document, select the text and use Workspace → Studio."
        case .form: "This page contains entered text. I stopped before leaving it."
        case .windows: "There are multiple possible destination windows. Leave one document open."
        case .noRoute: "I couldn’t find a reliable passage or a relevant link on this site. Try a more specific topic."
        case .noPage: "Open a readable web page first. If several pages are visible, bring just one into view."
        case .changed: "The page or window changed unexpectedly. I stopped before continuing."
        case .ambiguous: "More than one link could match. Include a section name in your request."
        case .stalled: "The link didn’t reach the expected page. I stopped without pressing it again."
        case .budget: "I reached the search limit. Check the current page or narrow the topic."
        case .occupied: "That field already contains text. I left it alone."
        case .destination: "Name one empty, editable text field in a different open app."
        case .unsafeTopic: "Use a short topic without private information, addresses or links."
        case .unusable: "That result needs review before copying. Try a narrower topic."
        }
    }
}

/// These values never enter a WindowReport or model prompt. A URL is a
/// navigation constraint, not a command. Only the original AXLink is pressed.
struct RouteAddress: Hashable {
    let host: String
    let path: String
    let port: Int
    let exact: String
    let query: String?

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              !host.isEmpty, parts.user == nil, parts.password == nil, url.baseURL == nil,
              url.absoluteString.utf8.count <= 2048 else { return nil }
        self.host = host
        self.port = parts.port ?? 443
        self.path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        self.exact = url.absoluteString
        self.query = parts.percentEncodedQuery
    }

    func sameDocument(as target: RouteAddress) -> Bool {
        func canonical(_ path: String) -> String {
            path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        return host == target.host && port == target.port && canonical(path) == canonical(target.path)
            && query == target.query
    }

    func admits(_ target: RouteAddress) -> Bool {
        guard host == target.host, port == target.port, !sameDocument(as: target),
              !target.exact.contains("#"),
              target.query == nil || target.query?.wholeMatch(of: #/page=[1-9][0-9]{0,4}/#) != nil,
              target.path.utf8.count <= 340,
              target.path.wholeMatch(of: #/[/a-zA-Z0-9_.~-]+/#) != nil,
              !target.path.contains("//"), !target.path.contains("..") else { return false }
        let ext = (target.path as NSString).pathExtension.lowercased()
        guard ["", "htm", "html"].contains(ext) else { return false }
        let segments = target.path.split(separator: "/")
        return segments.allSatisfy { RouteLink.safe(String($0)) }
    }
}

struct RouteLink: Equatable {
    let id: Int
    let label: String
    let address: RouteAddress
    let visible: Bool

    static func safeField(_ text: String) -> Bool {
        let words = Set(SequencePrompt.key(text).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return AutomaticControls.permittedLabel(text) && words.isDisjoint(with: [
            "search", "filter", "address", "recipient", "message", "email", "url", "command", "terminal",
            "shell", "console", "prompt", "chat", "to", "cc", "bcc", "script", "query", "code"
        ])
    }

    static func safe(_ text: String) -> Bool {
        // Reject action-like labels and path segments independently. A
        // benign looking label cannot rescue an account or download URL.
        let spaced = text.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        let folded = SequencePrompt.key(spaced)
        let joined = folded.folding(options: .diacriticInsensitive, locale: nil).filter(\.isLetter)
        let harmful = ["delete", "destroy", "remove", "erase", "unsubscribe", "logout", "logoff", "signout",
            "checkout", "paynow", "buynow", "addtocart", "donate", "markasread", "abmelden", "ausloggen",
            "deconnexion", "cerrarsesion", "cıkısyap", "cikisyap", "oturumukapat", "sepeteekle", "satınal",
            "confirm", "purchase", "authorize", "changepassword", "passwordreset", "resetaccount",
            "acceptinvite", "sendmessage", "emptycart", "subscribe", "grantaccess", "download"]
        guard !harmful.contains(where: joined.contains) else { return false }
        guard AutomaticControls.permittedLabel(text), AutomaticControls.permittedLabel(folded),
              !folded.contains("@"), !folded.contains("://") else { return false }
        let words = Set(folded.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return words.isDisjoint(with: ["accept","agree","approve","apply","add","archive","auth","authenticate",
            "ban","book","cart","change","clear","close","connect","consent","create","decline","deactivate",
            "disable","disconnect","dismiss","edit","enable","execute","export","follow","forget","invite",
            "join","launch","leave","log","manage","message","modify","oauth","optout","out","payment",
            "profile","register","renew","reportabuse","reserve","revoke","run","save","settings","signin",
            "signout","start","stop","switch","token","transfer","unfollow","update","verify","vote","wipe"])
    }

    /// Require a destination that describes the link itself. The local
    /// model and any remote suggestion see the same filtered inventory.
    func describesDestination(from: RouteAddress) -> Bool {
        let label = SequencePrompt.key(label)
        if address.query != nil && ["next", "next page", "more results"].contains(label) {
            return address.path == from.path
        }
        let components = address.path.split(separator: "/").filter { !$0.allSatisfy(\.isNumber) }
        guard let last = components.last else { return false }
        let stem = String(last).lowercased().split(separator: ".").first.map(String.init) ?? ""
        let words = Set(stem.split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 1 })
        return label.split { !$0.isLetter && !$0.isNumber }.contains { words.contains($0) }
    }

    static func ranked(_ links: [Self], topic: PageTopic, visited: Set<RouteAddress>, from: RouteAddress) -> [Self] {
        let eligible = links.filter { link in
            from.admits(link.address) && !visited.contains(where: { $0.sameDocument(as: link.address) })
                && safe(link.label) && link.describesDestination(from: from)
        }
        let names = Dictionary(grouping: eligible, by: { SequencePrompt.key($0.label) })
        var seen = Set<String>()
        return eligible.compactMap { link -> (Self, Int)? in
            let name = SequencePrompt.key(link.label)
            guard names[name]?.allSatisfy({ $0.address == link.address }) == true,
                  seen.insert(name).inserted else { return nil }
            return (link, topic.score(link.label))
        }.sorted { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            if left.0.visible != right.0.visible { return left.0.visible }
            return left.0.id < right.0.id
        }.prefix(24).map(\.0)
    }

    static func localChoice(_ choices: [Self], topic: PageTopic) throws -> Self? {
        if let first = choices.first {
            let best = topic.score(first.label)
            if best > 0 {
                if choices.dropFirst().contains(where: {
                    $0.address != first.address && topic.score($0.label) == best
                }) { throw JourneyError.ambiguous }
                return first
            }
        }
        let next = choices.filter { ["next", "next page", "older entries", "more results"].contains(SequencePrompt.key($0.label)) }
        guard next.count < 2 else { throw JourneyError.ambiguous }
        return next.first
    }
}
