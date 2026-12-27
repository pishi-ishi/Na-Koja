import NaKojaCore
import SwiftUI

/// Saved recordings. File work happens off the main thread.
@MainActor @Observable
final class Library {
    private(set) var sessions: [SessionSummary] = []
    var problem: String?
    private let store: SessionStore

    init(store: SessionStore) { self.store = store }

    func reload(excluding active: UUID?) async {
        await perform { try $0.list(excluding: active) }.map { sessions = $0 }
    }
    func load(_ id: UUID) async -> Session? { await perform { try $0.load(id) } }
    func rename(_ id: UUID, to name: String) async { await perform { try $0.rename(id, to: name) } }
    func delete(_ id: UUID) async {
        await perform { try $0.delete(id) }
        sessions.removeAll { $0.id == id }
    }
    func export(_ id: UUID, as format: ExportFormat, to directory: URL = .temporaryDirectory) async -> URL? {
        await perform { try Exporter.write(try $0.load(id), as: format, to: directory) }
    }
    @discardableResult
    func addDemo() async -> (beat: UUID, start: UUID)? {
        await perform {
            let now = Date().timeIntervalSince1970.rounded()
            let start = DemoSession.start(startedAt: now - 120), beat = DemoSession.make(startedAt: now - 600)
            try $0.add(beat)
            try $0.add(start)
            return (beat.header.id, start.header.id)
        }
    }

    @discardableResult
    private func perform<T: Sendable>(_ work: @escaping @Sendable (SessionStore) throws -> T) async -> T? {
        let store = store
        do { return try await Task.detached { try work(store) }.value } catch {
            problem = error.localizedDescription
            return nil
        }
    }
}

struct RacesView: View {
    let library: Library
    let recorder: Recorder
    @State var path: [UUID]
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: SessionSummary?

    var body: some View {
        NavigationStack(path: $path) {
            List(library.sessions) { s in
                NavigationLink(value: s.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.name).font(.headline)
                        Text("\(Format.date(s.startedAt)) · \(Format.duration(s.duration)) · \(Format.nauticalMiles(s.distance)) NM")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if !s.endedCleanly {
                            Text("Recovered: the app closed before Stop").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .swipeActions { Button("Delete") { deleting = s }.tint(.red) }
            }
            .overlay {
                if library.sessions.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "sailboat",
                                           description: Text("Record a sail, or add the demo to try replay and export."))
                }
            }
            .navigationTitle("Races")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add demo") { Task { await library.addDemo(); await reload() } }
                }
            }
            .navigationDestination(for: UUID.self) { SessionView(id: $0, library: library) }
            .onAppear { Task { await reload() } }
            .onChange(of: recorder.isRecording) { Task { await reload() } }
            .confirmationDialog("Delete \(deleting?.name ?? "")? This can't be undone.",
                                isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { s in
                Button("Delete", role: .destructive) { Task { await library.delete(s.id) } }
            }
            .alert("Something went wrong", isPresented: .init(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
            } message: { Text(library.problem ?? "") }
        }
    }

    private func reload() async { await library.reload(excluding: recorder.recording?.id) }
}
