import Foundation

/// A trip's highlight reel as an edit: its words, which stops, which photos at each, and how
/// to cut them together (colour look, pace, and per photo a crop, camera move and transition).
/// Made on the phone by `ReelPlanner`, or by AI on the server, which looks at the photos.
struct ReelPlan: Codable, Equatable, Sendable {
    var title: String
    var subtitle: String
    /// In time order.
    var stops: [ReelStop]
    /// The last card's line.
    var outro: String
    /// The colour grade applied to every photo.
    var look: Look = .natural
    var pace: Pace = .medium

    enum Look: String, Codable, CaseIterable, Sendable {
        case natural, warm, film, vivid, cool, mono
    }

    enum Pace: String, Codable, CaseIterable, Sendable {
        case slow, medium, fast

        /// Seconds each photo stays on screen.
        var photoSeconds: Double {
            switch self {
            case .slow: 2.2
            case .medium: 1.7
            case .fast: 1.25
            }
        }

        /// Seconds the map shows each stop.
        var mapSeconds: Double {
            switch self {
            case .slow: 2.0
            case .medium: 1.8
            case .fast: 1.5
            }
        }
    }

    /// How the camera moves across a photo while it's on screen.
    enum Motion: String, Codable, CaseIterable, Sendable {
        case pushIn = "push_in", pullOut = "pull_out", panLeft = "pan_left", panRight = "pan_right"
    }

    /// How a photo replaces what was on screen before it.
    enum Transition: String, Codable, CaseIterable, Sendable {
        case crossfade, zoom, slide, whip, flash
    }

    /// One photo in the reel and how it's shown.
    struct Shot: Codable, Equatable, Sendable {
        var photoID: UUID
        /// Where the subject is, 0...1 from the left and from the top. The crop keeps it in frame.
        var focusX = 0.5
        var focusY = 0.5
        var motion = Motion.pushIn
        var transition = Transition.crossfade
    }

    struct ReelStop: Codable, Equatable, Sendable {
        var stopID: UUID
        /// In the order they play.
        var shots: [Shot]
        var caption: String

        var photoIDs: [UUID] { shots.map(\.photoID) }
    }
}

extension ReelPlan.ReelStop {
    /// Shots with the app's own camera moves and transitions, for plans that only pick photos.
    init(stopID: UUID, photoIDs: [UUID], caption: String, startingAt offset: Int = 0) {
        self.init(stopID: stopID, shots: ReelPlanner.defaultShots(photoIDs, offset: offset), caption: caption)
    }
}

enum ReelPlanner {
    static let maxStops = 6
    static let maxPhotosPerStop = 3

    /// The plan the phone makes on its own: the busiest stops, a few photos from each,
    /// spread across the people who took them, captioned with the place's name, with
    /// camera moves and transitions varied so no two cuts in a row look the same.
    static func plan(trip: Trip, stops: [Stop], names: [String: PlaceName]) -> ReelPlan {
        let chosen = pickStops(stops)
        var shotsSoFar = 0
        return ReelPlan(
            title: trip.name,
            subtitle: trip.places.map(\.name).joined(separator: ", "),
            stops: chosen.enumerated().map { index, stop in
                let ids = pickPhotos(stop.photos).map(\.id)
                defer { shotsSoFar += ids.count }
                return ReelPlan.ReelStop(stopID: stop.id, photoIDs: ids,
                                         caption: names[stop.nameKey]?.spot ?? "Stop \(index + 1)",
                                         startingAt: shotsSoFar)
            },
            outro: "Everyone's photos, one trip."
        )
    }

    /// Centred shots whose moves and transitions take turns. The first photo of a stop
    /// cross-fades in from the map; the rest cut with a slide, zoom or whip.
    static func defaultShots(_ photoIDs: [UUID], offset: Int) -> [ReelPlan.Shot] {
        let motions: [ReelPlan.Motion] = [.pushIn, .panLeft, .pullOut, .panRight]
        let cuts: [ReelPlan.Transition] = [.slide, .zoom, .whip]
        return photoIDs.enumerated().map { index, id in
            let n = offset + index
            return ReelPlan.Shot(photoID: id, motion: motions[n % motions.count],
                                 transition: index == 0 ? .crossfade : cuts[n % cuts.count])
        }
    }

    /// Up to `maxStops`: the ones with the most photos when there are more, back in time order.
    static func pickStops(_ stops: [Stop], limit: Int = maxStops) -> [Stop] {
        guard stops.count > limit else { return stops }
        let busiest = stops.enumerated()
            .sorted { ($0.element.photos.count, -$0.offset) > ($1.element.photos.count, -$1.offset) }
            .prefix(limit)
        return busiest.sorted { $0.offset < $1.offset }.map(\.element)
    }

    /// Up to `limit` photos, taking turns between the people who took them, each person's
    /// spread out over the stop, played back in time order.
    static func pickPhotos(_ photos: [TripPhoto], limit: Int = maxPhotosPerStop) -> [TripPhoto] {
        guard photos.count > limit else { return photos }
        var byOwner: [UUID: [TripPhoto]] = [:]
        var owners: [UUID] = []
        for photo in photos.sorted(by: { $0.takenAt < $1.takenAt }) {
            if byOwner[photo.ownerID] == nil { owners.append(photo.ownerID) }
            byOwner[photo.ownerID, default: []].append(photo)
        }
        var picked: [TripPhoto] = []
        var round = 0
        while picked.count < limit {
            var tookAny = false
            for owner in owners where picked.count < limit {
                let theirs = byOwner[owner]!
                // Spread each person's picks: first, then middle, then the rest in order.
                let order = spreadOrder(theirs.count)
                guard round < order.count else { continue }
                picked.append(theirs[order[round]])
                tookAny = true
            }
            if !tookAny { break }
            round += 1
        }
        return picked.sorted { $0.takenAt < $1.takenAt }
    }

    /// Indexes 0..<count in the order that keeps picks far apart: first, middle, quarters, ...
    static func spreadOrder(_ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var order = [0]
        var seen: Set<Int> = [0]
        var parts = 2
        while order.count < count {
            for k in stride(from: 1, to: parts, by: 2) {
                let index = (count * k) / parts
                if !seen.contains(index) {
                    seen.insert(index)
                    order.append(index)
                }
            }
            parts *= 2
            if parts > count * 4 {
                order += (0..<count).filter { !seen.contains($0) }
                break
            }
        }
        return order
    }

    /// Makes a plan from elsewhere (AI) safe to play: only stops and photos this trip has,
    /// each photo at its own stop, within the limits, in time order, with no empty stops,
    /// and subject points inside the photo. `nil` when nothing usable is left.
    static func validated(_ plan: ReelPlan, stops: [Stop]) -> ReelPlan? {
        let order = Dictionary(uniqueKeysWithValues: stops.enumerated().map { ($1.id, $0) })
        var seenStops: Set<UUID> = []
        let kept: [ReelPlan.ReelStop] = plan.stops.compactMap { item in
            guard let index = order[item.stopID], !seenStops.contains(item.stopID) else { return nil }
            let stop = stops[index]
            let ownIDs = Set(stop.photos.map(\.id))
            var seenPhotos: Set<UUID> = []
            let shots = item.shots
                .filter { ownIDs.contains($0.photoID) && seenPhotos.insert($0.photoID).inserted }
                .prefix(maxPhotosPerStop)
                .map { shot -> ReelPlan.Shot in
                    var shot = shot
                    shot.focusX = clamp(shot.focusX)
                    shot.focusY = clamp(shot.focusY)
                    return shot
                }
            // A stop counts as used only once it has photos, so a later, valid mention still gets in.
            guard !shots.isEmpty else { return nil }
            seenStops.insert(item.stopID)
            let caption = item.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            return ReelPlan.ReelStop(stopID: item.stopID, shots: Array(shots),
                                     caption: caption.isEmpty ? "Stop \(index + 1)" : String(caption.prefix(80)))
        }
        .sorted { order[$0.stopID]! < order[$1.stopID]! }
        guard !kept.isEmpty else { return nil }
        func clean(_ text: String, _ limit: Int) -> String {
            String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }
        return ReelPlan(title: clean(plan.title, 60), subtitle: clean(plan.subtitle, 90),
                        stops: Array(kept.prefix(maxStops)), outro: clean(plan.outro, 90),
                        look: plan.look, pace: plan.pace)
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0.5
    }
}
