import CoreData
import XCTest

@testable import SwiftViewerCore

/// 実際に使われる予備のモデル（コードで組み立てる）と、SwiftViewer.xcdatamodel の属性・関連が同じこと。
/// SwiftPM のビルドでは .xcdatamodeld がコンパイルされないため、両者がずれると、どちらで開いたかで
/// 自動移行が走り、列が消えたり、存在しない属性に触れて落ちたりする。
final class CoreDataModelConsistencyTests: XCTestCase {
    func testProgrammaticModelMatchesXcdatamodel() throws {
        let contents = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SwiftViewerCore/SwiftViewer.xcdatamodeld/SwiftViewer.xcdatamodel/contents")
        let document = try XMLDocument(contentsOf: contents)
        var fromFile: [String: Set<String>] = [:]
        for entity in try document.nodes(forXPath: "//entity") {
            guard let element = entity as? XMLElement, let name = element.attribute(forName: "name")?.stringValue
            else { continue }
            let properties = try element.nodes(forXPath: "attribute/@name | relationship/@name").compactMap(\.stringValue)
            fromFile[name] = Set(properties)
        }
        let programmatic = Dictionary(uniqueKeysWithValues: PersistenceController.createProgrammaticModel().entities.map {
            ($0.name ?? "", Set($0.propertiesByName.keys))
        })
        XCTAssertEqual(programmatic, fromFile)
    }
}
