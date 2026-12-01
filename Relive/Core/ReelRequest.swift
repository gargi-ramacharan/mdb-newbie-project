import Foundation

/// What the app sends the server's `highlight-reel` function so AI can plan a reel: the trip,
/// the candidate stops, and small copies of their candidate photos.
struct ReelRequest: Codable, Sendable, Equatable {
    struct Photo: Codable, Sendable, Equatable {
        var id: UUID
        /// First name of who took it.
        var by: String
        /// Local time it was taken, like "9:40 AM".
        var time: String
        /// A small JPEG, base64. `nil` for the demo's drawn stand-ins, which get `note` instead.
        var image: String?
        var note: String?
    }

    struct StopInfo: Codable, Sendable, Equatable {
        var id: UUID
        var name: String
        var city: String?
        /// Day of the trip, from 1.
        var day: Int
        var photos: [Photo]
    }

    var tripName: String
    var dates: String
    var places: [String]
    var people: [String]
    /// In time order.
    var stops: [StopInfo]

    /// Caps on what's sent, to keep the request small and the AI's choice manageable.
    static let maxStops = 10
    static let maxPhotosPerStop = 6
}
