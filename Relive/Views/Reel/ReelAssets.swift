import SwiftUI
import MapKit

/// Everything a reel draws, loaded up front so playback and video export never wait:
/// the chosen photos and a satellite map of the stops with each stop's spot on it.
struct ReelAssets: @unchecked Sendable {
    /// Reel canvas size in points; the video is this many pixels.
    static let canvas = CGSize(width: 1080, height: 1920)

    struct Scene {
        var stop: Stop
        var caption: String
        /// The photos with the look applied, each with how to show it.
        var photos: [(photo: TripPhoto, image: UIImage, shot: ReelPlan.Shot)]
        /// Where the stop sits on `map`, in canvas points.
        var mapPoint: CGPoint
    }

    var trip: Trip
    var plan: ReelPlan
    var scenes: [Scene]
    /// Covers the canvas; `nil` offline, when the reel draws the path on plain ink.
    var map: UIImage?
    var stats: TripStats

    @MainActor
    static func load(trip: Trip, plan: ReelPlan, stops: [Stop], store: TripStore) async -> ReelAssets {
        let byID = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, $0) })
        let chosen = plan.stops.compactMap { item in byID[item.stopID].map { (item, $0) } }
        let coordinates = chosen.map { CLLocationCoordinate2D(latitude: $0.1.latitude, longitude: $0.1.longitude) }
        let snapshot = await mapSnapshot(of: coordinates)

        var scenes: [Scene] = []
        for (index, (item, stop)) in chosen.enumerated() {
            var photos: [(TripPhoto, UIImage, ReelPlan.Shot)] = []
            for shot in item.shots {
                guard let photo = stop.photos.first(where: { $0.id == shot.photoID }),
                      let image = await image(for: photo, trip: trip, store: store) else { continue }
                let graded = await Task.detached(priority: .userInitiated) { ReelLooks.apply(plan.look, to: image) }.value
                photos.append((photo, graded, shot))
            }
            guard !photos.isEmpty else { continue }
            let point = snapshot.map { $0.point(for: coordinates[index]) }
                ?? fallbackPoint(coordinates[index], among: coordinates)
            scenes.append(Scene(stop: stop, caption: item.caption, photos: photos, mapPoint: point))
        }
        let stats = TripStats.compute(trip: trip, stops: stops, names: store.placeNames)
        return ReelAssets(trip: trip, plan: plan, scenes: scenes, map: snapshot?.image, stats: stats)
    }

    /// A photo at a size that stays sharp on the 1080 x 1920 canvas without weighing down playback.
    @MainActor
    static func image(for photo: TripPhoto, trip: Trip, store: TripStore, side: CGFloat = 1600) async -> UIImage? {
        switch photo.ref {
        case .asset(let id):
            return await PhotoScanner.image(for: id, side: side, contentMode: .aspectFit)
        case .remote(let path):
            guard let data = await store.albumPhoto(path: path), let full = UIImage(data: data) else { return nil }
            let scale = min(1, side / max(full.size.width, full.size.height))
            return await full.byPreparingThumbnail(ofSize: CGSize(width: full.size.width * scale,
                                                                  height: full.size.height * scale)) ?? full
        case .placeholder(let symbol, _):
            let paper = trip.member(photo.ownerID)?.color ?? Theme.card
            let renderer = ImageRenderer(content: PlaceholderPhoto(symbol: symbol, paper: paper)
                .frame(width: 400, height: 400))
            renderer.scale = 3
            return renderer.uiImage
        }
    }

    /// A satellite view framing every stop, one pixel per canvas point (larger snapshots fail).
    private static func mapSnapshot(of coordinates: [CLLocationCoordinate2D]) async -> MKMapSnapshotter.Snapshot? {
        guard !coordinates.isEmpty else { return nil }
        let lats = coordinates.map(\.latitude), lons = coordinates.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2,
                                            longitude: (lons.min()! + lons.max()!) / 2)
        // Room around the stops for the captions at the bottom; never closer than a few streets.
        let span = MKCoordinateSpan(latitudeDelta: max((lats.max()! - lats.min()!) * 1.9, 0.02),
                                    longitudeDelta: max((lons.max()! - lons.min()!) * 1.6, 0.02))
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, span: span)
        options.size = canvas
        options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        options.traitCollection = UITraitCollection(displayScale: 1)
        do {
            return try await MKMapSnapshotter(options: options).start()
        } catch {
            print("Reel map snapshot failed: \(error)")
            return nil
        }
    }

    /// Without a map: lays the stops out by latitude and longitude in the middle of the canvas.
    private static func fallbackPoint(_ c: CLLocationCoordinate2D, among all: [CLLocationCoordinate2D]) -> CGPoint {
        let lats = all.map(\.latitude), lons = all.map(\.longitude)
        let width = max(lons.max()! - lons.min()!, 1e-6), height = max(lats.max()! - lats.min()!, 1e-6)
        let box = CGRect(x: 180, y: 520, width: canvas.width - 360, height: canvas.height - 1100)
        let x = all.count == 1 ? box.midX : box.minX + box.width * (c.longitude - lons.min()!) / width
        let y = all.count == 1 ? box.midY : box.maxY - box.height * (c.latitude - lats.min()!) / height
        return CGPoint(x: x, y: y)
    }
}
