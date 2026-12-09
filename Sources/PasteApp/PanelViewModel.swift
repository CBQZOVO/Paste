import Foundation
import PasteAgent
import PasteCore
import SwiftUI

/// Isolated observable state for the search field so typing, expanding and
/// focus transitions only re-evaluate the search input instead of diffing
/// the entire 500-card strip on every keystroke.
@MainActor
final class SearchFieldModel: ObservableObject {
    @Published var text = ""
    @Published var expanded = false
    @Published var focused = false
    @Published var focusTick = 0
}

/// Executes read-only SQLite search queries off the main thread using WAL
/// snapshots so typing in the search field never blocks keystrokes or IME.
private final class AsyncClipSearcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pasteclone.search", qos: .userInitiated)
    private let databasePath: String
    private var readOnlyStore: ClipStore?
    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0

    init(databasePath: String) {
        self.databasePath = databasePath
    }

    var supportsBackgroundReads: Bool {
        !databasePath.isEmpty && databasePath != ":memory:"
    }

    func nextGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        latestGeneration &+= 1
        return latestGeneration
    }

    func invalidatePending() {
        _ = nextGeneration()
    }

    private func isLatest(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == latestGeneration
    }

    func search(
        generation: UInt64,
        filter: PinboardFilter,
        query: String,
        searchMode: String,
        kind: ClipKind?,
        limit: Int64,
        completion: @escaping @Sendable (UInt64, Result<[Clip], Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self, self.isLatest(generation) else { return }
            do {
                let store: ClipStore
                if let existing = self.readOnlyStore {
                    store = existing
                } else {
                    let opened = try ClipStore(path: self.databasePath, readOnly: true)
                    self.readOnlyStore = opened
                    store = opened
                }
                let clips = try store.listClips(
                    filter: filter,
                    search: query,
                    searchMode: searchMode,
                    kind: kind,
                    limit: limit
                )
                guard self.isLatest(generation) else { return }
                completion(generation, .success(clips))
            } catch {
                guard self.isLatest(generation) else { return }
                completion(generation, .failure(error))
            }
        }
    }
}

/// Single source of truth for the panel. There is one process and one store,
/// so every write (clear history, delete, pin) refreshes this object and all
/// views update together. `AppSettings` lives only here; the controller and
/// the settings window read it through this object.
@MainActor
final class PanelViewModel: ObservableObject {
    @Published private(set) var state = PanelState()
    @Published var pinboards: [Pinboard] = []
    @Published var settings: AppSettings
    @Published var paused: Bool
    @Published var toast: String?
    @Published var currentBoard: Int64?
    /// Incremented on every show so the card strip scrolls back to the first
    /// card without tearing down and rebuilding the entire ScrollView.
    @Published var showTick = 0
    /// Incremented only on explicit keyboard/wheel navigation so search result
    /// updates do not run spring scrollTo animations over a mutating LazyHStack.
    @Published var navigationTick = 0
    /// Snapshot of "now" quantized to the minute so cards do not call Date()
    /// inside body and keep Equatable hits across searches within the same minute.
    @Published private(set) var referenceTimeMs: Int64 = PanelViewModel.currentMinuteMs()

    let search = SearchFieldModel()
    let store: ClipStore

    var onPaste: ((Clip, Bool) -> Void)?
    var onCopy: ((Clip) -> Void)?
    var onTogglePause: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onSettingsChanged: ((AppSettings) -> Void)?
    /// Returns false when the system refused the change, so the settings UI
    /// can keep the old value instead of persisting a dead toggle.
    var onAutostartChanged: ((Bool) -> Bool)?

    private let searcher: AsyncClipSearcher
    private var toastWork: DispatchWorkItem?
    private var queryWork: DispatchWorkItem?
    private var activeQuery = ""

    private static let filterOrder: [ClipKind?] = [nil, .text, .link, .image, .file, .color]
    /// Cards shown in the strip. History beyond this is still stored and
    /// searchable, just not paginated in the panel yet.
    private static let panelLimit: Int64 = 500

    init(store: ClipStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        self.paused = settings.paused
        self.searcher = AsyncClipSearcher(databasePath: store.databasePath)
    }

    var selected: Clip? { PanelLogic.selectedClip(state) }
    var hasActiveQuery: Bool { !search.text.isEmpty || !activeQuery.isEmpty }

    var detailClip: Clip? {
        guard let id = state.detailClipId else { return nil }
        return state.clips.first { $0.id == id }
    }

    // MARK: - Queries

    func refetch(resetSelection: Bool = false, includePinboards: Bool = true) {
        queryWork?.cancel()
        queryWork = nil
        searcher.invalidatePending()
        do {
            let filter: PinboardFilter = currentBoard.map { .board($0) } ?? .history
            let query = activeQuery
            let clips = try store.listClips(
                filter: filter,
                search: query,
                searchMode: settings.searchMode,
                kind: state.kindFilter,
                limit: Self.panelLimit
            )
            applyFetchedClips(clips, query: query, resetSelection: resetSelection)
            if includePinboards {
                let nextBoards = (try? store.listPinboards()) ?? []
                if nextBoards != pinboards { pinboards = nextBoards }
            }
        } catch {
            showToast("读取历史失败")
        }
    }

    func setQuery(_ query: String) {
        if search.text != query {
            search.text = query
        }
        scheduleSearch(query)
    }

    func scheduleSearch(_ query: String) {
        guard query != activeQuery || queryWork != nil else { return }
        activeQuery = query
        queryWork?.cancel()
        let generation = searcher.nextGeneration()
        let filter: PinboardFilter = currentBoard.map { .board($0) } ?? .history
        let searchMode = settings.searchMode
        let kind = state.kindFilter
        let delay: TimeInterval = query.isEmpty ? 0 : 0.10

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queryWork = nil
            if self.searcher.supportsBackgroundReads {
                self.searcher.search(
                    generation: generation,
                    filter: filter,
                    query: query,
                    searchMode: searchMode,
                    kind: kind,
                    limit: Self.panelLimit
                ) { [weak self] completedGen, result in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.activeQuery == query else { return }
                            switch result {
                            case .success(let clips):
                                self.applyFetchedClips(clips, query: query, resetSelection: true)
                            case .failure:
                                // Fallback to the primary store if the read-only handle fails.
                                _ = completedGen
                                self.refetch(resetSelection: true, includePinboards: false)
                            }
                        }
                    }
                }
            } else {
                self.refetch(resetSelection: true, includePinboards: false)
            }
        }
        queryWork = work
        if delay == 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func clearSearch(collapse: Bool = false) {
        if collapse { search.expanded = false }
        if !search.text.isEmpty {
            search.text = ""
        }
        scheduleSearch("")
    }

    func appendToQuery(_ character: String) {
        search.expanded = true
        setQuery(search.text + character)
        search.focusTick += 1
    }

    func beginSearch() {
        search.expanded = true
        search.focusTick += 1
    }

    /// Reset the transient panel state when it hides: the next show() starts
    /// with a clean search and a closed detail overlay. The selected board
    /// and filter are deliberate user choices and survive.
    func resetForHide() {
        // No delayed refetch after hiding: show() refetches with the cleared
        // query when the panel opens again.
        queryWork?.cancel()
        queryWork = nil
        searcher.invalidatePending()
        activeQuery = ""
        search.expanded = false
        search.focused = false
        search.text = ""
        var next = state
        next.query = ""
        next.detailClipId = nil
        state = next
    }

    private func applyFetchedClips(_ clips: [Clip], query: String, resetSelection: Bool) {
        var next = state
        next.query = query
        PanelLogic.replaceClips(&next, clips)
        if resetSelection {
            next.selection = 0
        }
        let minuteMs = Self.currentMinuteMs()
        if minuteMs != referenceTimeMs {
            referenceTimeMs = minuteMs
        }
        state = next
        ThumbnailCache.shared.prewarm(clips: clips.prefix(12))
    }

    private static func currentMinuteMs() -> Int64 {
        (Int64(Date().timeIntervalSince1970 * 1_000) / 60_000) * 60_000
    }

    func setKind(_ kind: ClipKind?) {
        var next = state
        next.kindFilter = kind
        state = next
        refetch()
    }

    func cycleKind() {
        let current = Self.filterOrder.firstIndex { $0 == state.kindFilter } ?? 0
        setKind(Self.filterOrder[(current + 1) % Self.filterOrder.count])
    }

    func setBoard(_ id: Int64?) {
        currentBoard = id
        refetch()
    }

    // MARK: - Navigation / actions

    func select(index: Int) {
        let clamped = min(max(index, 0), max(0, state.clips.count - 1))
        guard clamped != state.selection else { return }
        var next = state
        next.selection = clamped
        state = next
    }

    func move(_ delta: Int) {
        var next = state
        PanelLogic.move(&next, delta: delta)
        guard next.selection != state.selection || next.detailClipId != state.detailClipId else {
            return
        }
        state = next
        navigationTick += 1
    }

    func toggleDetail() {
        var next = state
        PanelLogic.toggleDetail(&next)
        state = next
    }

    func closeDetail() {
        var next = state
        next.detailClipId = nil
        state = next
    }

    func toggleSidebar() {
        var next = state
        next.sidebarOpen.toggle()
        state = next
    }

    func pasteSelected(plain: Bool = false) {
        guard let clip = selected else { return }
        onPaste?(clip, plain || settings.alwaysPlainText)
    }

    func copySelected() {
        guard let clip = selected else { return }
        onCopy?(clip)
    }

    func deleteSelected() {
        guard let clip = selected else { return }
        // Only delete the PNG once the row is really gone; deleting it on a
        // failed write would leave a dangling image_path behind.
        guard ((try? store.deleteClip(id: clip.id)) ?? 0) > 0 else { return }
        if let path = clip.imagePath {
            ThumbnailCache.shared.invalidate(path: path)
            try? FileManager.default.removeItem(atPath: path)
        }
        refetch()
    }

    func clearHistory() {
        do {
            let paths = try store.clearHistory()
            for path in paths.compactMap({ $0 }) {
                try? FileManager.default.removeItem(atPath: path)
            }
            ThumbnailCache.shared.removeAll()
            refetch()
            showToast("历史已清空")
        } catch {
            NSLog("[paste] clear history failed: %@", String(describing: error))
            showToast("清空历史失败")
        }
    }

    func pinSelected() {
        guard let clip = selected else { return }
        // When browsing a board, pin there; in history, use the first board.
        let board = currentBoard.flatMap { id in pinboards.first { $0.id == id } }
            ?? pinboards.first
        guard let board else {
            showToast("先在侧栏创建一个收藏板")
            return
        }
        let target = clip.pinboardId == board.id ? nil : board.id
        _ = try? store.setPinboard(id: clip.id, pinboardId: target)
        refetch()
    }

    func createPinboard(name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        _ = try? store.insertPinboard(name: name)
        refetch()
    }

    func deletePinboard(_ id: Int64) {
        // deletePinboard is transactional on the store side: it unpins its
        // clips in the same commit, so no clip can be orphaned.
        _ = try? store.deletePinboard(id: id)
        if currentBoard == id { currentBoard = nil }
        refetch()
    }

    func applySettings(_ next: AppSettings) {
        settings = next
        try? store.saveSettings(next)
        onSettingsChanged?(next)
        refetch()
    }

    func showToast(_ message: String) {
        toast = message
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }
}
