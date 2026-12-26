import Foundation

final class DatePlanStore {
    static let shared = DatePlanStore()

    private static let fileName = "date_plans.json"

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let fileManager = FileManager.default
    private let lastSelectedKey = "plannerLastSelectedPlanID"

    /// `Documents/CovelaUserData/<scopeId>/date_plans.json`.
    ///
    /// Before storage became per account, every account on the device shared
    /// `Documents/date_plans.json`. Nothing trustworthy says which account wrote each
    /// plan (`createdByUserID` is copied from an email the user can edit), so the
    /// legacy file is never moved on its own: the planner asks the signed-in user once
    /// (`legacyPlansToOffer` / `importLegacyPlans`). This is also why the path is not
    /// `CovelaUserScope.scopedItem(named:)`, which would move the legacy file into
    /// whichever account opened it first.
    private var fileURL: URL {
        CovelaUserScope.documentsDirectory.appendingPathComponent(Self.fileName)
    }

    private init() {}

    // MARK: - Last Selected

    /// Per account, like the plans themselves (PR #1 review r4851359105).
    private var defaults: UserDefaults { DataPersistenceManager.shared.currentScopeDefaults }

    var lastSelectedPlanID: UUID? {
        if let own = defaults.string(forKey: lastSelectedKey) { return UUID(uuidString: own) }
        // Earlier versions kept one selection for every account on the phone. It is this
        // account's only if this account has that plan.
        guard let shared = UserDefaults.standard.string(forKey: lastSelectedKey).flatMap(UUID.init(uuidString:)),
              allPlans().contains(where: { $0.id == shared }) else { return nil }
        return shared
    }

    func setLastSelectedPlanID(_ id: UUID?) {
        if let id {
            defaults.set(id.uuidString, forKey: lastSelectedKey)
        } else {
            defaults.removeObject(forKey: lastSelectedKey)
        }
    }

    // MARK: - CRUD

    func allPlans() -> [DatePlan] {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let plans = try? decoder.decode([DatePlan].self, from: data) else {
            return []
        }
        return plans
    }

    func upcomingPlans() -> [DatePlan] {
        allPlans()
            .filter { !$0.isPast }
            .sorted { $0.date < $1.date }
    }

    func createPlan(_ plan: DatePlan) {
        var plans = allPlans()
        plans.append(plan)
        persist(plans)
        notifySyncEngine()
    }

    func updatePlan(_ updated: DatePlan) {
        var plans = allPlans()
        guard let idx = plans.firstIndex(where: { $0.id == updated.id }) else { return }
        plans[idx] = updated
        persist(plans)
        notifySyncEngine()
    }

    func deletePlan(id: UUID) {
        var plans = allPlans()
        plans.removeAll { $0.id == id }
        persist(plans)
        if lastSelectedPlanID == id {
            setLastSelectedPlanID(nil)
        }
        notifySyncEngine()
    }

    /// Saves plans written by `DatePlansSyncResource` from pulled server changes.
    /// Does not notify the sync engine: these are not local edits.
    func replacePlansFromSync(_ plans: [DatePlan]) {
        persist(plans)
    }

    // MARK: - Plans saved before per-account storage (PR #1 review r4712198743)

    /// The shared pre-account file. Nothing in it says which account made the plans,
    /// so it is never moved automatically: the signed-in user is asked once
    /// (product decision 2026-11-27) and only an account that says yes gets them.
    private var legacyFileURL: URL {
        CovelaUserScope.legacyDocumentsDirectory.appendingPathComponent(Self.fileName)
    }
    /// Where an imported legacy file is kept, inside the account that took it.
    private static let importedBackupName = "date_plans.legacy-imported.json"
    /// Per account: this account said the earlier plans aren't theirs.
    private static let legacyDeclinedKey = "datePlans.legacyImportDeclined"

    /// Plans from the shared pre-account file that the signed-in account hasn't been
    /// asked about yet (and doesn't already have). Read only.
    func legacyPlansToOffer() -> [DatePlan] {
        guard AuthService.shared.isSignedIn,
              !DataPersistenceManager.shared.currentScopeDefaults.bool(forKey: Self.legacyDeclinedKey),
              fileManager.fileExists(atPath: legacyFileURL.path),
              let data = try? Data(contentsOf: legacyFileURL),
              let legacy = try? decoder.decode([DatePlan].self, from: data) else { return [] }
        let existing = Set(allPlans().map(\.id))
        return legacy.filter { !existing.contains($0.id) }
    }

    /// The signed-in user confirmed the earlier plans are theirs: adds them to this
    /// account and moves the shared file into this account's folder as a backup, so
    /// no other account on the phone is offered them. Returns how many were added.
    @discardableResult
    func importLegacyPlans() -> Int {
        let offered = legacyPlansToOffer()
        guard !offered.isEmpty else { return 0 }
        guard persist(allPlans() + offered) else { return 0 }
        let backup = CovelaUserScope.documentsDirectory.appendingPathComponent(Self.importedBackupName)
        try? fileManager.removeItem(at: backup)
        try? fileManager.moveItem(at: legacyFileURL, to: backup)
        notifySyncEngine()
        return offered.count
    }

    /// The signed-in user said the earlier plans aren't theirs: don't ask this account
    /// again. The shared file stays where it is for whoever they belong to.
    func declineLegacyPlans() {
        DataPersistenceManager.shared.currentScopeDefaults.set(true, forKey: Self.legacyDeclinedKey)
    }

    // MARK: - Persistence

    @discardableResult
    private func persist(_ plans: [DatePlan]) -> Bool {
        guard let data = try? encoder.encode(plans) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Sync

    private func notifySyncEngine() {
        guard DatePlansSyncResource.isNetworkSyncEnabled else { return }
        CoupleSyncEngine.shared.localDidChange()
    }
}
