import Foundation
import Testing
@testable import CodeIsland
import CodeIslandCore

@MainActor
struct QuestionPermissionResponseTests {
    @Test(arguments: ["claude", "untagged", "opencode"])
    func pickerReturnsAnswersUsingTheProvidersContract(source: String) async throws {
        let first = "你想改哪个名称？"
        let second = "哪些页面要更新？"
        let options = [["label": "A", "description": "第一项"], ["label": "B", "description": "第二项"]]
        let questions: [[String: Any]] = [
            ["question": first, "header": "改名", "options": options, "multiSelect": false],
            ["question": second, "header": "改名", "options": options, "multiSelect": true]
        ]
        let original: [String: Any] = ["questions": questions, "metadata": ["source": "settings"]]
        var payload: [String: Any] = [
            "hook_event_name": "PermissionRequest", "session_id": "picker-test", "_source": source,
            "tool_name": "AskUserQuestion", "tool_input": original
        ]
        if source == "untagged" { payload.removeValue(forKey: "_source") }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let event = try #require(HookEvent(from: data))
        let state = AppState()
        let result = await withCheckedContinuation { continuation in
            state.handleAskUserQuestion(event, continuation: continuation)
            state.answerQuestionMulti([(question: first, answer: "A"), (question: second, answer: "A, B")])
        }
        let root = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let output = try #require(root["hookSpecificOutput"] as? [String: Any])
        #expect(output["hookEventName"] as? String == "PermissionRequest")
        let decision = try #require(output["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
        let updatedInput = try #require(decision["updatedInput"] as? [String: Any])
        var expected = original
        expected["answers"] = [first: "A", second: "A, B"]
        if source == "opencode" {
            expected["answer"] = "A"
        }
        #expect((updatedInput as NSDictionary).isEqual(to: expected))
    }
}
