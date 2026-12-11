import XCTest
@testable import Agentman

final class MergeTests: XCTestCase {
    private func tool(_ id: String, _ status: String, ts: Int64 = 1) -> Message {
        Message(id: id, sessionId: "s", role: .tool, ts: ts, text: nil,
                tool: ToolCall(name: "Bash", summary: "ls", status: status), isSidechain: nil)
    }

    // A command that was running when it arrived settles when it finishes.
    func testAFinishedCallReplacesItsRunningRow() {
        let (all, added) = AgentsStore.merged([tool("t1", "running")], with: [tool("t1", "ok")])
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.tool?.status, "ok")
        XCTAssertTrue(added.isEmpty)
    }

    // Both copies in one batch make one row, the later one.
    func testOneBatchWithBothCopiesMakesOneRow() {
        let (all, added) = AgentsStore.merged([], with: [tool("t1", "running"), tool("t1", "ok")])
        XCTAssertEqual(all.map(\.tool?.status), ["ok"])
        XCTAssertEqual(added.map(\.tool?.status), ["ok"])
    }

    // A history page read before the result was written never sets a
    // finished call running again.
    func testAnOlderCopyNeverRestartsAFinishedCall() {
        let (all, _) = AgentsStore.merged([tool("t1", "ok")], with: [tool("t1", "running")])
        XCTAssertEqual(all.first?.tool?.status, "ok")
    }

    func testNewMessagesKeepTimeOrder() {
        let (all, added) = AgentsStore.merged([tool("t2", "ok", ts: 2)], with: [tool("t1", "ok", ts: 1), tool("t3", "running", ts: 3)])
        XCTAssertEqual(all.map(\.id), ["t1", "t2", "t3"])
        XCTAssertEqual(added.count, 2)
    }

    // Back after a lost connection, the newest page is read and then the ones
    // before it, until they meet what the thread showed: a few at most.
    func testACatchUpReadsBackUntilItMeetsWhatWasShown() {
        let page = [tool("a", "ok", ts: 50), tool("b", "ok", ts: 60)]
        XCTAssertTrue(AgentsStore.needsAnotherPage(page, hasMore: true, since: 40, pages: 1))
        XCTAssertFalse(AgentsStore.needsAnotherPage(page, hasMore: true, since: 50, pages: 1), "it meets what was shown")
        XCTAssertFalse(AgentsStore.needsAnotherPage(page, hasMore: false, since: 40, pages: 1), "the start of the conversation")
        XCTAssertFalse(AgentsStore.needsAnotherPage(page, hasMore: true, since: 40, pages: AgentsStore.catchUpPages), "a long absence stops")
        XCTAssertFalse(AgentsStore.needsAnotherPage([], hasMore: true, since: 40, pages: 1))
    }

    // Antigravity and OpenCode withdraw a streamed preview by re-sending its
    // id with empty text when the settled step called tools with no text. The
    // withdrawn row must disappear completely so it neither renders an empty
    // gap with a Copy button nor splits consecutive tool calls into separate runs.
    func testWithdrawnPreviewIsRemovedAndDoesNotSplitToolRuns() {
        let preview = Message(id: "s000002", sessionId: "s", role: .assistant, ts: 2, text: "Checking git status")
        let (withPreview, _) = AgentsStore.merged([tool("s000001", "ok", ts: 1)], with: [preview])
        XCTAssertEqual(withPreview.map(\.id), ["s000001", "s000002"])

        let withdrawn = Message(id: "s000002", sessionId: "s", role: .assistant, ts: 2, text: "")
        let (settled, added) = AgentsStore.merged(withPreview, with: [withdrawn, tool("s000003", "ok", ts: 3)])
        XCTAssertEqual(settled.map(\.id), ["s000001", "s000003"])
        XCTAssertEqual(added.map(\.id), ["s000003"])

        // A brand-new empty/whitespace assistant message is ignored, while tool
        // messages with nil/empty text stay untouched.
        let (afterBlank, addedBlank) = AgentsStore.merged(
            settled,
            with: [
                Message(id: "s000004", sessionId: "s", role: .assistant, ts: 4, text: "   \n "),
                tool("s000005", "ok", ts: 5),
            ]
        )
        XCTAssertEqual(afterBlank.map(\.id), ["s000001", "s000003", "s000005"])
        XCTAssertEqual(addedBlank.map(\.id), ["s000005"])

        // Consecutive tool calls fold into one ToolRun with zero blank gaps.
        let items = ThreadItem.items(from: afterBlank)
        XCTAssertEqual(items.count, 1)
        if case .tools(let calls, _) = items.first {
            XCTAssertEqual(calls.count, 3)
        } else {
            XCTFail("Expected one folded ToolRun, got \(items)")
        }
    }
}
