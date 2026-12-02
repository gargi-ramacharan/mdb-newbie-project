import Foundation

/// One pin on the trip map: photos taken at the same place, however far apart in time.
struct Stop: Identifiable, Hashable, Sendable {
    /// Time-ordered; every photo has a location.
    var photos: [TripPhoto]
    var latitude: Double
    var longitude: Double

    /// Stable while the stop's first photo stays the same.
    var id: UUID { photos[0].id }
    var start: Date { photos[0].takenAt }
    var end: Date { photos[photos.count - 1].takenAt }
    var nameKey: String { Geo.key(latitude, longitude) }
}

enum StopClusterer {
    /// A photo joins a stop when it is within this distance of the stop's centre. Time doesn't
    /// matter: a long stay, or coming back on another day, stays one stop. Kept about as small as
    /// phone GPS allows (indoors it drifts 30-100 m); the map merges stops further when zoomed out.
    static let radiusKm = 0.1

    /// Groups located photos into stops, returned in order of each stop's first photo.
    static func stops(from photos: [TripPhoto]) -> [Stop] {
        let located = photos.filter(\.hasLocation).sorted { $0.takenAt < $1.takenAt }
        var stops: [Stop] = []

        for photo in located {
            let lat = photo.latitude!, lon = photo.longitude!
            // Join the closest stop in range, so a photo between two places picks the nearer one.
            let nearest = stops.indices
                .map { (index: $0, km: Geo.distanceKm(stops[$0].latitude, stops[$0].longitude, lat, lon)) }
                .filter { $0.km <= radiusKm }
                .min { $0.km < $1.km }
            if let i = nearest?.index {
                stops[i].photos.append(photo)
                let n = Double(stops[i].photos.count)
                stops[i].latitude += (lat - stops[i].latitude) / n
                stops[i].longitude += (lon - stops[i].longitude) / n
            } else {
                stops.append(Stop(photos: [photo], latitude: lat, longitude: lon))
            }
        }
        return stops.sorted { $0.start < $1.start }
    }
}
