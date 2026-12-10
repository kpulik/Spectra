import Foundation
import XCTest
@testable import SpectraApp

final class AssistantMarkdownTests: XCTestCase {
    func testHeadingsAndListItemsKeepTheirStructure() {
        let message = "## Findings\n\n- **Memory** rose\n  - Check the process\n3. Open Diagnostics\n\n> Check again later"
        XCTAssertEqual(AssistantMarkdown.blocks(message), [
            .heading(level: 2, text: "Findings"),
            .item(marker: "•", indent: 0, text: "**Memory** rose"),
            .item(marker: "•", indent: 2, text: "Check the process"),
            .item(marker: "3.", indent: 0, text: "Open Diagnostics"),
            .quote("Check again later")
        ])
    }

    func testCodeIsNotParsedAsMarkdown() {
        XCTAssertEqual(AssistantMarkdown.blocks("Before\n```swift\n# literal\n  x * 2\n```\nAfter"), [
            .paragraph("Before"),
            .code("# literal\n  x * 2"),
            .paragraph("After")
        ])
        XCTAssertEqual(AssistantMarkdown.blocks("~~~\n**unfinished**"), [.code("**unfinished**")])
    }

    func testInlineFormattingDoesNotCreateLinks() {
        let text = AssistantMarkdown.inline("**CPU** and *memory*, `top`, [help](https://example.invalid).")
        XCTAssertEqual(String(text.characters), "CPU and memory, top, help.")
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil })
    }

    func testPlainTelemetryPreservesLineBreaksAndMultiplication() {
        XCTAssertEqual(AssistantMarkdown.blocks("CPU 27%\r\n8 * 2 = 16"), [.paragraph("CPU 27%\n8 * 2 = 16")])
        XCTAssertEqual(AssistantMarkdown.blocks("\n   "), [])
    }
}
