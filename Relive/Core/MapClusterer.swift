import Foundation

/// Stops that sit close together at the map's current zoom, drawn as one pin.
struct StopGroup: Identifiable, Hashable, Sendable {
    /// Indexes into the stops that were grouped, in time order.
    var stopIndexes: [Int]
    var latitude: Double
    var longitude: Double
    var photoCount: Int

    var id: Int { stopIndexes[0] }
    var isSingle: Bool { stopIndexes.count == 1 }
}

enum MapClusterer {
    /// Pins closer than this share of the visible map's width merge into one.
    static let mergeShareOfView = 0.12

    /// Merges stops closer than `mergeKm` into groups. Zoomed out across a country, each city
    /// becomes one group; zoomed into a city, its stops come apart again. Repeatedly joins the
    /// closest pair, so the result doesn't depend on the order of the stops.
    static func groups(_ stops: [Stop], mergeKm: Double) -> [StopGroup] {
        var groups = stops.enumerated().map { index, stop in
            StopGroup(stopIndexes: [index], latitude: stop.latitude, longitude: stop.longitude,
                      photoCount: stop.photos.count)
        }
        while groups.count > 1 {
            var best: (i: Int, j: Int, km: Double)?
            for i in groups.indices {
                for j in groups.indices where j > i {
                    let km = Geo.distanceKm(groups[i].latitude, groups[i].longitude,
                                            groups[j].latitude, groups[j].longitude)
                    if km < mergeKm, km < (best?.km ?? .infinity) { best = (i, j, km) }
                }
            }
            guard let best else { break }
            let a = groups[best.i], b = groups[best.j]
            // Weighted by photos, so the pin leans toward where most of them were taken.
            let total = Double(a.photoCount + b.photoCount)
            groups[best.i] = StopGroup(
                stopIndexes: (a.stopIndexes + b.stopIndexes).sorted(),
                latitude: (a.latitude * Double(a.photoCount) + b.latitude * Double(b.photoCount)) / total,
                longitude: (a.longitude * Double(a.photoCount) + b.longitude * Double(b.photoCount)) / total,
                photoCount: a.photoCount + b.photoCount
            )
            groups.remove(at: best.j)
        }
        return groups.sorted { $0.id < $1.id }
    }

    /// The order the path visits groups: every photo in time order mapped to its group,
    /// skipping repeats, so going A → B → A draws there and back even though A is one stop.
    static func path(through groups: [StopGroup], stops: [Stop]) -> [StopGroup] {
        let groupOfStop = Dictionary(uniqueKeysWithValues: groups.flatMap { g in g.stopIndexes.map { ($0, g) } })
        let visits = stops.enumerated()
            .flatMap { index, stop in stop.photos.map { (time: $0.takenAt, group: groupOfStop[index]) } }
            .sorted { $0.time < $1.time }
        var path: [StopGroup] = []
        for visit in visits {
            guard let group = visit.group else { continue }
            if path.last?.id != group.id { path.append(group) }
        }
        return path
    }
}
