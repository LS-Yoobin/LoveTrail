import Foundation

// PR #1 review r4712198743: plans saved in the shared pre-account file are offered to
// the signed-in account once and move only on a yes (product decision 2026-11-27).

var failures = 0
func check(_ c: Bool, _ m: String, line: Int = #line) { if !c { failures += 1; print("    FAIL (line \(line)): \(m)") } }
/// Where earlier versions kept the selected plan, for every account on the phone.
let sharedSelectionKey = "plannerLastSelectedPlanID"
func test(_ name: String, _ body: () -> Void) {
    try? FileManager.default.removeItem(at: TestEnv.root)
    TestEnv.defaults = [:]
    TestEnv.userId = nil
    UserDefaults.standard.removeObject(forKey: sharedSelectionKey)
    let before = failures
    body()
    print(failures == before ? "PASS  \(name)" : "FAIL  \(name)")
}
func plan(_ title: String) -> DatePlan {
    DatePlan(id: UUID(), title: title, date: Date(timeIntervalSince1970: 1_800_000_000),
             createdByUserID: "someone@example.com", createdAt: Date(), updatedAt: Date())
}
func writeLegacy(_ plans: [DatePlan]) {
    _ = CovelaUserScope.legacyDocumentsDirectory
    try! JSONEncoder().encode(plans).write(to: TestEnv.root.appendingPathComponent("date_plans.json"))
}
var legacyExists: Bool { FileManager.default.fileExists(atPath: TestEnv.root.appendingPathComponent("date_plans.json").path) }
let store = DatePlanStore.shared

test("D0 existing behaviour: nothing is read or moved without asking") {
    writeLegacy([plan("Old 1"), plan("Old 2")])
    TestEnv.userId = "acct-a"
    check(store.allPlans().isEmpty, "plans not shown before the user says yes")
    check(legacyExists, "legacy file untouched")
}

test("D1 signed-in account says yes: plans added to that account only, shared file retired") {
    writeLegacy([plan("Old 1"), plan("Old 2")])
    TestEnv.userId = "acct-a"
    check(store.legacyPlansToOffer().count == 2, "offered 2")
    check(store.importLegacyPlans() == 2, "imported 2")
    check(store.allPlans().map(\.title).sorted() == ["Old 1", "Old 2"], "A has them")
    check(!legacyExists, "shared file moved")
    check(FileManager.default.fileExists(atPath: CovelaUserScope.documentsDirectory.appendingPathComponent("date_plans.legacy-imported.json").path), "backup kept in A's folder")
    TestEnv.userId = "acct-b"
    check(store.legacyPlansToOffer().isEmpty, "B is not offered A's plans")
    check(store.allPlans().isEmpty, "B has nothing")
}

test("D2 account says no: file stays, that account isn't asked again, another account can still be asked") {
    writeLegacy([plan("Old")])
    TestEnv.userId = "acct-a"
    store.declineLegacyPlans()
    check(store.legacyPlansToOffer().isEmpty, "A not asked again")
    check(store.allPlans().isEmpty && legacyExists, "nothing moved")
    TestEnv.userId = "acct-b"
    check(store.legacyPlansToOffer().count == 1, "B can still be asked")
}

test("D3 signed out: never offered") {
    writeLegacy([plan("Old")])
    TestEnv.userId = nil
    check(store.legacyPlansToOffer().isEmpty, "anonymous scope not offered")
}

test("D4 no duplicates: a plan the account already has is not added twice; own plans kept") {
    let shared = plan("Same")
    writeLegacy([shared, plan("Other")])
    TestEnv.userId = "acct-a"
    store.createPlan(shared)
    store.createPlan(plan("Mine"))
    check(store.importLegacyPlans() == 1, "only the missing one")
    check(store.allPlans().count == 3, "Same, Mine, Other: \(store.allPlans().map(\.title))")
}

test("D5 unreadable legacy file: nothing offered, nothing moved") {
    _ = CovelaUserScope.legacyDocumentsDirectory
    try! Data("not json".utf8).write(to: TestEnv.root.appendingPathComponent("date_plans.json"))
    TestEnv.userId = "acct-a"
    check(store.legacyPlansToOffer().isEmpty && store.importLegacyPlans() == 0, "nothing offered")
    check(legacyExists, "file kept")
}

// PR #1 review r4851359105: the selected plan is remembered per account.

test("D6 selection doesn't cross accounts and is restored on switching back") {
    let a1 = plan("A1"), a2 = plan("A2"), b1 = plan("B1")
    TestEnv.userId = "acct-a"
    store.createPlan(a1); store.createPlan(a2)
    store.setLastSelectedPlanID(a1.id)
    TestEnv.userId = "acct-b"
    check(store.lastSelectedPlanID == nil, "B sees no selection")
    store.createPlan(b1)
    store.setLastSelectedPlanID(b1.id)
    TestEnv.userId = nil
    check(store.lastSelectedPlanID == nil, "signed out sees no selection")
    TestEnv.userId = "acct-a"
    check(store.lastSelectedPlanID == a1.id, "A's selection restored")
    TestEnv.userId = "acct-b"
    check(store.lastSelectedPlanID == b1.id, "B's selection restored")
}

test("D7 deleting the selected plan clears only this account's selection") {
    let a1 = plan("A1"), b1 = plan("B1")
    TestEnv.userId = "acct-a"; store.createPlan(a1); store.setLastSelectedPlanID(a1.id)
    TestEnv.userId = "acct-b"; store.createPlan(b1); store.setLastSelectedPlanID(b1.id)
    store.deletePlan(id: b1.id)
    check(store.lastSelectedPlanID == nil, "B's cleared")
    TestEnv.userId = "acct-a"
    check(store.lastSelectedPlanID == a1.id, "A's kept")
    store.deletePlan(id: a1.id)
    check(store.lastSelectedPlanID == nil, "A's cleared")
}

test("D8 selection saved by an earlier version: used only by the account that has that plan, also after importing it") {
    let old = plan("Old"), mine = plan("Mine")
    writeLegacy([old])
    UserDefaults.standard.set(old.id.uuidString, forKey: sharedSelectionKey)
    TestEnv.userId = "acct-b"
    check(store.lastSelectedPlanID == nil, "B doesn't have it")
    TestEnv.userId = "acct-a"
    check(store.lastSelectedPlanID == nil, "not before the plans are brought over")
    store.importLegacyPlans()
    check(store.lastSelectedPlanID == old.id, "A keeps its earlier selection")
    store.createPlan(mine); store.setLastSelectedPlanID(mine.id)
    check(store.lastSelectedPlanID == mine.id, "a new choice replaces it")
    store.deletePlan(id: mine.id); store.deletePlan(id: old.id)
    check(store.lastSelectedPlanID == nil, "a deleted plan is never selected")
}

UserDefaults.standard.removeObject(forKey: sharedSelectionKey)
try? FileManager.default.removeItem(at: TestEnv.root)
print(failures == 0 ? "\nALL PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
