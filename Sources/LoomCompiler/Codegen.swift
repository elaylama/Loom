import Foundation
import LoomCore

public enum LoomCompiler {
    static let preludeBase = 1 << 40

    public static func compile(_ source: String, prelude: String? = nil, libraries: LoomLibraries? = nil, trust: LoomTrust = .app, resources: ((String) -> String?)? = nil, modules: LoomModuleResolver? = nil, sourceID: String? = nil, theme: LoomThemeVocabulary? = nil, warnings: ((CompileError) -> Void)? = nil) throws -> Document {
        try compileDocument(source, preparePrelude: { try prelude.map(PreparedPrelude.init) }, libraries: libraries, trust: trust,
                            resources: resources, modules: modules, sourceID: sourceID, theme: theme, warnings: warnings, includesSourceMap: false).document
    }

    public struct PreparedPrelude {
        fileprivate let components: [String: ComponentAST]
        fileprivate let constants: [(name: String, value: ExprAST, loc: Location)]

        public init(_ source: String) throws {
            var lexer = Lexer(source, offsetBase: LoomCompiler.preludeBase)
            var parser = Parser(try lexer.tokens())
            let file = try parser.file(allowingComponentOverrides: true)
            components = file.components
            constants = file.state.filter { file.constantNames.contains($0.0) }.map { (name: $0.0, value: $0.1, loc: $0.2) }
        }
    }

    public final class PreludeCache {
        private let lock = NSLock()
        private var entry: (source: String, prelude: PreparedPrelude)?

        public init() {}

        fileprivate func prepare(_ source: String) throws -> PreparedPrelude {
            lock.lock()
            defer { lock.unlock() }
            if let entry, entry.source == source { return entry.prelude }
            let prelude = try PreparedPrelude(source)
            entry = (source, prelude)
            return prelude
        }
    }

    public static func compile(_ source: String, prelude: PreparedPrelude, libraries: LoomLibraries? = nil, trust: LoomTrust = .app, resources: ((String) -> String?)? = nil, modules: LoomModuleResolver? = nil, sourceID: String? = nil, theme: LoomThemeVocabulary? = nil, warnings: ((CompileError) -> Void)? = nil) throws -> Document {
        try compileDocument(source, preparePrelude: { prelude }, libraries: libraries, trust: trust, resources: resources, modules: modules, sourceID: sourceID, theme: theme, warnings: warnings, includesSourceMap: false).document
    }

    static func compile(_ source: String, prelude: PreparedPrelude, libraries: LoomLibraries, resources: ((String) -> String?)?, modules: @escaping LoomModuleResolver, sourceID: String, moduleParseCache: ModuleParseCache?) throws -> Document {
        try compileDocument(source, preparePrelude: { prelude }, libraries: libraries, trust: .app, resources: resources, modules: modules, sourceID: sourceID, warnings: nil, includesSourceMap: false, moduleParseCache: moduleParseCache).document
    }

    package static func compile(_ source: String, prelude: PreparedPrelude, libraries: LoomLibraries, trust: LoomTrust, resources: ((String) -> String?)?, modules: LoomModuleResolver?, theme: LoomThemeVocabulary?, warnings: ((CompileError) -> Void)?, localizationReferences: (([(key: String, line: Int)]) -> Void)?) throws -> Document {
        try compileDocument(source, preparePrelude: { prelude }, libraries: libraries, trust: trust,
                            resources: resources, modules: modules, theme: theme, warnings: warnings,
                            includesSourceMap: false, localizationReferences: localizationReferences).document
    }

    public static func compileWithSourceMap(_ source: String, prelude: String? = nil, libraries: LoomLibraries? = nil, trust: LoomTrust = .app, resources: ((String) -> String?)? = nil, modules: LoomModuleResolver? = nil, sourceID: String? = nil, warnings: ((CompileError) -> Void)? = nil) throws -> (document: Document, sourceMap: [Int32: Range<Int>]) {
        try compileDocument(source, preparePrelude: { try prelude.map(PreparedPrelude.init) }, libraries: libraries, trust: trust,
                            resources: resources, modules: modules, sourceID: sourceID, warnings: warnings, includesSourceMap: true)
    }

    public static func compileWithSourceMap(_ source: String, prelude: String?, preludeCache: PreludeCache, libraries: LoomLibraries? = nil, trust: LoomTrust = .app, resources: ((String) -> String?)? = nil, modules: LoomModuleResolver? = nil, sourceID: String? = nil, warnings: ((CompileError) -> Void)? = nil) throws -> (document: Document, sourceMap: [Int32: Range<Int>]) {
        try compileWithSourceMap(source, prelude: prelude, preludeCache: preludeCache, libraries: libraries, trust: trust,
                                 resources: resources, modules: modules, sourceID: sourceID, moduleParseCache: nil, warnings: warnings)
    }

    package static func compileWithSourceMap(_ source: String, prelude: String?, preludeCache: PreludeCache, libraries: LoomLibraries?, trust: LoomTrust, resources: ((String) -> String?)? = nil, modules: LoomModuleResolver?, sourceID: String?, moduleParseCache: ModuleParseCache?, warnings: ((CompileError) -> Void)?) throws -> (document: Document, sourceMap: [Int32: Range<Int>]) {
        try compileDocument(source, preparePrelude: { try prelude.map(preludeCache.prepare) }, libraries: libraries, trust: trust,
                            resources: resources, modules: modules, sourceID: sourceID, warnings: warnings, includesSourceMap: true,
                            moduleParseCache: moduleParseCache)
    }

    private static func compileDocument(_ source: String, preparePrelude: () throws -> PreparedPrelude?, libraries: LoomLibraries?, trust: LoomTrust, resources: ((String) -> String?)?, modules: LoomModuleResolver? = nil, sourceID: String? = nil, theme: LoomThemeVocabulary? = nil, warnings: ((CompileError) -> Void)?, includesSourceMap: Bool, moduleParseCache: ModuleParseCache? = nil, localizationReferences: (([(key: String, line: Int)]) -> Void)? = nil) throws -> (document: Document, sourceMap: [Int32: Range<Int>]) {
        guard trust == .app || source.utf8.count <= LoomRuntimeLimits.sourceBytes else {
            throw CompileError(message: "source is larger than 1 MiB", line: 1, column: 1)
        }
        var lexer = Lexer(source)
        let tokens = try lexer.tokens()
        var parser = Parser(tokens, recordsViewSpans: includesSourceMap)
        var file = try parser.file()
        var graph: ModuleGraph?
        if !file.moduleImports.isEmpty {
            let first = file.moduleImports[0]
            let builtinOnly = file.moduleImports.allSatisfy { $0.path.hasPrefix("loom:") }
            guard let resolver = modules ?? (builtinOnly ? LoomBuiltinModules.noFiles : nil) else { throw CompileError(message: "module imports require a resolver", line: first.loc.line, column: first.loc.column) }
            var linker = ModuleGraph.Linker(resolver: resolver, entry: file)
            if trust == .app, let moduleParseCache {
                linker.parseModule = { try moduleParseCache.parse($0) }
            }
            let (linked, linkedGraph) = try linker.link(rootID: sourceID)
            file = linked
            graph = linkedGraph
        }
        var preludeComponents: Set<String> = []
        if let prelude = try preparePrelude() {
            graph?.prelude = prelude.components
            for (name, component) in prelude.components where file.components[name] == nil {
                file.components[name] = component
                preludeComponents.insert(name)
            }
            if !prelude.constants.isEmpty {
                var linked = graph ?? ModuleGraph()
                linked.prelude = prelude.components
                linked.addPreludeConstants(prelude.constants)
                graph = linked
            }
        }
        var gen = Codegen(file: file, includesSourceMap: includesSourceMap)
        gen.preludeComponents = preludeComponents
        gen.modules = graph
        gen.libraries = libraries ?? LoomLibraries.standard
        gen.trust = trust
        gen.resources = resources
        gen.moduleResolver = modules
        gen.sourceID = sourceID
        gen.lintEagerRepeats = warnings != nil
        gen.lintsUnscrolledLists = warnings != nil && trust < .app
        gen.lintsTheme = warnings != nil
        gen.themeVocabulary = theme
        var document = try gen.run()
        document.symbols = gen.recorder.symbols
        if trust < .app {
            guard document.sources.count <= LoomRuntimeLimits.sourceSubscriptions else {
                throw CompileError(message: "too many source subscriptions", line: 1, column: 1)
            }
        }
        if let warnings = warnings { gen.warnings.forEach(warnings) }
        if let localizationReferences { localizationReferences(LoomSourceIndex.scan(tokens).strings) }
        var map: [Int32: Range<Int>] = [:]
        for (node, start) in gen.sourceMap ?? [:] {
            if let end = file.spans[start], end > start { map[node] = start..<end }
        }
        return (document, map)
    }

    public static func compileToData(_ source: String) throws -> [UInt8] {
        [UInt8](try compile(source).encoded())
    }
}

final class SymbolRecorder {
    let symbols = LoomDebugSymbols()
    var function: String?
    var call: Int32 = -1
    var callSites: [Int] = []

    func enter(_ name: String, site: LoomSourceSite) -> Int32 {
        let outer = call
        symbols.calls.append(LoomSymbol(name: name, kind: .component, site: site, parent: outer))
        call = Int32(symbols.calls.count - 1)
        return outer
    }
}

final class Scope {
    private static let constantScope = Scope(parent: nil)
    let parent: Scope?
    var locals: [String: Int32] = [:]
    var localTypes: [String: LoomType] = [:]
    var params: [String: (ExprAST, Scope)] = [:]
    var componentSlots: ComponentSlots?
    var caller: Scope?
    var localCount: Int32
    var mutables: Set<String> = []
    let depth: Int
    let module: Int
    let inComponent: Bool

    init(parent: Scope?, module: Int = 0, inComponent: Bool = false) {
        self.parent = parent
        self.module = parent?.module ?? module
        self.inComponent = parent?.inComponent ?? inComponent
        self.localCount = parent?.localCount ?? 0
        self.depth = (parent?.depth ?? 0) + 1
    }

    func lookupType(_ name: String) -> LoomType? {
        if let type = localTypes[name] { return type }
        if locals[name] != nil { return .unknown }
        if params[name] != nil { return nil }
        return parent?.lookupType(name)
    }

    func lookupLocal(_ name: String) -> Int32? {
        if let l = locals[name] { return l }
        if params[name] != nil { return nil }
        if let p = parent { return p.lookupLocal(name) }
        return caller?.lookupLocal(name)
    }

    func declaresOwn(_ name: String) -> Bool {
        if locals[name] != nil || params[name] != nil { return true }
        return parent?.declaresOwn(name) ?? false
    }

    func lookupParam(_ name: String) -> (ExprAST, Scope)? {
        if locals[name] != nil { return nil }
        if let p = params[name] { return p }
        return parent?.lookupParam(name)
    }

    var slotsInScope: ComponentSlots? { componentSlots ?? parent?.slotsInScope }

    func lookupMutable(_ name: String) -> Int32? {
        if let l = locals[name] { return mutables.contains(name) ? l : nil }
        if params[name] != nil { return nil }
        return parent?.lookupMutable(name)
    }

    func bindLocal(_ name: String, mutable: Bool = false) {
        params[name] = nil
        locals[name] = localCount
        localCount += 1
        if mutable { mutables.insert(name) } else { mutables.remove(name) }
    }

    func bindConstant(_ name: String, _ value: Value) {
        locals[name] = nil
        mutables.remove(name)
        params[name] = (.literal(value), Self.constantScope)
    }
}

struct Codegen {
    let file: FileAST
    private let pureDeclarationIndices: [String: Int]
    var analyzedShaders: [Int: LoomShaderInfo] = [:]
    var nodes: [Node] = []
    var exprs: [Expr] = []
    var exprIndex: [Expr: Int32] = [:]
    var actions: [Action] = []
    private var actionIndices: [Action: Int32] = [:]
    private var indexedActionCount = 0
    var slots: [String: Int32] = [:]
    var expansionDepth = 0
    var sourceMap: [Int32: Int]?
    var libraries = LoomLibraries.standard
    var trust: LoomTrust = .app
    var functions: [String] = []
    var modules: ModuleGraph?
    var constantStack: Set<String> = []
    var moduleValues: [String: Value] = [:]
    var userFunctions: [String: (index: Int32, arity: Int)] = [:]
    var inlineBodies: [String: InlineBody] = [:]
    var inlining: Set<String> = []
    var inlineDepth = 0
    var inlineEnabled = true
    var emittedModuleConstant = false
    var resolvedActionFunctions: [String: ActionFuncAST] = [:]
    var pendingCPSActions: [CPSWorkItem] = []
    var generatedActionCount = 0
    var asyncTempCounter = 0
    var foldable: [Int32: Bool] = [:]
    private var jsonSchemas: [String: Value] = [:]
    var resources: ((String) -> String?)?
    var vectors: [LoomVector] = []
    var vectorIndex: [UInt64: Int] = [:]
    var warnings: [CompileError] = []
    var lintEagerRepeats = false
    var dynamicRepeatWarnings: [Int32: CompileError] = [:]
    var lintsUnscrolledLists = false
    var unscrolledLists: [Int32: CompileError] = [:]
    var constantRepeatSlots: [Int32: Int32] = [:]
    var lintedPadding: Set<Int> = []
    var lintedTransparent: Set<String> = []
    var preludeComponents: Set<String> = []
    var jointSources: [PropValue: [ExprAST]] = [:]
    var in3D = false
    var panel3D = false
    var voxelCache: [String: Value] = [:]
    var gameAssetCache: [String: Value] = [:]
    var order: [String: [String]] = [:]
    var moduleResolver: LoomModuleResolver?
    var sourceID: String?
    var foldExceeded = false
    var themeVocabulary: LoomThemeVocabulary?
    var lintsTheme = false
    var lintedTheme: Set<ThemeLintSite> = []
    var recorder = SymbolRecorder()

    func site(_ l: Location, module: Int) -> LoomSourceSite {
        let file: String?
        if module != 0, let source = modules?.sources[module] {
            file = source
        } else if l.offset >= LoomCompiler.preludeBase {
            file = "prelude"
        } else {
            file = sourceID
        }
        return LoomSourceSite(file: file, line: l.line, column: l.column)
    }

    static func displayName(_ name: String) -> String {
        guard name.hasPrefix("@"), let dot = name.firstIndex(of: ".") else { return name }
        return String(name[name.index(after: dot)...])
    }

    func noteFunction(_ name: String, _ index: Int32, _ l: Location) {
        recorder.function = name
        recorder.symbols.exprs[index] = LoomSymbol(name: Codegen.displayName(name), kind: .function, site: site(l, module: modules?.origins[name] ?? 0))
    }

    mutating func noteLambda(_ ref: Int32, _ what: String, _ l: Location, module: Int) {
        guard recorder.symbols.exprs[ref] == nil else { return }
        let owner = recorder.function.map(Codegen.displayName) ?? "view"
        recorder.symbols.exprs[ref] = LoomSymbol(name: "\(what) in \(owner)", kind: .lambda, site: site(l, module: module))
    }

    mutating func hostFunction(_ name: String, _ argc: Int, kind: LoomFunction.Kind, _ l: Location, module: Int = 0) throws -> Int32 {
        let library = String(name.prefix { $0 != "." })
        guard (modules?.imports[module] ?? file.imports).contains(library) else { throw error("add `import \(library)` to use \(name)", l) }
        guard libraries.libraries[library] != nil else { throw error("unknown library \(library)", l) }
        guard let f = libraries.function(name, kind: kind) else {
            guard let other = libraries.function(name) else { throw error("unknown function \(name)", l) }
            switch (kind, other.kind) {
            case (.source, _): throw error("\(name) is not a source; only sources go after `from`", l)
            case (_, .source): throw error("\(name) is a source; use it as `state x = initial from \(name)(…)`", l)
            case (.async, _): throw error("\(name) is not async; remove `await`", l)
            case (.action, .async): throw error("\(name) is async; call it with `await`", l)
            case (.pure, .async): throw error("\(name) is async; call it with `await` inside an action", l)
            case (.pure, _): throw error("\(name) is an action; call it in an action block", l)
            default: throw error("\(name) returns a value; use it in an expression", l)
            }
        }
        guard trust.allows(f.access) else { throw error("\(name) needs \(f.access.name) access; this document is \(trust.name)", l) }
        if let refused = libraries.refusal(name, f) { throw error(refused, l) }
        guard f.arity.contains(argc) else { throw error("\(f.signature) takes \(f.arity.lowerBound == f.arity.upperBound ? "\(f.arity.lowerBound)" : "\(f.arity.lowerBound)…\(f.arity.upperBound)") arguments", l) }
        if let i = functions.firstIndex(of: name) { return Int32(i) }
        functions.append(name)
        return Int32(functions.count - 1)
    }

    init(file: FileAST, includesSourceMap: Bool) {
        self.file = file
        self.pureDeclarationIndices = Dictionary(
            file.functions.enumerated().lazy.map { ($0.element.name, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        self.sourceMap = includesSourceMap ? [:] : nil
    }

    func pureDeclaration(_ name: String) -> PureFunction? {
        pureDeclarationIndices[name].map { file.functions[$0] }
    }

    static let literalChunk = 64

    func error(_ m: String, _ l: Location?) -> CompileError {
        CompileError(message: m, line: l?.line ?? 0, column: l?.column ?? 0)
    }

    private static func isLiteralData(_ expression: ExprAST, budget: inout Int) -> Bool {
        switch expression {
        case .literal, .enumCase: return true
        case let .list(items):
            budget -= items.count
            return budget >= 0 && items.allSatisfy { isLiteralData($0, budget: &budget) }
        case let .record(fields):
            budget -= fields.count
            return budget >= 0 && fields.allSatisfy { isLiteralData($0.1, budget: &budget) }
        default: return false
        }
    }

    mutating func run() throws -> Document {
        var state: [StateSlot] = []
        let global = Scope(parent: nil)
        for (i, s) in file.state.enumerated() {
            guard slots[s.0] == nil else { throw error("duplicate state \(s.0)", s.2) }
            slots[s.0] = Int32(i)
        }
        try validateDeclarations()
        try compileFunctions()
        if let modules, !modules.orderedConstants.isEmpty {
            let functionsUseConstants = emittedModuleConstant
            var dataBudget = functionsUseConstants ? 0 : exprs.reduce(0) { $0 + $1.code.count }
            var recompileFunctions = false
            for name in modules.orderedConstants {
                guard let (expression, loc) = modules.constants[name] else { continue }
                guard let value = try constant(expression, Scope(parent: nil, module: modules.origins[name] ?? 0)) else {
                    throw error(foldExceeded ? Codegen.foldBudgetMessage("module let \(name)") : "module let needs a constant initial value", loc)
                }
                moduleValues[name] = value
                if recompileFunctions { continue }
                if case .literal = expression { continue }
                recompileFunctions = functionsUseConstants || !Self.isLiteralData(expression, budget: &dataBudget)
            }
            if recompileFunctions {
                exprs.removeAll(keepingCapacity: true)
                exprIndex.removeAll(keepingCapacity: true)
                userFunctions.removeAll(keepingCapacity: true)
                foldable.removeAll(keepingCapacity: true)
                recorder.symbols.exprs.removeAll(keepingCapacity: true)
                try compileFunctions()
            }
        }
        for (name, e, l) in file.state {
            if let type = file.stateTypes[name] { try requireType(e, type, scope: global, loc: l) }
            guard let v = try constant(e, global) else {
                throw error(foldExceeded ? Codegen.foldBudgetMessage("state \(name)") : "state \(name) needs a constant initial value" + (file.constantNames.contains(name) ? ". A top-level let is a state slot; to compute a value from state, move the let inside the root view, where it is a local" : ""), l)
            }
            state.append(StateSlot(name: name, initial: v))
        }
        guard !file.roots.isEmpty else { throw error("no views", nil) }
        let rootViews = try views(file.roots, global)
        let root: Int32
        if rootViews.count == 1 {
            root = rootViews[0]
        } else {
            root = add(Node(kind: .vstack, props: [], children: rootViews))
        }
        var sources: [Source] = []
        for s in file.sources {
            guard let slot = slots[s.slot] else { throw error("unknown state \(s.slot)", s.loc) }
            guard !sources.contains(where: { $0.slot == slot }) else { throw error("state \(s.slot) already has a source", s.loc) }
            let index = try hostFunction(s.call, s.args.count, kind: .source, s.loc)
            sources.append(Source(slot: slot, function: index, args: try s.args.map { try exprRef($0, global) }))
        }
        var meta = LoomRecord()
        if !file.shaders.isEmpty { meta["shaders"] = try shaderTable() }
        for m in file.meta {
            guard let v = try constant(m.value, global) else {
                throw error(foldExceeded ? Codegen.foldBudgetMessage("meta \(m.key)") : "meta \(m.key) needs a constant value", m.loc)
            }
            meta[m.key] = v
        }
        var handlers: [Handler] = []
        for h in file.handlers {
            guard h.params.count <= 16 else { throw error("handler \(h.name) takes at most 16 parameters", h.loc) }
            let scope = Scope(parent: nil)
            for (i, p) in h.params.enumerated() { scope.locals[p] = Int32(i) }
            scope.localCount = Int32(h.params.count)
            handlers.append(Handler(name: h.name, parameters: h.params.count, action: try action(h.body, scope, exclusive: h.exclusive)))
        }
        if !dynamicRepeatWarnings.isEmpty { warnAboutEagerRepeats(root, written: Codegen.writtenSlots(actions)) }
        if !unscrolledLists.isEmpty { warnAboutUnscrolledLists(root) }
        return Document(title: file.title, state: state, exprs: exprs, actions: actions, nodes: nodes, root: root, functions: functions, handlers: handlers, sources: sources, meta: meta, vectors: vectors)
    }

    mutating func compileFunctions() throws {
        var pureFunctions = file.functions
        resolvedActionFunctions = file.actionFunctions
        if !resolvedActionFunctions.isEmpty {
            let knownPure = Set(pureFunctions.map(\.name))
            var waiting: [String: [String]] = [:]
            var ready: [String] = []
            for (name, action) in file.actionFunctions where !action.isAsync && action.body.count == 1 {
                switch action.body[0] {
                case let .host(callee, _, _):
                    if libraries.function(callee, kind: .pure) != nil && libraries.function(callee, kind: .action) == nil {
                        ready.append(name)
                    }
                case let .callAction(callee, _, _):
                    if Builtin.named(callee) != nil || EachOp.named(callee) != nil || knownPure.contains(callee) {
                        ready.append(name)
                    } else if file.actionFunctions[callee] != nil {
                        waiting[callee, default: []].append(name)
                    }
                default:
                    break
                }
            }
            while let name = ready.popLast(), let action = resolvedActionFunctions.removeValue(forKey: name) {
                switch action.body[0] {
                case let .host(callee, args, loc), let .callAction(callee, args, loc):
                    pureFunctions.append((name, action.params, .call(callee, args, loc), action.loc))
                default:
                    break
                }
                if let callers = waiting.removeValue(forKey: name) { ready.append(contentsOf: callers) }
            }
        }
        pureFunctions.sort { $0.loc.offset < $1.loc.offset }
        for (_, af) in resolvedActionFunctions {
            guard Builtin.named(af.name) == nil, EachOp.named(af.name) == nil else { throw error("func \(af.name) has the name of a built-in function", af.loc) }
        }
        for f in pureFunctions where file.functionTypes[f.name]?.isHigherOrder != true {
            let builtin = Builtin.named(f.name)
            let each = EachOp.named(f.name)
            guard builtin.map({ $0.rawValue < Builtin.unique.rawValue }) != true, each == nil || each == .groupBy else { throw error("func \(f.name) has the name of a built-in function", f.loc) }
            userFunctions[f.name] = (Int32(exprs.count), f.params.count)
            exprs.append(Expr(code: [.push(.null)]))
        }
        for f in pureFunctions where file.functionTypes[f.name]?.isHigherOrder != true && (file.funcBindings[f.name] ?? []).isEmpty {
            let module = modules?.origins[f.name] ?? 0
            if inlineCandidate(f.body, module: module) { inlineBodies[f.name] = InlineBody(params: f.params, body: f.body, module: module) }
        }
        for f in pureFunctions where file.functionTypes[f.name]?.isHigherOrder != true {
            guard let slot = userFunctions[f.name] else { continue }
            let index = Int(slot.index)
            noteFunction(f.name, slot.index, f.loc)
            exprs[index] = Expr(code: try functionCode(f))
            if exprs[index].code.count > 4096 {
                inlineEnabled = false
                defer { inlineEnabled = true }
                exprs[index] = Expr(code: try functionCode(f))
            }
        }
        recorder.function = nil
    }

    mutating func functionCode(_ f: (name: String, params: [String], body: ExprAST, loc: Location)) throws -> [Instr] {
        let scope = Scope(parent: nil, module: modules?.origins[f.name] ?? 0)
        for p in f.params { scope.bindLocal(p) }
        let types = file.functionTypes[f.name]
        if let types { scope.localTypes = types.parameters }
        let bindings = file.funcBindings[f.name] ?? []
        var code: [Instr] = []
        if bindings.isEmpty {
            if let result = types?.result { try requireType(f.body, result, scope: scope, loc: f.loc) }
            try emit(f.body, scope, &code)
        } else {
            guard f.params.count + bindings.count <= 64 else { throw error("func \(f.name) has too many local bindings (max 64)", f.loc) }
            code = [.frame(UInt8(f.params.count + bindings.count))]
            try emitPureBindings(bindings[...], body: f.body, resultType: types?.result, generics: types?.generics ?? [], scope: scope, loc: f.loc, code: &code)
        }
        return code
    }

    mutating func emitPureBindings(_ bindings: ArraySlice<PureBinding>, body: ExprAST, resultType: LoomType?, generics: Set<String>, scope: Scope, loc: Location, code: inout [Instr]) throws {
        var current = scope
        for binding in bindings {
            if let declared = binding.type {
                try validateType(declared, binding.loc, generics: generics)
                try requireType(binding.value, declared, scope: current, loc: binding.loc)
            }
            try emit(binding.value, current, &code)
            let inner = Scope(parent: current)
            code.append(.store(UInt8(current.localCount)))
            inner.bindLocal(binding.name)
            inner.localTypes[binding.name] = binding.type ?? (checksTypes ? typeOf(binding.value, current) : nil)
            current = inner
        }
        if let resultType { try requireType(body, resultType, scope: current, loc: loc) }
        try emit(body, current, &code)
    }

    mutating func isFoldable(_ f: Int32) -> Bool {
        if let known = foldable[f] { return known }
        foldable[f] = true
        var ok = true
        for i in exprs[Int(f)].code {
            switch i {
            case .slot, .host: ok = false
            case let .call(fn, _) where fn.requiresEnvironment: ok = false
            case let .apply(g, _): ok = ok && isFoldable(g)
            case let .each(_, g, _): ok = ok && isFoldable(g)
            default: break
            }
            if !ok { break }
        }
        foldable[f] = ok
        return ok
    }

    func lowestCapture(_ f: Int32, depth: Int = 0) -> Int {
        guard depth < VM.callDepthLimit, Int(f) < exprs.count else { return Int.max }
        var low = exprs[Int(f)].lowestLocal
        for i in exprs[Int(f)].code {
            if case let .each(_, g, base) = i {
                let inner = lowestCapture(g, depth: depth + 1)
                if inner < Int(base) { low = min(low, inner) }
            }
        }
        return low
    }

    mutating func lambda(_ op: EachOp, _ fn: ExprAST, element: LoomType?, _ scope: Scope, _ l: Location) throws -> Instr {
        let base = scope.localCount
        guard base + Int32(op.frame) <= Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", l) }
        let resolved = closure(fn, in: scope)
        let inner = Scope(parent: resolved?.scope ?? scope)
        inner.localCount = base
        let params: [String]
        let body: ExprAST
        switch resolved?.expression ?? fn {
        case let .lambda(p, b, _):
            guard p.count <= op.frame else { throw error("this lambda takes at most \(op.frame) parameters", l) }
            params = p
            body = b
        case let .literal(.string(field)):
            params = ["@item"]
            body = .field(.ident("@item", l), field)
        default:
            throw error("expected a lambda like x => x.value", l)
        }
        for p in params { inner.bindLocal(p) }
        let itemIndex = op == .reduce ? 1 : 0
        if params.indices.contains(itemIndex) { inner.localTypes[params[itemIndex]] = element }
        if params.indices.contains(itemIndex + 1) { inner.localTypes[params[itemIndex + 1]] = .named("int") }
        inner.localCount = base + Int32(op.frame)
        let ref = try exprRef(body, inner)
        noteLambda(ref, "\(op) lambda", l, module: scope.module)
        return .each(op, ref, UInt8(base))
    }

    mutating func add(_ n: Node) -> Int32 {
        nodes.append(n)
        if recorder.call >= 0 { recorder.symbols.nodeCalls[Int32(nodes.count - 1)] = recorder.call }
        return Int32(nodes.count - 1)
    }

    static let maxLocals = Int32(LoomRuntimeLimits.actionLocals)

    mutating func views(_ list: [ViewAST], _ scope: Scope) throws -> [Int32] {
        var out: [Int32] = []
        var i = 0
        while i < list.count {
            guard case .local = list[i] else {
                out += try view(list[i], scope)
                i += 1
                continue
            }
            let inner = Scope(parent: scope)
            var props: [Prop] = []
            while i < list.count, case let .local(name, e, l, declaredType) = list[i], props.count < 64 {
                if let declaredType {
                    try validateType(declaredType, l)
                    try requireType(e, declaredType, scope: inner, loc: l)
                }
                if let closure = closure(e, in: inner) {
                    if !props.isEmpty { break }
                    guard scope.depth < 128 else { throw error("too many closure bindings", l) }
                    let binding = Scope(parent: inner)
                    binding.params[name] = (closure.expression, closure.scope)
                    out += try views(Array(list[(i + 1)...]), binding)
                    return out
                }
                let inferred = declaredType ?? (checksTypes ? typeOf(e, inner) : nil)
                if let c = try constant(e, inner) {
                    inner.bindConstant(name, c)
                } else {
                    guard inner.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", l) }
                    props.append(Prop(.items, .expr(try exprRef(e, inner))))
                    inner.bindLocal(name)
                }
                inner.localTypes[name] = inferred
                i += 1
            }
            let rest = try views(Array(list[i...]), inner)
            if props.isEmpty {
                out += rest
            } else if !rest.isEmpty {
                out.append(add(Node(kind: .bind, props: props, children: rest, locals: UInt8(clamping: scope.localCount))))
            }
            return out
        }
        return out
    }

    func modifierTargetLocals(_ index: Int32, callerLocals: Int32) -> Int32 {
        var node = nodes[Int(index)]
        guard node.kind == .bind else { return callerLocals }
        while node.children.count == 1, nodes[Int(node.children[0])].kind == .bind { node = nodes[Int(node.children[0])] }
        return Int32(node.locals) + Int32(node.props.count)
    }

    mutating func modifierTarget(_ index: Int32) -> Int32 {
        let node = nodes[Int(index)]
        guard node.kind == .bind else { return index }
        if node.children.count == 1 { return modifierTarget(node.children[0]) }
        let stack = add(Node(kind: .vstack, children: node.children))
        nodes[Int(index)].children = [stack]
        return stack
    }

    static func writtenSlots(_ actions: [Action]) -> Set<Int32> {
        var written = Set<Int32>()
        func visit(_ ops: [ActionOp]) {
            for op in ops {
                switch op {
                case let .set(slot, _), let .append(slot, _), let .remove(slot, _), let .toggle(slot), let .setField(slot, _, _, _), let .setIndex(slot, _, _):
                    written.insert(slot)
                case let .animate(_, inner):
                    visit(inner)
                case let .timer(_, _, _, target, inner):
                    if case let .state(slot) = target { written.insert(slot) }
                    visit(inner)
                case let .ifElse(_, a, b):
                    visit(a)
                    visit(b)
                case .emit, .cancelTimer, .host, .bind, .setLocal, .awaitHost, .awaitGroup, .jump:
                    break
                }
            }
        }
        for action in actions { visit(action.ops) }
        return written
    }

    mutating func warnAboutUnscrolledLists(_ root: Int32) {
        var pending: [(Int32, Bool)] = [(root, false)]
        while let (index, scrolled) = pending.popLast() {
            let node = nodes[Int(index)]
            if !scrolled, let warning = unscrolledLists[index] {
                warnings.append(warning)
            }
            let inside = scrolled || node.kind == .scroll
            pending.append(contentsOf: node.children.map { ($0, inside) })
        }
    }

    mutating func warnAboutEagerRepeats(_ root: Int32, written: Set<Int32>) {
        var pending: [(Int32, NodeKind?)] = [(root, nil)]
        var warned: Set<String> = []
        while let (index, parent) = pending.popLast() {
            let node = nodes[Int(index)]
            if parent != .list, parent != .hlist, let warning = dynamicRepeatWarnings[index], constantRepeatSlots[index].map(written.contains) ?? true,
               warned.insert("\(warning.file ?? ""):\(warning.line):\(warning.column)").inserted {
                warnings.append(warning)
            }
            let container = node.kind.isTransparent ? parent : node.kind
            pending.append(contentsOf: node.children.reversed().map { ($0, container) })
        }
    }

    func hasStaticRepeatBound(_ items: ExprAST) -> Bool {
        switch items {
        case .list, .record:
            return true
        case let .call(name, args, _):
            switch (name, args.count) {
            case ("slice", 3):
                if case .literal(.int) = args[1], case .literal(.int) = args[2] { return true }
                return hasStaticRepeatBound(args[0])
            case ("filter", 2), ("sortBy", 2), ("map", 2):
                return hasStaticRepeatBound(args[0])
            default:
                return false
            }
        case let .ternary(_, yes, no):
            return hasStaticRepeatBound(yes) && hasStaticRepeatBound(no)
        default:
            return false
        }
    }

    mutating func view(_ v: ViewAST, _ scope: Scope) throws -> [Int32] {
        switch v {
        case .local:
            return []
        case .content:
            return try expandSlot("content", arguments: [], fallback: [], scope: scope, loc: nil)
        case let .slot(name, arguments, fallback, loc):
            return try expandSlot(name, arguments: arguments, fallback: fallback, scope: scope, loc: loc)
        case let .conditional(cond, then, otherwise):
            var children = [add(Node(kind: .group, children: try views(then, scope)))]
            if let o = otherwise { children.append(add(Node(kind: .group, children: try views(o, scope)))) }
            if let c = try constant(cond, scope) {
                let pick = c.isTruthy ? children.first : children.dropFirst().first
                return pick.map { nodes[Int($0)].children.array } ?? []
            }
            return [add(Node(kind: .conditional, props: [Prop(.condition, try propValue(cond, scope))], children: children))]
        case let .forEach(item, index, items, key, body, modifiers, loc):
            let inner = Scope(parent: scope)
            let base = scope.localCount
            inner.locals[item] = base
            if checksTypes { inner.localTypes[item] = typeOf(items, scope).element }
            inner.locals[index ?? "@index"] = base + 1
            inner.localCount = base + 2
            var props = [Prop(.items, try propValue(items, scope))]
            let identity = key == nil ? loopIdentity(items, scope, reorderable: modifiers.contains { $0.name == "onMove" }) : nil
            let rowKey = key ?? identity.map { defaultLoopKey($0, item: item, index: index ?? "@index", loc: loc) }
            if let k = rowKey { props.append(Prop(.key, try propValue(k, inner))) }
            for m in modifiers {
                guard m.name == "onMove", let last = m.args.last, case let .action(stmts) = last.value else { throw error("a for loop takes only .onMove { … }", m.loc) }
                var moveExclusive = false
                for a in m.args.dropLast() {
                    if a.label == "exclusive", case let .expr(e) = a.value, case let .bool(b)? = try constant(e, scope) {
                        moveExclusive = b
                        continue
                    }
                    guard a.label == "hold", case let .expr(e) = a.value else { throw error(".onMove takes only hold: and exclusive:", m.loc) }
                    props.append(Prop(.hold, try propValue(e, scope)))
                }
                props.append(Prop(.onMove, .action(try action(stmts, actionScope(.onMove, scope), exclusive: moveExclusive))))
            }
            let children = try views(body, inner)
            let node = add(Node(kind: .forEach, props: props, children: children, locals: UInt8(clamping: base)))
            if lintEagerRepeats {
                let importedFile = scope.module == 0 ? nil : modules?.sources[scope.module]
                if loc.offset < LoomCompiler.preludeBase || importedFile != nil {
                    if case .expr = props[0].value, !hasStaticRepeatBound(items) {
                        let collection: String
                        if case let .ident(name, _) = items { collection = name } else { collection = "items" }
                        var warning = error("This for loop builds every row at once and its collection has no compile-time bound. Use a List in a ScrollView (or HList, LazyGrid) for long data, or bound it with slice(\(collection), 0, 50) using the largest count the design allows, not the length of your mock data", loc)
                        warning.file = importedFile
                        dynamicRepeatWarnings[node] = warning
                        if case let .ident(name, _) = items, file.constantNames.contains(name), scope.lookupLocal(name) == nil, scope.lookupParam(name) == nil,
                           let slot = slots[name], case .list? = file.state.first(where: { $0.0 == name })?.1, file.sources.allSatisfy({ $0.slot != name }) {
                            constantRepeatSlots[node] = slot
                        }
                    }
                    if let identity, var warning = positionalRecordWarning(identity, item: item, local: base, children: children, loc: loc) {
                        warning.file = importedFile
                        appendLoopKeyWarning(warning)
                    }
                }
            }
            return [node]
        case let .call(name, args, children, trailing, modifiers, loc):
            let site: Int? = if sourceMap != nil {
                loc.offset < LoomCompiler.preludeBase ? loc.offset : recorder.callSites.last
            } else {
                nil
            }
            let linked = modules?.symbol(name, module: scope.module) ?? name
            let fromPrelude = scope.module != 0 && file.components[linked] == nil
            if let comp = fromPrelude ? modules?.prelude[name] : file.components[linked] {
                if Codegen.opaqueScreens.contains(name), (fromPrelude || preludeComponents.contains(linked)), clearBackground {
                    throw error("\(name) paints .background over the whole view, so a document with meta background = \"clear\" hides what is under it. Use a bare ZStack or VStack with .fillWidth().fillHeight()", loc)
                }
                if let site = site { recorder.callSites.append(site) }
                let outerCall = recorder.enter(Codegen.displayName(linked), site: self.site(loc, module: scope.module))
                defer { recorder.call = outerCall }
                let out = try expand(comp, args: args, children: children, modifiers: modifiers, scope: scope, loc: loc, module: modules?.origins[linked] ?? 0)
                if let site = site {
                    recorder.callSites.removeLast()
                    for o in out where sourceMap?[o] == nil { sourceMap?[o] = site }
                }
                return out
            }
            if in3D || name == "Mesh" || name == "Light" || name == "Voxels" || name == "Terrain" || name == "Model" || name == "GlyphGrass" || name == "NavGrid" || name == "Particles3D", let out = try node3D(name, args, children, trailing, modifiers, scope, loc) {
                if let site = site { for o in out { sourceMap?[o] = site } }
                return out
            }
            guard var kind = NodeKind.named(name) else { throw error("unknown view \(name)", loc) }
            var args = args
            if kind == .list {
                kind = try listAxis(&args, loc)
            }
            if name == "LazyGrid" || name == "LazyVGrid" {
                if let first = args.indices.first(where: { args[$0].label == nil }), case .expr = args[first].value { args[first].label = "columns" }
                guard kind == .list, args.contains(where: { $0.label == "columns" || $0.label == "minCellWidth" }) else { throw error("\(name) needs columns: or minCellWidth:", loc) }
            }
            if kind == .scroll {
                kind = try scrollAxis(&args, loc)
            }
            var modifiers = modifiers
            if kind == .scene3D, let at = modifiers.firstIndex(where: { $0.name == "hoverPaused" }) {
                let m = modifiers.remove(at: at)
                guard m.args.count <= 1, m.args.first?.label == nil, !args.contains(where: { $0.label == "hoverPaused" }) else { throw error("Scene3D takes one .hoverPaused(bool)", m.loc) }
                if case let .expr(e)? = m.args.first?.value { args.append(Arg(label: "hoverPaused", value: .expr(e))) } else { args.append(Arg(label: "hoverPaused", value: .expr(.literal(.bool(true))))) }
            }
            if kind == .scene3D, let at = modifiers.firstIndex(where: { $0.name == "ascii" }) {
                let m = modifiers.remove(at: at)
                guard !modifiers.contains(where: { $0.name == "ascii" }), !args.contains(where: { $0.label == "ascii" }) else { throw error("Scene3D takes one .ascii(…)", m.loc) }
                args.append(Arg(label: "ascii", value: .expr(try ascii3D(m))))
            }
            var props: [Prop] = []
            var childIdx: [Int32] = []
            if name == "MetalView" { props.append(Prop(.shader, try shaderValue(args, fill: true, scope: scope, loc: loc))) }
            var plain = name == "MetalView" ? [] : args
            if name == "Pager" {
                props.append(Prop(.pager, .constant(true)))
                plain = []
                for a in args {
                    guard a.label == "selection", case let .expr(e) = a.value else { throw error("Pager takes selection: $page (or a value with .onChange) and its pages as children", loc) }
                    if Codegen.isBinding(e, scope) {
                        props.append(Prop(.binding, try bindingSlot(e, loc, scope)))
                    } else {
                        props.append(Prop(.value, try propValue(e, scope)))
                    }
                }
            }
            if name == "Physics" {
                var fields: [(String, ExprAST)] = []
                var aligned = false
                for a in args {
                    guard case let .expr(e) = a.value, let label = a.label else { throw error("Physics takes labelled values (\(Codegen.physicsLabels.sorted().joined(separator: ", ")))", loc) }
                    if label == "alignment" { aligned = true; props.append(Prop(.align, try propValue(e, scope))); continue }
                    guard Codegen.physicsLabels.contains(label) else { throw error("unknown Physics argument \(label) (\(Codegen.physicsLabels.sorted().joined(separator: ", ")))", loc) }
                    if label == "fields" { try validateFields(e, loc) }
                    if label == "camera" { try validateCamera2D(e, loc) }
                    fields.append((label, e))
                }
                plain = []
                props.append(Prop(.physics, try propValue(.record(fields), scope)))
                if !aligned { props.append(Prop(.align, .constant("topLeading"))) }
            }
            if name == "Tilemap" || name == "Sprite" {
                props.append(contentsOf: try gameView(name, args, scope: scope, loc: loc))
                plain = []
            }
            if kind == .storyRing {
                props.append(Prop(.storyRing, try propValue(.record(try storyRingFields(args, loc)), scope)))
                plain = []
            }
            let metal3D = kind == .scene3D && Codegen.isScene3D(args)
            if metal3D {
                props.append(try scene3DProps(args, scope: scope, loc: loc))
                plain = []
            } else if kind == .particles || kind == .scene3D {
                var fields: [(String, ExprAST)] = []
                plain = []
                for a in args {
                    if case let .expr(e) = a.value, a.label != nil || kind == .scene3D {
                        fields.append((a.label ?? "perspective", e))
                    } else {
                        plain.append(a)
                    }
                }
                if !fields.isEmpty { props.append(Prop(kind == .particles ? .particles : .transform, try propValue(.record(fields), scope))) }
            } else if kind == .chart || kind == .chartPreview || kind == .chartLegend {
                var optionFields: [(String, ExprAST)] = []
                var explicitOptions: ExprAST? = nil
                plain = []
                for (i, a) in args.enumerated() {
                    if case let .action(stmts) = a.value {
                        guard let key = Codegen.argumentActionKey(a.label) else { throw error(Codegen.unknownActionArgument(a.label ?? ""), loc) }
                        props.append(Prop(key, .action(try action(stmts, actionScope(key, scope)))))
                        continue
                    }
                    guard case let .expr(e) = a.value else { continue }
                    switch a.label {
                    case "type":
                        props.append(Prop(.chartType, try propValue(e, scope)))
                    case "series":
                        props.append(Prop(.series, try propValue(e, scope)))
                    case "x":
                        props.append(Prop(.axisX, try propValue(e, scope)))
                    case "range":
                        if Codegen.isBinding(e, scope) {
                            props.append(Prop(.chartRange, try bindingSlot(e, loc, scope)))
                        } else {
                            props.append(Prop(.chartRange, try propValue(e, scope)))
                        }
                    case "visible":
                        if Codegen.isBinding(e, scope) {
                            props.append(Prop(.chartVisible, try bindingSlot(e, loc, scope)))
                        } else {
                            props.append(Prop(.chartVisible, try propValue(e, scope)))
                        }
                    case "options":
                        explicitOptions = e
                    case let label? where Codegen.chartOptionLabels.contains(label):
                        optionFields.append((label, e))
                    case nil where i == 0 && kind == .chartLegend:
                        props.append(Prop(.series, try propValue(e, scope)))
                    case nil where i == 0:
                        props.append(Prop(.chartType, try propValue(e, scope)))
                    default:
                        plain.append(a)
                    }
                }
                if let base = explicitOptions {
                    if optionFields.isEmpty {
                        props.append(Prop(.chartOptions, try propValue(base, scope)))
                    } else {
                        var merged: [(String, ExprAST)] = [("_base", base)]
                        merged.append(contentsOf: optionFields)
                        props.append(Prop(.chartOptions, try propValue(.record(merged), scope)))
                    }
                } else if !optionFields.isEmpty {
                    props.append(Prop(.chartOptions, try propValue(.record(optionFields), scope)))
                }
            }
            var buttonExclusive = false
            if kind == .button, let idx = plain.firstIndex(where: { $0.label == "exclusive" }) {
                guard case let .expr(e) = plain[idx].value, case let .bool(b)? = try constant(e, scope) else {
                    throw error("exclusive: must be a constant Bool", loc)
                }
                buttonExclusive = b
                plain.remove(at: idx)
            }
            for (i, a) in plain.enumerated() {
                try positional(kind: kind, index: i, arg: a, props: &props, children: &childIdx, scope: scope, loc: loc, exclusive: buttonExclusive)
            }
            if let t = trailing { props.append(Prop(.onTap, .action(try action(t, scope, exclusive: buttonExclusive)))) }
            if kind == .text, let c = children {
                props.append(Prop(.spans, try propValue(try spans(c), scope)))
            } else if let c = children {
                let was = in3D, hadPanels = panel3D
                in3D = metal3D
                panel3D = false
                defer { in3D = was; panel3D = hadPanels || panel3D }
                childIdx += try views(c, scope)
                if metal3D && panel3D { props.append(Prop(.panel3d, .constant(.bool(true)))) }
            }
            let split = modifiers.firstIndex { $0.views != nil } ?? modifiers.count
            lintFramePadding(modifiers[..<split])
            if kind == .button, plain.contains(where: { $0.label == nil }) {
                for m in Codegen.titledButtonStyle(modifiers[..<split], loc) { try modifier(m, props: &props, scope: scope) }
                lintTitledButtonInk(modifiers[..<split], loc: loc, scope: scope)
            }
            for m in modifiers[..<split] { try modifier(m, props: &props, scope: scope) }
            lintTextTransition(modifiers[..<split], kind: kind, view: name, titledButton: kind == .button && plain.contains(where: { $0.label == nil }), scope: scope)
            try checkTapPoint(kind, props, loc)
            try checkSecretField(kind, props, loc)
            try checkSecretText(kind, props, loc)
            try checkScrollInsets(kind, props, loc)
            var index = add(Node(kind: kind, props: dedupe(props), children: childIdx))
            recorder.symbols.nodeSites[index] = self.site(loc, module: scope.module)
            if let site = site { sourceMap?[index] = site }
            if lintsUnscrolledLists, kind == .list {
                let importedFile = scope.module == 0 ? nil : modules?.sources[scope.module]
                if loc.offset < LoomCompiler.preludeBase || importedFile != nil {
                    var warning = error("This List doesn't scroll by itself, so rows past the visible area are cut off. Put it in a scroll view with a height: ScrollView { List { … } }.grow() (loom docs lists).", loc)
                    warning.file = importedFile
                    unscrolledLists[index] = warning
                }
            }
            if split < modifiers.count { index = try masked(index, Array(modifiers[split...]), scope: scope) }
            return [index]
        }
    }

    func spans(_ children: [ViewAST]) throws -> ExprAST {
        var items: [ExprAST] = []
        for child in children {
            guard case let .call(name, args, kids, trailing, modifiers, loc) = child, name == "Span", kids == nil, trailing == nil else {
                throw error("Text { … } takes only Span(\"…\") children", nil)
            }
            guard let first = args.first, case let .expr(text) = first.value, args.count == 1 else { throw error("Span takes one text argument", loc) }
            var fields: [(String, ExprAST)] = [("text", text)]
            for raw in modifiers {
                let m = try Codegen.colorModifier(raw) ?? raw
                var values: [(String?, ExprAST)] = []
                for a in m.args {
                    guard case let .expr(e) = a.value else { throw error("Span modifiers take values", m.loc) }
                    values.append((a.label, e))
                }
                let value = values.first?.1
                switch m.name {
                case "bold": fields.append(("weight", .literal(.string("bold"))))
                case "italic": fields.append(("italic", value ?? .literal(.bool(true))))
                case "monospaced", "mono": fields.append(("mono", value ?? .literal(.bool(true))))
                case "rounded": fields.append(("rounded", value ?? .literal(.bool(true))))
                case "code":
                    fields.append(("code", .literal(.bool(true))))
                    fields.append(("mono", .literal(.bool(true))))
                    fields.append(("background", .literal(.string(LoomRichMarkdown.codeFill.string))))
                case "fontWeight", "weight":
                    guard let v = value else { throw error(".\(m.name) needs a weight", m.loc) }
                    fields.append(("weight", v))
                case "fontSize", "size":
                    guard let v = value else { throw error(".\(m.name) needs a size", m.loc) }
                    fields.append(("size", v))
                case "font":
                    for (label, v) in values {
                        switch label {
                        case "size": fields.append(("size", v))
                        case "weight": fields.append(("weight", v))
                        default: throw error("Span .font takes size: and weight:", m.loc)
                        }
                    }
                case "color", "foreground":
                    guard let v = value else { throw error(".\(m.name) needs a colour", m.loc) }
                    fields.append(("color", v))
                case "background", "fill":
                    guard let v = value else { throw error(".\(m.name) needs a colour", m.loc) }
                    fields.append(("background", v))
                    if let pad = values.first(where: { $0.0 == "padding" })?.1 { fields.append(("backgroundPadding", pad)) }
                case "badge":
                    guard let v = value else { throw error(".badge needs a colour", m.loc) }
                    fields.append(("background", v))
                    fields.append(("badge", .literal(.bool(true))))
                case "strikethrough": fields.append(("strike", value ?? .literal(.bool(true))))
                case "underline": fields.append(("underline", value ?? .literal(.bool(true))))
                case "spoiler": fields.append(("spoiler", value ?? .literal(.bool(true))))
                case "emoji":
                    guard let v = value else { throw error(".emoji needs a custom emoji id", m.loc) }
                    fields.append(("emoji", v))
                case "image":
                    guard let v = value else { throw error(".image needs an image name", m.loc) }
                    fields.append(("image", v))
                case "link":
                    guard let v = value else { throw error(".link needs a target", m.loc) }
                    fields.append(("link", v))
                default: throw error("Span has no modifier .\(m.name)", m.loc)
                }
            }
            var seen = Set<String>()
            items.append(.record(fields.reversed().filter { seen.insert($0.0).inserted }.reversed()))
        }
        guard items.count <= LoomSpans.maxSpans else { throw error("a Text with more than \(LoomSpans.maxSpans) spans", nil) }
        return .list(items)
    }

    func dedupe(_ props: [Prop]) -> [Prop] {
        guard props.count > 1 else { return props }
        var seen = SIMD4<UInt64>.zero
        func insert(_ key: PropKey) -> Bool {
            let index = Int(key.rawValue)
            let word = index / 64
            let bit = UInt64(1) << (index % 64)
            if seen[word] & bit != 0 { return false }
            seen[word] |= bit
            return true
        }
        for i in props.indices.reversed() where !insert(props[i].key) {
            var result: [Prop] = []
            result.reserveCapacity(props.count - 1)
            result.append(contentsOf: props[(i + 1)...].reversed())
            for prop in props[..<i].reversed() where insert(prop.key) {
                result.append(prop)
            }
            result.reverse()
            return result
        }
        return props
    }

    mutating func expand(_ comp: ComponentAST, args: [Arg], children: [ViewAST]?, modifiers: [Modifier], scope: Scope, loc: Location, module: Int) throws -> [Int32] {
        guard expansionDepth < 32 else { throw error("component \(comp.name) expands too deeply", loc) }
        expansionDepth += 1
        defer { expansionDepth -= 1 }
        let inner = Scope(parent: nil, module: module, inComponent: true)
        inner.localCount = scope.localCount
        var positionalIndex = 0
        let positional = args.filter { $0.label == nil }
        var labels = Set<String>()
        for label in args.compactMap(\.label) {
            guard comp.params.contains(where: { $0.0 == label }) else { throw error("unknown parameter \(label) for \(comp.name)", loc) }
            guard labels.insert(label).inserted else { throw error("duplicate argument \(label)", loc) }
        }
        for (pname, def) in comp.params {
            var value: ExprAST? = nil
            if let a = args.first(where: { $0.label == pname }) {
                guard case let .expr(e) = a.value else { throw error("parameter \(pname) needs a value", loc) }
                value = e
            } else {
                if positionalIndex < positional.count, case let .expr(e) = positional[positionalIndex].value {
                    value = e
                    positionalIndex += 1
                }
            }
            if let v = value {
                if let type = comp.paramTypes[pname] { try requireType(v, type, scope: scope, loc: loc) }
                inner.params[pname] = (v, scope)
            } else if let d = def {
                let defaults = Scope(parent: nil, module: module)
                defaults.params = inner.params
                defaults.localTypes = inner.localTypes
                if let type = comp.paramTypes[pname] { try requireType(d, type, scope: defaults, loc: loc) }
                inner.params[pname] = (d, defaults)
            } else {
                throw error("missing argument \(pname) for \(comp.name)", loc)
            }
            inner.localTypes[pname] = comp.paramTypes[pname] ?? (checksTypes ? value.map { typeOf($0, scope) } : nil)
        }
        if module == 0 { inner.caller = scope }
        guard positionalIndex == positional.count else { throw error("too many arguments for \(comp.name)", loc) }
        if let children { inner.componentSlots = try ComponentSlots(children, scope: scope, loc: loc) }
        var out = try views(comp.body, inner)
        if let slots = inner.componentSlots, let name = slots.unused.sorted().first {
            throw error("unknown slot \(name) for \(comp.name)", loc)
        }
        if !modifiers.isEmpty {
            if out.count != 1 {
                out = [add(Node(kind: .vstack, children: out))]
            }
            let split = modifiers.firstIndex { $0.views != nil } ?? modifiers.count
            let targetLocals = modifierTargetLocals(out[0], callerLocals: scope.localCount)
            let target = modifierTarget(out[0])
            var node = nodes[Int(target)]
            lintFramePadding(modifiers[..<split])
            var added: [(String, ArraySlice<Prop>)] = []
            let modifierScope = targetLocals > scope.localCount ? Scope(parent: scope) : scope
            if modifierScope !== scope { modifierScope.localCount = targetLocals }
            for m in modifiers[..<split] {
                let before = node.props.count
                try modifier(m, props: &node.props, scope: modifierScope)
                if node.kind.isTransparent { added.append((m.name, node.props[before...])) }
            }
            if !added.isEmpty { lintTransparentModifiers(added, all: node.props, component: comp.name, kind: node.kind, scope: scope, loc: loc) }
            try checkTapPoint(node.kind, node.props, loc)
            try checkSecretField(node.kind, node.props, loc)
            try checkSecretText(node.kind, node.props, loc)
            try checkScrollInsets(node.kind, node.props, loc)
            node.props = dedupe(node.props)
            nodes[Int(target)] = node
            if split < modifiers.count { out = [try masked(out[0], Array(modifiers[split...]), scope: scope)] }
        }
        return out
    }

    mutating func masked(_ index: Int32, _ modifiers: [Modifier], scope: Scope) throws -> Int32 {
        guard let first = modifiers.first, let views = first.views else { return index }
        let content = try self.views(views, scope)
        let mask = add(Node(kind: .zstack, props: [Prop(.maskContent, .constant(true))], children: content))
        let rest = modifiers.dropFirst()
        let split = rest.firstIndex { $0.views != nil } ?? rest.endIndex
        var props: [Prop] = [Prop(.mask, .constant("content"))]
        for m in rest[..<split] { try modifier(m, props: &props, scope: scope) }
        let wrapper = add(Node(kind: .zstack, props: dedupe(props), children: [index, mask]))
        return split < rest.endIndex ? try masked(wrapper, Array(rest[split...]), scope: scope) : wrapper
    }

    func listAxis(_ args: inout [Arg], _ loc: Location) throws -> NodeKind {
        var kind = NodeKind.list
        var kept: [Arg] = []
        for a in args {
            guard a.label == nil || a.label == "axis", case let .expr(e) = a.value else { kept.append(a); continue }
            let axis: String
            switch e {
            case let .enumCase(v): axis = v
            case let .literal(.string(v)) where a.label == "axis": axis = v
            default:
                if a.label == "axis" { throw error("List axis must be .horizontal or .vertical", loc) }
                kept.append(a)
                continue
            }
            switch axis {
            case "horizontal": kind = .hlist
            case "vertical": kind = .list
            default: throw error("List axis must be .horizontal or .vertical", loc)
            }
        }
        args = kept
        return kind
    }

    func scrollAxis(_ args: inout [Arg], _ loc: Location) throws -> NodeKind {
        var kind = NodeKind.scroll
        var kept: [Arg] = []
        for a in args {
            guard a.label == nil || a.label == "axis", case let .expr(e) = a.value else { kept.append(a); continue }
            let axis: String
            switch e {
            case let .enumCase(v): axis = v
            case let .literal(.string(v)) where a.label == "axis": axis = v
            default:
                if a.label == "axis" { throw error("ScrollView axis must be .horizontal or .vertical", loc) }
                kept.append(a)
                continue
            }
            switch axis {
            case "horizontal": kind = .hscroll
            case "vertical": kind = .scroll
            default: throw error("ScrollView axis must be .horizontal or .vertical", loc)
            }
        }
        if kind == .scroll, kept.contains(where: { $0.label == "reveal" }) { throw error("reveal: needs ScrollView(.horizontal)", loc) }
        args = kept
        return kind
    }

    mutating func positional(kind: NodeKind, index: Int, arg: Arg, props: inout [Prop], children: inout [Int32], scope: Scope, loc: Location, exclusive: Bool = false) throws {
        if case let .action(stmts) = arg.value {
            guard let key = Codegen.argumentActionKey(arg.label) else { throw error(Codegen.unknownActionArgument(arg.label ?? ""), loc) }
            try actionProp(key, stmts, scope: scope, exclusive: exclusive, props: &props)
            return
        }
        guard case let .expr(e) = arg.value else { return }
        if let label = arg.label {
            switch (kind, label) {
            case (.textField, "text"), (.searchField, "text"), (.tokenField, "text"), (.slider, "value"), (.toggle, "isOn"), (.codeField, "code"), (_, "binding"):
                props.append(Prop(.binding, try bindingSlot(e, loc, scope, advice: Codegen.bindingAdvice(kind, label))))
                return
            case (.vstack, "alignment"), (.hstack, "alignment"), (.zstack, "alignment"):
                props.append(Prop(.align, try propValue(e, scope)))
                return
            case (.hscroll, "reveal"):
                props.append(Prop(.text, try propValue(e, scope)))
                return
            case (.scroll, "offset"), (.hscroll, "offset"):
                props.append(Prop(.scrollBinding, try slotTarget(e, "offset: takes a state binding: ScrollView(offset: $y)", loc, scope)))
                return
            case (.hscroll, "wheel"):
                guard case .literal(.string("horizontal")) = e else { throw error("wheel: must be \"horizontal\"", loc) }
                props.append(Prop(.stripWheel, .constant(true)))
                return
            case (.fireTimer, "deadline"):
                props.append(Prop(.value, try propValue(e, scope)))
                return
            case (.fireTimer, "timeout"):
                props.append(Prop(.maxValue, try propValue(e, scope)))
                return
            case (.fireTimer, "colors"):
                props.append(Prop(.steps, try propValue(e, scope)))
                return
            case (.fireTimer, "disc"):
                props.append(Prop(.inset, try propValue(e, scope)))
                return
            case (.colorPicker, "color"):
                props.append(Prop(.markers, try propValue(e, scope)))
                return
            case (.timePicker, "time"):
                props.append(Prop(.markers, try propValue(e, scope)))
                return
            case (.fireTimer, "paused"):
                props.append(Prop(.hold, try propValue(e, scope)))
                return
            case (.fireTimer, "sparksWhilePaused"):
                props.append(Prop(.markers, try propValue(e, scope)))
                return
            case (.codeField, "count"):
                props.append(Prop(.columns, try propValue(e, scope)))
                return
            case (.tokenField, "tokens"):
                props.append(Prop(.steps, try propValue(e, scope)))
                return
            case (.tokenField, "failed"):
                props.append(Prop(.markers, try propValue(e, scope)))
                return
            case (.waveform, "from"):
                props.append(Prop(.minValue, try propValue(e, scope)))
                return
            case (.waveform, "to"):
                props.append(Prop(.maxValue, try propValue(e, scope)))
                return
            case (.waveform, "outside"):
                props.append(Prop(.offTint, try propValue(e, scope)))
                return
            case (.waveform, "played"):
                props.append(Prop(.tint, try propValue(e, scope)))
                return
            default:
                guard let key = PropKey.named(label) else { throw error("unknown argument \(label)", loc) }
                let value = try propValue(e, scope)
                lintTheme(key, value, e, scope: scope, loc: loc)
                props.append(Prop(key, value))
                return
            }
        }
        if case .binding = e {
            props.append(Prop(.binding, try bindingSlot(e, loc)))
            return
        }
        switch kind {
        case .text: props.append(Prop(.text, try propValue(e, scope)))
        case .image, .media, .particles: props.append(Prop(.image, try propValue(e, scope)))
        case .textField, .searchField, .tokenField: props.append(Prop(.placeholder, try propValue(e, scope)))
        case .progress, .slider, .stepSlider: props.append(Prop(.value, try propValue(e, scope)))
        case .grid: props.append(Prop(.columns, try propValue(e, scope)))
        case .radialProgress: props.append(Prop(.text, try propValue(e, scope)))
        case .infiniteProgress: props.append(Prop(.progress, try propValue(e, scope)))
        case .voiceBlob: props.append(Prop(.value, try propValue(e, scope)))
        case .waveform: props.append(Prop(.peaks, try propValue(e, scope)))
        case .pieChart: props.append(Prop(.steps, try propValue(e, scope)))
        case .rect: props.append(Prop(.pathData, try propValue(e, scope)))
        case .svg: props.append(Prop(.svg, .constant(.int(try svg(e, scope, loc)))))
        case .vstack, .hstack, .zstack, .list, .hlist, .wrap: props.append(Prop(.spacing, try propValue(e, scope)))
        case .button, .toggle:
            var labelProps = [Prop(.text, try propValue(e, scope))]
            if kind == .button { labelProps.append(Prop(.lineLimit, .constant(.int(1)))) }
            let label = add(Node(kind: .text, props: labelProps))
            children.append(label)
        default:
            throw error("\(kind) takes no positional arguments", loc)
        }
    }

    mutating func svg(_ e: ExprAST, _ scope: Scope, _ loc: Location) throws -> Int {
        guard case let .string(text)? = try constant(e, scope) else { throw error("Svg needs a constant: a file name or inline \"\"\"<svg …>\"\"\"", loc) }
        let source: String
        if text.drop(while: { $0.isWhitespace }).hasPrefix("<") {
            source = text
        } else {
            guard trust == .app else { throw error("Svg requires inline data at \(trust.name) trust", loc) }
            guard LoomSVG.isSafeResourceName(text) else { throw error("Svg file name \(text) must be relative, without ..", loc) }
            guard let loaded = resources?(text) ?? LoomSVG.bundleResource(text) else { throw error("Svg file \(text) not found", loc) }
            source = loaded
        }
        let compiled: (vector: LoomVector, warnings: [String])
        do {
            compiled = try LoomSVG.compile(source, limits: VectorLimits.of(trust))
        } catch let e as SVGError {
            throw error("\(e)", loc)
        }
        for w in compiled.warnings { warnings.append(error("svg: \(w)", loc)) }
        if let i = vectorIndex[compiled.vector.digest], vectors[i] == compiled.vector { return i }
        guard vectors.count < 4096 else { throw error("more than 4096 Svg drawings in one document", loc) }
        vectors.append(compiled.vector)
        vectorIndex[compiled.vector.digest] = vectors.count - 1
        return vectors.count - 1
    }

    static func isBinding(_ e: ExprAST, _ scope: Scope) -> Bool {
        if case .binding = e { return true }
        if case let .ident(name, _) = e, let (ast, s) = scope.lookupParam(name) { return isBinding(ast, s) }
        return false
    }

    mutating func bindingSlot(_ e: ExprAST, _ loc: Location, _ scope: Scope? = nil, advice: String? = nil) throws -> PropValue {
        if case let .ident(name, _) = e, let (ast, s) = scope?.lookupParam(name) {
            return try bindingSlot(ast, loc, s, advice: advice)
        }
        let rule = advice ?? Codegen.bindingAdvice(nil, "binding")
        guard case let .binding(name, l) = e else { throw error("expected a $binding: " + rule, Codegen.location(of: e) ?? loc) }
        guard let s = slots[name] else { throw error("unknown state \(name): " + rule, l) }
        return .binding(s)
    }

    static func bindingAdvice(_ kind: NodeKind?, _ label: String) -> String {
        let rule = "\(label): takes $slot, a whole state slot, or a component parameter that was given one; a field or a list item cannot be bound"
        switch kind {
        case .toggle?: return rule + "; pass the value and change it in an action: Toggle(value: item.on).onTap { … }"
        case .slider?: return rule + "; pass the value and change it in an action: Slider(item.level).onChange { … newValue … }"
        case .textField?, .searchField?, .tokenField?, .codeField?: return rule + "; keep the text in a slot of its own and copy it into the item in .onChange { … newValue … }"
        case .segments?: return rule + "; pass the value and change it in an action: Segments(titles: …, selected: item.mode).onChange { … newValue … }"
        default: return rule + "; pass the value as a plain argument and change it in .onChange { … newValue … }"
        }
    }

    static func location(of e: ExprAST) -> Location? {
        switch e {
        case let .ident(_, l), let .binding(_, l), let .call(_, _, l), let .lambda(_, _, l): return l
        case let .awaitCall(_, _, _, l): return l
        case let .field(base, _, l): return location(of: base) ?? l
        case let .index(base, _): return location(of: base)
        case let .unary(_, inner): return location(of: inner)
        case let .binary(_, lhs, rhs): return location(of: lhs) ?? location(of: rhs)
        case let .ternary(c, a, b): return location(of: c) ?? location(of: a) ?? location(of: b)
        case let .interpolation(parts), let .list(parts): return parts.lazy.compactMap { location(of: $0) }.first
        case let .record(fields): return fields.lazy.compactMap { location(of: $0.1) }.first
        case .literal, .enumCase: return nil
        }
    }

    mutating func slotTarget(_ e: ExprAST, _ message: String, _ loc: Location, _ scope: Scope) throws -> PropValue {
        guard Codegen.isBinding(e, scope), case let .binding(slot) = try bindingSlot(e, loc, scope) else { throw error(message, loc) }
        return .constant(.int(Int(slot)))
    }

    static let physicsLabels: Set<String> = ["gravity", "bounds", "scale", "paused", "pauseAnimations", "substeps", "hz", "seed", "maxBodies", "inertia", "fields", "eventPairs", "camera", "world", "timeScale", "tickHz", "layers", "continuous"]
    static let deformableLabels: Set<String> = ["pressure", "compressibility", "stiffness", "particles", "tear", "pinned", "material", "category", "mask", "breakImpulse", "drag"]
    static let bodyTypes: Set<String> = ["dynamic", "static", "kinematic", "sensor", "breakable", "soft", "rope", "chain", "cloth", "fluid", "particles", "platformer", "custom"]
    static let physicsMaterials: Set<String> = ["rubber", "ice", "wood", "metal", "jelly"]
    static let bodyLabels = Set(["type", "shape", "density", "friction", "restitution", "bullet", "sensor", "fixedRotation", "linearDamping", "angularDamping", "gravityScale", "velocity", "spin", "drag", "radius", "events", "rolling", "collide", "oneWay", "minArea", "layer", "collidesWith"])
        .union(platformerLabels)
        .union(deformableLabels)
    static let platformerLabels: Set<String> = ["speed", "acceleration", "airControl", "jumpHeight", "coyote", "buffer", "slope", "airJumps", "keys", "snap", "fallGravity", "lowJumpGravity", "maxFall"]
    static let letterLabels: Set<String> = ["hertz", "damping", "catchAfter", "gravityScale", "density", "friction", "restitution", "linearDamping", "angularDamping", "collide"]
    static let jointLabels: Set<String> = ["to", "kind", "at", "anchor", "length", "min", "max", "hertz", "damping", "lower", "upper", "motor", "torque", "axis", "collide", "links", "width", "color", "force", "ratio", "pulleyAnchor", "breakImpulse"]
    static let jointKinds: Set<String> = ["spring", "distance", "revolute", "weld", "rope", "prismatic", "wheel", "motor", "mouse", "pulley", "gear"]
    static let chartOptionLabels: Set<String> = ["dualAxis", "xFormat", "currency", "rate", "zoomable", "zoomed", "zoomToPie", "header", "title", "style", "animated", "loading", "skeletonSeries", "error", "strings", "minRange", "paged"]

    static let paddingLabels: [String: PropKey] = ["h": .paddingH, "horizontal": .paddingH, "v": .paddingV, "vertical": .paddingV, "top": .paddingTop, "bottom": .paddingBottom, "leading": .paddingLeading, "trailing": .paddingTrailing, "left": .paddingLeading, "right": .paddingTrailing, "all": .padding]

    static let marginLabels: [String: PropKey] = ["h": .marginH, "horizontal": .marginH, "v": .marginV, "vertical": .marginV, "top": .marginTop, "bottom": .marginBottom, "leading": .marginLeading, "trailing": .marginTrailing, "left": .marginLeading, "right": .marginTrailing, "all": .margin]
    static let cornerLabels: Set<String> = ["topLeading", "topTrailing", "bottomLeading", "bottomTrailing", "all", "curve", "clamp"]
    static let sideLabels: [String: String] = ["top": "top", "bottom": "bottom", "leading": "leading", "trailing": "trailing", "left": "leading", "right": "trailing"]

    static func effectKey(_ name: String) -> PropKey? {
        switch name {
        case "gradient": return .gradient
        case "shadow": return .shadowStyle
        case "rotation3D": return .rotation3D
        case "mask": return .mask
        case "particles": return .particles
        case "replicate": return .replicate
        case "transform": return .transform
        case "anchor": return .anchor
        case "backdrop": return .backdrop
        case "stroke": return .stroke
        case "scrub": return .scrub
        case "roll": return .roll
        case "cube": return .cube
        default: return nil
        }
    }

    static let colorModifiers: Set<String> = ["color", "foreground", "background", "fill", "tint", "pressColor", "hoverColor", "hoverTint", "pressTint", "borderColor", "border"]
    static let colorLabels: Set<String> = ["opacity", "alpha", "light", "dark"]

    static func colorModifier(_ m: Modifier) throws -> Modifier? {
        guard colorModifiers.contains(m.name), m.args.contains(where: { colorLabels.contains($0.label ?? "") }) else { return nil }
        var color: ExprAST? = nil
        var light: ExprAST? = nil, dark: ExprAST? = nil, opacity: ExprAST? = nil
        var rest: [Arg] = []
        for (i, a) in m.args.enumerated() {
            guard case let .expr(e) = a.value else { rest.append(a); continue }
            switch a.label {
            case "light": light = e
            case "dark": dark = e
            case "opacity", "alpha": opacity = e
            case "color": color = e
            case nil where i == 0: color = e
            default: rest.append(a)
            }
        }
        var args: [ExprAST] = []
        if let c = color { args.append(c) }
        if let l = light { args.append(l) }
        if let d = dark { args.append(d) }
        guard !args.isEmpty, args.count <= 2, !(color != nil && light != nil) else { throw CompileError(message: ".\(m.name)(…) takes a colour, or light: and dark:, then opacity:", line: m.loc.line, column: m.loc.column) }
        if let o = opacity { args.append(o) }
        let call = ExprAST.call("color", args, m.loc)
        var out = m
        out.args = [Arg(label: m.name == "border" ? "color" : nil, value: .expr(call))] + rest
        return out
    }

    static let opaqueScreens: Set<String> = ["Screen", "FillScreen"]

    var clearBackground: Bool {
        file.meta.contains { m in
            guard m.key == "background", case let .literal(.string(v)) = m.value else { return false }
            return v == "clear"
        }
    }

    static func titledButtonStyle(_ modifiers: ArraySlice<Modifier>, _ loc: Location) -> [Modifier] {
        func m(_ name: String, _ args: [(String?, ExprAST)]) -> Modifier {
            Modifier(name: name, args: args.map { Arg(label: $0.0, value: .expr($0.1)) }, loc: loc)
        }
        var out = [
            m("font", [("size", .literal(.int(13))), ("weight", .literal(.string("medium")))]),
            m("color", [(nil, .enumCase("accentText"))]),
            m("padding", [("h", .literal(.int(12))), ("v", .literal(.int(6)))]),
            m("background", [(nil, .enumCase("accent"))]),
            m("cornerRadius", [(nil, .literal(.int(8)))]),
            m("pressScale", [(nil, .literal(.double(0.97)))]),
            m("cursor", [(nil, .literal(.string("pointingHand")))]),
        ]
        if let disabled = modifiers.last(where: { $0.name == "disabled" }) {
            let on: ExprAST
            if case let .expr(e)? = disabled.args.first?.value { on = e } else { on = .literal(.bool(true)) }
            out.append(m("opacity", [(nil, .ternary(on, .literal(.double(0.5)), .literal(.int(1))))]))
        }
        return out
    }

    static let horizontalPadding: Set<String> = ["leading", "trailing", "left", "right", "h", "horizontal", "all"]
    static let verticalPadding: Set<String> = ["top", "bottom", "v", "vertical", "all"]

    mutating func lintFramePadding(_ modifiers: ArraySlice<Modifier>) {
        var fixedWidth = false, fixedHeight = false
        for m in modifiers {
            if m.name == "frame" {
                for (i, a) in m.args.enumerated() {
                    if a.label == "width" || (a.label == nil && i == 0) { fixedWidth = true }
                    if a.label == "height" { fixedHeight = true }
                }
            } else if m.name == "padding", fixedWidth || fixedHeight, m.loc.offset < LoomCompiler.preludeBase {
                let hits = m.args.contains { a in
                    guard let label = a.label else { return true }
                    return (fixedWidth && Codegen.horizontalPadding.contains(label)) || (fixedHeight && Codegen.verticalPadding.contains(label))
                }
                guard hits, lintedPadding.insert(m.loc.offset).inserted else { continue }
                warnings.append(error("padding after a fixed .frame(...) is inside the frame: the view keeps the frame's size and its content shrinks. For space outside the view use .margin(...), or put the padding before the frame", m.loc))
                return
            }
        }
    }

    static let keptOnTransparent: Set<PropKey> = [.foreground, .font, .fontSize, .fontWeight, .fontDesign, .monospaced, .hidden, .aboveNatives, .belowNatives]

    static func exitOnly(_ p: Prop) -> Bool {
        guard case let .constant(.string(t)) = p.value else { return false }
        return t.hasPrefix("|")
    }

    static func mayExit(_ p: Prop) -> Bool {
        guard case let .constant(.string(t)) = p.value else { return true }
        return t.contains("|")
    }

    mutating func lintTransparentModifiers(_ added: [(String, ArraySlice<Prop>)], all: [Prop], component: String, kind: NodeKind, scope: Scope, loc: Location) {
        let exits = all.contains { $0.key == .transition && Codegen.mayExit($0) }
        func kept(_ p: Prop) -> Bool {
            if Codegen.keptOnTransparent.contains(p.key) { return true }
            if p.key == .transition { return Codegen.exitOnly(p) }
            if p.key == .animation { return exits }
            return false
        }
        let names = added.filter { !$0.1.allSatisfy(kept) }.map(\.0)
        guard !names.isEmpty else { return }
        let file: String?
        if loc.offset < LoomCompiler.preludeBase {
            file = nil
        } else if scope.module != 0, let path = modules?.sources[scope.module] {
            file = path
        } else {
            return
        }
        guard lintedTransparent.insert("\(scope.module):\(loc.offset)").inserted else { return }
        let root = kind == .forEach ? "a for loop" : "an if"
        let list = names.map { "." + $0 }.joined(separator: ", ")
        let note = names.contains("transition") ? " (.transition keeps only its exit side)" : ""
        var warning = error("\(list) on \(component) \(names.count == 1 ? "is" : "are") dropped\(note): its body is \(root), which has no layer or frame, so the renderer ignores them. Give \(component) a ZStack root or move the modifiers into its branches", loc)
        warning.file = file
        warnings.append(warning)
    }

    mutating func modifier(_ m: Modifier, props: inout [Prop], scope: Scope) throws {
        if m.name == "onMove" { throw error(".onMove applies to a for loop", m.loc) }
        if m.name == "geometry" {
            guard m.args.count == 1, m.args[0].label == nil, case let .expr(e) = m.args[0].value else { throw error(".geometry takes one state binding: .geometry($size)", m.loc) }
            props.append(Prop(.geometryBinding, try slotTarget(e, ".geometry takes one state binding: .geometry($size)", m.loc, scope)))
            return
        }
        if m.name == "game" { throw error("unknown modifier .game; use Tilemap(\"name\") or Sprite(\"sheet\")", m.loc) }
        if let rewritten = try Codegen.colorModifier(m) { return try modifier(rewritten, props: &props, scope: scope) }
        if m.name == "bold" { props.append(Prop(.fontWeight, .constant("bold"))); return }
        if m.name == "italic" { return }
        if m.name == "onSwipeDrag" {
            var args: [Arg] = [Arg(label: "drag", value: .expr(.literal(.bool(true))))]
            for a in m.args {
                switch a.value {
                case let .action(stmts):
                    let prelude: [StmtAST] = Codegen.swipeDragFields.map { .local($0, .field(.ident("action", m.loc), $0, m.loc), mutable: false, m.loc) }
                    args.append(Arg(label: nil, value: .action(prelude + stmts)))
                case .expr:
                    guard let label = a.label, Codegen.swipeDragLabels.contains(label) else { throw error("onSwipeDrag takes leading:, trailing:, edge: and an action block", m.loc) }
                    args.append(a)
                }
            }
            return try modifier(Modifier(name: "reveal", args: args, loc: m.loc), props: &props, scope: scope)
        }
        if m.name == "reveal" {
            var fields: [(String, ExprAST)] = []
            var revealExclusive = false
            var revealActions: [[StmtAST]] = []
            for a in m.args {
                switch a.value {
                case let .action(stmts):
                    revealActions.append(stmts)
                case let .expr(e):
                    if a.label == "exclusive" {
                        guard case let .bool(b)? = try constant(e, scope) else { throw error("exclusive: must be a constant Bool", m.loc) }
                        revealExclusive = b
                        continue
                    }
                    guard let label = a.label, Codegen.revealLabels.contains(label) else { throw error("reveal takes leading:, trailing:, trailingInset:, style:, surface:, surfaceRadius:, surfaceInset:, edge:, drag: and an action block", m.loc) }
                    fields.append((label, e))
                }
            }
            for stmts in revealActions {
                props.append(Prop(.onReveal, .action(try action(stmts, actionScope(.onReveal, scope), exclusive: revealExclusive))))
            }
            if !fields.isEmpty { props.append(Prop(.reveal, try propValue(.record(fields), scope))) }
            return
        }
        if m.name == "sound" {
            var fields: [(String, ExprAST)] = []
            for (i, a) in m.args.enumerated() {
                guard case let .expr(e) = a.value else { throw error("sound takes values, not actions", m.loc) }
                let label = a.label ?? (i == 0 ? "name" : "")
                guard Codegen.soundLabels.contains(label) else {
                    throw error("sound takes a name, then \(Codegen.soundLabels.subtracting(["name"]).sorted().map { $0 + ":" }.joined(separator: ", "))", m.loc)
                }
                guard !fields.contains(where: { $0.0 == label }) else { throw error("sound repeats \(label)", m.loc) }
                fields.append((label, e))
            }
            guard fields.contains(where: { $0.0 == "name" }) else { throw error(".sound(\"name\") needs a sound name", m.loc) }
            props.append(Prop(.sound, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "audio" {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value, let label = a.label, Codegen.audioLabels.contains(label) else {
                    throw error("audio takes \(Codegen.audioLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", m.loc)
                }
                guard !fields.contains(where: { $0.0 == label }) else { throw error("audio repeats \(label)", m.loc) }
                if label == "spatial", case let .enumCase(mode) = e {
                    guard Codegen.audioSpatialModes.contains(mode) else {
                        throw error("audio spatial: is one of \(Codegen.audioSpatialModes.sorted().map { "." + $0 }.joined(separator: ", "))", m.loc)
                    }
                    fields.append((label, .literal(.string(mode))))
                    continue
                }
                fields.append((label, e))
            }
            props.append(Prop(.audio, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "loadMore" {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value, let label = a.label, Codegen.loadMoreLabels.contains(label) else {
                    throw error("loadMore takes id:, threshold:, hasMore:, loading:, token: and enabled:; handle it in on loadMore(id)", m.loc)
                }
                fields.append((label, e))
            }
            props.append(Prop(.loadMore, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "body" {
            var fields: [(String, ExprAST)] = []
            for (i, a) in m.args.enumerated() {
                guard case let .expr(e) = a.value else { throw error("body takes values, not actions", m.loc) }
                let label = a.label ?? (i == 0 ? "type" : "")
                guard Codegen.bodyLabels.contains(label) else { throw error("unknown body argument \(label.isEmpty ? "#\(i + 1)" : label) (\(Codegen.bodyLabels.sorted().joined(separator: ", ")))", m.loc) }
                if ["type", "shape", "material"].contains(label), case let .enumCase(c) = e {
                    let allowed: Set<String> = label == "type" ? Codegen.bodyTypes : (label == "material" ? Codegen.physicsMaterials : ["box", "circle", "capsule", "rounded"])
                    guard allowed.contains(c) else { throw error("body \(label) is one of \(allowed.sorted().map { "." + $0 }.joined(separator: ", "))", m.loc) }
                }
                fields.append((label, e))
            }
            if !fields.contains(where: { $0.0 == "type" }) { fields.append(("type", .literal(.string("dynamic")))) }
            props.append(Prop(.body, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "letters" {
            var fields: [(String, ExprAST)] = [("type", .literal(.string("dynamic"))), ("letters", .literal(.bool(true)))]
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("letters takes values, not actions", m.loc) }
                guard let label = a.label, Codegen.letterLabels.contains(label) else { throw error("letters takes \(Codegen.letterLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", m.loc) }
                fields.append((label, e))
            }
            props.append(Prop(.body, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "joint" {
            var fields: [(String, ExprAST)] = []
            for (i, a) in m.args.enumerated() {
                guard case let .expr(e) = a.value else { throw error("joint takes values, not actions", m.loc) }
                let label = a.label ?? (i == 0 ? "to" : "")
                guard Codegen.jointLabels.contains(label) else { throw error("unknown joint argument \(label.isEmpty ? "#\(i + 1)" : label) (\(Codegen.jointLabels.sorted().joined(separator: ", ")))", m.loc) }
                if label == "kind", case let .enumCase(c) = e, !Codegen.jointKinds.contains(c) {
                    throw error("joint kind is one of \(Codegen.jointKinds.sorted().map { "." + $0 }.joined(separator: ", "))", m.loc)
                }
                fields.append((label, e))
            }
            if !fields.contains(where: { $0.0 == "kind" }) { fields.append(("kind", .literal(.string("spring")))) }
            var items: [ExprAST] = [.record(fields)]
            if let i = props.lastIndex(where: { $0.key == .joint }) {
                items = (jointSources[props[i].value] ?? []) + items
                props.remove(at: i)
            }
            guard items.count <= 16 else { throw error("at most 16 joints per element", m.loc) }
            let value = try propValue(.list(items), scope)
            jointSources[value] = items
            props.append(Prop(.joint, value))
            return
        }
        if m.name == "glassGroup" {
            guard m.args.count <= 1 else { throw error("glassGroup takes one value, spacing:", m.loc) }
            guard let a = m.args.first else { props.append(Prop(.glassGroup, .constant(0))); return }
            guard case let .expr(e) = a.value, a.label == nil || a.label == "spacing" else { throw error("glassGroup takes spacing:", m.loc) }
            props.append(Prop(.glassGroup, try propValue(e, scope)))
            return
        }
        if m.name == "glass" {
            var fields: [(String, ExprAST)] = [("material", .literal(.string("glass")))]
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("glass takes values, not actions", m.loc) }
                fields.append((a.label ?? "radius", e))
            }
            props.append(Prop(.backdrop, try propValue(.record(fields), scope)))
            return
        }
        if Codegen.shaderModifiers.contains(m.name) { props.append(Prop(.shader, try shaderValue(m.args, fill: false, via: m.name, scope: scope, loc: m.loc))); return }
        if let key = Codegen.effectKey(m.name), m.args.contains(where: { $0.label != nil }) {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("\(m.name) takes values, not actions", m.loc) }
                fields.append((a.label ?? "value", e))
            }
            props.append(Prop(key, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "cornerRadius" || m.name == "radius" || m.name == "corner", m.args.contains(where: { $0.label != nil }) {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("\(m.name) takes values, not actions", m.loc) }
                let label = a.label ?? "all"
                guard Codegen.cornerLabels.contains(label) else { throw error("unknown corner \(label) (topLeading, topTrailing, bottomLeading, bottomTrailing, curve, clamp)", m.loc) }
                fields.append((label, e))
            }
            props.append(Prop(.corners, try propValue(.record(fields), scope)))
            return
        }
        if m.name == "contentInsets" || m.name == "scrollerInsets" {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("\(m.name) takes values, not actions", m.loc) }
                guard let label = a.label, label == "top" || label == "bottom" else { throw error(".\(m.name) takes top: and bottom:", m.loc) }
                fields.append((label, e))
            }
            guard !fields.isEmpty else { throw error(".\(m.name) needs top: or bottom:", m.loc) }
            props.append(Prop(m.name == "contentInsets" ? .contentInsets : .scrollerInsets, try propValue(.record(fields), scope)))
            return
        }
        var m = m
        if m.name == "border", m.args.contains(where: { $0.label.flatMap { Codegen.sideLabels[$0] } != nil }) {
            var fields: [(String, ExprAST)] = []
            var rest: [Arg] = []
            for a in m.args {
                if let label = a.label, let side = Codegen.sideLabels[label] {
                    guard case let .expr(e) = a.value else { throw error("border takes values, not actions", m.loc) }
                    fields.append((side, e))
                } else {
                    rest.append(a)
                }
            }
            props.append(Prop(.borderSides, try propValue(.record(fields), scope)))
            if !rest.contains(where: { $0.label == "color" || $0.label == nil }) { props.append(Prop(.borderColor, .constant("separator"))) }
            m.args = rest
            if rest.isEmpty { return }
        }
        if m.name == "animation" || m.name == "keyframes" || m.name == "colorAnimation", m.args.contains(where: { $0.label != nil }) {
            var fields: [(String, ExprAST)] = []
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error("\(m.name) takes values, not actions", m.loc) }
                fields.append((a.label ?? "value", e))
            }
            props.append(Prop(m.name == "animation" ? .animation : (m.name == "keyframes" ? .keyframes : .colorAnimation), try propValue(.record(fields), scope)))
            return
        }
        if m.name == "counter", m.args.contains(where: { $0.label == nil || $0.label == "mode" }) {
            throw error("counter() has one behaviour; it takes count:, kerned: and reversed:", m.loc)
        }
        if m.name == "counter", !m.args.isEmpty {
            props.append(Prop(.counter, .constant(true)))
        }
        var actionExclusive = false
        if m.args.contains(where: { if case .action = $0.value { return true } else { return false } }),
           let idx = m.args.firstIndex(where: { $0.label == "exclusive" }) {
            guard case let .expr(e) = m.args[idx].value, case let .bool(b)? = try constant(e, scope) else {
                throw error("exclusive: must be a constant Bool", m.loc)
            }
            actionExclusive = b
            m.args.remove(at: idx)
        }
        for (i, a) in m.args.enumerated() {
            if case let .action(stmts) = a.value {
                guard let key = Codegen.modifierActionKey(m.name) else { throw error(Codegen.unknownActionModifier(m.name), m.loc) }
                try actionProp(key, stmts, scope: scope, exclusive: actionExclusive, props: &props)
                continue
            }
            guard case let .expr(e) = a.value else { continue }
            let key: PropKey?
            if let label = a.label {
                switch m.name {
                case "padding": key = Codegen.paddingLabels[label]
                case "margin": key = Codegen.marginLabels[label]
                case "lineHeight": key = label == "points" ? .lineHeightPoints : (label == "multiple" ? .lineHeight : nil)
                case "offset": key = label == "x" ? .offsetX : (label == "y" ? .offsetY : nil)
                case "scale": key = label == "x" ? .scaleX : (label == "y" ? .scaleY : nil)
                case "font": key = label == "size" ? .fontSize : (label == "weight" ? .fontWeight : PropKey.named(label))
                case "border": key = label == "width" ? .borderWidth : (label == "color" ? .borderColor : (label == "dash" ? .dash : nil))
                case "accessibility": key = ["label": .accessibilityLabel, "role": .accessibilityRole, "value": .accessibilityValue, "help": .accessibilityHelp, "selected": .accessibilitySelected, "unclippedFrame": .accessibilityUnclippedFrame][label]
                case "counter": key = ["mode": .counter, "count": .counterCount, "kerned": .counterKerned, "reversed": .counterReversed][label]
                default: key = PropKey.named(label)
                }
            } else if i == 0 {
                switch m.name {
                case "border": key = .borderColor
                case "frame": key = .width
                case "accessibility": key = .accessibilityLabel
                case "weight": key = .fontWeight
                default: key = PropKey.named(m.name)
                }
            } else if m.name == "border" {
                key = .borderWidth
            } else {
                key = nil
            }
            guard let k = key else { throw error("unknown modifier argument .\(m.name)(\(a.label ?? "_"):)", m.loc) }
            if k == .binding {
                props.append(Prop(.binding, try bindingSlot(e, m.loc, scope)))
            } else {
                let value = try propValue(e, scope)
                if k == .prefix || k == .suffix, case .constant(.string("")) = value { continue }
                lintTheme(k, value, e, scope: scope, loc: m.loc)
                props.append(Prop(k, value))
            }
        }
        if m.args.isEmpty {
            switch m.name {
            case "border": props.append(Prop(.borderWidth, .constant(1))); props.append(Prop(.borderColor, .constant("separator")))
            case "grow", "fill", "flexible":
                props.append(Prop(.grow, .constant(1)))
            case "fillWidth": props.append(Prop(.maxWidth, .constant("infinity")))
            case "fillHeight": props.append(Prop(.maxHeight, .constant("infinity")))
            case "shadow": props.append(Prop(.shadow, .constant(6)))
            case "animation": props.append(Prop(.animation, .constant(0.25)))
            case "colorAnimation": props.append(Prop(.colorAnimation, .constant(0.25)))
            default:
                guard let k = PropKey.named(m.name) else { throw error("unknown modifier .\(m.name)", m.loc) }
                props.append(Prop(k, .constant(true)))
            }
        }
    }

    static let soundLabels: Set<String> = ["name", "loop", "volume", "pitch", "pan", "playing", "trigger", "spatial", "range", "voices", "fade"]

    static let audioLabels: Set<String> = ["music", "musicVolume", "loopMusic", "crossfade", "volume", "effectsVolume", "paused", "listener", "range", "rolloff", "spatial", "voices"]

    static let audioSpatialModes: Set<String> = ["panning", "hrtf"]

    static let loadMoreLabels: Set<String> = ["id", "threshold", "hasMore", "loading", "token", "enabled"]

    static let revealLabels: Set<String> = ["leading", "trailing", "trailingInset", "style", "surface", "surfaceRadius", "surfaceInset", "edge", "drag"]
    static let swipeDragLabels: Set<String> = ["leading", "trailing", "edge"]
    static let swipeDragFields = ["phase", "progress", "velocity", "translation"]

    static func actionKey(_ name: String?) -> PropKey {
        switch name {
        case "onChange": return .onChange
        case "onMenu": return .onMenu
        case "onLink": return .onLink
        case "onDrag": return .onDrag
        case "onMove": return .onMove
        case "reveal", "onReveal", "onSwipeDrag": return .onReveal
        case "onLongPress": return .onLongPress
        case "onSwipe": return .onSwipe
        case "onHover": return .onHover
        case "onRemove": return .onRemove
        case "onFocus": return .onFocus
        case "onScrub": return .onScrub
        case "onPage": return .onPage
        case "onDrop": return .onDrop
        case "onDropHover": return .onDropHover
        case "onDoubleTap": return .onDoubleTap
        case "onMagnify": return .onMagnify
        case "onRotate": return .onRotate
        case "onPress": return .onPress
        case "onScroll": return .onScroll
        case "onLook": return .onLook
        case "onZoom": return .onZoom
        case "onZoomOut": return .onZoomOut
        case "accessibilityAction", "onAccessibilityAction": return .onAccessibilityAction
        case "onAccessibilityPress": return .onAccessibilityPress
        default: return .onTap
        }
    }

    static let actionModifierNames = ["onTap", "onChange", "onMenu", "onLongPress", "onDoubleTap", "onMagnify", "onRotate", "onPress", "onScroll", "onLook", "onHover", "onDrag", "onSwipe", "onSwipeDrag", "onFocus", "onLink", "onRemove", "onScrub", "onPage", "onDrop", "onDropHover", "onZoom", "onZoomOut", "reveal", "onReveal", "accessibilityAction", "onAccessibilityAction", "onAccessibilityPress"]

    static func modifierActionKey(_ name: String) -> PropKey? {
        guard actionModifierNames.contains(name) else { return nil }
        return actionKey(name)
    }

    static func argumentActionKey(_ label: String?) -> PropKey? {
        guard let label, label != "action" else { return .onTap }
        return modifierActionKey(label)
    }

    static func unknownActionArgument(_ label: String) -> String {
        unknownAction("action argument \(label)", label)
    }

    static let swiftUIActionHints: [String: String] = [
        "onScrollGeometryChange": "bind the offset with ScrollView(offset: $y) or the extents with .geometry($g); .onChange { … } on the ScrollView runs as it scrolls",
        "onScrollPhaseChange": "bind the offset with ScrollView(offset: $y) or the extents with .geometry($g); .onChange { … } on the ScrollView runs as it scrolls",
        "onAppear": "a document has no appear or disappear event; the host sets state or calls an `on` handler",
        "onDisappear": "a document has no appear or disappear event; the host sets state or calls an `on` handler",
        "task": "a document has no appear event; the host sets state or calls an `on` handler",
        "onSubmit": "a TextField runs its .onTap { … } on Return",
        "onCommit": "a TextField runs its .onTap { … } on Return",
        "onTapGesture": "use .onTap { … }",
        "onClick": "use .onTap { … }",
        "contextMenu": "use .onMenu { … }; the block runs on a right click or a long press",
        "onKeyPress": "keys reach a document through `on key(name, modifiers)`: arrows, escape, pageUp, pageDown, home, end, return, delete, space",
        "onReceive": "libraries publish values into state slots; an `on` handler runs when the host calls it",
        "onDelete": "use .reveal(trailing: […]) { … } on the row, or .onRemove { … }",
        "gesture": "use .onDrag { … }, .onLongPress { … } or .onSwipe { … }",
    ]

    static func unknownActionModifier(_ name: String) -> String {
        unknownAction("action modifier .\(name)", name)
    }

    static func unknownAction(_ what: String, _ name: String) -> String {
        if let hint = swiftUIActionHints[name] {
            return "unknown \(what): \(hint) (\(LoomDocs.unavailable(name) == nil ? "`loomc docs start`, What a document cannot see" : "`loomc docs \(name)`"))"
        }
        let lowered = name.lowercased()
        let limit = max(2, name.count / 3)
        var scored: [(name: String, distance: Int)] = []
        for candidate in actionModifierNames {
            let distance = editDistance(lowered, candidate.lowercased())
            if distance <= limit { scored.append((candidate, distance)) }
        }
        scored.sort { $0.distance != $1.distance ? $0.distance < $1.distance : $0.name < $1.name }
        let near: [String] = scored.prefix(3).map { "." + $0.name }
        let suggestion = near.isEmpty ? "" : " (did you mean \(near.joined(separator: ", "))?)"
        return "unknown \(what)\(suggestion); a block goes on .onTap, .onChange, .onMenu, .onLongPress, .onDoubleTap, .onMagnify, .onRotate, .onPress, .onScroll, .onLook, .onHover, .onDrag, .onSwipe, .onFocus, .onLink, .onRemove, .onDrop, .onDropHover, .onScrub, .onPage, .onZoom, .onZoomOut, .reveal or .accessibilityAction"
    }

    func actionScope(_ key: PropKey, _ scope: Scope) -> Scope {
        switch key {
        case .onChange: return changeScope(scope)
        case .onLink: return linkScope(scope)
        case .onDrag:
            let inner = Scope(parent: scope)
            for (i, name) in ["dx", "dy", "ended", "x", "y"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 5
            return inner
        case .onReveal, .onAccessibilityAction:
            let inner = Scope(parent: scope)
            inner.locals["action"] = scope.localCount
            inner.localCount = scope.localCount + 1
            return inner
        case .onSwipe:
            let inner = Scope(parent: scope)
            inner.locals["direction"] = scope.localCount
            inner.localCount = scope.localCount + 1
            return inner
        case .onHover:
            let inner = Scope(parent: scope)
            inner.locals["hovering"] = scope.localCount
            inner.localCount = scope.localCount + 1
            return inner
        case .onRemove:
            let inner = Scope(parent: scope)
            inner.locals["id"] = scope.localCount
            inner.localCount = scope.localCount + 1
            return inner
        case .onFocus:
            let inner = Scope(parent: scope)
            for (i, name) in ["focused", "responder", "animated"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 3
            return inner
        case .onDropHover, .onDrop:
            let inner = Scope(parent: scope)
            let names = key == .onDrop ? ["kinds", "files", "text", "pasteboard"] : ["hovering", "kinds", "files", "text"]
            for (i, name) in names.enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + Int32(names.count)
            return inner
        case .onDoubleTap:
            let inner = Scope(parent: scope)
            for (i, name) in ["x", "y"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 2
            return inner
        case .onPress:
            let inner = Scope(parent: scope)
            for (i, name) in ["pressed", "x", "y"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 3
            return inner
        case .onMagnify, .onRotate:
            let inner = Scope(parent: scope)
            for (i, name) in [key == .onMagnify ? "magnification" : "degrees", "ended", "x", "y", "cancelled"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 5
            return inner
        case .onScroll:
            let inner = Scope(parent: scope)
            for (i, name) in ["dx", "dy", "phase", "momentum", "x", "y", "t", "precise", "modifiers"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 9
            return inner
        case .onLook:
            let inner = Scope(parent: scope)
            for (i, name) in ["dx", "dy", "locked"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 3
            return inner
        case .onMove:
            let inner = Scope(parent: scope)
            for (i, name) in ["from", "to"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 2
            return inner
        case .onScrub:
            let inner = Scope(parent: scope)
            for (i, name) in ["phase", "value"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 2
            return inner
        case .onPage:
            let inner = Scope(parent: scope)
            for (i, name) in ["position", "animated"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 2
            return inner
        case .onZoom:
            let inner = Scope(parent: scope)
            for (i, name) in ["x", "index"].enumerated() { inner.locals[name] = scope.localCount + Int32(i) }
            inner.localCount = scope.localCount + 2
            return inner
        case .onZoomOut:
            return scope
        default: return scope
        }
    }

    func linkScope(_ scope: Scope) -> Scope {
        let inner = Scope(parent: scope)
        inner.locals["url"] = scope.localCount
        inner.localCount = scope.localCount + 1
        return inner
    }

    func changeScope(_ scope: Scope) -> Scope {
        let inner = Scope(parent: scope)
        inner.locals["newValue"] = scope.localCount
        inner.localCount = scope.localCount + 1
        return inner
    }

    mutating func propValue(_ e: ExprAST, _ scope: Scope) throws -> PropValue {
        let expressionCount = exprs.count
        var code: [Instr] = []
        if let value = try constant(e, scope, &code) { return .constant(value) }
        if !foldExceeded, exprs.count == expressionCount, code.count <= 4096 {
            return .expr(internExpr(code))
        }
        return .expr(try exprRef(e, scope))
    }

    mutating func exprRef(_ e: ExprAST, _ scope: Scope) throws -> Int32 {
        var code: [Instr] = []
        try emit(e, scope, &code)
        if code.count > 4096 && inlineEnabled {
            inlineEnabled = false
            defer { inlineEnabled = true }
            code = []
            try emit(e, scope, &code)
        }
        guard code.count <= 4096 else { throw error("expression too long", nil) }
        return internExpr(code)
    }

    private mutating func internExpr(_ code: [Instr]) -> Int32 {
        let ex = Expr(code: code)
        if let i = exprIndex[ex] { return i }
        exprs.append(ex)
        exprIndex[ex] = Int32(exprs.count - 1)
        return Int32(exprs.count - 1)
    }

    static func conversionHint(_ name: String) -> String {
        switch name {
        case "Double", "Int", "Float", "CGFloat", "Int64", "Number":
            return ". Numbers need no casts: / is real division (7 / 2 is 3.5) and whole results print without a fraction; use floor, round or fixed(x, 0) for whole numbers and parseInt or parseDouble for strings"
        case "String":
            return ". Use str(x) or \"\\(x)\""
        case "Bool":
            return ". Compare instead, for example x != 0"
        default:
            return ""
        }
    }

    static func foldBudgetMessage(_ subject: String) -> String {
        "\(subject): computing its value when compiling takes more than \(VM.stepLimit) evaluation steps, the compile-time limit. Build fewer or smaller records here; supply large data from the host (runtime.set) or, for tests and shots, from \"state\" in the screen's .mock.json"
    }

    mutating func constant(_ e: ExprAST, _ scope: Scope) throws -> Value? {
        var code: [Instr] = []
        return try constant(e, scope, &code)
    }

    private mutating func constant(_ e: ExprAST, _ scope: Scope, _ code: inout [Instr]) throws -> Value? {
        if case let .literal(value) = e {
            foldExceeded = false
            return value
        }
        try emit(e, scope, &code)
        foldExceeded = false
        for i in code {
            switch i {
            case .slot, .local, .host: return nil
            case let .call(fn, _) where fn.requiresEnvironment: return nil
            case let .apply(f, _): if !isFoldable(f) { return nil }
            case let .each(_, f, base): if !isFoldable(f) || lowestCapture(f) < Int(base) { return nil }
            default: continue
            }
        }
        var work = 0
        let value = VM.eval(Expr(code: code), slots: [], locals: [], env: nil, program: exprs, work: &work)
        if work > VM.stepLimit, value.isNull {
            foldExceeded = true
            return nil
        }
        return value
    }

    private func checkEnumComparison(_ a: ExprAST, _ b: ExprAST, scope: Scope) throws {
        let left = typeOf(a, scope).unwrapped
        let right = typeOf(b, scope).unwrapped
        if case .enumeration? = declaration(left), case .enumCase = b { try requireType(b, left, scope: scope, loc: nil) }
        if case .enumeration? = declaration(right), case .enumCase = a { try requireType(a, right, scope: scope, loc: nil) }
    }

    mutating func emit(_ e: ExprAST, _ scope: Scope, _ code: inout [Instr]) throws {
        switch e {
        case let .literal(v): code.append(.push(v))
        case let .enumCase(name): code.append(.push(.string(name)))
        case let .ident(name, l):
            if try emitPreludeConstant(name, loc: l, scope: scope, code: &code) {
                break
            } else if let local = scope.lookupLocal(name) {
                code.append(.local(local))
            } else if let (ast, s) = scope.lookupParam(name) {
                try emit(ast, s, &code)
            } else if scope.module == 0, let slot = slots[name] {
                code.append(.slot(slot))
            } else if try emitModuleConstant(name, scope: scope, code: &code) {
                break
            } else {
                throw error("unknown name \(name)", l)
            }
        case let .binding(name, l):
            guard scope.module == 0, let slot = slots[name] else { throw error("unknown state \(name)", l) }
            code.append(.slot(slot))
        case let .interpolation(parts):
            guard parts.count <= Self.literalChunk * 2 else { throw error("a string with more than \(Self.literalChunk * 2) interpolated parts; split it", nil) }
            for p in parts { try emit(p, scope, &code) }
            code.append(.concat(UInt16(clamping: parts.count)))
        case let .list(items):
            guard items.count <= VM.collectionLimit else { throw error("a list literal with more than \(VM.collectionLimit) items", nil) }
            var start = 0
            repeat {
                let chunk = items[start..<min(items.count, start + Self.literalChunk)]
                for i in chunk { try emit(i, scope, &code) }
                code.append(.makeList(UInt16(chunk.count)))
                if start > 0 { code.append(.binary(.add)) }
                start += Self.literalChunk
            } while start < items.count
        case let .record(fields):
            guard fields.count <= Self.literalChunk * 2 else { throw error("a record literal with more than \(Self.literalChunk * 2) fields; nest it", nil) }
            for (_, v) in fields { try emit(v, scope, &code) }
            code.append(.makeRecord(fields.map { $0.0 }))
        case let .unary(op, x):
            try emit(x, scope, &code)
            code.append(.unary(op))
        case let .binary(op, a, b):
            if checksTypes, op == .eq || op == .ne {
                try checkEnumComparison(a, b, scope: scope)
            }
            try emit(a, scope, &code)
            try emit(b, scope, &code)
            code.append(.binary(op))
        case let .ternary(c, a, b):
            try emit(c, scope, &code)
            let jf = code.count
            code.append(.jumpIfFalse(0))
            try emit(a, scope, &code)
            let j = code.count
            code.append(.jump(0))
            code[jf] = .jumpIfFalse(Int32(code.count))
            try emit(b, scope, &code)
            code[j] = .jump(Int32(code.count))
        case let .field(base, name, loc):
            if modules != nil, case let .ident(prefix, _) = base, scope.lookupLocal(prefix) == nil, scope.lookupParam(prefix) == nil,
               (scope.module != 0 || slots[prefix] == nil), try emitModuleConstant(prefix + "." + name, scope: scope, code: &code) { break }
            if name == "allCases", let enumName = enumReference(base, scope), let decl = file.types[enumName] {
                code.append(.push(.list(decl.bareCases.map(Value.string))))
                break
            }
            if checksTypes, let value = try checkMember(base, name, scope: scope, loc: loc) { code.append(.push(.string(value))); break }
            if let (fields, s) = recordLiteral(base, scope), let v = fields.last(where: { $0.0 == name }) {
                try emit(v.1, s, &code)
                break
            }
            try emit(base, scope, &code)
            code.append(.field(name))
        case let .index(base, i):
            if checksTypes, case let .literal(.string(field)) = i {
                _ = try checkMember(base, field, scope: scope, loc: nil)
            }
            if case let .literal(.int(k)) = i, let (items, s) = listLiteral(base, scope), k >= 0, k < items.count {
                try emit(items[k], s, &code)
                break
            }
            try emit(base, scope, &code)
            try emit(i, scope, &code)
            code.append(.index)
        case let .awaitCall(_, _, _, l):
            throw error("await is only allowed inside actions", l)
        case let .lambda(_, _, l):
            throw error("a lambda only goes in map, filter, sum, sortBy, any, all, count, first, findIndex, minBy, maxBy groupBy or reduce", l)
        case let .call(name, args, l):
            try emitCall(name, args, scope, &code, loc: l)
        }
        if code.count > 4096 { throw error("expression too long", nil) }
    }

    mutating func emitCall(_ name: String, _ args: [ExprAST], _ scope: Scope, _ code: inout [Instr], loc l: Location) throws {
        if name == "cubicBezier" {
            guard args.count == 4 else { throw error("cubicBezier takes 4 numbers: cubicBezier(x1, y1, x2, y2)", l) }
            for a in args { try emit(a, scope, &code) }
            code.append(.makeList(4))
            return
        }
        if let (enumeration, member) = enumConstructor(name, scope) {
            if member == "from", let decl = file.types[enumeration] {
                guard args.count == 1 else { throw error("\(enumeration).from takes one string argument", l) }
                let allowed = Value.list(decl.bareCases.map(Value.string))
                let helper = Expr(code: [.push(allowed), .local(0), .call(.contains, 2), .jumpIfFalse(6), .local(0), .jump(7), .push(.null)])
                let ref: Int32
                if let existing = exprIndex[helper] {
                    ref = existing
                } else {
                    exprs.append(helper)
                    ref = Int32(exprs.count - 1)
                    exprIndex[helper] = ref
                }
                try emit(args[0], scope, &code)
                code.append(.apply(ref, 1))
                return
            }
            guard let payload = file.types[enumeration]?.payloads[member], args.count == 1 else { throw error("expected an enum case with one payload", l) }
            try requireType(args[0], payload, scope: scope, loc: l)
            code.append(.push(.string(enumeration)))
            code.append(.push(.string(member)))
            try emit(args[0], scope, &code)
            code.append(.makeRecord(["$enum", "$case", "$payload"]))
            return
        }
        if name == "match" && userFunctions[name] == nil {
            try emitMatch(args, scope, &code, loc: l)
            return
        }
        if let target = closure(.ident(name, l), in: scope) {
            guard case let .lambda(parameters, body, _) = target.expression, parameters.count == args.count else { throw error("wrong number of closure arguments for \(name)", l) }
            try emitScopedCall(args, parameters: parameters, body: body, caller: scope, closureScope: target.scope, bindings: [:], code: &code, loc: l)
            return
        }
        let resolvedName = modules?.symbol(name, module: scope.module) ?? name
        if file.functionTypes[resolvedName]?.isHigherOrder == true {
            try emitHigherOrder(name, args, scope, &code, loc: l)
            return
        }
        if let f = userFunctions[resolvedName] {
            guard args.count == f.arity else { throw error("\(name) takes \(f.arity) argument\(f.arity == 1 ? "" : "s")", l) }
            if let types = file.functionTypes[resolvedName],
               let function = pureDeclaration(resolvedName) {
                let bindings = types.generics.isEmpty ? [:] : try genericBindings(types, parameters: function.params, arguments: args, scope: scope, loc: l)
                for (parameter, value) in zip(function.params, args) {
                    if let type = types.parameters[parameter] { try requireType(value, substitute(type, generics: types.generics, bindings: bindings), scope: scope, loc: l) }
                }
            }
            if try emitInlined(resolvedName, args, scope, &code) { return }
            for a in args { try emit(a, scope, &code) }
            code.append(.apply(f.index, UInt8(f.arity)))
            return
        }
        if name.contains(".") {
            let index = try hostFunction(name, args.count, kind: .pure, l, module: scope.module)
            for a in args { try emit(a, scope, &code) }
            code.append(.host(index, UInt8(clamping: args.count)))
            return
        }
        if let af = resolvedActionFunctions[name] {
            throw error(af.isAsync ? "\(name) is async; call it with `await` inside an action" : "\(name) is an action function; call it inside an action", l)
        }
        if let op = EachOp.named(name), args.contains(where: { closure($0, in: scope) != nil }) || (Builtin.named(name) == nil && args.count == 2) {
            guard args.count == (op == .reduce ? 3 : 2) else { throw error(op == .reduce ? "reduce(list, initial, (acc, x) => …)" : "\(name)(list, x => …)", l) }
            for a in args.dropLast() { try emit(a, scope, &code) }
            let element = checksTypes ? typeOf(args[0], scope).element : nil
            code.append(try lambda(op, args[args.count - 1], element: element, scope, l))
            return
        }
        guard let fn = Builtin.named(name) else { throw error("unknown function \(name)" + Codegen.conversionHint(name), l) }
        if fn == .jsonDecode {
            try emitJSONDecode(args, scope, &code, loc: l)
            return
        }
        if [.jsonParse, .jsonEncode, .dateParse, .parseInt, .parseDouble].contains(fn), args.count != 1 { throw error("\(name) takes one argument", l) }
        if [.dateFormat, .dateDayRange].contains(fn), !(1...2).contains(args.count) { throw error("\(name) takes a date and an optional time zone", l) }
        if fn == .regexExtract, !(2...3).contains(args.count) { throw error("regexExtract takes string, pattern and optional group", l) }
        if fn == .regexFindAll, !(2...4).contains(args.count) { throw error("regexFindAll takes string, pattern, optional limit and optional group", l) }
        if fn == .mergeRecord, !(1...16).contains(args.count) { throw error("mergeRecord takes 1…16 records", l) }
        if fn == .indexOf, !(2...3).contains(args.count) { throw error("indexOf takes a text or a list, the part to find and an optional start index", l) }
        if fn == .removeAt, args.count != 2 { throw error("removeAt takes a list and an index", l) }
        for a in args { try emit(a, scope, &code) }
        code.append(.call(fn, UInt8(clamping: args.count)))
    }

    mutating func emitMatch(_ args: [ExprAST], _ scope: Scope, _ code: inout [Instr], loc: Location) throws {
        guard args.count == 4, case let .field(base, member, _) = args[1], let name = enumReference(base, scope),
              let payload = file.types[name]?.payloads[member], case let .lambda(parameters, body, _) = args[2],
              parameters.count == 1 else { throw error("use match(value, Enum.case, payload => expression, fallback)", loc) }
        let subjectType = typeOf(args[0], scope).unwrapped
        guard subjectType == .unknown || subjectType == .named(name) else { throw error("pattern expects \(name), got \(subjectType)", loc) }
        guard scope.localCount + Int32(EachOp.map.frame) <= Self.maxLocals else { throw error("too many locals in match", loc) }
        let subject = ExprAST.ident("$subject", loc)
        let frame = Scope(parent: scope)
        frame.bindLocal("$subject")
        frame.localCount = scope.localCount + Int32(EachOp.map.frame)
        let matched = Scope(parent: frame)
        matched.params[parameters[0]] = (.field(subject, "$payload"), frame)
        matched.localTypes[parameters[0]] = payload
        try emit(args[0], scope, &code)
        code.append(.makeList(1))
        var branch: [Instr] = [.local(scope.localCount), .field("$enum"), .push(.string(name)), .binary(.eq),
                               .local(scope.localCount), .field("$case"), .push(.string(member)), .binary(.eq), .binary(.and)]
        let test = branch.count
        branch.append(.jumpIfFalse(0))
        try emit(body, matched, &branch)
        let jump = branch.count
        branch.append(.jump(0))
        branch[test] = .jumpIfFalse(Int32(branch.count))
        try emit(args[3], frame, &branch)
        branch[jump] = .jump(Int32(branch.count))
        exprs.append(Expr(code: branch))
        noteLambda(Int32(exprs.count - 1), "match", loc, module: scope.module)
        code.append(.each(.map, Int32(exprs.count - 1), UInt8(scope.localCount)))
        code.append(.push(.int(0)))
        code.append(.index)
    }

    private mutating func emitJSONDecode(_ args: [ExprAST], _ scope: Scope, _ code: inout [Instr], loc l: Location) throws {
        guard args.count == 2, let type = jsonDecodeTypeName(args[1], scope: scope) else { throw error("use jsonDecode(text, Type)", l) }
        let schema = try jsonSchema(named: type, loc: l)
        try emit(args[0], scope, &code)
        code.append(.push(schema))
        code.append(.call(.jsonDecode, 2))
    }

    private mutating func jsonSchema(named name: String, loc: Location) throws -> Value {
        if let schema = jsonSchemas[name] { return schema }
        var budget = 1024
        let schema = try jsonSchema(.named(name), depth: 0, budget: &budget, loc: loc)
        jsonSchemas[name] = schema
        return schema
    }

    private func jsonSchema(_ type: LoomType, depth: Int, budget: inout Int, loc: Location) throws -> Value {
        guard depth < 14, budget > 0 else { throw error("JSON type is recursive or too large", loc) }
        budget -= 1
        switch type {
        case let .named(name):
            switch file.types[name]?.shape {
            case let .record(fields):
                var schema: [String: Value] = [:]
                for (key, fieldType) in fields.sorted(by: { $0.key < $1.key }) { schema[key] = try jsonSchema(fieldType, depth: depth + 1, budget: &budget, loc: loc) }
                return .list([.string("record"), .record(schema)])
            case let .enumeration(cases):
                let payloadTypes = file.types[name]?.payloads ?? [:]
                var payloads: [String: Value] = [:]
                for (key, payloadType) in payloadTypes.sorted(by: { $0.key < $1.key }) { payloads[key] = try jsonSchema(payloadType, depth: depth + 1, budget: &budget, loc: loc) }
                return .list([.string("enum"), .record(["name": .string(name), "bare": .list(cases.subtracting(payloadTypes.keys).sorted().map(Value.string)), "payloads": .record(payloads)])])
            case nil:
                try validateType(type, loc)
                guard name != "fn" else { throw error("closures cannot be decoded", loc) }
                return .string(name)
            }
        case let .optional(member): return .list([.string("optional"), try jsonSchema(member, depth: depth + 1, budget: &budget, loc: loc)])
        case let .list(member): return .list([.string("list"), try jsonSchema(member, depth: depth + 1, budget: &budget, loc: loc)])
        case let .dictionary(key, member):
            guard key == .named("string") else { throw error("JSON object keys must be strings", loc) }
            return .list([.string("dictionary"), try jsonSchema(member, depth: depth + 1, budget: &budget, loc: loc)])
        case .unknown, .null: throw error("expected a JSON type", loc)
        }
    }

    mutating func action(_ stmts: [StmtAST], _ scope: Scope, exclusive: Bool = false) throws -> Int32 {
        if exclusive || needsCPS(stmts) {
            return try compileAsyncAction(stmts, scope, exclusive: exclusive)
        }
        let ops = try actionOps(stmts, scope)
        let a = Action(ops: ops, exclusive: exclusive)
        let index = Int32(actions.count)
        if actions.count < 24 {
            if let i = actions.firstIndex(of: a) { return Int32(i) }
        } else {
            for i in indexedActionCount..<actions.count {
                let existing = actions[i]
                if actionIndices[existing] == nil { actionIndices[existing] = Int32(i) }
            }
            indexedActionCount = actions.count
            if let i = actionIndices[a] { return i }
            actionIndices[a] = index
            indexedActionCount += 1
        }
        actions.append(a)
        return index
    }

    mutating func slot(_ name: String, _ l: Location, scope: Scope) throws -> Int32 {
        guard scope.module == 0, let s = slots[name] else { throw error("unknown state \(name)", l) }
        return s
    }

    mutating func actionOps(_ stmts: [StmtAST], _ scope: Scope) throws -> [ActionOp] {
        var ops: [ActionOp] = []
        var scope = scope
        for s in stmts {
            switch s {
            case let .local(name, e, mutable, l, declaredType):
                if let declaredType {
                    try validateType(declaredType, l)
                    try requireType(e, declaredType, scope: scope, loc: l)
                }
                if let target = closure(e, in: scope) {
                    guard !mutable else { throw error("a closure needs an immutable let binding", l) }
                    let inner = Scope(parent: scope)
                    inner.params[name] = (target.expression, target.scope)
                    scope = inner
                    continue
                }
                guard scope.localCount < Self.maxLocals else { throw error("more than \(Self.maxLocals) locals in scope", l) }
                ops.append(.bind(expr: try exprRef(e, scope)))
                let inner = Scope(parent: scope)
                inner.bindLocal(name, mutable: mutable)
                if let declaredType { inner.localTypes[name] = declaredType }
                else if checksTypes { inner.localTypes[name] = typeOf(e, scope) }
                scope = inner
            case let .assign(name, e, l):
                if scope.lookupLocal(name) == nil, let type = file.stateTypes[name] { try requireType(e, type, scope: scope, loc: l) }
                if let local = scope.lookupMutable(name) {
                    ops.append(.setLocal(index: local, expr: try exprRef(e, scope)))
                } else if scope.lookupLocal(name) != nil && slots[name] == nil {
                    throw error("\(name) is a let; declare it with var to change it", l)
                } else {
                    ops.append(.set(slot: try slot(name, l, scope: scope), expr: try exprRef(e, scope)))
                }
            case let .compound(name, op, e, l):
                if let type = file.stateTypes[name], scope.lookupLocal(name) == nil {
                    try requireType(.binary(op, .ident(name, l), e), type, scope: scope, loc: l)
                }
                if let local = scope.lookupMutable(name) {
                    ops.append(.setLocal(index: local, expr: try exprRef(.binary(op, .ident(name, l), e), scope)))
                } else {
                    ops.append(.set(slot: try slot(name, l, scope: scope), expr: try exprRef(.binary(op, .ident(name, l), e), scope)))
                }
            case let .toggle(name, l):
                if let type = file.stateTypes[name] { try requireType(.literal(.bool(false)), type, scope: scope, loc: l) }
                ops.append(.toggle(slot: try slot(name, l, scope: scope)))
            case let .append(name, e, l):
                if let element = file.stateTypes[name]?.element { try requireType(e, element, scope: scope, loc: l) }
                ops.append(.append(slot: try slot(name, l, scope: scope), expr: try exprRef(e, scope)))
            case let .remove(name, e, l): ops.append(.remove(slot: try slot(name, l, scope: scope), index: try exprRef(e, scope)))
            case let .setIndex(name, i, e, l):
                if let type = file.stateTypes[name] {
                    if let element = type.element {
                        try requireType(e, element, scope: scope, loc: l)
                    } else if case let .record(fields)? = declaration(type) {
                        guard case let .literal(.string(field)) = i, let expected = fields[field] else {
                            throw error("use a declared field to update \(type)", l)
                        }
                        try requireType(e, expected, scope: scope, loc: l)
                    }
                }
                ops.append(.setIndex(slot: try slot(name, l, scope: scope), index: try exprRef(i, scope), expr: try exprRef(e, scope)))
            case let .setField(name, i, f, e, l):
                if let type = file.stateTypes[name], case let .record(fields)? = declaration(type.element ?? type) {
                    guard let expected = fields[f] else { throw error("unknown field \(f) on \(type.element ?? type)", l) }
                    try requireType(e, expected, scope: scope, loc: l)
                }
                ops.append(.setField(slot: try slot(name, l, scope: scope), index: try exprRef(i, scope), field: f, expr: try exprRef(e, scope)))
            case let .emit(name, args): ops.append(.emit(name: name, args: try args.map { try exprRef($0, scope) }))
            case let .timer(kind, key, delay, binding, body, loc):
                ops.append(try timerOperation(kind, key: key, delay: delay, binding: binding, body: body, scope: &scope, loc: loc))
            case let .cancelTimer(name, loc):
                ops.append(.cancelTimer(expr: try exprRef(.ident(name, loc), scope)))
            case let .animate(d, inner): ops.append(.animate(duration: Int32(max(0, min(60_000, d * 1000))), ops: try actionOps(inner, scope)))
            case let .ifElse(c, t, o): ops.append(.ifElse(cond: try exprRef(c, scope), then: try actionOps(t, scope), otherwise: try actionOps(o, scope)))
            case let .host(name, args, l):
                let index = try hostFunction(name, args.count, kind: .action, l, module: scope.module)
                ops.append(.host(function: index, args: try args.map { try exprRef($0, scope) }))
            case .awaitStmt, .forEach, .tryCatch, .callAction, .returnStmt:
                break
            }
        }
        return ops
    }
}
