import XCTest
@testable import Qwerky

/// Intent (LAUN-107, RICE #15): select several items with the comma, let an action's result feed the next action, and use proxy objects such as the Finder selection.
final class ChainTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-chain-\(UUID().uuidString)").path
        let fm = FileManager.default
        for d in ["Viagem", "Viagem/Fotos", "Apps/Notas.app"] { try fm.createDirectory(atPath: "\(root)/\(d)", withIntermediateDirectories: true) }
        for f in ["Viagem/foto10.png", "Viagem/foto2.png", "Viagem/.oculto", "Viagem/Roteiro.txt", "relatorio.pdf"] { fm.createFile(atPath: "\(root)/\(f)", contents: Data("x".utf8)) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    func testHeldItemsKeepOrderAndNeverHoldAPathTwice() {
        var held = HeldItems()
        XCTAssertTrue(held.add([Hit.item(at: "\(root)/relatorio.pdf")]))
        XCTAssertTrue(held.add([Hit.item(at: "\(root)/Viagem")]))
        XCTAssertFalse(held.add([Hit.item(at: "\(root)/relatorio.pdf")]), "the same path added again changes nothing")
        XCTAssertEqual(held.items.map(\.name), ["relatorio.pdf", "Viagem"])
        XCTAssertEqual(held.removeLast()?.name, "Viagem")
        XCTAssertEqual(held.count, 1)
    }

    func testTheItemUnderTheCursorJoinsTheHeldOnesOnce() {
        var held = HeldItems()
        held.add([Hit.item(at: "\(root)/relatorio.pdf")])
        let under = [Hit.item(at: "\(root)/Viagem"), Hit.item(at: "\(root)/relatorio.pdf")]
        XCTAssertEqual(held.combined(with: under).map(\.name), ["relatorio.pdf", "Viagem"])
    }

    func testASetFromAnActionIsReplacedByTypingButACommaSetIsNot() {
        var held = HeldItems()
        held.replace(with: [Hit.item(at: "\(root)/Viagem")])
        XCTAssertTrue(held.replacedByTyping)
        held.add([Hit.item(at: "\(root)/relatorio.pdf")])
        XCTAssertFalse(held.replacedByTyping, "a comma turns the result into a set the person is building")
    }

    func testCommonKeepsWhatEveryListHasInTheFirstListsOrder() {
        XCTAssertEqual(Chain.common([["open", "show", "quit", "trash"], ["trash", "open", "show"], ["show", "open", "trash", "contents"]]), ["open", "show", "trash"])
        XCTAssertEqual(Chain.common([[String]]()), [])
    }

    func testParentsOfSeveralPathsAreListedOnce() {
        XCTAssertEqual(Chain.parents(of: ["\(root)/Viagem/foto2.png", "\(root)/Viagem/Roteiro.txt", "\(root)/relatorio.pdf", "/"]), ["\(root)/Viagem", root])
    }

    func testContentsAreVisibleNamesInFinderOrder() {
        XCTAssertEqual(Chain.contents(of: ["\(root)/Viagem"]).map { ($0 as NSString).lastPathComponent }, ["foto2.png", "foto10.png", "Fotos", "Roteiro.txt"])
    }

    func testContentsStopAtTheLimit() {
        XCTAssertEqual(Chain.contents(of: ["\(root)/Viagem", root], limit: 3).count, 3)
    }

    func testItemsFoundByPathKnowAppFolderAndFile() {
        XCTAssertEqual(Hit.item(at: "\(root)/Apps/Notas.app").kind, "app")
        XCTAssertEqual(Hit.item(at: "\(root)/Apps/Notas.app").name, "Notas")
        XCTAssertEqual(Hit.item(at: "\(root)/Viagem").kind, "folder")
        XCTAssertEqual(Hit.item(at: "\(root)/relatorio.pdf").kind, "file")
    }

    func testProxyObjectsAnswerTypedWordsOfThreeLettersOrMore() {
        XCTAssertEqual(ProxyObject.matching("sel"), [.finderSelection])
        XCTAssertEqual(ProxyObject.matching("Finder"), [.finderSelection, .finderFolder])
        XCTAssertEqual(ProxyObject.matching("fol"), [.finderFolder])
        XCTAssertEqual(ProxyObject.matching("frontm"), [.frontApp])
        XCTAssertEqual(ProxyObject.matching("front"), [.finderFolder, .frontApp], "front folder and front app both start with it")
        XCTAssertEqual(ProxyObject.matching("se"), [], "two letters would put a proxy in most app searches")
        XCTAssertEqual(ProxyObject.matching("safari"), [])
    }

    func testAProxyHitRoundTripsThroughItsPath() {
        for p in ProxyObject.allCases {
            XCTAssertEqual(ProxyObject(path: p.hit.path), p)
            XCTAssertTrue(p.hit.isProxy)
        }
    }

    func testFinderAnswerKeepsOnlyAbsolutePathsWithoutTrailingSlash() {
        XCTAssertEqual(ProxyResolver.parsePaths("/Users/ana/Documents/\n\n  /Users/ana/foto.png \nmissing value\n/\n"), ["/Users/ana/Documents", "/Users/ana/foto.png", "/"])
    }

    func testProxyItemsAreTheFilesTheResolverNamed() {
        let root = self.root
        let r = ProxyResolver(finderSelection: { ["\(root)/relatorio.pdf", "\(root)/Viagem"] }, finderFolder: { [] }, frontApp: { [] })
        XCTAssertEqual(r.items(.finderSelection).map(\.kind), ["file", "folder"])
        XCTAssertEqual(r.items(.finderFolder).count, 0)
    }
}
