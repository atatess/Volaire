import SwiftUI
import VolaireAX

/// What to look for, before any window is read. Kept so that a failed attempt can be adjusted.
struct SearchSetup: Identifiable {
    let id = UUID()
    var topic = ""
    var app: AppChoice?
}

/// One reviewed observation. The driver only accepts a search made from this frame.
struct SearchReview: Identifiable {
    let id = UUID()
    let app: AppChoice
    let topic: String
    /// One ready search for each page that can be named.
    let searches: [PageSearch]
    /// The window shows several pages, so the choice is never made for the user.
    let mustChoose: Bool
    /// The text a match would replace.
    let source: String

    init(app: AppChoice, topic: String, frame: WorkspaceFrame, source: String) throws {
        guard frame.windows.count == 1, let window = frame.windows.first else { throw WindowOperationError.stale }
        guard !window.webContentMissing else { throw VisiblePassageError.webContentMissing }
        mustChoose = window.needsPageChoice
        if mustChoose {
            var failure: any Error = VisiblePassageError.ambiguousPage
            searches = window.readingPages.compactMap { page in
                do { return try PageSearch(topic: topic, in: frame, page: page) } catch {
                    failure = error
                    return nil
                }
            }
            guard !searches.isEmpty else { throw failure }
        } else {
            searches = [try PageSearch(topic: topic, in: frame)]
        }
        self.app = app
        self.topic = topic
        self.source = source
    }

    func contains(_ search: PageSearch) -> Bool {
        searches.contains { $0.frameID == search.frameID && $0.page == search.page && $0.topic == search.topic }
    }
}

enum SearchSheet: Identifiable {
    case setup(SearchSetup)
    case review(SearchReview)

    var id: UUID {
        switch self {
        case .setup(let setup): setup.id
        case .review(let review): review.id
        }
    }
}

/// Looks further down a page than its visible part. Scrolling starts only after a review.
struct FindOnPageButton: View {
    let studio: Studio

    var body: some View {
        Button("Find on page", systemImage: "doc.text.magnifyingglass", action: studio.beginSearch)
            .buttonStyle(.bordered)
            .help("Name a topic and choose an app. Volaire can scroll one page to find a matching passage.")
    }
}

/// Presented by the main view, because the button itself is disabled while a sheet is open.
struct SearchSheetView: View {
    let studio: Studio
    let sheet: SearchSheet

    var body: some View {
        Group {
            switch sheet {
            case .setup(let setup): SearchSetupView(studio: studio, setup: setup)
            case .review(let review): SearchReviewView(studio: studio, review: review)
            }
        }
        .padding(22)
        .frame(width: 464)
        .interactiveDismissDisabled()
    }
}

private struct SearchSetupView: View {
    let studio: Studio
    let setup: SearchSetup
    @State private var topic: String
    @State private var app: AppChoice?
    @State private var apps: [AppChoice] = []
    @FocusState private var editingTopic: Bool

    init(studio: Studio, setup: SearchSetup) {
        self.studio = studio
        self.setup = setup
        _topic = State(initialValue: setup.topic)
        _app = State(initialValue: setup.app)
    }

    /// The remembered app may have quit.
    private var chosen: AppChoice? { app.flatMap { apps.contains($0) ? $0 : nil } }
    private var ready: Bool { chosen != nil && !topic.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find on page").font(.title2.bold())
            Text("Look for a passage that isn’t on screen yet. Open the page in its app first.")
                .foregroundStyle(.secondary)
            LabeledContent("Topic") {
                TextField("Topic", text: $topic, prompt: Text("For example, ferry departures"))
                    .labelsHidden().textFieldStyle(.roundedBorder).focused($editingTopic).onSubmit(next)
            }
            LabeledContent("App") {
                Picker("App", selection: Binding(get: { chosen }, set: { app = $0 })) {
                    Text("Choose an app").tag(AppChoice?.none)
                    ForEach(apps) { Text($0.name).tag(AppChoice?.some($0)) }
                }.labelsHidden()
            }
            Text("Next, Volaire reads that app’s open window on this Mac. You’ll review the page before anything scrolls.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: studio.cancelSearch).keyboardShortcut(.cancelAction)
                Button("Continue", action: next).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .openApps($apps)
        .onAppear { editingTopic = true }
    }

    private func next() {
        guard ready, let chosen else { return }
        studio.reviewSearch(topic, in: chosen, from: setup)
    }
}

private struct SearchReviewView: View {
    let studio: Studio
    let review: SearchReview
    @State private var chosen: ReadingPage.ID?
    @State private var draft = false

    init(studio: Studio, review: SearchReview) {
        self.studio = studio
        self.review = review
        _chosen = State(initialValue: review.mustChoose ? nil : review.searches.first?.page.id)
    }

    private var search: PageSearch? { review.searches.first { $0.page.id == chosen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(review.mustChoose ? "Which page should Volaire search?" : "Search this page?").font(.title2.bold())
            if review.mustChoose {
                ScrollView {
                    Picker("Page", selection: $chosen) {
                        ForEach(review.searches, id: \.page.id) { choice in
                            Text(verbatim: choice.page.title).tag(ReadingPage.ID?.some(choice.page.id))
                        }
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(150, CGFloat(review.searches.count) * 26 + 6))
            } else if let search {
                Label { Text(verbatim: search.page.title).lineLimit(3) } icon: { Image(systemName: "globe") }
                    .font(.headline)
            }
            Text(verbatim: "Looking for “\(review.topic)” in \(review.app.name)")
                .lineLimit(3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 7) {
                Label("Volaire scrolls this page at most \(PageSearch.maxScrolls) times and stops at the first match. Scrolling can load more content. The page stays where the search stops.",
                      systemImage: "arrow.up.and.down")
                Label("It won’t click or type. The text stays on this Mac and nothing is sent to ChatGPT.",
                      systemImage: "lock")
                Label("A match replaces your source text. Without a match, your text stays as it is.",
                      systemImage: "doc.text")
            }.font(.callout)
            Toggle("Then draft the slide offline", isOn: $draft).disabled(!studio.canDraftFromSearch)
            Text(studio.canDraftFromSearch
                 ? "This changes only the local preview, using the found passage."
                 : "Drafting right away needs an up-to-date local preview.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: studio.cancelSearch).keyboardShortcut(.cancelAction)
                Button("Search page") {
                    if let search { studio.runSearch(search, in: review, draft: draft) }
                }
                .buttonStyle(.borderedProminent).disabled(search == nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
