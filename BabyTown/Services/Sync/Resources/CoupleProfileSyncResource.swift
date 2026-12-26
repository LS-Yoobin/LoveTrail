import Foundation

/// Couple profile ↔ `GET`/`PATCH /couple/profile` (BAB-68).
///
/// Shared fields: the garden profile note and its mood.
/// Per partner (server `partner_profiles`, each user may only write their own entry):
/// this user's nickname and avatar go up; the other partner's come down.
///
/// Kept local: garden mood (expires after 24h on each device), canvas positions and
/// scales, relationship stage, breakup dates. The server has no fields for those.
@MainActor
final class CoupleProfileSyncResource: CoupleSyncDocument, CoupleSyncServerOwnedFields, CoupleSyncMediaHandling {
    let key = "profile"
    let path = "couple/profile"
    let writeMethod = "PATCH"

    private static let ownAvatarKey = "avatar.me"
    /// The partner avatar path stored locally.
    private static let partnerAvatarKey = "avatar.partner"
    /// The partner avatar path the server last reported. Persisted, so a failed
    /// download is retried on the next sync rather than forgotten.
    private static let partnerAvatarWantedKey = "avatar.partner.wanted"
    /// This user's avatar path as the server last reported it ("" = no photo). Echoed
    /// back while there is no local change to send, so a photo that is missing locally
    /// or still uploading is neither cleared nor re-sent on every sync (BAB-147).
    private static let ownAvatarServerKey = "avatar.me.server"
    /// The server photo the user saw when they removed theirs (PR #1 review r4712217277).
    /// A pending removal only ever removes *that* photo: once the server reports a
    /// different one (set later on another phone), or nothing is recorded (data was
    /// reset since), the removal is obsolete and is dropped instead of sent.
    private static let ownAvatarRemovalTargetKey = "avatar.me.removal"
    /// The same rejected photo is offered to the file server again after this long
    /// (the backend may have been fixed); a changed photo is tried at once.
    static var rejectedUploadRetryInterval: TimeInterval = 6 * 3600
    /// Fingerprint of the photo the file server refused (or answered with a path that
    /// can never be used) and when, so it isn't re-uploaded on every cycle.
    private static let ownAvatarRejectedKey = "avatar.me.rejected"

    /// Call when the user removes their own photo (`saveUserAvatar(nil)`).
    static func noteOwnAvatarRemoved(registry: SyncMediaRegistry = .shared) {
        // The server's photo as last pulled; if that pull predates this phone's own
        // upload (first pairing pushes after its first pull), the uploaded one.
        let server = registry.entry(for: ownAvatarServerKey)?.remotePath
        let uploaded = registry.entry(for: ownAvatarKey)?.remotePath
        let target = server.flatMap { $0.isEmpty ? nil : $0 } ?? uploaded ?? server
        if let target {
            registry.record(key: ownAvatarRemovalTargetKey, remotePath: target, fingerprint: nil)
        } else {
            registry.remove(key: ownAvatarRemovalTargetKey)
        }
    }

    /// Call when the user picks a new photo: any earlier removal no longer applies.
    static func forgetOwnAvatarRemoval(registry: SyncMediaRegistry = .shared) {
        registry.remove(key: ownAvatarRemovalTargetKey)
    }

    /// This account's own photo has been uploaded from this phone at least once.
    static func hasUploadedOwnAvatar(registry: SyncMediaRegistry = .shared) -> Bool {
        registry.entry(for: ownAvatarKey) != nil
    }

    private let dpm: DataPersistenceManager
    private let registry: SyncMediaRegistry
    /// Signed URL from the latest pull (short-lived, so not persisted).
    private var partnerAvatarSignedURL: String?

    init(dpm: DataPersistenceManager = .shared, registry: SyncMediaRegistry = .shared) {
        self.dpm = dpm
        self.registry = registry
    }

    private var ownUserId: String? {
        AuthService.shared.currentUser?.id.lowercased()
    }

    /// `nil` when this phone has no nickname for the user (reinstall, or signing in to an
    /// account that is already paired). That is not the user clearing it.
    private var ownNickname: String? {
        let name = dpm.loadUserNickname() ?? dpm.loadCoupleProfile().displayName ?? ""
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
    }

    // MARK: Document

    func localBody() -> [String: Any]? {
        let profile = dpm.loadCoupleProfile()
        var own: [String: Any] = [:]
        // Left out when missing here: the server then keeps the current one. Sending ""
        // would clear it, and the partner would lose the name (PR #1 review r4851359102).
        if let ownNickname { own["nickname"] = ownNickname }
        if let avatar = ownAvatarBodyValue() {
            own["avatar_path"] = avatar
        }
        var body: [String: Any] = [
            "note": profile.profileNote ?? "",
            "mood": profile.profileNoteMood?.rawValue ?? "",
            "partner_profile": own,
        ]
        for (field, date) in adoptedFoundingDates() {
            body[field] = SyncJSON.string(from: date)
        }
        return body
    }

    /// "Your First Memories" dates the couple shares (product decision 2026-11-27): the
    /// date picked there wins over the server's automatic `official_date` (invite
    /// acceptance time). Only dates of founding moments already confirmed on the
    /// server are sent, so a date this phone had before adopting the partner's never
    /// overwrites it. The founding moment's timestamp is the source; this mirrors it.
    private func adoptedFoundingDates() -> [String: Date] {
        let moments = dpm.loadMoments()
        var dates: [String: Date] = [:]
        for (prompt, field) in Self.foundingDateFields {
            guard MomentsSyncResource.isFoundingAdopted(prompt: prompt, dpm: dpm, registry: registry),
                  let founding = MomentsSyncResource.canonicalFounding(in: moments, prompt: prompt) else { continue }
            dates[field] = founding.dateTaken
        }
        return dates
    }

    private static let foundingDateFields = [
        ("When we first met", "first_met_date"),
        ("When we became official", "official_date"),
    ]

    func comparableBody(fromServer dto: [String: Any]) -> [String: Any] {
        let own = partnerEntry(in: dto, own: true)
        var ownBody: [String: Any] = [:]
        // Same keys `localBody()` sends, so a missing nickname never reads as an edit.
        if ownNickname != nil { ownBody["nickname"] = own?["nickname"] as? String ?? "" }
        // Same form `localBody()` produces: a valid path, else no key. An empty or
        // invalid server value has no key here, so it never reads as a local edit.
        if let path = own?["avatar_path"] as? String, CovelaMediaPath.isValidRemoteMediaPath(path) {
            ownBody["avatar_path"] = path
        }
        var body: [String: Any] = [
            "note": dto["note"] as? String ?? "",
            "mood": dto["mood"] as? String ?? "",
            "partner_profile": ownBody,
        ]
        // Same keys `localBody()` sends: only for adopted founding dates.
        for field in adoptedFoundingDates().keys {
            body[field] = SyncJSON.date(from: dto[field]).map(SyncJSON.string(from:)) ?? ""
        }
        return body
    }

    func serverHasContent(_ dto: [String: Any]) -> Bool {
        let note = dto["note"] as? String ?? ""
        let mood = dto["mood"] as? String ?? ""
        return !note.isEmpty || !mood.isEmpty
    }

    func applyRemote(_ dto: [String: Any]) {
        var profile = dpm.loadCoupleProfile()
        let note = dto["note"] as? String ?? ""
        profile.profileNote = note.isEmpty ? nil : note
        profile.profileNoteMood = ProfileNoteMood(rawValue: dto["mood"] as? String ?? "")
        dpm.saveCoupleProfile(profile)
        // The partner's entry is applied by `applyServerOwnedFields`, on every pull.
    }

    // MARK: Own avatar (BAB-147)

    /// What `partner_profile.avatar_path` should say, or `nil` to leave the key out:
    /// - local photo uploaded → its permanent server key;
    /// - the user removed their photo → `""` (the backend's "remove"; `null` is a 400);
    /// - anything else (photo not uploaded yet, upload failed or rejected, photo missing
    ///   on this phone) → the server's current value, so nothing changes there.
    /// Never a local file path or URL.
    private func ownAvatarBodyValue() -> String? {
        if let data = dpm.loadOwnAvatarData() {
            if let path = registry.remotePath(for: Self.ownAvatarKey, fingerprint: SyncMediaRegistry.fingerprint(of: data)),
               CovelaMediaPath.isValidRemoteMediaPath(path) {
                return path
            }
            return serverOwnAvatarPath
        }
        if dpm.isOwnAvatarRemovalPending {
            guard let target = registry.entry(for: Self.ownAvatarRemovalTargetKey)?.remotePath else {
                // Not tied to a server photo this phone knew about (data reset since the
                // removal, or set by an older app version): it could delete a photo set
                // later on another phone, so it is dropped. The photo stays.
                dropOwnAvatarRemoval(reason: "no target")
                return serverOwnAvatarPath
            }
            let server = registry.entry(for: Self.ownAvatarServerKey)?.remotePath
            // The server already reported no photo: nothing left to remove.
            if server == "" { return nil }
            if let server, server != target {
                // A newer photo arrived from another phone after this removal.
                dropOwnAvatarRemoval(reason: "server photo changed")
                return serverOwnAvatarPath
            }
            return ""
        }
        return serverOwnAvatarPath
    }

    private func dropOwnAvatarRemoval(reason: String) {
        dpm.clearOwnAvatarRemovalPending()
        registry.remove(key: Self.ownAvatarRemovalTargetKey)
        CoupleSyncLog.event("profile own avatar removal dropped: \(reason)")
    }

    /// The server's valid avatar path for this user; `nil` when it has none, an
    /// invalid one, or no pull has reported it yet.
    private var serverOwnAvatarPath: String? {
        guard let path = registry.entry(for: Self.ownAvatarServerKey)?.remotePath,
              CovelaMediaPath.isValidRemoteMediaPath(path) else { return nil }
        return path
    }

    private func recordServerOwnAvatar(in dto: [String: Any]) {
        // Only from a well-formed answer; a missing own entry means "no photo yet".
        guard ownUserId != nil, dto["partner_profiles"] is [[String: Any]] else { return }
        let raw = partnerEntry(in: dto, own: true)?["avatar_path"] as? String ?? ""
        if raw.isEmpty {
            // Server has no photo for this user: a pending removal is done.
            if dpm.isOwnAvatarRemovalPending {
                dpm.clearOwnAvatarRemovalPending()
                registry.remove(key: Self.ownAvatarRemovalTargetKey)
                CoupleSyncLog.event("profile own avatar removal confirmed")
            }
        } else if dpm.isOwnAvatarRemovalPending,
                  registry.entry(for: Self.ownAvatarRemovalTargetKey)?.remotePath != raw {
            // The server now holds a photo other than the one removed here (another
            // phone set it, or the target was lost in a reset): never send "" over it.
            dropOwnAvatarRemoval(reason: "server photo changed")
        }
        if !raw.isEmpty, !CovelaMediaPath.isValidRemoteMediaPath(raw) {
            CoupleSyncLog.event("profile own avatar_path on server is invalid; not echoed")
        }
        if registry.entry(for: Self.ownAvatarServerKey)?.remotePath != raw {
            registry.record(key: Self.ownAvatarServerKey, remotePath: raw, fingerprint: nil)
        }
    }

    // MARK: Server-owned fields (BAB-147)

    /// The other partner's nickname and avatar. They are not part of `comparableBody`
    /// (that only covers what this user writes), so a change to them alone used to go
    /// unnoticed; the engine now calls this on every successful pull.
    /// Only ever writes the partner slots, never this user's own nickname or photo.
    func applyServerOwnedFields(_ dto: [String: Any]) -> Bool {
        recordServerOwnAvatar(in: dto)
        // Defaults shown while no founding date was picked (never sent back).
        for (prompt, field) in Self.foundingDateFields {
            dpm.saveServerFoundingDate(SyncJSON.date(from: dto[field]), promptText: prompt)
        }
        let entryCount = (dto["partner_profiles"] as? [[String: Any]])?.count ?? -1
        let hasOwn = partnerEntry(in: dto, own: true) != nil
        // No partner entry yet (the partner has not synced): keep what is stored.
        guard let partner = partnerEntry(in: dto, own: false) else {
            CoupleSyncLog.event("profile pulled entries=\(entryCount) own=\(hasOwn) partner=false")
            return false
        }
        var changed = false

        // Blank means the partner has no nickname (any more): drop the stored one, so the
        // name from the invite shows instead of an outdated one. No value at all says
        // nothing about it: keep what is stored (PR #1 review r4851359102).
        if let nickname = (partner["nickname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           nickname != dpm.loadSyncedPartnerNickname() ?? "" {
            if nickname.isEmpty {
                dpm.clearSyncedPartnerNickname()
            } else {
                dpm.saveSyncedPartnerNickname(nickname)
            }
            changed = true
        }

        let log = { (avatar: String) in
            CoupleSyncLog.event("profile pulled entries=\(entryCount) own=\(hasOwn) partner=true nicknameChanged=\(changed) partnerAvatar=\(avatar)")
        }

        let path = partner["avatar_path"] as? String ?? ""
        if path.isEmpty {
            // The partner removed their photo: drop our copy so it can't linger.
            let hadAvatar = registry.entry(for: Self.partnerAvatarWantedKey) != nil
                || registry.entry(for: Self.partnerAvatarKey) != nil
            guard hadAvatar else { log("none"); return changed }
            registry.remove(key: Self.partnerAvatarWantedKey)
            registry.remove(key: Self.partnerAvatarKey)
            partnerAvatarSignedURL = nil
            dpm.removeOtherPartnerAvatar()
            log("removed")
            return true
        }
        guard CovelaMediaPath.isValidRemoteMediaPath(path) else {
            // e.g. a `file://` path the backend accepted from a client: it can never be
            // downloaded. Keep whatever photo is stored instead of retrying it forever.
            log("invalid")
            return changed
        }

        if registry.entry(for: Self.partnerAvatarWantedKey)?.remotePath != path {
            registry.record(key: Self.partnerAvatarWantedKey, remotePath: path, fingerprint: nil)
            log("new")
        } else {
            log("same")
        }
        // Fresh signed URL for the download step; the photo itself changes (and views
        // are notified) only once `downloadPendingMedia` has written the new bytes.
        partnerAvatarSignedURL = partner["avatar_url"] as? String
        return changed
    }

    private func partnerEntry(in dto: [String: Any], own: Bool) -> [String: Any]? {
        guard let ownUserId,
              let entries = dto["partner_profiles"] as? [[String: Any]] else { return nil }
        return entries.first { entry in
            let isOwn = (entry["user_id"] as? String)?.lowercased() == ownUserId
            return own ? isOwn : !isOwn
        }
    }

    // MARK: Media

    func uploadPendingMedia() async throws {
        guard let data = dpm.loadOwnAvatarData() else { return }
        let fingerprint = SyncMediaRegistry.fingerprint(of: data)
        if let existing = registry.remotePath(for: Self.ownAvatarKey, fingerprint: fingerprint),
           CovelaMediaPath.isValidRemoteMediaPath(existing) { return }
        if wasRecentlyRejected(fingerprint) { return }
        do {
            let path = try await SyncMediaTransfer.uploadJPEG(data, filename: "avatar.jpg")
            // Only a permanent server key may become `avatar_path`. Anything else is
            // not recorded, so the PATCH keeps the server's current photo.
            guard CovelaMediaPath.isValidRemoteMediaPath(path) else {
                CoupleSyncLog.event("profile own avatar upload returned an invalid path; not used")
                recordRejected(fingerprint)
                return
            }
            registry.record(key: Self.ownAvatarKey, remotePath: path, fingerprint: fingerprint)
            registry.remove(key: Self.ownAvatarRejectedKey)
            CoupleSyncLog.event("profile own avatar uploaded")
        } catch SyncMediaTransfer.TransferError.rejected {
            // A permanent refusal (400, 413 …): remembered for this photo, so the same
            // bytes aren't re-sent on every cycle (PR #1 review r4712319598).
            CoupleSyncLog.event("profile own avatar upload rejected; server photo kept")
            recordRejected(fingerprint)
            return
        } catch {
            CoupleSyncLog.event("profile own avatar upload offline; cycle stops before PATCH")
            throw error
        }
    }

    private func wasRecentlyRejected(_ fingerprint: String) -> Bool {
        guard let rejected = registry.entry(for: Self.ownAvatarRejectedKey),
              rejected.fingerprint == fingerprint,
              let at = rejected.fileStamp.flatMap(TimeInterval.init) else { return false }
        return Date().timeIntervalSince1970 - at < Self.rejectedUploadRetryInterval
    }

    /// `fileStamp` holds the time of the refusal for this entry.
    private func recordRejected(_ fingerprint: String) {
        registry.record(
            key: Self.ownAvatarRejectedKey,
            remotePath: "",
            fingerprint: fingerprint,
            fileStamp: String(Date().timeIntervalSince1970)
        )
    }

    func downloadPendingMedia() async -> Bool {
        guard let wanted = registry.entry(for: Self.partnerAvatarWantedKey)?.remotePath,
              registry.entry(for: Self.partnerAvatarKey)?.remotePath != wanted else { return false }
        let signedURL = partnerAvatarSignedURL
        partnerAvatarSignedURL = nil
        guard let data = await SyncMediaTransfer.download(signedURL: signedURL, path: wanted) else {
            return false
        }
        dpm.saveOtherPartnerAvatarData(data)
        registry.record(
            key: Self.partnerAvatarKey,
            remotePath: wanted,
            fingerprint: SyncMediaRegistry.fingerprint(of: data)
        )
        return true
    }
}
