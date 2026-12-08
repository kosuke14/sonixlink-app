import SwiftUI
import UIKit

struct LibraryHomeView: View {
    @ObservedObject var model: SonixLinkModel
    @State private var showingSearch = false
    @State private var showingQueue = false
    @State private var showingNowPlaying = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $model.selectedSection) {
                ForEach(LibrarySection.allCases) { section in
                    NavigationStack {
                        LibraryRowsView(model: model, section: section, destination: nil)
                            .navigationTitle(section.title)
                            .navigationBarTitleDisplayMode(.large)
                            .navigationDestination(for: BrowseDestination.self) { destination in
                                BrowseListView(model: model, destination: destination)
                            }
                            .toolbar {
                                ToolbarItemGroup(placement: .navigationBarTrailing) {
                                    Button {
                                        showingSearch = true
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                    }
                                    .accessibilityLabel(L10n.string("Search"))

                                    Menu {
                                        Button {
                                            model.refreshLibrary()
                                        } label: {
                                            Label(L10n.string("Refresh library index"), systemImage: "arrow.clockwise")
                                        }
                                        Button {
                                            Task { await model.disconnect() }
                                        } label: {
                                            Label(L10n.string("Change player"), systemImage: "switch.2")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                    }
                                    .accessibilityLabel(L10n.string("More options"))
                                }
                            }
                    }
                    .tabItem { Label(section.title, systemImage: section.symbol) }
                    .tag(section)
                }
            }
            MiniPlayerBar(model: model) { showingNowPlaying = true }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
        .tint(model.accentColor)
        .sheet(isPresented: $showingSearch) {
            NavigationStack {
                SearchView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button(L10n.string("Done")) { showingSearch = false }
                        }
                    }
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showingQueue) {
            NavigationStack {
                QueueView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button(L10n.string("Done")) { showingQueue = false }
                        }
                    }
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showingNowPlaying) {
            NavigationStack {
                NowPlayingView(model: model) {
                    showingNowPlaying = false
                    Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        showingQueue = true
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(L10n.string("Done")) { showingNowPlaying = false }
                    }
                }
            }
            .presentationDetents([.large])
        }
    }
}

struct LibraryRowsView: View {
    @ObservedObject var model: SonixLinkModel
    let section: LibrarySection?
    let destination: BrowseDestination?
    @State private var rows: [LibraryRow] = []
    @State private var loading = true

    private var context: PlayContext {
        if let destination { return destination.playContext }
        return section == .favourites ? .favourites : .all
    }

    private var reloadKey: String {
        "\(section?.rawValue ?? destination?.id ?? "library"):\(model.refreshToken)"
    }

    var body: some View {
        List {
            ForEach(rows) { row in
                if let target = section?.destination(for: row) {
                    NavigationLink(value: target) {
                        LibraryRowCell(model: model, row: row)
                    }
                } else if row.isTrack {
                    Button {
                        model.play(row, in: context)
                    } label: {
                        LibraryRowCell(model: model, row: row)
                    }
                    .buttonStyle(.plain)
                } else {
                    LibraryRowCell(model: model, row: row)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if rows.isEmpty && !loading {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                    Text(L10n.string("Nothing here."))
                        .foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            } else if loading && rows.isEmpty {
                ProgressView().tint(model.accentColor)
            }
        }
        .refreshable { await loadRows() }
        .task(id: reloadKey) { await loadRows() }
    }

    @MainActor
    private func loadRows() async {
        loading = true
        if let section {
            rows = await model.rows(in: section)
        } else if let destination {
            rows = await model.tracks(in: destination)
        }
        loading = false
    }
}

struct BrowseListView: View {
    @ObservedObject var model: SonixLinkModel
    let destination: BrowseDestination

    var body: some View {
        LibraryRowsView(model: model, section: nil, destination: destination)
            .navigationTitle(destination.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct LibraryRowCell: View {
    @ObservedObject var model: SonixLinkModel
    let row: LibraryRow

    private var detail: String {
        let pieces = [row.subtitle, row.count > 0 ? L10n.format("%d tracks", row.count) : ""]
            .filter { !$0.isEmpty }
        return pieces.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverThumbnail(model: model, row: row, size: 50)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title.isEmpty ? URL(fileURLWithPath: row.path).lastPathComponent : row.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !row.isTrack {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }
}

struct CoverThumbnail: View {
    @ObservedObject var model: SonixLinkModel
    let row: LibraryRow
    let size: CGFloat
    @State private var image: UIImage?

    private var imageTaskID: String { "\(row.id):\(row.artMtime):\(row.artSize)" }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: row.isTrack ? "music.note" : "square.stack")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: size, height: size)
        .background(Color(uiColor: .tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .task(id: imageTaskID) { image = await model.thumbnail(for: row) }
        .accessibilityHidden(true)
    }
}

struct SearchView: View {
    @ObservedObject var model: SonixLinkModel
    @State private var query = ""
    @State private var results = SearchResults()

    private var hasResults: Bool {
        !results.tracks.isEmpty || !results.albums.isEmpty || !results.artists.isEmpty
    }

    var body: some View {
        List {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L10n.string("Search tracks, albums, and artists"))
                    .foregroundStyle(.secondary)
            } else if !hasResults {
                Text(L10n.string("No results."))
                    .foregroundStyle(.secondary)
            } else {
                if !results.tracks.isEmpty {
                    Section {
                        ForEach(results.tracks) { row in
                            Button { model.play(row, in: .all) } label: {
                                LibraryRowCell(model: model, row: row)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(L10n.string("Tracks"))
                    }
                }
                if !results.albums.isEmpty {
                    Section {
                        ForEach(results.albums) { row in
                            NavigationLink(value: BrowseDestination(kind: .album, title: row.title, filter: row.filter)) {
                                LibraryRowCell(model: model, row: row)
                            }
                        }
                    } header: {
                        Text(L10n.string("Albums"))
                    }
                }
                if !results.artists.isEmpty {
                    Section {
                        ForEach(results.artists) { row in
                            NavigationLink(value: BrowseDestination(kind: .artist, title: row.title, filter: row.filter)) {
                                LibraryRowCell(model: model, row: row)
                            }
                        }
                    } header: {
                        Text(L10n.string("Artists"))
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(L10n.string("Search"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text(L10n.string("Search the library")))
        .navigationDestination(for: BrowseDestination.self) { destination in
            BrowseListView(model: model, destination: destination)
        }
        .task(id: query) {
            let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                results = SearchResults()
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            results = await model.search(clean)
        }
    }
}
