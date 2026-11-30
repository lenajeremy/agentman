import XCTest
@testable import Agentman

final class TaskPanelTests: XCTestCase {
    func testHunkHeadersBecomeHowManyLinesWereSkipped() {
        let diff = """
        diff --git a/a.html b/a.html
        --- a/a.html
        +++ b/a.html
        @@ -37,4 +37,5 @@
         <section>
        -<a href="old">
        +<a href="new">
        +<script></script>
         </section>
        @@ -60,2 +61,2 @@ <footer>
        -<p>0.49</p>
        +<p>latest</p>
         </footer>
        """
        let rows = DiffRow.folded(DiffRow.parse(diff))
        let folds = rows.filter { $0.kind == .hunk }.map(\.text)
        // Lines 1–36 before the first; 41–59 between them.
        XCTAssertEqual(folds, ["36 lines unchanged", "19 lines unchanged"])
        XCTAssertEqual(rows.filter { $0.kind == .add }.count, 3)
        XCTAssertEqual(rows.filter { $0.kind == .remove }.count, 2)
    }

    func testAHunkAtTheTopHasNoFold() {
        let rows = DiffRow.folded(DiffRow.parse("@@ -1,2 +1,3 @@\n a\n+b\n c\n@@ -3,1 +4,1 @@\n-d\n+e"))
        XCTAssertTrue(rows.filter { $0.kind == .hunk }.isEmpty, "Nothing skipped before either")
        XCTAssertEqual(DiffRow.folded(DiffRow.parse("@@ -2 +2 @@\n-x\n+y")).first?.text, "1 line unchanged")
    }

    func testTheBranchSummary() {
        func state(changes: Int = 0, ahead: Int = 0, behind: Int = 0, upstream: String? = "origin/main") -> GitState {
            GitState(sessionId: "a", branch: "main", defaultBranch: "main", upstream: upstream, ahead: ahead, behind: behind,
                     aheadOfDefault: 0, remote: "origin", changes: changes)
        }
        XCTAssertEqual(BranchButton.summary(state(changes: 2)), "On main · 2 files changed · up to date with origin")
        XCTAssertEqual(BranchButton.summary(state(changes: 1, ahead: 1)), "On main · 1 file changed · 1 to push")
        XCTAssertEqual(BranchButton.summary(state(upstream: nil)), "On main · not pushed anywhere")
        XCTAssertEqual(BranchButton.summary(state(behind: 3)), "On main · 3 behind")
    }

    func testTheHeadlineIsAgentmansFirstSentenceOrNothing() {
        func brief(_ summary: String) -> Brief { Brief(sessionId: "a", name: "x", summary: summary, updatedAt: 0) }
        XCTAssertEqual(TaskPanel.headline(brief: brief("The button gets the newest build. It reads the release.")),
                       "The button gets the newest build.")
        XCTAssertEqual(TaskPanel.headline(brief: brief("Fixed it")), "Fixed it")
        XCTAssertNil(TaskPanel.headline(brief: brief("  ")))
        XCTAssertNil(TaskPanel.headline(brief: nil), "No headline rather than the file count twice")
    }
}
