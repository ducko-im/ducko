import AppKit
import Testing
@testable import DuckoUI

@MainActor
struct ContactListDropOutlineTests {
    private final class Rows: NSObject, NSTableViewDataSource {
        func numberOfRows(in tableView: NSTableView) -> Int {
            5
        }

        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
            nil
        }
    }

    @Test
    func `the drop outline covers the given rows and goes away for nil`() throws {
        let rows = Rows()
        let table = ContactListTableControl(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row")))
        table.rowHeight = 20
        table.dataSource = rows
        table.reloadData()

        table.showDropOutline(around: 1 ... 3)
        let outline = try #require(table.subviews.first { $0 is ContactListDropOutline })
        #expect(outline.frame == table.rect(ofRow: 1).union(table.rect(ofRow: 3)))

        table.showDropOutline(around: nil)
        #expect(!table.subviews.contains { $0 is ContactListDropOutline })
    }

    @Test
    func `leaving the table removes the drop outline`() {
        let rows = Rows()
        let table = ContactListTableControl(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row")))
        table.dataSource = rows
        table.reloadData()
        table.showDropOutline(around: 1 ... 2)

        table.draggingExited(nil)

        #expect(!table.subviews.contains { $0 is ContactListDropOutline })
    }
}
