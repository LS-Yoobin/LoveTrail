import AVFoundation
import CryptoKit
import Foundation
import UIKit

/// Moments (`moments.json` + `ThumbnailStore`) ↔ `/couple/moments` (BAB-67).
///
/// Synced: the photo (the stored thumbnail JPEG), date taken, place, coordinates,
/// caption, lock state and prompt.
///
/// Kept local:
/// - Pin state (each partner pins their own), Photos-library asset ids, "added from
///   On This Day", country.
///
/// Founding moments ("Your First Memories": "When we first met" / "When we became
/// official") are shared by the couple (product decision 2026-11-27). Each device
/// re-creates them with a new local id whenever the photo changes, so they are not
/// matched by local id: each prompt maps to one fixed server id per couple
/// (`foundingRecordId`). They sync once the server couple id is known.
/// - The first one written to the server wins: a device's first write sends a base
///   of 1970, so the server answers 409 if the record already exists and this device
///   adopts the server's version instead of overwriting it.
/// - A different photo this device had before adopting is kept as a regular moment.
/// - The moment's timestamp is the founding date; `CoupleProfileSyncResource` mirrors
///   adopted dates into `first_met_date` / `official_date`.
/// Reels sync as video (`media_type: video`, uploaded through the file server's
/// `video` field). The server keeps one media file per moment, so the partner's phone
/// makes the thumbnail from the video.
/// - Moment voice notes (no playback reads them today).
@MainActor
final class MomentsSyncResource: CoupleSyncCollection, CoupleSyncMediaHandling {
    let key = "moments"
    let path = "couple/moments"

    private let dpm: DataPersistenceManager
    private let registry: SyncMediaRegistry
    private let thumbnails: ThumbnailStore
    private var signedMediaURLs: [String: String] = [:]

    init(
        dpm: DataPersistenceManager = .shared,
        registry: SyncMediaRegistry = .shared,
        thumbnails: ThumbnailStore = .shared
    ) {
        self.dpm = dpm
        self.registry = registry
        self.thumbnails = thumbnails
    }

    private static func mediaKey(_ recordId: String) -> String { "moment.\(recordId)" }
    /// Marks a wanted media entry as a video (stored in the entry's unused fingerprint).
    private static let wantedVideoMarker = "type:video"

    /// The file that represents this moment on the server: the reel video if there is
    /// one, otherwise the stored photo.
    private func mediaFile(for moment: Moment) -> (url: URL, type: String) {
        if let videoURL = moment.resolvedVideoURL {
            return (videoURL, "video")
        }
        return (thumbnails.url(for: moment.id), "photo")
    }
    private static func wantedMediaKey(_ recordId: String) -> String { "moment.\(recordId).wanted" }

    private static func isFoundingPrompt(_ prompt: String?) -> Bool {
        guard let prompt else { return false }
        return HomeViewModel.foundingPrompts.contains(prompt)
    }

    // MARK: Founding moments

    /// Fixed order, so `syncedEntries()` is deterministic.
    static let foundingPromptOrder = ["When we became official", "When we first met"]

    /// The server id of a founding moment: the same on both phones of a couple, and
    /// different for every couple (first 12 bytes of a SHA-256).
    static func foundingRecordId(coupleProfileId: String, prompt: String) -> String {
        let digest = SHA256.hash(data: Data("covela.founding.v1|\(coupleProfileId.lowercased())|\(prompt)".utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The founding moment shown for a prompt (HomeViewModel keeps one; if a stale
    /// duplicate exists, the most recently pinned wins, like its repair).
    static func canonicalFounding(in moments: [Moment], prompt: String) -> Moment? {
        moments.filter { $0.promptText == prompt }
            .max { ($0.pinnedAt ?? .distantPast) < ($1.pinnedAt ?? .distantPast) }
    }

    private static func adoptedKey(_ recordId: String) -> String { "founding.adopted.\(recordId)" }
    private static func serverDeletedKey(_ recordId: String) -> String { "founding.deleted.\(recordId)" }
    private static let firstWriteBase = "1970-01-01T00:00:00.000Z"

    /// Whether this device has seen the couple's founding record for `prompt` on the
    /// server (its own write came back, or the partner's was adopted).
    static func isFoundingAdopted(prompt: String, dpm: DataPersistenceManager = .shared, registry: SyncMediaRegistry = .shared) -> Bool {
        guard let couple = dpm.loadServerCoupleProfileId() else { return false }
        return registry.entry(for: adoptedKey(foundingRecordId(coupleProfileId: couple, prompt: prompt))) != nil
    }

    private var coupleProfileId: String? { dpm.loadServerCoupleProfileId() }

    /// Founding prompt for a server id of this couple, if it is one. On the first sync
    /// moments are pulled before the couple profile, so the couple id may come from
    /// the record itself (`couple_profile_id`, set by the server for this couple).
    private func foundingPrompt(forRecordId recordId: String, dto: [String: Any]? = nil) -> String? {
        guard let couple = coupleProfileId ?? (dto?["couple_profile_id"] as? String) else { return nil }
        return Self.foundingPromptOrder.first { Self.foundingRecordId(coupleProfileId: couple, prompt: $0) == recordId }
    }

    /// Every moment that syncs, with its server id: regular moments by their local id,
    /// founding moments by their fixed couple id (only once the couple id is known).
    private func syncedEntries(_ moments: [Moment]? = nil) -> [(moment: Moment, recordId: String)] {
        let all = moments ?? dpm.loadMoments()
        var entries = all.filter { !HomeViewModel.isFoundingMoment($0) }
            .map { (moment: $0, recordId: SyncIDCodec.objectId(for: $0.id)) }
        if let couple = coupleProfileId {
            for prompt in Self.foundingPromptOrder {
                guard let founding = Self.canonicalFounding(in: all, prompt: prompt) else { continue }
                entries.append((moment: founding, recordId: Self.foundingRecordId(coupleProfileId: couple, prompt: prompt)))
            }
        }
        return entries
    }

    /// This device's founding record is on the server now: later partner edits are
    /// edits of the shared record, not a first adoption.
    func didWrite(recordId: String) {
        guard foundingPrompt(forRecordId: recordId) != nil else { return }
        registry.record(key: Self.adoptedKey(recordId), remotePath: "1", fingerprint: nil)
        registry.remove(key: Self.serverDeletedKey(recordId))
    }

    func baseForFirstWrite(recordId: String) -> String? {
        guard foundingPrompt(forRecordId: recordId) != nil else { return nil }
        // After the partner deleted it, re-creating it here is a deliberate new write.
        if registry.entry(for: Self.serverDeletedKey(recordId)) != nil { return nil }
        return Self.firstWriteBase
    }

    // MARK: Collection

    func localRecords() -> [String: [String: Any]] {
        var records: [String: [String: Any]] = [:]
        for (moment, recordId) in syncedEntries() {
            let media = mediaFile(for: moment)
            var body: [String: Any?] = [
                "media_type": media.type,
                "timestamp": SyncJSON.string(from: moment.dateTaken),
                "place_name": Self.nonEmpty(moment.placeName),
                "caption": moment.caption ?? "",
                "is_locked": moment.isLocked,
                "unlock_at": moment.unlockTime.map(SyncJSON.string(from:)),
                "prompt": Self.nonEmpty(moment.promptText),
            ]
            if let latitude = moment.latitude, let longitude = moment.longitude {
                body["coordinates"] = ["latitude": latitude, "longitude": longitude]
            }
            // While the partner's file for this record is still being downloaded, the
            // record already *is* that file: report its path. Otherwise the download
            // reads as a local change and is written back, which bumps the record's
            // `updated_at` and turns the author's next edit into a false 409 (dropped).
            // This holds even when an older file is still on disk under the same local
            // id: a first memory the partner edited keeps this device's row and file
            // until the new photo arrives (QA 2026-11-27, F11). This device's own new
            // photo is never hidden by it: uploading clears the pending download.
            let downloaded = registry.entry(for: Self.mediaKey(recordId))?.remotePath
            let pending = registry.entry(for: Self.wantedMediaKey(recordId))?.remotePath
            let mediaPath: String?
            if let pending, pending != downloaded {
                mediaPath = pending
            } else {
                mediaPath = registry.remotePath(for: Self.mediaKey(recordId), fileAt: media.url) ?? pending
            }
            if let mediaPath {
                body["media_path"] = mediaPath
            }
            // A founding record is first written only with its photo, so a record
            // without one can never become the couple's "first on the server".
            if mediaPath == nil, HomeViewModel.isFoundingMoment(moment),
               registry.entry(for: Self.adoptedKey(recordId)) == nil {
                continue
            }
            records[recordId] = SyncJSON.compacted(body)
        }
        return records
    }

    func comparableBody(fromServer dto: [String: Any]) -> [String: Any]? {
        guard let timestamp = SyncJSON.date(from: dto["timestamp"]) else { return nil }
        let prompt = Self.nonEmpty(dto["prompt"] as? String)
        if Self.isFoundingPrompt(prompt) {
            // Only this couple's fixed record for that prompt is a founding moment.
            let recordId = (dto["id"] as? String)?.lowercased() ?? ""
            guard foundingPrompt(forRecordId: recordId, dto: dto) == prompt else { return nil }
        }

        var body: [String: Any?] = [
            "media_type": (dto["media_type"] as? String) == "video" ? "video" : "photo",
            "timestamp": SyncJSON.string(from: timestamp),
            "place_name": Self.nonEmpty(dto["place_name"] as? String),
            "caption": dto["caption"] as? String ?? "",
            "is_locked": SyncJSON.bool(dto["is_locked"]) ?? false,
            "unlock_at": SyncJSON.date(from: dto["unlock_at"]).map(SyncJSON.string(from:)),
            "prompt": prompt,
            "media_path": Self.nonEmpty(dto["media_path"] as? String),
        ]
        if let coordinates = Self.coordinates(from: dto) {
            body["coordinates"] = ["latitude": coordinates.latitude, "longitude": coordinates.longitude]
        }
        return SyncJSON.compacted(body)
    }

    func applyRemote(upserts: [[String: Any]], deletedIds: [String]) {
        var moments = dpm.loadMoments()
        let deleted = Set(deletedIds)
        let polaroidIDs = LocalPolaroidStore.storedEntryIDs()

        moments.removeAll { moment in
            guard !HomeViewModel.isFoundingMoment(moment) else { return false }
            let recordId = SyncIDCodec.objectId(for: moment.id)
            guard deleted.contains(recordId) else { return false }
            thumbnails.remove(for: moment.id)
            registry.remove(key: Self.mediaKey(recordId))
            registry.remove(key: Self.wantedMediaKey(recordId))
            return true
        }
        for recordId in deleted {
            guard let prompt = foundingPrompt(forRecordId: recordId) else { continue }
            applyFoundingDeletion(prompt: prompt, recordId: recordId, in: &moments)
        }

        for dto in upserts {
            guard let recordId = (dto["id"] as? String)?.lowercased(),
                  let timestamp = SyncJSON.date(from: dto["timestamp"]) else { continue }
            let prompt = Self.nonEmpty(dto["prompt"] as? String)
            if Self.isFoundingPrompt(prompt) {
                guard let prompt, foundingPrompt(forRecordId: recordId, dto: dto) == prompt else { continue }
                if coupleProfileId == nil, let couple = dto["couple_profile_id"] as? String {
                    // Same value the couple profile pull would save a moment later.
                    dpm.saveServerCoupleProfileId(couple)
                }
                applyFoundingUpsert(dto, prompt: prompt, recordId: recordId, timestamp: timestamp, in: &moments)
                continue
            }

            let index = moments.firstIndex { SyncIDCodec.matches($0.id, objectId: recordId) }
            let existing = index.map { moments[$0] }
            // A Moment the server revealed from one of *this* user's polaroids (BAB-143)
            // keeps the polaroid's UUID, so the app's own 9 PM reveal recognises it
            // instead of adding a second copy.
            let polaroidId = polaroidIDs.first { SyncIDCodec.matches($0, objectId: recordId) }
            guard let localId = existing?.id ?? polaroidId ?? SyncIDCodec.uuid(forObjectId: recordId) else { continue }

            // `dateTaken` is immutable, so rebuild the value and carry local-only fields over.
            var moment = Moment(syncedId: localId, dateTaken: timestamp, copying: existing)
            moment.placeName = Self.nonEmpty(dto["place_name"] as? String)
            let caption = dto["caption"] as? String ?? ""
            moment.caption = caption.isEmpty ? nil : caption
            moment.isLocked = SyncJSON.bool(dto["is_locked"]) ?? false
            moment.unlockTime = SyncJSON.date(from: dto["unlock_at"])
            moment.promptText = prompt
            if let coordinates = Self.coordinates(from: dto) {
                moment.latitude = coordinates.latitude
                moment.longitude = coordinates.longitude
            } else {
                moment.latitude = nil
                moment.longitude = nil
            }
            if existing == nil {
                moment.isPlaceNameUserSet = moment.placeName != nil
            }

            if let index {
                moments[index] = moment
            } else {
                moments.append(moment)
            }

            if let mediaPath = Self.nonEmpty(dto["media_path"] as? String),
               registry.entry(for: Self.mediaKey(recordId))?.remotePath != mediaPath {
                let isVideo = (dto["media_type"] as? String) == "video"
                registry.record(
                    key: Self.wantedMediaKey(recordId),
                    remotePath: mediaPath,
                    fingerprint: isVideo ? Self.wantedVideoMarker : nil
                )
                if let url = dto["media_url"] as? String { signedMediaURLs[recordId] = url }
            }
        }

        moments.sort { $0.dateTaken > $1.dateTaken }
        dpm.saveMoments(moments)
    }

    /// The couple's founding record for `prompt` arrived (the partner's, or this
    /// device's own write coming back).
    private func applyFoundingUpsert(_ dto: [String: Any], prompt: String, recordId: String, timestamp: Date, in moments: inout [Moment]) {
        let existing = Self.canonicalFounding(in: moments, prompt: prompt)
        let serverPath = Self.nonEmpty(dto["media_path"] as? String)
        let ownPath = registry.entry(for: Self.mediaKey(recordId))?.remotePath
        let adopted = registry.entry(for: Self.adoptedKey(recordId)) != nil

        if let existing, !adopted, serverPath != ownPath {
            // First time this device sees the couple's record and it isn't the photo
            // this device uploaded: the record on the server wins, and the photo this
            // device had is kept as a regular moment (product decision 2026-11-27).
            moments.append(Self.regularCopy(of: existing, thumbnails: thumbnails))
            registry.remove(key: Self.mediaKey(recordId))
            CoupleSyncLog.event("founding \(Self.logName(prompt)) adopted from server; local photo kept as a moment")
        }

        let localId = existing?.id ?? SyncIDCodec.uuid(forObjectId: recordId) ?? UUID()
        var founding = Moment(syncedId: localId, dateTaken: timestamp, copying: existing)
        founding.promptText = prompt
        founding.isPinned = true
        founding.pinnedAt = existing?.pinnedAt ?? Date()
        founding.placeName = Self.nonEmpty(dto["place_name"] as? String)
        let caption = dto["caption"] as? String ?? ""
        founding.caption = caption.isEmpty ? nil : caption
        if let coordinates = Self.coordinates(from: dto) {
            founding.latitude = coordinates.latitude
            founding.longitude = coordinates.longitude
        } else {
            founding.latitude = nil
            founding.longitude = nil
        }
        moments.removeAll { $0.promptText == prompt }
        moments.append(founding)

        registry.record(key: Self.adoptedKey(recordId), remotePath: "1", fingerprint: nil)
        registry.remove(key: Self.serverDeletedKey(recordId))
        dpm.saveFoundingPhotoDate(timestamp, promptText: prompt)

        if let serverPath, registry.entry(for: Self.mediaKey(recordId))?.remotePath != serverPath {
            registry.record(key: Self.wantedMediaKey(recordId), remotePath: serverPath, fingerprint: nil)
            if let url = dto["media_url"] as? String { signedMediaURLs[recordId] = url }
        }
    }

    /// The couple's founding record for `prompt` was deleted on the server.
    private func applyFoundingDeletion(prompt: String, recordId: String, in moments: inout [Moment]) {
        let adopted = registry.entry(for: Self.adoptedKey(recordId)) != nil
        registry.record(key: Self.serverDeletedKey(recordId), remotePath: "1", fingerprint: nil)
        registry.remove(key: Self.adoptedKey(recordId))
        registry.remove(key: Self.wantedMediaKey(recordId))
        // A founding moment this device never synced is not the deleted one: keep it;
        // it is written again as a new record.
        guard adopted else { return }
        for moment in moments where moment.promptText == prompt { thumbnails.remove(for: moment.id) }
        moments.removeAll { $0.promptText == prompt }
        registry.remove(key: Self.mediaKey(recordId))
        // Otherwise HomeViewModel rebuilds it from the pinned photo on the next launch.
        dpm.removeFoundingPhoto(promptText: prompt)
    }

    /// A founding moment turned into an ordinary moment (new id, unpinned, no prompt),
    /// with its own copy of the photo.
    private static func regularCopy(of founding: Moment, thumbnails: ThumbnailStore) -> Moment {
        var copy = Moment(syncedId: UUID(), dateTaken: founding.dateTaken, copying: founding)
        copy.promptText = nil
        copy.isPinned = false
        copy.pinnedAt = nil
        copy.placeName = founding.placeName
        copy.caption = founding.caption
        copy.latitude = founding.latitude
        copy.longitude = founding.longitude
        if let data = thumbnails.fileData(for: founding.id) {
            thumbnails.storeDownloadedJPEG(data, for: copy.id)
        }
        return copy
    }

    private static func logName(_ prompt: String) -> String {
        prompt == "When we first met" ? "firstMet" : "official"
    }

    // MARK: Media

    func uploadPendingMedia() async throws {
        for (moment, recordId) in syncedEntries() {
            let media = mediaFile(for: moment)
            // Cheap stat-based check first; only new or changed files are read.
            guard registry.remotePath(for: Self.mediaKey(recordId), fileAt: media.url) == nil else { continue }
            let data: Data?
            if media.type == "video" {
                data = try? Data(contentsOf: media.url)
            } else {
                data = thumbnails.fileData(for: moment.id)
            }
            guard let data else { continue }
            do {
                let path: String
                if media.type == "video" {
                    let ext = media.url.pathExtension.isEmpty ? "mov" : media.url.pathExtension
                    path = try await SyncMediaTransfer.uploadVideo(data, filename: "moment.\(ext)")
                } else {
                    path = try await SyncMediaTransfer.uploadJPEG(data, filename: "moment.jpg")
                }
                registry.record(
                    key: Self.mediaKey(recordId),
                    remotePath: path,
                    fingerprint: SyncMediaRegistry.fingerprint(of: data),
                    fileStamp: SyncMediaRegistry.fileStamp(at: media.url)
                )
                // This device's new file replaces whatever partner file was still
                // marked for download; otherwise that older file would be downloaded
                // over the new one (founding photos change; found in F3/F4).
                registry.remove(key: Self.wantedMediaKey(recordId))
            } catch SyncMediaTransfer.TransferError.rejected {
                continue
            }
        }
    }

    func downloadPendingMedia() async -> Bool {
        var wroteAny = false
        var reelIDs: [UUID] = []
        for (moment, recordId) in syncedEntries() {
            guard let wantedEntry = registry.entry(for: Self.wantedMediaKey(recordId)),
                  registry.entry(for: Self.mediaKey(recordId))?.remotePath != wantedEntry.remotePath else { continue }
            let wanted = wantedEntry.remotePath
            let signedURL = signedMediaURLs.removeValue(forKey: recordId)
            guard let data = await SyncMediaTransfer.download(signedURL: signedURL, path: wanted) else { continue }

            let storedURL: URL
            if wantedEntry.fingerprint == Self.wantedVideoMarker {
                MomentVideoStore.shared.storeDownloadedVideo(data, for: moment.id)
                storedURL = MomentVideoStore.shared.url(for: moment.id)
                if let poster = await Self.posterImage(forVideoAt: storedURL),
                   let jpeg = poster.jpegData(compressionQuality: 0.8) {
                    thumbnails.storeDownloadedJPEG(jpeg, for: moment.id)
                }
                reelIDs.append(moment.id)
            } else {
                thumbnails.storeDownloadedJPEG(data, for: moment.id)
                storedURL = thumbnails.url(for: moment.id)
                // A founding photo also lives in pinned_photos, which HomeViewModel
                // rebuilds founding moments from; keep it the couple's photo.
                if let prompt = moment.promptText, Self.isFoundingPrompt(prompt) {
                    dpm.saveFoundingPhoto(data, promptText: prompt)
                }
            }
            registry.record(
                key: Self.mediaKey(recordId),
                remotePath: wanted,
                fingerprint: SyncMediaRegistry.fingerprint(of: data),
                fileStamp: SyncMediaRegistry.fileStamp(at: storedURL)
            )
            wroteAny = true
        }

        // Point the moments at their downloaded reels, and tell HomeViewModel right away
        // (before any further network wait) so it can't save its stale copy over this.
        if !reelIDs.isEmpty {
            var moments = dpm.loadMoments()
            for index in moments.indices where reelIDs.contains(moments[index].id) {
                moments[index].videoFileName = MomentVideoStore.shared.fileName(for: moments[index].id)
            }
            dpm.saveMoments(moments)
            NotificationCenter.default.post(
                name: .coupleSyncDidApplyRemoteChanges,
                object: nil,
                userInfo: ["resources": Set([key])]
            )
        }
        return wroteAny
    }

    /// First frame of a downloaded reel, used as its thumbnail.
    private static func posterImage(forVideoAt url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        guard let (cgImage, _) = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: Helpers

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private static func coordinates(from dto: [String: Any]) -> (latitude: Double, longitude: Double)? {
        guard let coordinates = dto["coordinates"] as? [String: Any],
              let latitude = SyncJSON.double(coordinates["latitude"]),
              let longitude = SyncJSON.double(coordinates["longitude"]) else { return nil }
        return (latitude, longitude)
    }
}
