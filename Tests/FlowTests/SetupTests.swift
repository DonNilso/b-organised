import Testing
import Foundation
@testable import Flow

struct SetupTests {
    @Test func pageIDFromLinks() {
        #expect(NotionSetup.pageID("https://www.notion.so/My-Tasks-0123456789abcdef0123456789abcdef?v=fedcba9876543210fedcba9876543210")
                == "0123456789abcdef0123456789abcdef")
        #expect(NotionSetup.pageID("01234567-89ab-cdef-0123-456789abcdef") == "0123456789abcdef0123456789abcdef")
        #expect(NotionSetup.pageID("not a link") == nil)
    }

    @Test func matchesAStatusDatabase() throws {
        let props: [String: [String: Any]] = [
            "Task name": ["type": "title"],
            "Status": ["type": "status", "status": [
                "options": [["id": "a", "name": "Not started"], ["id": "b", "name": "Doing"],
                            ["id": "c", "name": "Waiting"], ["id": "d", "name": "Done"], ["id": "e", "name": "Archived"]],
                "groups": [["name": "To-do", "option_ids": ["a"]], ["name": "In progress", "option_ids": ["b", "c"]],
                           ["name": "Complete", "option_ids": ["d", "e"]]],
            ]],
            "Category": ["type": "select", "select": ["options": [["name": "Work"], ["name": "Home"]]]],
            "Deadline": ["type": "date"],
            "Parent item": ["type": "relation"],
            "Notes": ["type": "rich_text"],
        ]
        let (m, areas) = try NotionSetup.match(props, dataSourceID: "ds", name: "Tasks")
        #expect(m.title == "Task name" && m.status == "Status" && m.statusType == "status")
        #expect(m.statusValues["Doing"] == .inProgress && m.statusValues["Waiting"] == .waiting)
        #expect(m.statusWrite[.done] == "Done" && m.archivedValues == ["Archived"])
        #expect(m.area == "Category" && m.fixedArea == nil && areas == ["Work", "Home"])
        #expect(m.due == "Deadline" && m.parent == "Parent item")
    }

    @Test func aDatabaseWithoutAreasIsItsOwnArea() throws {
        let props: [String: [String: Any]] = [
            "Name": ["type": "title"],
            "Status": ["type": "select", "select": ["options": [["name": "Todo"], ["name": "Done"]]]],
        ]
        let (m, _) = try NotionSetup.match(props, dataSourceID: "ds", name: "Team")
        #expect(m.statusType == "select" && m.area == nil && m.fixedArea == "Team")
        #expect(m.statusWrite[.notStarted] == "Todo")
    }

    @Test func needsADoneStatus() {
        let props: [String: [String: Any]] = [
            "Name": ["type": "title"],
            "Status": ["type": "select", "select": ["options": [["name": "Todo"]]]],
        ]
        #expect(throws: NotionSetup.Problem.self) { try NotionSetup.match(props, dataSourceID: "ds", name: "X") }
    }
}
