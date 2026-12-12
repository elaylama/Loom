import XCTest
import LoomCompiler
import LoomCore

final class PreludeConstantsTests: XCTestCase {
    private let prelude = #"""
    let pageInset = 20
    let doubleInset = pageInset * 2
    component Inset() { VStack(spacing: 0) { content }.padding(h: pageInset) }
    """#

    private let literalPrelude = #"""
    component Inset() { VStack(spacing: 0) { content }.padding(h: 20) }
    """#

    func testPreludeConstantsCompileToTheSameDocumentAsLiterals() throws {
        let tokens = try LoomCompiler.compile(#"Inset { Text("a").frame(width: doubleInset).padding(leading: pageInset) }"#, prelude: prelude)
        let literals = try LoomCompiler.compile(#"Inset { Text("a").frame(width: 40).padding(leading: 20) }"#, prelude: literalPrelude)
        XCTAssertEqual(tokens.encoded(), literals.encoded())
    }

    func testDocumentWithoutConstantsCompilesUnchanged() throws {
        let source = #"Inset { Text("a") }"#
        XCTAssertEqual(try LoomCompiler.compile(source, prelude: prelude).encoded(), try LoomCompiler.compile(source, prelude: literalPrelude).encoded())
    }

    func testDocumentNamesWinOverPreludeConstants() throws {
        let state = try LoomCompiler.compile("let pageInset = 5\nText(pageInset)", prelude: prelude)
        XCTAssertEqual(LoomRuntime(document: state).root.style.text, "5")
        let local = try LoomCompiler.compile("VStack { let pageInset = 3\nText(pageInset) }", prelude: prelude)
        XCTAssertEqual(LoomRuntime(document: local).root.children.first?.style.text, "3")
        let parameter = try LoomCompiler.compile("component Label(pageInset) { Text(pageInset) }\nLabel(pageInset: 7)", prelude: prelude)
        XCTAssertEqual(LoomRuntime(document: parameter).root.style.text, "7")
    }

    func testPreludeComponentsKeepTheirConstantsWhenTheDocumentReusesTheName() throws {
        for source in ["let pageInset = 5\nInset { Text(\"a\") }", "VStack { let pageInset = 3\nInset { Text(pageInset) } }"] {
            XCTAssertEqual(try LoomCompiler.compile(source, prelude: prelude).encoded(), try LoomCompiler.compile(source, prelude: literalPrelude).encoded(), source)
        }
    }

    func testPreludeConstantsReachDocumentsAndModules() throws {
        let document = try LoomCompiler.compile("Text(doubleInset)", prelude: prelude)
        XCTAssertEqual(LoomRuntime(document: document).root.style.text, "40")
        let source = #"""
        import parts from "./parts.loom"
        Text(parts.inset())
        """#
        let viaModule = try LoomCompiler.compile(source, prelude: prelude, modules: { path, _ in
            LoomModuleSource(id: path, text: "func inset() = pageInset + 1")
        })
        XCTAssertEqual(LoomRuntime(document: viaModule).root.style.text, "21")
        let shadowed = try LoomCompiler.compile(source, prelude: prelude, modules: { path, _ in
            LoomModuleSource(id: path, text: "let pageInset = 2\nfunc inset() = pageInset + 1")
        })
        XCTAssertEqual(LoomRuntime(document: shadowed).root.style.text, "3")
    }

    func testModuleDataPreservesFunctionCodeAndLambdaSites() throws {
        let source = #"""
        import cards from "./cards.loom"
        state items = ["A", "B"]
        Text(cards.titles(items, cards.style.suffixes[0]))
        """#
        func compile(_ suffix: String) throws -> Document {
            let cards = """
            let style = ["suffixes": [\(suffix), "?"]]
            func titles(items, suffix) = join(map(items, x => x + suffix), ",")
            """
            return try LoomCompiler.compile(source, modules: { path, _ in
                LoomModuleSource(id: path, text: cards)
            })
        }
        let literal = try compile(#""!""#)
        let computed = try compile(#"trim(" ! ")"#)
        XCTAssertEqual(LoomRuntime(document: literal).root.style.text, "A!,B!")
        XCTAssertEqual(literal.encoded(), computed.encoded())
        let symbols = try XCTUnwrap(literal.symbols)
        XCTAssertTrue(symbols.exprs.values.contains { $0.kind == .lambda })
        XCTAssertEqual(symbols.exprs, computed.symbols?.exprs)
    }

    func testFunctionReadingModuleRecordStillUsesFoldedValue() throws {
        let source = #"""
        import cards from "./cards.loom"
        Text(cards.caption())
        """#
        let cards = #"""
        let style = ["caption": "Inbox"]
        func caption() = style.caption
        """#
        let document = try LoomCompiler.compile(source, modules: { path, _ in
            LoomModuleSource(id: path, text: cards)
        })
        XCTAssertEqual(LoomRuntime(document: document).root.style.text, "Inbox")
        let symbols = try XCTUnwrap(document.symbols)
        let index = try XCTUnwrap(symbols.exprs.first { $0.value.name == "caption" }?.key)
        let code = document.exprs[Int(index)].code
        XCTAssertEqual(code.first, .push(.record(["caption": .string("Inbox")])))
    }
}
