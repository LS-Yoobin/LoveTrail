import Foundation
import UIKit

// The invited partner's own photo, from the onboarding step to the inviter's phone, with
// the real DataPersistenceManager and sync engine (PR #1 review r4851359098). See run.sh.

let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
guard let home = ProcessInfo.processInfo.environment["OWN_AVATAR_TEST_HOME"],
      documents.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: home).resolvingSymlinksInPath().path) else {
    print("Not running: storage isn't redirected to the temporary home folder. Use run.sh.")
    exit(2)
}
URLProtocol.registerClass(FakeMediaURLProtocol.self)

var failures = 0
var testIndex = 0
var suites: Set<String> = []
let dpm = DataPersistenceManager.shared
let engine = CoupleSyncEngine.shared
engine.register(CoupleProfileSyncResource())

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { failures += 1; print("    FAIL (line \(line)): \(message)") }
}
func test(_ name: String, _ body: () async -> Void) async {
    testIndex += 1
    AuthService.shared.switchAccount(to: nil)
    FakeServer.shared = FakeServer()
    FakeServer.media = [:]
    let before = failures
    await body()
    print(failures == before ? "PASS  \(name)" : "FAIL  \(name)")
}

func photo(_ color: UIColor) -> UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { $0.cgContext.setFillColor(color.cgColor); $0.fill(CGRect(x: 0, y: 0, width: 24, height: 24)) }
}
func jpeg(_ image: UIImage) -> Data { image.jpegData(compressionQuality: 0.85)! }
let red = photo(.red), blue = photo(.blue), green = photo(.green)

/// One account. All of them live in the real per-account storage of this one "phone".
struct Account {
    let id: String
    init(_ name: String) { id = "own-avatar-test-\(ProcessInfo.processInfo.environment["OWN_AVATAR_TEST_RUN"] ?? "0")-\(name)-\(testIndex)-\(UUID().uuidString.prefix(6).lowercased())"; suites.insert("com.covela.userdata.\(id)") }

    func signIn() { AuthService.shared.switchAccount(to: id) }
    /// ContentView's launch task, up to the first sync.
    func launch() { signIn(); dpm.migrateOwnAvatarIfNeeded() }
    func sync() async {
        signIn()
        for _ in 0..<200 where engine.status == .syncing { try? await Task.sleep(nanoseconds: 10_000_000) }
        await engine.sync(trigger: .manual)
    }

    var file: (String) -> URL { { documents.appendingPathComponent("CovelaUserData/\(id)/pinned_photos/\($0)") } }
    var defaults: UserDefaults { UserDefaults(suiteName: "com.covela.userdata.\(id)")! }
    var serverPhoto: Data? { (FakeServer.shared.entries[id]?["avatar_path"] as? String).flatMap { FakeServer.media[$0] } }
    /// What this account shows in its own slot and in the partner's.
    var ownPhoto: Data? { signIn(); return dpm.loadOwnAvatarData() }
    var partnerPhoto: Data? { signIn(); return try? Data(contentsOf: file("synced_partner_avatar.jpg")) }
    var uploads: Int { FakeServer.shared.uploadAttempts }
    var patches: Int { FakeServer.shared.count("PATCH", "couple/profile", user: id) }

    /// PartnerOnboardingFlow, step by step.
    func partnerOnboarding(photo: UIImage?) {
        signIn()
        dpm.saveInviterName("Ari")
        dpm.saveUserNickname("Bo")
        dpm.savePartnerEmail("bo@example.com")
        if let photo { dpm.savePartnerProfilePhoto(photo) }
    }
    /// ContentView's `onComplete` for it.
    func finishPartnerOnboarding() {
        signIn()
        pair()
        dpm.saveInviterName("Ari")
        dpm.setPartnerAccount(true)
        dpm.setOnboardingCompleted(true)
    }
    func pair() {
        signIn()
        var profile = dpm.loadCoupleProfile()
        profile.relationshipStage = .officialCouple
        dpm.saveCoupleProfile(profile)
        FakeServer.shared.members.insert(id)
    }
    /// An inviter: own photo saved the ordinary way.
    func inviter(photo: UIImage?) {
        signIn()
        dpm.saveUserEmail("ari@example.com")
        dpm.saveUserNickname("Ari")
        if let photo { dpm.saveUserAvatar(photo) }
        pair()
    }
    /// What an earlier version left behind: the onboarding photo in the partner-photo
    /// file and, when `flagged`, the "already migrated" mark set before it was saved.
    func leftByEarlierVersion(photo: UIImage, flagged: Bool, at date: Date = Date()) {
        partnerOnboarding(photo: nil)
        try! jpeg(photo).write(to: file("partner_avatar.jpg"))
        try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file("partner_avatar.jpg").path)
        if flagged { defaults.set(true, forKey: "ownAvatarMigratedToUserFile") } else { defaults.removeObject(forKey: "ownAvatarMigratedToUserFile") }
        finishPartnerOnboarding()
    }
}

await test("O1 new invitee, launch migration runs before the photo is saved: the photo reaches the inviter") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: red)
    b.launch()                              // migration runs with nothing to move yet
    b.partnerOnboarding(photo: blue)
    b.finishPartnerOnboarding()
    await b.sync(); await a.sync(); await b.sync()
    check(b.ownPhoto == jpeg(blue), "B's own slot has the onboarding photo")
    check(b.serverPhoto == jpeg(blue), "uploaded")
    check(a.partnerPhoto == jpeg(blue), "A shows it")
    check(b.partnerPhoto == jpeg(red) && a.ownPhoto == jpeg(red), "A's photo went the other way, own slots untouched")
}

await test("O2 invitee onboarded while already signed in and synced once: photo goes out on the next sync") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: nil)
    b.launch(); b.pair()                    // joined with a code first
    await b.sync(); await a.sync()
    b.partnerOnboarding(photo: blue); b.finishPartnerOnboarding()
    await b.sync(); await a.sync()
    check(a.partnerPhoto == jpeg(blue), "A shows it")
}

await test("O3 update: photo stranded by the earlier version (flag set too early) is recovered on launch") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: red)
    b.leftByEarlierVersion(photo: blue, flagged: true)
    b.launch()
    await b.sync(); await a.sync()
    check(b.ownPhoto == jpeg(blue), "recovered into B's own slot")
    check(a.partnerPhoto == jpeg(blue), "A shows it")
}

await test("O4 update from before the photo move: migrated once; relaunching changes, uploads and sends nothing") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: red)
    b.leftByEarlierVersion(photo: blue, flagged: false)
    b.launch()
    await b.sync(); await a.sync(); await b.sync()
    let uploads = b.uploads, patches = b.patches
    for _ in 0..<3 { b.launch(); await b.sync() }
    check(b.ownPhoto == jpeg(blue) && a.partnerPhoto == jpeg(blue), "photo in place")
    check(b.uploads == uploads && b.patches == patches, "no repeat upload (\(uploads)→\(b.uploads)) or PATCH (\(patches)→\(b.patches))")
}

await test("O5 the photo saved last wins; a good newer photo is never replaced by the old onboarding one") {
    for flagged in [true, false] {
        let newer = Account("newer"), older = Account("older")
        newer.leftByEarlierVersion(photo: blue, flagged: flagged, at: Date(timeIntervalSinceNow: -3600))
        try! jpeg(green).write(to: newer.file("couple_user_avatar.jpg"))     // set later in the profile editor
        newer.launch()
        check(newer.ownPhoto == jpeg(green), "flagged=\(flagged): newer own photo kept")

        older.signIn()
        try! jpeg(green).write(to: older.file("couple_user_avatar.jpg"))     // from before joining
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: older.file("couple_user_avatar.jpg").path)
        older.leftByEarlierVersion(photo: blue, flagged: flagged)
        older.launch()
        check(older.ownPhoto == jpeg(blue), "flagged=\(flagged): onboarding photo is the newer one")
    }
}

await test("O6 account switch on one phone: photos never cross accounts") {
    let a = Account("ari"), b = Account("bo"), c = Account("cy"), d = Account("di")
    a.inviter(photo: red)
    b.launch(); b.partnerOnboarding(photo: blue)
    c.launch()                              // switched before B finished onboarding
    check(c.ownPhoto == nil, "C starts without a photo")
    c.partnerOnboarding(photo: nil); c.finishPartnerOnboarding(); FakeServer.shared.members.remove(c.id)
    c.launch()
    check(c.ownPhoto == nil, "C didn't pick one, so has none")
    d.leftByEarlierVersion(photo: green, flagged: true); FakeServer.shared.members.remove(d.id)
    b.finishPartnerOnboarding(); b.launch()
    await b.sync(); await a.sync()
    d.launch()
    check(b.ownPhoto == jpeg(blue) && b.serverPhoto == jpeg(blue) && a.partnerPhoto == jpeg(blue), "B's photo is B's")
    check(d.ownPhoto == jpeg(green) && c.ownPhoto == nil, "D recovered its own, C still none")
}

await test("O7 removed photo stays removed after relaunch, and a new one can be added") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: red)
    b.leftByEarlierVersion(photo: blue, flagged: true)
    b.launch(); await b.sync(); await a.sync()
    b.signIn(); dpm.saveUserAvatar(nil)
    b.launch(); await b.sync(); await a.sync(); await b.sync()
    b.launch(); await b.sync(); await a.sync()
    check(b.ownPhoto == nil && b.serverPhoto == nil && a.partnerPhoto == nil, "gone on both phones and the server")
    b.signIn(); dpm.saveUserAvatar(green)
    b.launch(); await b.sync(); await a.sync()
    check(a.partnerPhoto == jpeg(green), "new photo arrives")
}

await test("O8 a leftover onboarding photo is not brought back after the user removed their later photo") {
    // Removed here with the leftover still on disk (never migrated).
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: nil)
    b.leftByEarlierVersion(photo: blue, flagged: true)
    b.signIn(); dpm.saveUserAvatar(green); dpm.saveUserAvatar(nil)
    b.launch(); await b.sync(); await a.sync(); b.launch()
    check(b.ownPhoto == nil && a.partnerPhoto == nil, "not restored")
    // Uploaded a later photo and removed it, all in the earlier version (no pending flag there).
    let c = Account("cy")
    c.leftByEarlierVersion(photo: blue, flagged: true); FakeServer.shared.members.remove(c.id)
    SyncMediaRegistry.shared.record(key: "avatar.me", remotePath: "public/media/old.jpg", fingerprint: "old")
    c.launch()
    check(c.ownPhoto == nil, "not restored after an earlier-version removal")
}

await test("O9 the inviter's photo and a phone that isn't a partner account are left alone") {
    let a = Account("ari")
    a.inviter(photo: red)
    try! jpeg(blue).write(to: a.file("partner_avatar.jpg"))   // e.g. an abandoned invite link
    for _ in 0..<2 { a.launch(); await a.sync() }
    check(a.ownPhoto == jpeg(red) && a.serverPhoto == jpeg(red), "own photo unchanged")
}

await test("O10 Start Over, then onboarding again: only the new photo is used") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: nil)
    b.launch(); b.partnerOnboarding(photo: blue); b.finishPartnerOnboarding()
    await b.sync(); await a.sync()
    b.signIn(); dpm.clearAllData()
    try? FileManager.default.createDirectory(at: b.file("").deletingLastPathComponent(), withIntermediateDirectories: true)
    b.launch()
    check(b.ownPhoto == nil, "cleared")
    b.partnerOnboarding(photo: green); b.finishPartnerOnboarding()
    b.launch(); await b.sync(); await a.sync()
    check(a.partnerPhoto == jpeg(green), "A shows the new photo")
}

await test("O11 onboarding photo saved offline is delivered after reconnecting") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: nil)
    b.launch(); b.partnerOnboarding(photo: blue); b.finishPartnerOnboarding()
    FakeServer.shared.offlineAll = true
    await b.sync(); b.launch()
    FakeServer.shared.offlineAll = false
    await b.sync(); await a.sync()
    check(a.partnerPhoto == jpeg(blue), "A shows it")
}

await test("O12 partner's name on screen: synced nickname, then the invite name once it is blank on the server") {
    let a = Account("ari"), b = Account("bo")
    a.inviter(photo: nil)
    b.launch(); b.partnerOnboarding(photo: nil); b.finishPartnerOnboarding()
    a.signIn(); dpm.saveUserNickname("Ari Kim")
    await a.sync(); await b.sync()
    check(dpm.partnerDisplayName() == "Ari Kim", "nickname: \(dpm.partnerDisplayName() ?? "nil")")
    FakeServer.shared.entries[a.id]?["nickname"] = "  "; FakeServer.shared.version += 1
    await b.sync()
    check(dpm.partnerDisplayName() == "Ari", "invite name: \(dpm.partnerDisplayName() ?? "nil")")
    a.signIn()
    check(dpm.loadUserNickname() == "Ari Kim", "A's own nickname untouched")
}

AuthService.shared.switchAccount(to: nil)
for suite in suites.union(["com.covela.userdata.anonymous"]) { UserDefaults.standard.removePersistentDomain(forName: suite) }
print(failures == 0 ? "\nALL PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
