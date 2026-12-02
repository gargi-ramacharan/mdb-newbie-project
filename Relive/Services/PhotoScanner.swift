import Photos
import UIKit

/// Photos from your camera roll that look like they belong to a trip and aren't pooled yet.
struct ScanResult: Sendable {
    /// Taken during the trip dates and near one of its places.
    var suggested: [TripPhoto] = []
    /// Taken during the trip dates but with no GPS.
    var noLocation: [TripPhoto] = []
    /// Taken during the trip dates but outside every place's radius. Left out.
    var elsewhereCount = 0

    var all: [TripPhoto] { suggested + noLocation }
}

enum PhotoScanner {
    static var status: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    static func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// Finds your not-yet-pooled photos for a trip. Nothing is added to the trip here.
    static func scan(trip: Trip, me: Member) async -> ScanResult {
        if trip.isDemo {
            return sort(SeedData.demoCameraRoll(trip: trip, me: me), for: trip)
        }
        guard status == .authorized || status == .limited else { return ScanResult() }
        return await Task.detached(priority: .userInitiated) {
            sort(cameraRollPhotos(trip: trip, ownerID: me.id), for: trip)
        }.value
    }

    private static func sort(_ photos: [TripPhoto], for trip: Trip) -> ScanResult {
        var result = ScanResult()
        for photo in photos {
            if let lat = photo.latitude, let lon = photo.longitude {
                if trip.isNearPlaces(latitude: lat, longitude: lon) {
                    result.suggested.append(photo)
                } else {
                    result.elsewhereCount += 1
                }
            } else {
                result.noLocation.append(photo)
            }
        }
        return result
    }

    /// Camera-roll photos inside the trip dates that aren't in the album yet. Screenshots are skipped.
    private static func cameraRollPhotos(trip: Trip, ownerID: UUID) -> [TripPhoto] {
        let interval = trip.interval()
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@",
            interval.start as NSDate, interval.end as NSDate
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        // Pooled photos, and images this app saved, aren't suggested.
        var pooled = PhotoSaver.savedIdentifiers
        for photo in trip.photos {
            if case .asset(let id) = photo.ref { pooled.insert(id) }
        }

        let uploaded = AlreadyUploaded(trip: trip, owner: ownerID)

        var photos: [TripPhoto] = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in
            guard !pooled.contains(asset.localIdentifier),
                  !asset.mediaSubtypes.contains(.photoScreenshot),
                  let takenAt = asset.creationDate,
                  !uploaded.contains(takenAt) else { return }
            photos.append(TripPhoto(
                ownerID: ownerID,
                takenAt: takenAt,
                latitude: asset.location?.coordinate.latitude,
                longitude: asset.location?.coordinate.longitude,
                ref: .asset(asset.localIdentifier)
            ))
        }
        return photos
    }

    /// Photos you picked by hand from your whole library, any date or place, as trip photos
    /// with each photo's own time and GPS. Ones already in the trip are left out. `unreadable`
    /// counts picks the app can't open, which happens when it may only see some of your photos.
    static func picked(_ identifiers: [String], trip: Trip, ownerID: UUID) -> (photos: [TripPhoto], unreadable: Int) {
        var inTrip = Set(trip.photos.compactMap { photo -> String? in
            if case .asset(let id) = photo.ref { return id }
            return nil
        })
        let uploaded = AlreadyUploaded(trip: trip, owner: ownerID)
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var found: [String: PHAsset] = [:]
        assets.enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }

        var photos: [TripPhoto] = []
        for id in identifiers {
            guard let asset = found[id] else { continue }
            let takenAt = asset.creationDate ?? Date()
            guard !inTrip.contains(id), !uploaded.contains(takenAt) else { continue }
            inTrip.insert(id)
            photos.append(TripPhoto(
                ownerID: ownerID,
                takenAt: takenAt,
                latitude: asset.location?.coordinate.latitude,
                longitude: asset.location?.coordinate.longitude,
                ref: .asset(id)
            ))
        }
        return (photos, identifiers.count - found.count)
    }

    /// A JPEG of a camera-roll photo whose long edge is at most `maxSide` pixels. This is what
    /// gets uploaded, never the original. `nil` if the photo is gone or can't be loaded.
    static func jpegData(for localIdentifier: String, maxSide: CGFloat, quality: CGFloat = 0.8) async -> Data? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        // Photos kept in iCloud are downloaded for the upload.
        options.isNetworkAccessAllowed = true
        let image: UIImage? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: maxSide, height: maxSide),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
        return image?.jpegData(compressionQuality: quality)
    }

    /// Loads a camera-roll photo scaled to roughly `side` pixels. `.aspectFill` covers a
    /// `side`-square (for tiles); `.aspectFit` fits inside it, keeping the whole photo.
    static func image(for localIdentifier: String, side: CGFloat, contentMode: PHImageContentMode = .aspectFill) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        // With this delivery mode Photos calls the handler exactly once.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: contentMode,
                options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
