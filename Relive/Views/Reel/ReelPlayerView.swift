import SwiftUI
import Photos

/// A trip's highlight reel, full screen: plays on a loop, tap to pause, and saves or shares
/// as a video.
struct ReelPlayerView: View {
    let trip: Trip
    let stops: [Stop]
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var renderer: ReelRenderer?
    @State private var pickedByAI = false
    @State private var loadingStep = "Picking the highlights"
    /// Playback: time already played, plus time since `resumedAt` while playing.
    @State private var played = 0.0
    @State private var resumedAt: Date?
    @State private var export = ExportState.idle
    @State private var saveProblem: String?

    enum ExportState: Equatable {
        case idle
        case making(Double)
        case ready(URL)
        case saved(URL)
        case failed(String)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let renderer {
                TimelineView(.animation(paused: resumedAt == nil)) { timeline in
                    let time = currentTime(at: timeline.date, duration: renderer.duration)
                    Canvas { context, size in
                        context.withCGContext { cg in
                            cg.scaleBy(x: size.width / ReelAssets.canvas.width, y: size.height / ReelAssets.canvas.height)
                            renderer.draw(at: time, in: cg)
                        }
                    }
                }
                .aspectRatio(ReelAssets.canvas.width / ReelAssets.canvas.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    if resumedAt == nil {
                        Image(systemName: "play.fill")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(30)
                            .background(.black.opacity(0.4), in: Circle())
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { togglePlay() }
                .accessibilityLabel(resumedAt == nil ? "Play" : "Pause")
                .padding(.horizontal, 12)
            } else {
                VStack(spacing: 14) {
                    ProgressView().tint(.white).controlSize(.large)
                    Text(loadingStep)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.15), in: Circle())
                }
                .accessibilityLabel("Close")
                Spacer()
                if pickedByAI {
                    Label("Edited by AI", systemImage: "sparkles")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(.horizontal, 16)
        }
        .safeAreaInset(edge: .bottom) {
            if renderer != nil { controls.padding(.horizontal, 16).padding(.bottom, 8) }
        }
        .task { await load() }
        .onDisappear { resumedAt = nil }
    }

    @ViewBuilder
    private var controls: some View {
        switch export {
        case .idle, .failed:
            VStack(spacing: 8) {
                if case .failed(let reason) = export {
                    Text(reason).font(.footnote).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                }
                wideButton("Save video", systemImage: "arrow.down.to.line") { Task { await makeVideo() } }
            }
        case .making(let progress):
            VStack(spacing: 8) {
                ProgressView(value: progress).tint(.white)
                Text("Making the video").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            .padding(.vertical, 12)
        case .ready(let url), .saved(let url):
            VStack(spacing: 8) {
            if let saveProblem, case .ready = export {
                Text(saveProblem).font(.footnote).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                if case .saved = export {
                    wideButton("In your library", systemImage: "checkmark") {}
                        .disabled(true)
                } else {
                    wideButton("Save", systemImage: "arrow.down.to.line") { Task { await save(url) } }
                }
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(.white, in: Capsule())
                }
            }
            }
        }
    }

    private func wideButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Theme.canary, in: Capsule())
        }
    }

    // MARK: Playback

    private func currentTime(at date: Date, duration: Double) -> Double {
        var time = played
        if let resumedAt { time += date.timeIntervalSince(resumedAt) }
        // Loops, like a reel.
        return duration > 0 ? time.truncatingRemainder(dividingBy: duration) : 0
    }

    private func togglePlay() {
        if let resumedAt {
            played += Date().timeIntervalSince(resumedAt)
            self.resumedAt = nil
        } else {
            resumedAt = Date()
        }
    }

    // MARK: Loading and export

    private func load() async {
        guard renderer == nil else { return }
        let picked = await store.reelPlan(trip: trip, stops: stops) {
            loadingStep = "Asking AI to pick the highlights"
            return await makeRequest()
        }
        loadingStep = "Loading photos and the map"
        let assets = await ReelAssets.load(trip: trip, plan: picked.plan, stops: stops, store: store)
        pickedByAI = picked.byAI
        renderer = ReelRenderer(assets: assets)
        played = 0
        resumedAt = Date()
    }

    /// What the AI sees: the busiest stops and a few photos at each, as small JPEGs.
    private func makeRequest() async -> ReelRequest {
        var infos: [ReelRequest.StopInfo] = []
        for (index, stop) in ReelPlanner.pickStops(stops, limit: ReelRequest.maxStops).enumerated() {
            var photos: [ReelRequest.Photo] = []
            for photo in ReelPlanner.pickPhotos(stop.photos, limit: ReelRequest.maxPhotosPerStop) {
                var image: String?
                var note: String?
                if case .placeholder(let symbol, _) = photo.ref {
                    note = "A drawn stand-in for a demo photo, showing a \(symbol.replacingOccurrences(of: ".", with: " ")) icon."
                } else if let full = await ReelAssets.image(for: photo, trip: trip, store: store, side: 384) {
                    image = full.jpegData(compressionQuality: 0.6)?.base64EncodedString()
                }
                photos.append(ReelRequest.Photo(
                    id: photo.id, by: trip.member(photo.ownerID)?.firstName ?? "Someone",
                    time: trip.text(photo.takenAt, .dateTime.hour().minute()), image: image, note: note
                ))
            }
            let name = store.placeNames[stop.nameKey]
            infos.append(ReelRequest.StopInfo(id: stop.id, name: name?.spot ?? "Stop \(index + 1)", city: name?.city,
                                              day: trip.dayNumber(for: stop.start), photos: photos))
        }
        return ReelRequest(tripName: trip.name, dates: trip.dateRangeText, places: trip.places.map(\.name),
                           people: trip.members.map(\.name), stops: infos)
    }

    private func makeVideo() async {
        guard let renderer else { return }
        export = .making(0)
        do {
            let url = try await ReelExporter.export(renderer, name: trip.name) { value in
                Task { @MainActor in
                    if case .making = export { export = .making(value) }
                }
            }
            export = .ready(url)
            await save(url)
        } catch {
            export = .failed(error.localizedDescription)
        }
    }

    private func save(_ url: URL) async {
        do {
            saveProblem = nil
            try await PhotoSaver.saveVideo(url)
            export = .saved(url)
        } catch {
            // The file is made, so sharing still works even if saving to Photos didn't.
            export = .ready(url)
            saveProblem = error.localizedDescription
        }
    }
}
