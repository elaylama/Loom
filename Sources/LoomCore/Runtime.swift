import LoomGeometry
import Foundation

public struct Dirty: OptionSet {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let paint = Dirty(rawValue: 1)
    public static let layout = Dirty(rawValue: 2)
    public static let children = Dirty(rawValue: 4)
    public static let created = Dirty(rawValue: 8)
    public static let inserted = Dirty(rawValue: 16)
    public static let opacity = Dirty(rawValue: 32)
    public static let transform = Dirty(rawValue: 64)
    static let paintLayout = Dirty(rawValue: 3)
    public static let moved = Dirty(rawValue: 128)
    public static let motion: Dirty = [.opacity, .transform]
    public static let unpainted: Dirty = [.opacity, .transform, .moved]
}

private enum RevealRowLookup {
    case candidate(LoomFieldSite)
    case indexed([String: Int])
    case unavailable
}

final class ScrollState {
    fileprivate var revealRowLookup: RevealRowLookup?

    func setRowHeight(_ i: Int, _ h: CGFloat) {
        var list: [CGFloat] = []
        swap(&list, &rowHeights)
        list[i] = h
        swap(&list, &rowHeights)
    }

    func replaceRowHeights(_ heights: [CGFloat]) {
        var list = heights
        swap(&list, &rowHeights)
    }

    var insetTop: CGFloat = 0
    var insetBottom: CGFloat = 0
    var contentSize: CGSize = CGSize.zero
    var renderedRange: Range<Int> = 0..<0
    var createdRange: Range<Int> = 0..<0
    var createdLo: CGFloat = 0
    var createdHi: CGFloat = -1
    var scrollOffset: CGPoint = CGPoint.zero
    var lazyRows: [Element?]? = nil
    var realizedLo: Int = Int.max
    var realizedHi: Int = -1
    var realizedKnown = false
    var rowsPlaced = false
    var hasFullGridOffsets = false
    var placedOrigin = CGPoint.zero
    var placedWidth: CGFloat = 0
    var placedProposal = CGSize.zero
    var placeFrom = Int.max
    var placeThrough = -1
    var rowOffsets: [CGFloat] = [] {
        didSet { hasFullGridOffsets = false }
    }
    var rowHeights: [CGFloat] = [] {
        didSet { hasFullGridOffsets = false }
    }
    var estimatedRowHeight: CGFloat = 0
    var offsetsValid: Bool = false
    var offsetsPlaced: Bool = false
    var totalHeight: CGFloat = 0 {
        didSet { hasFullGridOffsets = false }
    }
    var listBase: CGFloat = 0
    var listFollowed = false
    var choice: Int = 0
    var displayOrder: [Int]? = nil
    var revealed: String? = nil
    var revealedWidth: CGFloat = 0
    var revealFromX: CGFloat = .nan
    var pagerOffset: CGFloat = 0
    var pagerShown: Int = -1
    var pagerKeep: Int = -1
    var pagerShift: CGFloat = 0
    var insertedSpan: ClosedRange<Int>? = nil
    var reflowFrom: Int = Int.max
    var reflowThrough: Int = -1
    var stickyRows: [Int]? = nil
    var sectionRows: [Int]? = nil {
        didSet { hasFullGridOffsets = false }
    }
    var grid: GridGeometry? = nil
    var fixedStickyRows: [Int] = []
    var pinnedRow: Element? = nil
    var pinnedOffset: CGFloat = 0
    var boundaries: [LayoutBoundary] = []
    var sticksToBottom = true
    var contentLead: CGFloat = 0
    var elastic = false
    var resizeDeferred = false

    func invalidateCreatedRange() {
        createdRange = 0..<0
        createdLo = 0
        createdHi = -1
    }

    func excludeCreated(_ rows: Range<Int>) {
        guard createdRange.overlaps(rows) else { return }
        let before = createdRange.lowerBound..<Swift.max(createdRange.lowerBound, rows.lowerBound)
        let after = Swift.min(createdRange.upperBound, rows.upperBound)..<createdRange.upperBound
        createdRange = before.count >= after.count ? before : after
        createdLo = 0
        createdHi = -1
    }
}

extension Element {
    @inline(__always)
    static func withEach(_ elements: [Element], _ body: (borrowing Element) -> Void) {
        if #available(macOS 10.14.4, *) {
            let slice = elements[...]
            let span = slice.span
            for i in span.indices {
                body(span[i])
            }
            return
        }
        for element in elements {
            body(element)
        }
    }
}

struct LayoutBoundary {
    static let limit = 8192
    static let keptCapacity = 256
    let element: Element
    let proposal: CGSize
}

struct UnownedElement {
    unowned let element: Element
}

public final class ElementLink {
    fileprivate var target: UnownedElement?

    fileprivate init(_ element: Element) {
        target = UnownedElement(element: element)
    }

    public var element: Element? { target?.element }
}

public final class Element {
    private var scroll: ScrollState?
    public var fitsChoice: Int {
        get { scroll?.choice ?? 0 }
        set { if newValue != 0 || scroll != nil { scrollState.choice = newValue } }
    }
    public var contentInsetTop: CGFloat {
        get {
            if case let .record(r) = storedStyle.contentInsets, let top = r["top"]?.asDouble { return CGFloat(top) }
            return scroll?.insetTop ?? 0
        }
        set { scrollState.insetTop = newValue }
    }
    public var contentInsetBottom: CGFloat {
        get {
            if case let .record(r) = storedStyle.contentInsets, let bottom = r["bottom"]?.asDouble { return CGFloat(bottom) }
            return scroll?.insetBottom ?? 0
        }
        set { scrollState.insetBottom = newValue }
    }
    public var hasStyleContentInsets: Bool {
        if case .record = storedStyle.contentInsets { return true }
        return false
    }
    public var styleScrollerInsets: (top: CGFloat, bottom: CGFloat)? {
        guard case let .record(r) = storedStyle.scrollerInsets else { return nil }
        return (CGFloat(r["top"]?.asDouble ?? 0), CGFloat(r["bottom"]?.asDouble ?? 0))
    }
    public var anchorsBottom: Bool { kind == .scroll && style.anchor.asString == "bottom" }
    public var sticksToBottom: Bool {
        get { anchorsBottom && (scroll?.sticksToBottom ?? true) }
        set { if anchorsBottom { scrollState.sticksToBottom = newValue } }
    }
    public var maxScrollOffset: CGFloat { max(0, contentSize.height - frame.height) }
    public var elasticOffsets: Bool {
        get { scroll?.elastic ?? false }
        set { if newValue || scroll != nil { scrollState.elastic = newValue } }
    }
    public var contentLead: CGFloat {
        get { scroll?.contentLead ?? 0 }
        set { if newValue != 0 || scroll != nil { scrollState.contentLead = newValue } }
    }
    public var resizeDeferred: Bool {
        get { scroll?.resizeDeferred ?? false }
        set { if newValue || scroll != nil { scrollState.resizeDeferred = newValue } }
    }
    var boundaryCount: Int { scroll?.boundaries.count ?? 0 }
    var pendingBoundaries: [Element] { scroll?.boundaries.map(\.element) ?? [] }

    func adoptBoundaries(_ b: inout [LayoutBoundary]) {
        let s = scrollState
        if s.boundaries.isEmpty {
            swap(&s.boundaries, &b)
        } else {
            s.boundaries.append(contentsOf: b)
            b.removeAll(keepingCapacity: b.capacity <= LayoutBoundary.keptCapacity)
        }
    }

    func takeBoundaries(_ b: inout [LayoutBoundary]) {
        if let s = scroll { swap(&s.boundaries, &b) }
    }

    func returnBoundaries(_ b: inout [LayoutBoundary]) {
        b.removeAll(keepingCapacity: b.capacity <= LayoutBoundary.keptCapacity)
        if let s = scroll, s.boundaries.isEmpty { swap(&s.boundaries, &b) }
    }

    private var scrollState: ScrollState {
        if let s = scroll { return s }
        let s = ScrollState()
        scroll = s
        return s
    }
    public var contentSize: CGSize {
        get { scroll?.contentSize ?? CGSize.zero }
        set { scrollState.contentSize = newValue }
    }
    public var renderedRange: Range<Int> {
        get { scroll?.renderedRange ?? 0..<0 }
        set { scrollState.renderedRange = newValue }
    }
    public var createdRange: Range<Int> {
        get { scroll?.createdRange ?? 0..<0 }
        set { scrollState.createdRange = newValue }
    }
    public var createdSpan: ClosedRange<CGFloat>? {
        get {
            guard let s = scroll, s.createdLo <= s.createdHi else { return nil }
            return s.createdLo...s.createdHi
        }
        set {
            let s = scrollState
            s.createdLo = newValue?.lowerBound ?? 0
            s.createdHi = newValue?.upperBound ?? -1
        }
    }
    public var scrollOffset: CGPoint {
        get { scroll?.scrollOffset ?? CGPoint.zero }
        set { scrollState.scrollOffset = newValue }
    }
    fileprivate var revealRowLookup: RevealRowLookup? {
        get { scroll?.revealRowLookup }
        set { scrollState.revealRowLookup = newValue }
    }

    public var lazyRows: [Element?]? {
        get { scroll?.lazyRows ?? nil }
        _modify {
            let s = scrollState
            var rows: [Element?]? = nil
            swap(&rows, &s.lazyRows)
            defer {
                swap(&rows, &s.lazyRows)
                s.realizedKnown = false
                s.rowsPlaced = false
            }
            yield &rows
        }
        set {
            scrollState.lazyRows = newValue
            scrollState.realizedKnown = false
            scrollState.rowsPlaced = false
        }
    }

    package func isLazyRowRealized(_ index: Int) -> Bool {
        scroll?.lazyRows?[index] != nil
    }

    package func firstUnrealizedLazyRow(from start: Int, offsets: [CGFloat], limit: CGFloat, forward: Bool) -> Int {
        guard let rows = scroll?.lazyRows else { return start }
        var index = start
        if forward {
            while index < offsets.count, offsets[index] <= limit, rows[index] != nil { index += 1 }
        } else {
            while index >= 0, offsets[index] >= limit, rows[index] != nil { index -= 1 }
        }
        return index
    }

    public var realizedSpan: ClosedRange<Int>? {
        guard let s = scroll, s.lazyRows != nil else { return nil }
        if !s.realizedKnown {
            var lo = Int.max, hi = -1
            for r in children {
                guard let i = r.locals.last?.asInt else { continue }
                if i < lo { lo = i }
                if i > hi { hi = i }
            }
            s.realizedLo = lo
            s.realizedHi = hi
            s.realizedKnown = true
        }
        return s.realizedLo <= s.realizedHi ? s.realizedLo...s.realizedHi : nil
    }

    func setLazyRow(_ i: Int, _ row: Element?) {
        let s = scrollState
        let known = s.realizedKnown
        var rows: [Element?]? = nil
        swap(&rows, &s.lazyRows)
        rows?[i] = row
        swap(&rows, &s.lazyRows)
        let covered = s.createdRange
        if covered.contains(i) {
            let before = covered.lowerBound..<i
            let after = (i + 1)..<covered.upperBound
            s.createdRange = before.count >= after.count ? before : after
            createdSpan = nil
        }
        guard known else { return }
        if row != nil {
            if i < s.realizedLo { s.realizedLo = i }
            if i > s.realizedHi { s.realizedHi = i }
        } else if s.realizedLo <= s.realizedHi, let n = s.lazyRows?.count {
            if i == s.realizedLo {
                var k = i + 1
                while k <= s.realizedHi && k < n && s.lazyRows?[k] == nil { k += 1 }
                if k > s.realizedHi { s.realizedLo = Int.max; s.realizedHi = -1 } else { s.realizedLo = k }
            } else if i == s.realizedHi {
                var k = i - 1
                while k >= s.realizedLo && s.lazyRows?[k] == nil { k -= 1 }
                s.realizedHi = k
            }
        }
        s.realizedKnown = true
    }
    public var rowOffsets: [CGFloat] {
        get { scroll?.rowOffsets ?? [] }
        _modify {
            let s = scrollState
            var values: [CGFloat] = []
            swap(&values, &s.rowOffsets)
            defer {
                swap(&values, &s.rowOffsets)
                s.rowsPlaced = false
            }
            yield &values
        }
        set {
            scrollState.rowOffsets = newValue
            scrollState.rowsPlaced = false
        }
    }
    public var rowHeightList: [CGFloat] { scroll?.rowHeights ?? [] }
    var rowHeights: [CGFloat] {
        get { scroll?.rowHeights ?? [] }
        _modify {
            let s = scrollState
            var values: [CGFloat] = []
            swap(&values, &s.rowHeights)
            defer {
                swap(&values, &s.rowHeights)
                s.rowsPlaced = false
            }
            yield &values
        }
        set {
            scrollState.replaceRowHeights(newValue)
            scrollState.rowsPlaced = false
        }
    }
    var lazyState: ScrollState { scrollState }
    var estimatedRowHeight: CGFloat {
        get { scroll?.estimatedRowHeight ?? 0 }
        set { scrollState.estimatedRowHeight = newValue }
    }
    public internal(set) var offsetsValid: Bool {
        get { scroll?.offsetsValid ?? false }
        set {
            scrollState.offsetsValid = newValue
            if !newValue { scrollState.offsetsPlaced = false }
        }
    }
    public var offsetsLaidOut: Bool { scroll.map { $0.offsetsValid || $0.offsetsPlaced } ?? false }
    var insertedSpan: ClosedRange<Int>? {
        get { scroll?.insertedSpan }
        set { if newValue != nil || scroll != nil { scrollState.insertedSpan = newValue } }
    }
    var reflowFrom: Int {
        get { scroll?.reflowFrom ?? Int.max }
        set { if newValue != Int.max || scroll != nil { scrollState.reflowFrom = newValue } }
    }
    var reflowThrough: Int {
        get { scroll?.reflowThrough ?? -1 }
        set { if newValue != -1 || scroll != nil { scrollState.reflowThrough = newValue } }
    }
    public internal(set) var stickyRows: [Int]? {
        get { scroll?.stickyRows }
        set { if newValue != nil || scroll != nil { scrollState.stickyRows = newValue } }
    }
    public internal(set) var sectionRows: [Int]? {
        get { scroll?.sectionRows }
        set { if newValue != nil || scroll != nil { scrollState.sectionRows = newValue } }
    }
    public internal(set) var gridGeometry: GridGeometry? {
        get { scroll?.grid }
        set { if newValue != nil || scroll != nil { scrollState.grid = newValue } }
    }
    public var stickyFixed: Bool { !fixedStickyRows.isEmpty }

    fileprivate var fixedStickyRows: [Int] {
        get { scroll?.fixedStickyRows ?? [] }
        set { scrollState.fixedStickyRows = newValue }
    }

    public var pinnedRow: (row: Element, dy: CGFloat)? {
        get { scroll?.pinnedRow.map { ($0, scroll?.pinnedOffset ?? 0) } }
        set {
            if newValue == nil && scroll?.pinnedRow == nil { return }
            scrollState.pinnedRow = newValue?.row
            scrollState.pinnedOffset = newValue?.dy ?? 0
        }
    }

    public var stickyTopInset: CGFloat {
        var p = layoutParent
        while let x = p {
            if x.kind == .scroll { return x.contentInsetTop }
            p = x.layoutParent
        }
        return 0
    }

    public func stickyHeader(top: CGFloat) -> (row: Int, y: CGFloat)? {
        guard let sticky = stickyRows, !sticky.isEmpty, offsetsValid, rowOffsets.count == rowCount, rowHeights.count == rowCount else { return nil }
        let offsets = rowOffsets
        var a = 0, b = sticky.count
        while a < b {
            let m = (a + b) / 2
            if sticky[m] < offsets.count && offsets[sticky[m]] <= top { a = m + 1 } else { b = m }
        }
        guard a > 0, sticky[a - 1] < offsets.count else { return nil }
        let row = sticky[a - 1]
        var y = max(top, offsets[row])
        if !stickyFixed, a < sticky.count, sticky[a] < offsets.count {
            let h = LayoutEngine.measured(rowHeights[row]) ? rowHeights[row] : rowHeightEstimate
            y = max(offsets[row], min(y, offsets[sticky[a]] - h))
        } else if !stickyFixed, scrollState.listFollowed {
            let h = LayoutEngine.measured(rowHeights[row]) ? rowHeights[row] : rowHeightEstimate
            y = max(offsets[row], min(y, totalHeight - h))
        }
        return (row, y)
    }

    var totalHeight: CGFloat {
        get { scroll?.totalHeight ?? 0 }
        set { scrollState.totalHeight = newValue }
    }
    public internal(set) var displayOrder: [Int]? {
        get { scroll?.displayOrder ?? nil }
        set {
            if newValue == nil && scroll == nil { return }
            scrollState.displayOrder = newValue
            scroll?.revealRowLookup = nil
        }
    }
    var revealed: (id: String?, width: CGFloat) {
        get { (scroll?.revealed, scroll?.revealedWidth ?? 0) }
        set {
            scrollState.revealed = newValue.id
            scrollState.revealedWidth = newValue.width
        }
    }
    public func takeRevealAnimation() -> CGFloat? {
        guard let s = scroll, !s.revealFromX.isNaN else { return nil }
        let from = s.revealFromX
        s.revealFromX = .nan
        return from
    }
    public var revealAnimationFrom: CGFloat {
        get { scroll?.revealFromX ?? .nan }
        set { scrollState.revealFromX = newValue }
    }
    public var isPager: Bool { kind == .hscroll && style.pager }
    public var pageCount: Int { layoutChildren.count }
    public var selectedPage: Int { max(0, min(layoutChildren.count - 1, Int(style.value))) }
    public var pagerOffset: CGFloat {
        get { scroll?.pagerOffset ?? 0 }
        set { scrollState.pagerOffset = newValue }
    }
    public var pagerKeep: Int {
        get { scroll?.pagerKeep ?? -1 }
        set { scrollState.pagerKeep = newValue }
    }
    var pagerShown: Int {
        get { scroll?.pagerShown ?? -1 }
        set { scrollState.pagerShown = newValue }
    }
    public func takePagerShift() -> CGFloat {
        guard let s = scroll else { return 0 }
        let shift = s.pagerShift
        s.pagerShift = 0
        return shift
    }
    func setPagerShift(_ shift: CGFloat) { scrollState.pagerShift = shift }
    public func pageAttached(_ page: Element) -> Bool {
        let pages = layoutChildren
        guard !pages.isEmpty else { return false }
        if pages[selectedPage] === page { return true }
        let keep = pagerKeep
        return keep >= 0 && keep < pages.count && pages[keep] === page
    }

    public let node: Int32
    public let kind: NodeKind
    var storedStyle = Style()
    @inlinable public var style: ElementStyle { ElementStyle(self) }

    @inline(__always)
    func updateStyle(_ body: (inout Style) -> Void) {
        var s = Style()
        swap(&s, &storedStyle)
        body(&s)
        swap(&s, &storedStyle)
    }
    var storedChildren: [Element] = []
    var storedParent: UnownedElement?
    public internal(set) var children: [Element] {
        get { storedChildren }
        set { storedChildren = newValue }
    }
    public internal(set) var parent: Element? {
        get { storedParent?.element }
        set { storedParent = newValue.map(UnownedElement.init) }
    }
    var storedKey: Value = .null
    public internal(set) var key: Value {
        get { storedKey }
        set {
            var value = newValue
            swap(&value, &storedKey)
        }
    }
    public let scope: LocalScope
    public var locals: LocalScope { scope }
    var values: [Value] = []

    func setValue(_ i: Int, _ v: Value) {
        var list: [Value] = []
        swap(&list, &values)
        list[i] = v
        swap(&list, &values)
        if kind == .forEach { scroll?.revealRowLookup = nil }
    }
    var selectorKeys: [(slot: Int, key: Value)] = []
    var deps = SlotSet()
    var subtreeDeps = SlotSet()
    var usesLocals = false
    var subtreeUsesLocals = false
    var textBoundarySkips: UInt8 = 0
    var storedHitFlags: UInt8 = 0
    var storedStyleStamp: UInt32 = 0
    public internal(set) var styleStamp: UInt32 {
        get { storedStyleStamp }
        set { storedStyleStamp = newValue }
    }

    public var hitFlags: UInt8 {
        get { storedHitFlags }
        set { storedHitFlags = newValue }
    }

    var storedFrame = CGRect.zero
    public internal(set) var frame: CGRect {
        get { storedFrame }
        set { storedFrame = newValue }
    }
    var measuredFor: CGSize? = nil
    public var awaitsMeasure: Bool { measuredFor == nil }
    var storedTextStamp: UInt32 = .max
    public var textStamp: UInt32 {
        get { storedTextStamp }
        set { storedTextStamp = newValue }
    }
    var measured = CGSize.zero
    var needsLayout = true
    var subtreeNeedsLayout = true

    var storedDirty: Dirty = [.created]
    var storedTouched = true
    var storedRendered = false
    var storedMayPaint = false
    var storedCullPlain: UInt16 = 0
    var storedRenderObject: AnyObject?
    var storedTextLayout: AnyObject?
    public var dirty: Dirty {
        get { storedDirty }
        set { storedDirty = newValue }
    }
    public var touched: Bool {
        get { storedTouched }
        set { storedTouched = newValue }
    }
    public var rendered: Bool {
        get { storedRendered }
        set { storedRendered = newValue }
    }
    public internal(set) var mayPaint: Bool {
        get { storedMayPaint }
        set { storedMayPaint = newValue }
    }
    public var cullPlain: UInt16 {
        get { storedCullPlain }
        set { storedCullPlain = newValue }
    }
    public var renderObject: AnyObject? {
        get { storedRenderObject }
        set { storedRenderObject = newValue }
    }
    public var textLayout: AnyObject? {
        get { storedTextLayout }
        set { storedTextLayout = newValue }
    }

    init(node: Int32, kind: NodeKind, scope: LocalScope) {
        self.node = node
        self.kind = kind
        self.scope = scope
    }

    deinit {
        storedLink?.target = nil
        var i = 0
        while i < children.count {
            children[i].parent = nil
            i += 1
        }
    }

    private var storedLink: ElementLink?
    public var link: ElementLink {
        if let link = storedLink { return link }
        let link = ElementLink(self)
        storedLink = link
        return link
    }

    var cachedLayoutChildren: [Element]?
    public var isLazy: Bool { lazyRows != nil }
    public var rowHeightEstimate: CGFloat { estimatedRowHeight > 0 ? estimatedRowHeight : 44 }
    public var rowCount: Int { lazyRows?.count ?? 0 }

    public func invalidateSubtreeLayout() {
        needsLayout = true
        subtreeNeedsLayout = true
        measuredFor = nil
        touched = true
        cullPlain = 0
        for c in children { c.invalidateSubtreeLayout() }
    }

    public func invalidateLayout() {
        var p: Element? = self
        needsLayout = true
        while let x = p {
            x.measuredFor = nil
            x.subtreeNeedsLayout = true
            x.touched = true
            x.cullPlain = 0
            p = x.parent
        }
    }

    public var layoutChildren: [Element] {
        if let c = cachedLayoutChildren { return c }
        var r: [Element] = []
        r.reserveCapacity(children.count)
        appendLayoutChildren(into: &r)
        cachedLayoutChildren = r
        return r
    }

    private func appendLayoutChildren(into r: inout [Element]) {
        for c in children {
            if c.kind.isTransparent { c.appendLayoutChildren(into: &r) } else if !c.storedStyle.hidden { r.append(c) }
        }
    }

    public var chosenAlternative: Element? {
        guard kind == .fits else { return nil }
        let c = layoutChildren
        return fitsChoice < c.count ? c[fitsChoice] : nil
    }

    @inlinable public func hostsChosenAlternative(_ child: Element) -> Bool {
        kind != .fits || hostsFitsChoice(child)
    }

    @usableFromInline func hostsFitsChoice(_ child: Element) -> Bool {
        guard let chosen = chosenAlternative else { return false }
        if child === chosen { return true }
        return child.kind.isTransparent && child.layoutChildren.contains { $0 === chosen }
    }

    public var isInactiveAlternative: Bool {
        var child = self
        var p = parent
        while let q = p {
            if q.kind == .fits, !q.hostsChosenAlternative(child) { return true }
            child = q
            p = q.parent
        }
        return false
    }

    public var effectiveFont: FontSpec {
        var f = style.font
        var p = parent
        while let x = p {
            if x.storedStyle.fontSet { f = f.merged(with: x.storedStyle.font) }
            p = x.parent
        }
        return f
    }

    public var effectiveForeground: ColorRef? {
        var p: Element? = self
        while let x = p {
            if let c = x.storedStyle.foreground { return c }
            p = x.parent
        }
        return nil
    }

    private var cachedLayoutParentKind: NodeKind??
    var markStamp: UInt32 = 0

    public var layoutParentKind: NodeKind? {
        if let k = cachedLayoutParentKind { return k }
        let k = layoutParent?.kind
        cachedLayoutParentKind = .some(k)
        return k
    }

    @inline(__always)
    var alignCode: UInt8 {
        let c = storedStyle.alignCode
        if c != Style.alignUnparsed { return c }
        let parsed = Style.alignCode(storedStyle.align)
        storedStyle.cacheAlignCode(parsed)
        return parsed
    }

    @inline(__always)
    func alignment(axis: Int) -> Align {
        let c = alignCode
        return c == 0 ? .center : Align(rawValue: c >> (axis == 0 ? 0 : 2) & 3) ?? .center
    }

    var baselineAligned: Bool { alignCode & 0x10 != 0 }

    public var layoutParent: Element? {
        var p = parent
        while let e = p, e.kind.isTransparent { p = e.parent }
        return p
    }

    public static func forEachPanel3D(in scene: Element, _ body: (Element) -> Void) {
        for c in scene.children {
            if c.storedStyle.panel3d != .null {
                body(c)
            } else if c.kind.isTransparent || c.storedStyle.node3d != .null {
                forEachPanel3D(in: c, body)
            }
        }
    }

    public func forEachDescendant(_ body: (Element) -> Void) {
        for c in children {
            body(c)
            c.forEachDescendant(body)
        }
    }

    public var subtreeCount: Int {
        var n = 1
        for c in children { n += c.subtreeCount }
        return n
    }
}

public protocol LoomRuntimeDelegate: AnyObject {
    func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value])
    func loomRuntimeNeedsFlush(_ runtime: LoomRuntime)
    func loomRuntimeWillScheduleActions(_ runtime: LoomRuntime)
}

package struct LoomLazyRowMove {
    package let list: Element
    package let key: Value
    package let row: Element?
    package let oldOffset: CGFloat
}

public struct UpdateResult {
    public var changed: [Element] = []
    public var removed: [Element] = []
    public var needsLayout = false
    public var animation: Double = 0
    public var animationCurve: LoomCurve?
    package var lazyRowMoves: [LoomLazyRowMove] = []
}

public final class LoomGeometryTarget {
    public weak var element: Element?
    public var published: Value = .null
    public var previous: Value = .null
    public var previousAt: Double = 0

    init(_ element: Element) {
        self.element = element
    }
}

public final class LoomRuntime {
    public let document: Document
    #if DEBUG || LOOM_DIAGNOSTICS
    public private(set) var diagnostics = LoomDiagnostics.current
    #endif
    public let hasPagers: Bool
    public let declinesFocus: Bool
    public let hasLoadMore: Bool
    public let hasGeometryBindings: Bool
    public let hasBlocksPaging: Bool
    public let hasSwallowsScroll: Bool
    private var scrollTargetBranches = Set<Int32>()
    package private(set) var hierarchyGeneration = 0
    var storedScrollTargetGeneration = 0
    var storedRealizedTooltipCount = 0
    package private(set) var scrollTargetGeneration: Int {
        get { storedScrollTargetGeneration }
        set { storedScrollTargetGeneration = newValue }
    }
    package private(set) var realizedTooltipCount: Int {
        get { storedRealizedTooltipCount }
        set { storedRealizedTooltipCount = newValue }
    }
    private var isBuildingInitialTree = true
    public private(set) var slots: [Value]
    private var storedRoot: Element?
    public private(set) var root: Element! {
        get { storedRoot }
        set { storedRoot = newValue }
    }
    public weak var delegate: LoomRuntimeDelegate?
    weak var documentScope: LoomDocumentScope?
    public var environment: LoomEnvironment? {
        didSet { hostEnvironment?.inner = environment }
    }
    public var libraries: LoomLibraries? {
        didSet { resolveHost() }
    }
    private var storedTrust: LoomTrust = .untrusted
    public var trust: LoomTrust {
        get { storedTrust }
        set {
            let oldValue = storedTrust
            storedTrust = newValue
            if newValue == .app { exceeded = nil }
            else if oldValue == .app { resetSlotLimits() }
            resolveHost()
        }
    }
    var storedExceeded: String?
    public private(set) var exceeded: String? {
        get { storedExceeded }
        set {
            var value = newValue
            swap(&value, &storedExceeded)
            #if DEBUG || LOOM_DIAGNOSTICS
            if let newValue, newValue != value { diagnostics?.record("error", newValue) }
            #endif
        }
    }
    private var meter = LoomMeter()

    private func meterEnter() {
        let now = meter.idle ? LoomTraceClock.uptimeNanoseconds() : 0
        meter.enter(at: now)
    }

    private func meterLeave() {
        let now = meter.closing ? LoomTraceClock.uptimeNanoseconds() : 0
        meter.leave(at: now)
    }

    private var meterExpired: Bool {
        guard meter.running else { return false }
        let now = LoomTraceClock.uptimeNanoseconds()
        return meter.expired(at: now)
    }
    private var work = 0
    private var nextCheck = 65_536
    private var frameWorkStart = 0
    private var actionWorkStart = 0
    private var slotSizes: [Int] = []
    private var remainingStateBytes = LoomRuntimeLimits.stateBytes
    public private(set) var lastActionError: String?
    private var hostEnvironment: HostEnvironment?
    private var hostActions: [(([Value], LoomCall) -> Void)?] = []
    private var asyncState: LoomAsyncState?
    private var handlerDepth = 0
    private var actionTimers: LoomActionTimers?
    private var retiredForTimers = false
    private var hostSources: [(([Value], LoomCall, @escaping (Value) -> Void) -> () -> Void)?] = []
    private var subscriptions: [SourceSubscription] = []
    private var sourceDeps = SlotSet()
    private var sourcesStarted = false
    private var sourceGeneration: UInt64 = 0

    deinit {
        stopSources()
        asyncState?.cancelAll(close: true)
    }

    public var defaultAwaitTimeout: Double {
        get { asyncState?.defaultAwaitTimeout ?? LoomRuntimeLimits.defaultAwaitTimeout }
        set { ensureAsyncState().defaultAwaitTimeout = newValue }
    }

    public var pendingAwaitCount: Int { asyncState?.pendingCost ?? 0 }

    public func cancelPendingAwaits() {
        asyncState?.cancelAll(close: false)
        #if DEBUG || LOOM_DIAGNOSTICS
        diagnostics?.actionDebugger?.reset()
        #endif
    }

    private func ensureAsyncState() -> LoomAsyncState {
        if let state = asyncState { return state }
        let state = LoomAsyncState()
        asyncState = state
        return state
    }

    public func stopSources() {
        guard !isPreparingLazyRowResource else { return }
        sourceGeneration &+= 1
        let cancels = subscriptions
        subscriptions = []
        cancels.forEach { $0.token?.live = false }
        cancels.forEach { $0.cancel?() }
    }

    public var activeSubscriptions: Int { subscriptions.reduce(0) { $0 + ($1.cancel == nil ? 0 : 1) } }

    @_spi(LoomTools) public func developerSources() -> [(name: String, slot: String, arguments: [Value], value: Value, connected: Bool)] {
        let redactor = redactor()
        return document.sources.enumerated().compactMap { index, source in
            let function = Int(source.function), slot = Int(source.slot)
            guard document.functions.indices.contains(function), document.state.indices.contains(slot) else { return nil }
            let name = document.state[slot].name
            let entry = subscriptions.indices.contains(index) ? subscriptions[index] : SourceSubscription()
            return (document.functions[function], name, entry.args.map(redactor.value), redactor.slot(name, slots[slot]), entry.cancel != nil)
        }
    }

    @_spi(LoomTools) public var developerTimers: [(id: String, kind: LoomTimerKind?, key: String?)] { actionTimers?.inventory ?? [] }

    public var actionTimerClock: ((LoomTimerKind, Double, @escaping () -> Void) -> (() -> Void)?)?

    @_spi(LoomTools) public var developerTimerClock: ((LoomTimerKind, Double, @escaping () -> Void) -> (() -> Void)?)? {
        get { actionTimerClock }
        set { actionTimerClock = newValue }
    }

    @_spi(LoomTools) public var developerAwaits: [(id: UInt64, exclusive: Bool, timed: Bool)] {
        (asyncState?.pending.values.map { ($0.id, $0.exclusiveKey != nil, $0.timer != nil) } ?? []).sorted { $0.0 < $1.0 }
    }

    private func startSources() {
        let generation = sourceGeneration &+ 1
        stopSources()
        guard generation == sourceGeneration else { return }
        sourceDeps = SlotSet()
        guard sourcesStarted else { return }
        subscriptions = document.sources.map { _ in SourceSubscription() }
        let limit = trust == .app ? document.sources.count : LoomRuntimeLimits.sourceSubscriptions
        for (i, source) in document.sources.prefix(limit).enumerated() {
            guard generation == sourceGeneration else { return }
            for a in source.args where Int(a) < exprs.count { sourceDeps.formUnion(exprs[Int(a)].deps) }
            let args = source.args.map { eval($0, []) }
            let previous = suspendedSourceArguments.indices.contains(i) ? suspendedSourceArguments[i] : nil
            subscribe(i, args: args, previous: previous, generation: generation)
        }
        if generation == sourceGeneration { suspendedSourceArguments.removeAll() }
    }

    private func subscribe(_ i: Int, args: [Value], previous: [Value]?, generation: UInt64) {
        guard generation == sourceGeneration, subscriptions.indices.contains(i) else { return }
        let source = document.sources[i]
        subscriptions[i].args = args
        guard Int(source.function) < hostSources.count, let subscribe = hostSources[Int(source.function)] else { return }
        let slot = Int(source.slot)
        let token = SourceToken()
        subscriptions[i].token = token
        let call = LoomCall(
            origin: delegate,
            current: slot < slots.count ? slots[slot] : .null,
            previous: previous,
            trust: trust,
            listOps: { [weak self] field, ops in
                guard Thread.isMainThread, let self, token.live, !ops.isEmpty,
                      self.applyListOps(slot: slot, field: field, ops) else { return false }
                if self.runsChange, slot < self.document.state.count {
                    self.handle("change", [.string(self.document.state[slot].name)])
                }
                return true
            },
            send: { [weak self] name, values in
                DispatchQueue.main.async {
                    guard token.live else { return }
                    self?.handle(name, values)
                }
            }
        )
        let cancel = subscribe(args, call) { [weak self] value in
            if Thread.isMainThread {
                guard token.live else { return }
                self?.deliver(slot, value)
            } else {
                self?.publishOffMain(slot: slot, value, notifyChange: true, token: token)
            }
        }
        if generation == sourceGeneration {
            subscriptions[i].cancel = {
                token.live = false
                cancel()
            }
        } else {
            token.live = false
            cancel()
        }
    }

    private lazy var runsChange = document.handlers.contains { $0.name == "change" }

    private func deliver(_ slot: Int, _ value: Value) {
        guard set(slot: slot, value) else { return }
        if runsChange, slot < document.state.count { handle("change", [.string(document.state[slot].name)]) }
    }

    private func refreshSources(_ changed: SlotSet) {
        let generation = sourceGeneration
        for (i, source) in document.sources.enumerated() where i < subscriptions.count {
            guard source.args.contains(where: { Int($0) < exprs.count && exprs[Int($0)].deps.intersects(changed) }) else { continue }
            let args = source.args.map { eval($0, []) }
            guard generation == sourceGeneration else { return }
            let old = subscriptions[i]
            guard args != old.args else { continue }
            subscriptions[i].cancel = nil
            old.token?.live = false
            old.cancel?()
            guard generation == sourceGeneration else { return }
            subscribe(i, args: args, previous: old.args, generation: generation)
        }
    }

    private var suspendedSourceArguments: [[Value]] = []

    public func suspendSources() {
        guard sourcesStarted else { return }
        sourcesStarted = false
        suspendedSourceArguments = subscriptions.map(\.args)
        stopSources()
    }

    public func activateSources() {
        guard !isPreparingLazyRowResource else { return }
        sourcesStarted = true
        startSources()
    }

    private var refreshing = false

    public func adopt(libraries new: LoomLibraries?) {
        guard new !== libraries else { return }
        guard let new = new, let current = libraries, !document.functions.isEmpty else {
            libraries = new
            return
        }
        let hasAsync = document.hasAsyncActions
        let a = current.resolve(document, trust: trust), b = new.resolve(document, trust: trust)
        let same = a.pure.map { $0 != nil } == b.pure.map { $0 != nil } && a.actions.map { $0 != nil } == b.actions.map { $0 != nil } && a.sources.map { $0 != nil } == b.sources.map { $0 != nil } && (!hasAsync || (a.asyncActions.map { $0 != nil } == b.asyncActions.map { $0 != nil } && a.asyncAllowed == b.asyncAllowed))
        if !same { libraries = new }
    }

    public func invalidateAllLayout() {
        func visit(_ e: Element) {
            e.measuredFor = nil
            e.needsLayout = true
            e.subtreeNeedsLayout = true
            e.touched = true
            e.textLayout = nil
            if e.isLazy { e.offsetsValid = false }
            e.children.forEach(visit)
        }
        visit(root)
        pending.needsLayout = true
    }

    public func refreshEnvironment() {
        guard !isPreparingLazyRowResource else { return }
        refreshing = true
        let saved = beginMarks()
        update(root, changed: SlotSet(), localsChanged: false)
        markEpoch = saved
        if !boundaries.isEmpty { handOffBoundaries() }
        refreshing = false
        if !pending.changed.isEmpty || pending.needsLayout { delegate?.loomRuntimeNeedsFlush(self) }
    }

    private func resolveHost() {
        guard !document.functions.isEmpty else {
            if hostEnvironment == nil { hostEnvironment = HostEnvironment(inner: environment, pure: []) }
            return
        }
        let hasAsync = document.hasAsyncActions
        let count = document.functions.count
        let emptyPure = [(([Value]) -> Value)?](repeating: nil, count: count)
        let emptyActions = [(([Value], LoomCall) -> Void)?](repeating: nil, count: count)
        let emptySources = [(([Value], LoomCall, @escaping (Value) -> Void) -> () -> Void)?](repeating: nil, count: count)
        var bindings = libraries?.resolve(document, trust: trust) ?? (pure: emptyPure, actions: emptyActions, asyncActions: emptyActions, asyncAllowed: [Bool](repeating: false, count: count), sources: emptySources)
        if !LoomStandardLibrary.scopedPluginQueries.isEmpty {
            for (index, name) in document.functions.enumerated() where bindings.pure[index] != nil {
                guard let query = LoomStandardLibrary.scopedPluginQueries[name] else { continue }
                bindings.pure[index] = { [weak self] args in query(args, self?.delegate) }
            }
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        var resolved = bindings
        if let diagnostics, diagnostics.onEntry != nil {
            let names = document.functions
            for i in names.indices {
                if let body = resolved.pure[i] { resolved.pure[i] = observedPure(body, name: names[i], diagnostics: diagnostics) }
                if let body = resolved.actions[i] { resolved.actions[i] = observedAction(body, name: names[i], diagnostics: diagnostics) }
                if let body = resolved.sources[i] { resolved.sources[i] = observedSource(body, name: names[i], diagnostics: diagnostics) }
            }
        }
        #else
        let resolved = bindings
        #endif
        hostActions = resolved.actions
        if hasAsync {
            let state = ensureAsyncState()
            state.hostAsync = resolved.asyncActions
            state.hostAsyncAllowed = resolved.asyncAllowed
        } else if let state = asyncState {
            state.hostAsync = []
            state.hostAsyncAllowed = []
        }
        hostSources = resolved.sources
        hostEnvironment = HostEnvironment(inner: environment, pure: resolved.pure)
        if sourcesStarted { startSources() }
    }
    public var profiler: LoomProfiler?
    private var storedStats = Stats()
    private var storedLiveElements = 0
    public private(set) var stats: Stats {
        get { storedStats }
        set { storedStats = newValue }
    }
    public private(set) var liveElements: Int {
        get { storedLiveElements }
        set { storedLiveElements = newValue }
    }
    var storedHoverHandlers = false
    var storedScrubHandlers = false
    var storedDropTargets = false
    var storedPressHandlers = false
    var storedPinchHandlers = false
    var storedScrollHandlers = false
    var storedLookHandlers = false
    public private(set) var hoverHandlers: Bool {
        get { storedHoverHandlers }
        set { storedHoverHandlers = newValue }
    }
    public private(set) var scrubHandlers: Bool {
        get { storedScrubHandlers }
        set { storedScrubHandlers = newValue }
    }
    public private(set) var dropTargets: Bool {
        get { storedDropTargets }
        set { storedDropTargets = newValue }
    }
    public private(set) var pressHandlers: Bool {
        get { storedPressHandlers }
        set { storedPressHandlers = newValue }
    }
    public private(set) var pinchHandlers: Bool {
        get { storedPinchHandlers }
        set { storedPinchHandlers = newValue }
    }
    public private(set) var scrollHandlers: Bool {
        get { storedScrollHandlers }
        set { storedScrollHandlers = newValue }
    }
    public private(set) var lookHandlers: Bool {
        get { storedLookHandlers }
        set { storedLookHandlers = newValue }
    }

    public struct Stats {
        public var elements = 0
        public var evaluations = 0
        public var flushes = 0
        public var rowUpdates = 0
    }

    private var changedSlots = SlotSet()

    private func noteChangedSlot(_ slot: Int) {
        var set = SlotSet()
        swap(&set, &changedSlots)
        set.insert(slot)
        swap(&set, &changedSlots)
    }
    private var changedFields: [Int: [String]] = [:]
    private var flushFields: [[String]?] = []
    private var fieldsKnown = false
    private var localPatchLocal = -1
    private var localPatchFields: [String] = []
    private var localPatchWhole = SlotSet()
    private var localPatchRecords: [LocalRecordChange] = []
    private var localReadSummaries: [LocalReadSummary?] = []
    private lazy var argumentReads = LoomArgumentReads(exprs)
    private var refinedDeps: [ExprFieldDeps?] = []
    private var hasFlushListOps = false
    private var boundLists: [ListTarget: [ObjectIdentifier: Element]] = [:]
    private var forEachBindings: [Int32: (target: ListTarget, itemsValueIndex: Int)?] = [:]
    private var listKeyExtractors: [ListTarget: ListKeyExtractor] = [:]
    private var keyIndices: [ListTarget: ChunkedKeyIndex] = [:]
    private var pendingListOps: [ListTarget: PendingListOpBatch] = [:]
    private var flushListOps: [ListTarget: PendingListOpBatch] = [:]
    private var listProjections: [ObjectIdentifier: ListProjection] = [:]
    private static let offMainHubLock = LoomUnfairLock()
    private var _offMainHub: OffMainHub?
    private var offMainMain: OffMainMainState?
    public weak var replacement: LoomRuntime? {
        didSet {
            if replacement != nil {
                retiredForTimers = true
                cancelScheduledActions()
                asyncState?.cancelAll(close: true)
            }
        }
    }

    public func cancelScheduledActions() {
        actionTimers?.cancelAll()
        actionTimers = nil
    }

    private var successor: LoomRuntime? {
        var next = replacement
        while let later = next?.replacement { next = later }
        return next
    }

    private final class SourceToken {
        var live = true
    }

    private struct SourceSubscription {
        var cancel: (() -> Void)?
        var args: [Value] = []
        var token: SourceToken?
    }

    private final class OffMainMainState {
        var tickets: [Int: UInt64] = [:]
        var suppressInvalidation = false
    }

    private final class OffMainSlotState {
        let lock = LoomUnfairLock()
        var shadow: Value = .null
        var synced = false
        var epoch: UInt64 = 0
        var inFlight = 0
    }

    private final class OffMainHub {
        let keyedListSlots: [LoomKeyedListSlot]
        let targetsBySlot: [Int: [LoomKeyedListSlot]]
        private let lock = LoomUnfairLock()
        private var states: [Int: OffMainSlotState] = [:]

        init(document: Document) {
            let slots = document.keyedListSlots
            self.keyedListSlots = slots
            var grouped: [Int: [LoomKeyedListSlot]] = [:]
            for s in slots { grouped[s.slot, default: []].append(s) }
            self.targetsBySlot = grouped
        }

        func state(for slot: Int) -> OffMainSlotState {
            lock.lock()
            if let existing = states[slot] {
                lock.unlock()
                return existing
            }
            let created = OffMainSlotState()
            states[slot] = created
            lock.unlock()
            return created
        }

        func existingState(for slot: Int) -> OffMainSlotState? {
            lock.lock()
            let existing = states[slot]
            lock.unlock()
            return existing
        }
    }

    private func offMainHub() -> OffMainHub {
        LoomRuntime.offMainHubLock.lock()
        if let existing = _offMainHub {
            LoomRuntime.offMainHubLock.unlock()
            return existing
        }
        LoomRuntime.offMainHubLock.unlock()
        let created = OffMainHub(document: document)
        LoomRuntime.offMainHubLock.lock()
        if let existing = _offMainHub {
            LoomRuntime.offMainHubLock.unlock()
            return existing
        }
        _offMainHub = created
        LoomRuntime.offMainHubLock.unlock()
        return created
    }

    public var keyedListSlots: [LoomKeyedListSlot] {
        offMainHub().keyedListSlots
    }
    private var markEpoch: UInt32 = 0
    private var boundaries: [LayoutBoundary] = []
    private var boundaryEpoch: UInt32 = 0
    private var boundaryParent: Element? = nil
    private var boundaryVia: Element? = nil
    private var boundaryFirst: Element? = nil
    private var markCounter: UInt32 = 0
    public var lazyAllowed = true
    public var rowHeightHint: ((_ list: Element, _ item: Value) -> CGFloat?)?
    private var lazyRowResources: LazyRowResources?
    private var lazyLists: [Element] = []
    private var storedLazyListGeneration = 0
    public var lazyListGeneration: Int { storedLazyListGeneration }

    private func editLazyLists(_ body: (inout [Element]) -> Void) {
        var lists: [Element] = []
        swap(&lists, &lazyLists)
        body(&lists)
        swap(&lists, &lazyLists)
        storedLazyListGeneration &+= 1
    }

    public var lazyForEaches: [Element] {
        pruneLazyLists()
        return lazyLists
    }

    private func pruneLazyLists() {
        guard let r = root else { return editLazyLists { $0.removeAll() } }
        let lists = lazyLists
        var kept: [Element] = []
        var removed = false
        for list in lists {
            var x = list
            while let p = x.parent { x = p }
            if x === r { kept.append(list) } else { removed = true }
        }
        if removed { editLazyLists { $0 = kept } }
    }

    package var hasLazyRowResources: Bool { lazyRowResources?.isActive == true }
    package var hasPendingLazyRowRemovals: Bool { lazyRowResources?.removals.isEmpty == false }
    package var isPreparingLazyRowResource: Bool { lazyRowResources?.preparing == true }

    package func bindLazyRowResources(to list: Element, prepare: @escaping (LoomLazyRowLifetime, Value) -> Void,
                                      retire: @escaping (LoomLazyRowLifetime) -> Void) -> Bool {
        precondition(Thread.isMainThread)
        guard !isPreparingLazyRowResource, trust == .app, lazyAllowed, list.isLazy, list.children.isEmpty,
              lazyForEaches.contains(where: { $0 === list }) else { return false }
        let node = nodes[Int(list.node)]
        guard supportsLazyRowResourceKey(node) else { return false }
        let resources = lazyRowResources ?? LazyRowResources()
        let id = ObjectIdentifier(list)
        guard resources.bindings[id] == nil else { return false }
        resources.bindings[id] = LazyRowResources.Binding(prepare: prepare, retire: retire)
        lazyRowResources = resources
        if rowHeightHint != nil, list.rowCount > 0 {
            list.rowHeights = hintedHeights(list, forEachItems(list, node: node))
            list.offsetsValid = false
            mark(list, .layout)
        }
        return true
    }

    private func supportsLazyRowResourceKey(_ node: Node) -> Bool {
        guard let key = node.prop(.key) else { return true }
        switch key {
        case .constant:
            return true
        case let .expr(index):
            let item = Int32(node.locals)
            return exprs[Int(index)].code.allSatisfy { instruction in
                switch instruction {
                case let .local(slot): return slot == item
                case .slot, .call, .host, .apply, .each: return false
                default: return true
                }
            }
        default:
            return false
        }
    }

    package func tracksLazyRowRemoval(_ root: Element) -> Bool {
        lazyRowResources?.removals[ObjectIdentifier(root)] != nil
    }

    @discardableResult
    package func mergeLazyRowRemovals(into removed: inout [Element]) -> Bool {
        guard let resources = lazyRowResources, !resources.removals.isEmpty else { return false }
        let count = removed.count
        let present = Set(removed.map { ObjectIdentifier($0) })
        for (id, removal) in resources.removals where !present.contains(id) {
            removed.append(removal.root)
        }
        return removed.count != count
    }

    package func finishLazyRowRemovals(_ removed: [Element]) {
        guard let resources = lazyRowResources, !resources.removals.isEmpty, !removed.isEmpty else { return }
        precondition(Thread.isMainThread)
        let retiring = removed.compactMap { resources.removals.removeValue(forKey: ObjectIdentifier($0)) }
        guard !retiring.isEmpty else { return }
        resources.retiringBatches += 1
        defer {
            resources.retiringBatches -= 1
            if lazyRowResources === resources, !resources.isActive { lazyRowResources = nil }
        }
        for removal in retiring {
            for lease in removal.leases { lease.end() }
        }
    }

    @discardableResult
    package func endLazyRowResources(detach: (Element) -> Void) -> Bool {
        guard let resources = lazyRowResources, resources.isActive, !resources.preparing else { return false }
        precondition(Thread.isMainThread)
        lazyRowResources = nil
        detach(root)
        for removal in resources.removals.values { detach(removal.root) }
        for removal in resources.removals.values {
            for lease in removal.leases { lease.end() }
        }
        for lease in resources.live.values { lease.end() }
        return true
    }

    @discardableResult
    public func realize(_ e: Element, row i: Int) -> Element? {
        guard !isPreparingLazyRowResource, let count = e.lazyRows?.count, i >= 0, i < count else { return nil }
        if let r = e.lazyRows?[i] { return r }
        if trust < .app, exceeded != nil || liveElements >= maximumElements {
            if exceeded == nil { exceeded = "more than \(maximumElements) elements" }
            return nil
        }
        let node = nodes[Int(e.node)]
        guard let item = forEachItem(e, node: node, at: i) else { return nil }
        meterEnter()
        defer { meterLeave() }
        let row = makeRow(e, node: node, item: item, index: i, resources: lazyRowResources)
        if let span = e.insertedSpan, span.contains(i) { row.dirty.insert(.inserted) }
        e.setLazyRow(i, row)
        var children: [Element] = []
        swap(&children, &e.storedChildren)
        children.append(row)
        swap(&children, &e.storedChildren)
        mark(e, .children, sameRowOrder: true)
        addDepsUp(e, from: row)
        return row
    }

    package func textProjectionSlots(for list: Element) -> [Int] {
        var dependencies = SlotSet()
        var visited = Set<Int32>()
        func node(_ index: Int32, children: Bool) {
            guard nodes.indices.contains(Int(index)), visited.insert(index).inserted else { return }
            for prop in nodes[Int(index)].props {
                switch prop.value {
                case let .expr(index): dependencies.formUnion(exprs[Int(index)].deps)
                case let .binding(index) where prop.key != .scrollBinding && prop.key != .geometryBinding: dependencies.insert(Int(index))
                default: break
                }
            }
            if children { for child in nodes[Int(index)].children { node(child, children: true) } }
        }
        node(list.node, children: true)
        var parent = list.parent
        while let ancestor = parent {
            node(ancestor.node, children: false)
            parent = ancestor.parent
        }
        return dependencies.slots.filter { slots.indices.contains($0) }
    }

    package func projectLazyRow(_ list: Element, index: Int, environment: LoomEnvironment, maximumElements: Int) -> (runtime: LoomRuntime, row: Element)? {
        guard trust == .app, !hasPendingChanges, !hasPendingLazyRowRemovals, !hasLazyRowResources,
              list.isLazy, index >= 0, index < list.rowCount, let parent = list.layoutParent, parent.kind == .list, !list.isLazyGrid else { return nil }
        let node = nodes[Int(list.node)]
        let value = structuralValue(list, node, .items)
        let mapped = list.displayOrder.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? index
        guard let item = item(of: value, at: mapped) else { return nil }
        var projectionDocument = document
        projectionDocument.nodes.append(Node(kind: .list, props: [Prop(.spacing, .constant(.int(0)))]))
        projectionDocument.root = Int32(projectionDocument.nodes.count - 1)
        let initialState = Dictionary(uniqueKeysWithValues: zip(document.state.map(\.name), slots))
        let projection = LoomRuntime(document: projectionDocument, initialState: initialState, lazy: false, trust: .user, maximumElements: maximumElements)
        guard projection.exceeded == nil else { return nil }
        projection.hostEnvironment = nil
        projection.environment = environment
        let projectedList = Element(node: list.node, kind: .group, scope: LocalScope.make(list.scope))
        projectedList.storedStyle.font = list.effectiveFont
        projectedList.storedStyle.fontSet = true
        projectedList.storedStyle.foreground = list.effectiveForeground
        projection.root.children = [projectedList]
        projectedList.parent = projection.root
        projection.meterEnter()
        let row = projection.makeRow(projectedList, node: node, item: item, index: index)
        projection.meterLeave()
        projectedList.children = [row]
        projection.recomputeSubtree(projectedList)
        projection.recomputeSubtree(projection.root)
        guard projection.exceeded == nil else { return nil }
        return (projection, row)
    }

    public func endInsertions() {
        pruneLazyLists()
        for fe in lazyLists {
            guard fe.insertedSpan != nil else { continue }
            fe.insertedSpan = nil
        }
    }

    public func unrealize(_ e: Element, row i: Int) {
        guard !isPreparingLazyRowResource, let count = e.lazyRows?.count, i >= 0, i < count, let row = e.lazyRows?[i] else { return }
        e.setLazyRow(i, nil)
        let n = e.children.count
        var a = 0, b = n - 1
        var children: [Element] = []
        swap(&children, &e.storedChildren)
        while a <= b {
            if children[a] === row { children.remove(at: a); break }
            if children[b] === row { children.remove(at: b); break }
            a += 1
            b -= 1
        }
        swap(&children, &e.storedChildren)
        remove(row)
        mark(e, .children, sameRowOrder: true)
    }
    private var selectors: [Int: [Value: [ObjectIdentifier: Element]]] = [:]
    private var selectorSeen: [Int: Value] = [:]
    private var pending = UpdateResult()
    private var pendingAnimation: Double = 0
    private var pendingAnimationCurve: LoomCurve?
    private let exprs: [Expr]
    private var fusedExprs: [Expr] = []
    private var fuseState: [UInt8] = []
    private var propPlans: [NodePropPlan?] = []

    private struct PropPlan {
        let key: PropKey
        let binding: Bool
        let source: Int32
    }

    private final class StaticStyle {
        let style: Style
        init(_ style: Style) { self.style = style }
    }

    private final class NodePropPlan {
        static let empty = NodePropPlan()
        let dynamic: [PropPlan]
        let deps: SlotSet
        let selectors: [(slot: Int, key: Operand)]
        let usesLocals: Bool
        let mayPaint: Bool
        let staticPrefix: Int
        let staticStyle: StaticStyle?

        init(dynamic: [PropPlan] = [], deps: SlotSet = .empty, selectors: [(slot: Int, key: Operand)] = [],
             usesLocals: Bool = false, mayPaint: Bool = false, staticPrefix: Int = 0, staticStyle: StaticStyle? = nil) {
            self.dynamic = dynamic
            self.deps = deps
            self.selectors = selectors
            self.usesLocals = usesLocals
            self.mayPaint = mayPaint
            self.staticPrefix = staticPrefix
            self.staticStyle = staticStyle
        }

        func sharing(_ style: Style) -> NodePropPlan {
            NodePropPlan(dynamic: dynamic, deps: deps, selectors: selectors, usesLocals: usesLocals, mayPaint: mayPaint,
                         staticPrefix: staticPrefix, staticStyle: StaticStyle(style))
        }
    }

    @inline(__always)
    private func propPlan(_ n: Int) -> NodePropPlan {
        if n < propPlans.count, let plan = propPlans[n] { return plan }
        return buildPropPlan(n)
    }

    @inline(__always)
    private func initialPropPlan(_ n: Int) -> NodePropPlan {
        guard n < propPlans.count, let plan = propPlans[n] else { return buildPropPlan(n) }
        return plan.staticPrefix > 0 && plan.staticStyle == nil ? buildStaticStyle(n, plan) : plan
    }

    @inline(never)
    private func buildStaticStyle(_ n: Int, _ plan: NodePropPlan) -> NodePropPlan {
        var style = Style()
        for p in nodes[n].props.prefix(plan.staticPrefix) {
            guard case let .constant(v) = p.value else { continue }
            switch p.key {
            case .condition, .items, .key: continue
            default: style.apply(p.key, v)
            }
        }
        if style.alignCode == Style.alignUnparsed { style.cacheAlignCode(Style.alignCode(style.align)) }
        let shared = plan.sharing(style)
        var plans: [NodePropPlan?] = []
        swap(&plans, &propPlans)
        plans[n] = shared
        swap(&plans, &propPlans)
        return shared
    }

    @inline(never)
    private func shareStaticStyle(_ e: Element, _ plan: NodePropPlan) -> Int {
        guard let shared = plan.staticStyle else { return -1 }
        e.storedStyle = shared.style
        return plan.staticPrefix - 1
    }

    private static func staticPrefix(_ node: Node) -> Int {
        guard node.kind != .bind else { return 0 }
        var count = 0, applied = 0
        scan: for p in node.props {
            guard case .constant = p.value else { break }
            switch p.key {
            case .loadMore, .tooltip, .binding, .svg, .scrollBinding, .geometryBinding: break scan
            case .condition, .items, .key: break
            default: applied += 1
            }
            count += 1
        }
        return applied > 0 ? count : 0
    }

    var staticStyleCount: Int { propPlans.reduce(0) { $0 + ($1?.staticStyle == nil ? 0 : 1) } }

    @inline(never)
    private func buildPropPlan(_ n: Int) -> NodePropPlan {
        let node = nodes[n]
        var dynamic: [PropPlan] = []
        var deps = SlotSet()
        var selectors: [(slot: Int, key: Operand)] = []
        var usesLocals = false
        var mayPaint = false
        for p in node.props {
            switch p.value {
            case let .expr(x):
                dynamic.append(PropPlan(key: p.key, binding: false, source: x))
                let ex = exprs[Int(x)]
                usesLocals = usesLocals || ex.usesLocals
                if node.kind != .bind, let selector = ex.selector, ex.deps.isOnly(selector.slot) {
                    selectors.append(selector)
                } else {
                    deps.formUnion(ex.deps)
                }
                switch p.key {
                case .background, .borderWidth, .opacity, .shadow, .scale, .rotation, .offsetX, .offsetY, .zIndex: mayPaint = true
                default: break
                }
            case let .binding(slot) where node.kind != .bind:
                dynamic.append(PropPlan(key: p.key, binding: true, source: slot))
                deps.insert(Int(slot))
            default: break
            }
        }
        let prefix = sharesStaticStyles ? LoomRuntime.staticPrefix(node) : 0
        let plan = dynamic.isEmpty && prefix == 0 ? NodePropPlan.empty :
            NodePropPlan(dynamic: dynamic, deps: deps, selectors: selectors, usesLocals: usesLocals, mayPaint: mayPaint, staticPrefix: prefix)
        var plans: [NodePropPlan?] = []
        swap(&plans, &propPlans)
        if plans.isEmpty { plans = [NodePropPlan?](repeating: nil, count: nodes.count) }
        plans[n] = plan
        swap(&plans, &propPlans)
        return plan
    }
    private let nodes: [Node]
    private let sharesStaticStyles: Bool
    private var treeState: [UInt8] = []

    private func setTreeState(_ i: Int, _ v: UInt8) {
        var states: [UInt8] = []
        swap(&states, &treeState)
        states[i] = v
        swap(&states, &treeState)
    }
    private var trees: [FastTree?] = []
    @inline(never)
    private func buildTree(_ i: Int) -> FastTree? {
        setTreeState(i, LoomRuntime.treeNone)
        guard case .none = exprs[i].fast, let t = FastTree.build(exprs[i].code) else { return nil }
        if trees.isEmpty { trees = [FastTree?](repeating: nil, count: exprs.count) }
        trees[i] = t
        setTreeState(i, LoomRuntime.treeReady)
        return t
    }

    private static let treeWarm = 256
    private static let fuseAfter: UInt8 = 16

    private func noteInterpreted(_ i: Int) {
        if fuseState.isEmpty { fuseState = [UInt8](repeating: 0, count: exprs.count) }
        let state = fuseState[i]
        guard state < LoomRuntime.fuseAfter else { return }
        if state + 1 == LoomRuntime.fuseAfter { fuse(from: i) } else { fuseState[i] = state + 1 }
    }

    @inline(never)
    private func fuse(from root: Int) {
        if fuseState.isEmpty { fuseState = [UInt8](repeating: 0, count: exprs.count) }
        var pending = [root]
        while let i = pending.popLast() {
            guard exprs.indices.contains(i), fuseState[i] != LoomRuntime.treeReady else { continue }
            fuseState[i] = LoomRuntime.treeReady
            if fusedExprs.isEmpty { fusedExprs = exprs }
            fusedExprs[i] = exprs[i].fusing()
            for c in exprs[i].callees() { pending.append(c.index) }
        }
    }
    private static let treeAfter: UInt8 = 8
    private static let treeReady: UInt8 = 254
    private static let treeNone: UInt8 = 255
    private var kernelState: [UInt8] = []
    private var kernels: [Kernel?] = []
    private static let kernelAfter: UInt8 = 16
    private static let kernelSpeculative: UInt8 = 252
    private static let kernelPlain: UInt8 = 253

    @inline(__always)
    private func kernel(_ i: Int) -> Kernel? {
        guard compiledTiers, i >= 0, i < exprs.count, exprs[i].compiles else { return nil }
        if kernelState.count != exprs.count { kernelState = [UInt8](repeating: 0, count: exprs.count) }
        let state = kernelState[i]
        if state == LoomRuntime.kernelSpeculative || state == LoomRuntime.kernelPlain { return i < kernels.count ? kernels[i] : nil }
        if state >= LoomRuntime.treeNone { return nil }
        if state + 1 < LoomRuntime.kernelAfter {
            kernelState[i] = state + 1
            return nil
        }
        return buildKernel(i, speculate: true)
    }

    @inline(never)
    private func buildKernel(_ i: Int, speculate: Bool) -> Kernel? {
        kernelState[i] = LoomRuntime.treeNone
        guard let k = Kernel.build(i, exprs, speculate: speculate) else { return nil }
        if kernels.count != exprs.count { kernels = [Kernel?](repeating: nil, count: exprs.count) }
        kernels[i] = k
        kernelState[i] = speculate ? LoomRuntime.kernelSpeculative : LoomRuntime.kernelPlain
        return k
    }

    @inline(never)
    private func kernelMissed(_ i: Int, _ k: Kernel) {
        guard k.deopts >= 8, k.deopts * 4 >= k.runs else { return }
        kernels[i] = nil
        if kernelState[i] == LoomRuntime.kernelSpeculative {
            _ = buildKernel(i, speculate: false)
        } else {
            kernelState[i] = LoomRuntime.treeNone
        }
    }

    var compiledTiers = true
    private var inPlaceState: [UInt8] = []
    private(set) var inPlaceKernels: [Int32: Kernel] = [:]

    @inline(__always)
    private func assign(_ s: Int32, _ e: Int32, _ locals: [Value]) {
        if trust == .app, compiledTiers, assignInPlace(s, e, locals) { return }
        set(slot: Int(s), eval(e, locals))
    }

    private func assignInPlace(_ s: Int32, _ e: Int32, _ locals: [Value]) -> Bool {
        let i = Int(e)
        guard i >= 0, i < exprs.count, s >= 0, Int(s) < slots.count else { return false }
        if inPlaceState.count != exprs.count { inPlaceState = [UInt8](repeating: 0, count: exprs.count) }
        let state = inPlaceState[i]
        if state == LoomRuntime.treeNone { return false }
        if state == 0 {
            let code = exprs[i].code
            guard code.count == 2, case .slot(s) = code[0], case .each(.map, _, _) = code[1] else {
                inPlaceState[i] = LoomRuntime.treeNone
                return false
            }
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil { return false }
        #endif
        guard !isPreparingLazyRowResource, case .list = slots[Int(s)] else { return false }
        if state < LoomRuntime.kernelAfter {
            inPlaceState[i] = state + 1
            return false
        }
        if state == LoomRuntime.kernelAfter {
            inPlaceState[i] = LoomRuntime.treeNone
            guard let k = Kernel.buildInPlace(i, exprs, slot: s) else { return false }
            k.scratch = KLoopRun(limit: 0, start: 0)
            inPlaceKernels[e] = k
            inPlaceState[i] = LoomRuntime.kernelSpeculative
        }
        guard let k = inPlaceKernels[e], let r = k.scratch else { return false }
        r.reset()
        var taken = Value.null
        swap(&taken, &slots[Int(s)])
        guard case var .list(items) = taken else {
            slots[Int(s)] = taken
            return false
        }
        taken = .null
        let start = VM.stepLimit - Swift.max(VM.stepLimit, LoomRuntimeLimits.appExpressionSteps)
        var steps = start
        let env = hostEnvironment ?? environment
        let ok = k.runInPlace(&items, slots, ValueBuffer(locals), env, exprs, &steps, r)
        slots[Int(s)] = .list(items)
        stats.evaluations += 1
        guard ok else {
            if k.deopts >= 8, k.deopts * 4 >= k.runs {
                inPlaceKernels[e] = nil
                inPlaceState[i] = LoomRuntime.treeNone
            }
            return false
        }
        work += steps - start
        if r.changed { noteListEdit(Int(s)) }
        return true
    }

    private var loopState: [UInt8] = []
    private(set) var loopKernels: [Int32: KLoop] = [:]

    @inline(__always)
    private func runLoopKernel(_ action: Int32, _ locals: inout [Value]) {
        let a = Int(action)
        guard a >= 0, a < document.actions.count else { return }
        if loopState.count != document.actions.count { loopState = [UInt8](repeating: 0, count: document.actions.count) }
        let state = loopState[a]
        if state == LoomRuntime.treeNone { return }
        enterLoopKernel(a, state, &locals)
    }

    @inline(never)
    private func enterLoopKernel(_ a: Int, _ state: UInt8, _ locals: inout [Value]) {
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil { return }
        #endif
        if isPreparingLazyRowResource { return }
        if state == 0 {
            loopState[a] = KLoop.header(document.actions, a) == nil ? LoomRuntime.treeNone : 1
            return
        }
        if state < LoomRuntime.kernelAfter {
            loopState[a] = state + 1
            return
        }
        if state == LoomRuntime.kernelAfter {
            guard buildLoopKernel(a, locals, speculate: true) else { return }
        }
        guard let loop = loopKernels[Int32(a)] else { return }
        guard loop.localCount <= LoomRuntimeLimits.actionLocals else { return }
        while locals.count < loop.localCount { locals.append(.null) }
        let r = KLoopRun(limit: LoomRuntime.actionStepLimit - actionSteps, start: VM.stepLimit - Swift.max(VM.stepLimit, LoomRuntimeLimits.appExpressionSteps))
        let env = hostEnvironment ?? environment
        let program = exprs
        var taken: [Value] = []
        swap(&taken, &slots)
        let ok = loop.run(&taken, &locals, env, program, r)
        swap(&taken, &slots)
        actionSteps += r.asteps
        work += r.work
        stats.evaluations += r.iterations
        for s in r.dirty { noteListEdit(Int(s)) }
        if !ok, loop.deopts >= 8, loop.deopts * 4 >= loop.runs {
            loopKernels[Int32(a)] = nil
            if loopState[a] == LoomRuntime.kernelSpeculative {
                _ = buildLoopKernel(a, locals, speculate: false)
            } else {
                loopState[a] = LoomRuntime.treeNone
            }
        }
    }

    private func buildLoopKernel(_ a: Int, _ locals: [Value], speculate: Bool) -> Bool {
        loopState[a] = LoomRuntime.treeNone
        guard let loop = KLoop.build(a, document.actions, exprs, locals, slots, speculate: speculate) else { return false }
        loopKernels[Int32(a)] = loop
        loopState[a] = speculate ? LoomRuntime.kernelSpeculative : LoomRuntime.kernelPlain
        return true
    }

    private func noteListEdit(_ slot: Int) {
        guard slot >= 0, slot < slots.count else { return }
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }
        let wasClean = changedSlots.isEmpty
        changedFields[slot] = nil
        invalidateListState(slot: slot, fields: nil)
        noteChangedSlot(slot)
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
    }

    @inline(__always)
    private func runKernel(_ i: Int, _ locals: ValueBuffer, allowance: Int) -> Value? {
        guard let k = kernel(i) else { return nil }
        let start = VM.stepLimit - Swift.max(VM.stepLimit, allowance)
        var steps = start
        if let r = k.run(slots, locals, hostEnvironment ?? environment, fusedExprs.isEmpty ? exprs : fusedExprs, &steps) {
            work += steps - start
            return r
        }
        kernelMissed(i, k)
        return nil
    }

    private let maximumElements: Int

    public convenience init(document: Document, environment: LoomEnvironment? = nil, initialState: [String: Value] = [:], lazy: Bool = true, libraries: LoomLibraries? = nil, trust: LoomTrust = .untrusted, maximumElements: Int = LoomRuntimeLimits.elements, profiler: LoomProfiler? = nil) {
        self.init(document: document, environment: environment, initialState: initialState, lazy: lazy, libraries: libraries, trust: trust, sharesStaticStyles: true, maximumElements: maximumElements, profiler: profiler)
    }

    init(document: Document, environment: LoomEnvironment? = nil, initialState: [String: Value] = [:], lazy: Bool = true, libraries: LoomLibraries? = nil, trust: LoomTrust = .untrusted, sharesStaticStyles: Bool, maximumElements: Int = LoomRuntimeLimits.elements, profiler: LoomProfiler? = nil) {
        self.maximumElements = min(max(1, maximumElements), LoomRuntimeLimits.elements)
        self.profiler = profiler
        self.sharesStaticStyles = sharesStaticStyles
        self.document = document
        self.libraries = libraries
        storedTrust = trust
        self.lazyAllowed = lazy
        self.exprs = document.exprs
        self.nodes = document.nodes
        self.hasPagers = document.nodes.contains { $0.kind == .hscroll && $0.prop(.pager) != nil }
        self.declinesFocus = document.nodes.contains { $0.prop(.takesFocus) != nil }
        var hasLoadMore = false
        var hasGeometryBindings = false
        var hasBlocksPaging = false
        var hasSwallowsScroll = false
        for node in document.nodes {
            for p in node.props {
                switch p.key {
                case .loadMore: hasLoadMore = true
                case .scrollBinding, .geometryBinding: hasGeometryBindings = true
                case .blocksPaging: hasBlocksPaging = true
                case .swallowsScroll: hasSwallowsScroll = true
                default: break
                }
            }
        }
        self.hasLoadMore = hasLoadMore
        self.hasGeometryBindings = hasGeometryBindings
        self.hasBlocksPaging = hasBlocksPaging
        self.hasSwallowsScroll = hasSwallowsScroll
        self.environment = environment
        self.slots = document.state.map { initialState[$0.name] ?? $0.initial }
        if trust < .app { resetSlotLimits() }
        resolveHost()
        meterEnter()
        self.root = instantiate(document.root, scope: LocalScope.empty, parent: nil)
        meterLeave()
        isBuildingInitialTree = false
        var fresh = UpdateResult()
        swap(&fresh, &pending)
        pending.needsLayout = true
    }

    private func resetSlotLimits() {
        remainingStateBytes = LoomRuntimeLimits.stateBytes
        slotSizes = []
        for i in slots.indices {
            let size: Int
            if let admitted = LoomRuntimeLimits.externalSize(slots[i], byteLimit: remainingStateBytes) {
                size = admitted
            } else {
                slots[i] = .null
                size = 0
                exceeded = "state memory limit"
            }
            remainingStateBytes -= size
            slotSizes.append(size)
        }
    }

    public func value(of name: String) -> Value? {
        document.slot(named: name).map { slots[$0] }
    }

    public func set(_ name: String, _ value: Value) {
        if let s = document.slot(named: name) { set(slot: s, value) }
    }

    public func set(_ name: String, _ value: Value, animation: Double) {
        guard let s = document.slot(named: name) else { return }
        if animation > 0 { pendingAnimation = max(pendingAnimation, animation) }
        set(slot: s, value)
    }

    public func animateNextFlush(_ duration: Double, curve: LoomCurve? = nil) {
        guard duration.isFinite, duration > 0 else { return }
        pendingAnimation = max(pendingAnimation, duration)
        if let curve { pendingAnimationCurve = curve }
    }

    public func setKeyedListSnapshot(_ name: String, _ value: Value) {
        guard let slot = document.slot(named: name) else { return }
        guard LoomListOps.enabled, let targets = offMainHub().targetsBySlot[slot] else {
            set(slot: slot, value)
            return
        }
        switch LoomOffMainListDiffer.diffSlot(old: slots[slot], new: value, targets: targets, exprs: exprs) {
        case .unchanged:
            break
        case .full:
            set(slot: slot, value)
        case let .delta(delta):
            if !delta.fieldPatches.isEmpty { applyRecordFields(slot: slot, patches: delta.fieldPatches) }
            for (field, ops) in delta.listOps { applyListOps(slot: slot, field: field, ops) }
        }
    }

    public func publish(_ name: String, _ value: Value) {
        guard let s = document.slot(named: name) else { return }
        publish(slot: s, value)
    }

    public func publish(slot: Int, _ value: Value) {
        if Thread.isMainThread {
            set(slot: slot, value)
        } else {
            publishOffMain(slot: slot, value, notifyChange: false)
        }
    }

    private func publishOffMain(slot: Int, _ value: Value, notifyChange: Bool, token: SourceToken? = nil) {
        guard slot >= 0, slot < document.state.count else { return }
        guard LoomListOps.enabled, LoomListOps.offMain, let targets = offMainHub().targetsBySlot[slot], !targets.isEmpty else {
            DispatchQueue.main.async { [self] in
                if token?.live == false { return }
                if let successor {
                    if !notifyChange { successor.set(document.state[slot].name, value) }
                    return
                }
                if notifyChange { deliver(slot, value) } else { set(slot: slot, value) }
            }
            return
        }
        let state = offMainHub().state(for: slot)
        state.lock.lock()
        let base = state.synced ? state.shadow : nil
        let baseEpoch = state.epoch
        state.lock.unlock()
        var delivery = LoomSlotDelivery.full(value)
        if let base { delivery = LoomOffMainListDiffer.diffSlot(old: base, new: value, targets: targets, exprs: exprs) }
        state.lock.lock()
        if state.epoch != baseEpoch || !state.synced { delivery = .full(value) }
        if case .unchanged = delivery {
            state.lock.unlock()
            return
        }
        let expected = state.epoch
        let dropValue = state.shadow
        state.shadow = value
        state.synced = true
        state.epoch &+= 1
        if state.epoch == 0 { state.epoch = 1 }
        let ticket = state.epoch
        state.inFlight += 1
        state.lock.unlock()
        _ = dropValue
        DispatchQueue.main.async { [self] in
            applyOffMain(slot: slot, state: state, delivery: delivery, value: value, expected: expected, ticket: ticket, notifyChange: notifyChange, token: token)
        }
    }

    private func applyOffMain(slot: Int, state: OffMainSlotState, delivery: LoomSlotDelivery, value: Value, expected: UInt64, ticket: UInt64, notifyChange: Bool, token: SourceToken?) {
        if token?.live == false || successor != nil {
            state.lock.lock()
            state.inFlight -= 1
            state.lock.unlock()
            if !notifyChange, let successor { successor.set(document.state[slot].name, value) }
            return
        }
        let mainState: OffMainMainState
        if let existing = offMainMain {
            mainState = existing
        } else {
            let created = OffMainMainState()
            offMainMain = created
            mainState = created
        }
        var changed = false
        let prevSuppress = mainState.suppressInvalidation
        mainState.suppressInvalidation = true
        switch delivery {
        case .unchanged:
            break
        case let .full(value):
            changed = set(slot: slot, value)
            mainState.tickets[slot] = ticket
            state.lock.lock()
            state.inFlight -= 1
            if state.epoch == ticket { state.synced = true }
            state.lock.unlock()
        case let .delta(delta):
            if mainState.tickets[slot] == expected {
                if !delta.fieldPatches.isEmpty {
                    if applyRecordFields(slot: slot, patches: delta.fieldPatches) { changed = true }
                }
                for (field, ops) in delta.listOps where !ops.isEmpty {
                    if applyListOps(slot: slot, field: field, ops) { changed = true }
                }
                mainState.tickets[slot] = ticket
                state.lock.lock()
                state.inFlight -= 1
                state.lock.unlock()
            } else {
                var resync: Value? = nil
                state.lock.lock()
                state.inFlight -= 1
                if state.epoch == ticket {
                    resync = state.shadow
                    state.synced = true
                }
                state.lock.unlock()
                if let resync {
                    changed = set(slot: slot, resync)
                    mainState.tickets[slot] = ticket
                }
            }
        }
        mainState.suppressInvalidation = prevSuppress
        if mainState.tickets[slot] == ticket {
            var released = slots[slot]
            state.lock.lock()
            if state.epoch == ticket { swap(&released, &state.shadow) }
            state.lock.unlock()
            _ = released
        }
        if changed && notifyChange && runsChange && slot < document.state.count {
            handle("change", [.string(document.state[slot].name)])
        }
    }

    private func invalidateOffMainSlot(_ slot: Int, _ mainState: OffMainMainState) {
        mainState.tickets[slot] = 0
        LoomRuntime.offMainHubLock.lock()
        let hub = _offMainHub
        LoomRuntime.offMainHubLock.unlock()
        guard let state = hub?.existingState(for: slot) else { return }
        var drop: Value = .null
        state.lock.lock()
        state.synced = false
        if state.inFlight == 0 {
            drop = state.shadow
            state.shadow = .null
        }
        state.lock.unlock()
        if case let .list(l) = drop, l.count >= LazyEdit.discardMinimum {
            LazyEdit.discard(l)
        } else if case let .record(r) = drop {
            for v in r.values {
                if case let .list(l) = v, l.count >= LazyEdit.discardMinimum {
                    LazyEdit.discard(l)
                }
            }
        }
    }

    @discardableResult
    func applyRecordFields(slot: Int, patches: [(field: String, value: Value)]) -> Bool {
        guard slot >= 0, slot < slots.count, !patches.isEmpty else { return false }
        var slotVal = Value.null
        swap(&slotVal, &slots[slot])
        guard case var .record(rec) = slotVal else {
            swap(&slotVal, &slots[slot])
            return false
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        let previous = diagnostics?.onEntry == nil ? nil : slotVal
        #endif
        slotVal = .null
        var changedKeysList: [String] = []
        changedKeysList.reserveCapacity(patches.count)
        for (field, value) in patches {
            if let existing = rec[field], LazyEdit.same(existing, value) { continue }
            rec[field] = value
            changedKeysList.append(field)
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        if !changedKeysList.isEmpty, let previous { observeState(slot, .record(rec), replacing: previous) }
        #endif
        slots[slot] = .record(rec)
        guard !changedKeysList.isEmpty else { return false }
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }
        let wasClean = changedSlots.isEmpty
        if changedSlots.contains(slot) {
            if var pending = changedFields[slot] {
                for f in changedKeysList where !pending.contains(f) { pending.append(f) }
                changedFields[slot] = pending
            }
        } else {
            changedFields[slot] = changedKeysList
        }
        invalidateListState(slot: slot, fields: changedKeysList)
        noteChangedSlot(slot)
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
        return true
    }

    @discardableResult
    public func set(slot: Int, _ value: Value) -> Bool {
        guard !isPreparingLazyRowResource, slot >= 0, slot < slots.count else { return false }
        var size: Int?
        if trust < .app {
            guard !running || lastActionError == nil else { return false }
            let available = remainingStateBytes + slotSizes[slot]
            guard let measured = LoomRuntimeLimits.externalSize(value, byteLimit: available) else {
                if running { lastActionError = "state memory limit" }
                return false
            }
            size = measured
        }
        let fields: [String]?
        if case let .record(old) = slots[slot], case let .record(new) = value {
            if old.sameStorage(as: new) { return false }
            let keys = LoomRuntime.changedKeys(old, new)
            guard !keys.isEmpty else { return false }
            fields = keys
        } else if case let .list(old) = slots[slot], case let .list(new) = value {
            if LazyEdit.sameListStorage(old, new) { return false }
            guard old != new else { return false }
            fields = nil
        } else {
            guard slots[slot] != value else { return false }
            fields = nil
        }
        if let size {
            remainingStateBytes += slotSizes[slot] - size
            slotSizes[slot] = size
        }
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }
        let wasClean = changedSlots.isEmpty
        if changedSlots.contains(slot) {
            if let fields, var pending = changedFields[slot] {
                for f in fields where !pending.contains(f) { pending.append(f) }
                changedFields[slot] = pending
            } else {
                changedFields[slot] = nil
            }
        } else {
            changedFields[slot] = fields
        }
        invalidateListState(slot: slot, fields: fields)
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil { observeState(slot, value, replacing: slots[slot]) }
        #endif
        slots[slot] = value
        noteChangedSlot(slot)
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
        return true
    }

    private func invalidateListState(slot: Int, fields: [String]?) {
        if !pendingListOps.isEmpty {
            let drop = pendingListOps.keys.filter { $0.matches(slot: slot, fields: fields) }
            for t in drop {
                pendingListOps.removeValue(forKey: t)
                clearBoundListValues(for: t)
            }
        }
        if !keyIndices.isEmpty {
            let drop = keyIndices.keys.filter { $0.matches(slot: slot, fields: fields) }
            for t in drop { keyIndices.removeValue(forKey: t) }
        }
    }

    private func clearBoundListValues(for target: ListTarget) {
        guard let bound = boundLists[target] else { return }
        for fe in bound.values {
            if let binding = forEachBinding(fe.node), binding.itemsValueIndex < fe.values.count {
                fe.setValue(binding.itemsValueIndex, .null)
            }
        }
    }

    private func setBoundListValues(for target: ListTarget, to value: Value) {
        guard let bound = boundLists[target] else { return }
        for fe in bound.values {
            if let binding = forEachBinding(fe.node), binding.itemsValueIndex < fe.values.count {
                fe.setValue(binding.itemsValueIndex, value)
            }
        }
    }

    private func forEachBinding(_ nodeId: Int32) -> (target: ListTarget, itemsValueIndex: Int)? {
        if let cached = forEachBindings[nodeId] { return cached }
        let node = nodes[Int(nodeId)]
        var found: (target: ListTarget, itemsValueIndex: Int)? = nil
        if node.kind == .forEach {
            var slot = 0
            for p in node.props {
                switch p.value {
                case let .expr(x):
                    if p.key == .items, let target = ListTarget.from(expr: exprs[Int(x)]) {
                        found = (target, slot)
                    }
                    slot += 1
                case .binding:
                    slot += 1
                default:
                    break
                }
            }
        }
        forEachBindings[nodeId] = found
        return found
    }

    private func keyExtractor(for target: ListTarget) -> ListKeyExtractor {
        if let ex = listKeyExtractors[target] { return ex }
        if let fe = boundLists[target]?.values.first {
            let result = ListKeyExtractor.from(node: nodes[Int(fe.node)], exprs: exprs)
            listKeyExtractors[target] = result
            return result
        }
        var found: ListKeyExtractor? = nil
        for (idx, node) in nodes.enumerated() where node.kind == .forEach {
            guard let binding = forEachBinding(Int32(idx)), binding.target == target else { continue }
            found = ListKeyExtractor.from(node: node, exprs: exprs)
            break
        }
        let result = found ?? .field(LoomFieldSite.make("id"))
        listKeyExtractors[target] = result
        return result
    }

    @discardableResult
    public func setListSnapshot(_ slotName: String, previous: [Value], next: [Value], changedRows: Range<Int>) -> Bool {
        guard !isPreparingLazyRowResource, let slot = document.slot(named: slotName) else { return false }
        let value = Value.list(next)
        let target = ListTarget(slot: slot, field: nil)
        guard trust == .app, LoomListOps.enabled, !changedSlots.contains(slot),
              case let .list(current) = slots[slot], LazyEdit.sameListStorage(current, previous),
              current.count == next.count, changedRows.lowerBound >= 0, changedRows.upperBound <= next.count,
              let lists = boundLists[target], !lists.isEmpty, lazyRowResources == nil else {
            return set(slot: slot, value)
        }

        var ops: [ResolvedListOp] = []
        for index in changedRows {
            let old = current[index], new = next[index]
            if LazyEdit.same(old, new) { continue }
            for list in lists.values {
                let node = nodes[Int(list.node)]
                guard !rowKeyNeedsEval(node) else { return set(slot: slot, value) }
                var locals = rowLocals(list, node: node, item: old, index: index)
                let key = rowKey(node, locals: locals, item: old)
                locals[locals.count - 2] = new
                if key != rowKey(node, locals: locals, item: new) { return set(slot: slot, value) }
            }
            let fields: [String]?
            if case let .record(a) = old, case let .record(b) = new {
                let keys = Self.changedKeys(a, b)
                if keys.isEmpty { continue }
                fields = keys
            } else {
                if old == new { continue }
                fields = nil
            }
            ops.append(.update(at: index, item: new, changedFields: fields))
        }
        guard !ops.isEmpty else { return false }

        let wasClean = changedSlots.isEmpty
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil { observeState(slot, value, replacing: slots[slot]) }
        #endif
        slots[slot] = value
        keyIndices.removeValue(forKey: target)
        setBoundListValues(for: target, to: value)
        pendingListOps[target] = PendingListOpBatch(oldCount: current.count, ops: ops, structural: false, rekeyedLists: [])
        noteChangedSlot(slot)
        if current.count >= LazyEdit.discardMinimum { LazyEdit.discard(current) }
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
        return true
    }

    @discardableResult
    public func applyListOps(_ slotName: String, _ ops: [LoomListOp]) -> Bool {
        guard let s = document.slot(named: slotName) else { return false }
        return applyListOps(slot: s, field: nil, ops)
    }

    @discardableResult
    public func applyListOps(_ slotName: String, field: String, _ ops: [LoomListOp]) -> Bool {
        guard let s = document.slot(named: slotName) else { return false }
        return applyListOps(slot: s, field: field, ops)
    }

    @discardableResult
    public func applyListOps(slot: Int, field: String? = nil, _ ops: [LoomListOp]) -> Bool {
        guard !isPreparingLazyRowResource, slot >= 0, slot < slots.count, !ops.isEmpty else { return false }
        let target = ListTarget(slot: slot, field: field)
        let needsFullReconcile = changedSlots.contains(slot) && pendingListOps[target] == nil
            && (field.flatMap { changedFields[slot]?.contains($0) } ?? true)
        let extractor = keyExtractor(for: target)
        if case let .expr(_, _, itemOnly) = extractor, needsFullReconcile || !itemOnly {
            return applyListOpsWithExpressionKey(slot: slot, field: field, extractor: extractor, ops)
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        let previousSlot = needsFullReconcile && diagnostics != nil ? slots[slot] : .null
        #endif
        if !needsFullReconcile { clearBoundListValues(for: target) }
        var slotVal = Value.null
        swap(&slotVal, &slots[slot])
        var recHolder: LoomRecord?
        var fieldIdx = -1
        var list: [Value]
        if let field {
            guard case var .record(rec) = slotVal, let index = rec.shape.index(of: field) else {
                swap(&slotVal, &slots[slot])
                if !needsFullReconcile, case let .record(r) = slots[slot], let v = r[field] { setBoundListValues(for: target, to: v) }
                return false
            }
            slotVal = .null
            guard let taken = rec.takeList(at: index) else {
                slots[slot] = .record(rec)
                if !needsFullReconcile, let v = rec[field] { setBoundListValues(for: target, to: v) }
                return false
            }
            recHolder = rec
            fieldIdx = index
            list = taken
        } else {
            guard case let .list(taken) = slotVal else {
                swap(&slotVal, &slots[slot])
                if !needsFullReconcile { setBoundListValues(for: target, to: slots[slot]) }
                return false
            }
            slotVal = .null
            list = taken
        }

        let oldCount = list.count
        var keyIndex = keyIndices[target]
        var originalRows: [Int: Value] = [:]
        var originalList: [Value]?
        var contentOnly = false
        var patchIndex: ListPatchIndex?
        if needsFullReconcile {
            var inserts = false, removes = false, moves = false
            for op in ops {
                switch op {
                case .insert: inserts = true
                case .remove: removes = true
                case .move: moves = true
                case .update, .patch: break
                }
            }
            contentOnly = !moves && !inserts && !removes
            if moves || (inserts && removes) { originalList = list }
        }
        func itemKey(_ item: Value, _ index: Int) -> Value {
            extractor.key(of: item, index: index, eval: { x, locals in self.eval(x, locals) })
        }
        func findIndex(key: Value, hint: Int?) -> Int? {
            if let h = hint, h >= 0, h < list.count, itemKey(list[h], h) == key { return h }
            if needsFullReconcile {
                if ops.count == 1 { return list.indices.first { itemKey(list[$0], $0) == key } }
                if contentOnly {
                    if patchIndex == nil { patchIndex = ListPatchIndex(ops: ops, list: list, keyOf: itemKey) }
                    return patchIndex?.index(of: key) { list.indices.first { itemKey(list[$0], $0) == key } }
                }
            }
            if keyIndex == nil {
                var keys: [Value] = []
                keys.reserveCapacity(list.count)
                for idx in 0..<list.count { keys.append(itemKey(list[idx], idx)) }
                let built = ChunkedKeyIndex(keys)
                keyIndex = built
                if !needsFullReconcile { keyIndices[target] = built }
            }
            if let ki = keyIndex, let idx = ki.index(of: key), idx < list.count, itemKey(list[idx], idx) == key {
                return idx
            }
            if keyIndex?.hasDuplicates == true {
                for idx in 0..<list.count where itemKey(list[idx], idx) == key { return idx }
            }
            return nil
        }

        var resolved: [ResolvedListOp] = []
        if !needsFullReconcile { resolved.reserveCapacity(ops.count) }
        var structural = false
        var rekeyedLists = Set<ObjectIdentifier>()
        let resourceLists = lazyRowResources.flatMap { resources in
            boundLists[target]?.filter { resources.bindings[$0.key] != nil }
        } ?? [:]
        func checkResourceKey(_ old: Value, _ new: Value, at index: Int) {
            for (id, list) in resourceLists where !rekeyedLists.contains(id) {
                let node = nodes[Int(list.node)]
                guard !rowKeyNeedsEval(node) else { continue }
                var locals = rowLocals(list, node: node, item: old, index: index)
                let oldKey = rowKey(node, locals: locals, item: old)
                locals[locals.count - 2] = new
                if rowKey(node, locals: locals, item: new) != oldKey { rekeyedLists.insert(id) }
            }
        }

        var nextOp = 0
        while nextOp < ops.count {
            let op = ops[nextOp]
            nextOp += 1
            switch op {
            case let .insert(at, record):
                guard list.count < VM.collectionLimit else { continue }
                let idx = Swift.max(0, Swift.min(list.count, at))
                if !needsFullReconcile { resolved.append(.insert(at: idx, item: record)) }
                structural = true
                keyIndex?.insert(itemKey(record, idx), at: idx)
                let nextInsert: Int? = if nextOp < ops.count, case let .insert(at, _) = ops[nextOp] {
                    Swift.max(0, Swift.min(list.count + 1, at))
                } else {
                    nil
                }
                if let nextInsert, nextInsert == idx || nextInsert == idx + 1,
                   list.count + 1 < VM.collectionLimit {
                    let advances = nextInsert == idx + 1
                    var records = [record]
                    while nextOp < ops.count, list.count + records.count < VM.collectionLimit,
                          case let .insert(at, item) = ops[nextOp] {
                        let next = Swift.max(0, Swift.min(list.count + records.count, at))
                        guard next == (advances ? idx + records.count : idx) else { break }
                        records.append(item)
                        if !needsFullReconcile { resolved.append(.insert(at: next, item: item)) }
                        keyIndex?.insert(itemKey(item, next), at: next)
                        nextOp += 1
                    }
                    if advances {
                        list.insert(contentsOf: records, at: idx)
                    } else {
                        list.insert(contentsOf: records.reversed(), at: idx)
                    }
                } else {
                    list.insert(record, at: idx)
                }
            case let .remove(key, at):
                guard let idx = findIndex(key: key, hint: at) else { continue }
                if !needsFullReconcile { resolved.append(.remove(at: idx)) }
                structural = true
                keyIndex?.remove(at: idx)
                var lower = idx, upper = idx + 1
                var descends = false
                while nextOp < ops.count, case let .remove(key, hint?) = ops[nextOp] {
                    if upper - lower == 1 { descends = hint == idx - 1 }
                    guard hint == (descends ? lower - 1 : idx) else { break }
                    let original = descends ? lower - 1 : upper
                    guard list.indices.contains(original), itemKey(list[original], hint) == key else { break }
                    if descends { lower -= 1 } else { upper += 1 }
                    if !needsFullReconcile { resolved.append(.remove(at: hint)) }
                    keyIndex?.remove(at: hint)
                    nextOp += 1
                }
                if upper - lower == 1 {
                    list.remove(at: idx)
                } else {
                    list.removeSubrange(lower..<upper)
                }
            case let .move(key, to, from):
                guard let src = findIndex(key: key, hint: from), list.count > 1 else { continue }
                let dst = Swift.max(0, Swift.min(list.count - 1, to))
                guard src != dst else { continue }
                let moved = list.remove(at: src)
                list.insert(moved, at: dst)
                keyIndex?.move(from: src, to: dst)
                if !needsFullReconcile { resolved.append(.move(from: src, to: dst, key: key)) }
                structural = true
            case let .update(key, record, at):
                guard let idx = findIndex(key: key, hint: at) else { continue }
                let old = list[idx]
                if LazyEdit.same(old, record) { continue }
                var changedKeysList: [String]? = nil
                if !needsFullReconcile, case let .record(oldRec) = old, case let .record(newRec) = record {
                    let keys = LoomRuntime.changedKeys(oldRec, newRec)
                    if keys.isEmpty { continue }
                    changedKeysList = keys
                }
                checkResourceKey(old, record, at: idx)
                if needsFullReconcile && !structural && originalList == nil && originalRows[idx] == nil {
                    originalRows[idx] = old
                }
                list[idx] = record
                keyIndex?.replace(at: idx, with: itemKey(record, idx))
                patchIndex?.replace(old: itemKey(old, idx), new: itemKey(record, idx), at: idx)
                if !needsFullReconcile { resolved.append(.update(at: idx, item: record, changedFields: changedKeysList)) }
            case let .patch(key, fields, at):
                guard !fields.isEmpty, let idx = findIndex(key: key, hint: at) else { continue }
                let old = list[idx]
                guard case var .record(rec) = old else { continue }
                var changedKeysList: [String] = []
                changedKeysList.reserveCapacity(fields.count)
                for (k, v) in fields {
                    if let cur = rec[k], LazyEdit.same(cur, v) { continue }
                    rec[k] = v
                    changedKeysList.append(k)
                }
                guard !changedKeysList.isEmpty else { continue }
                let updated = Value.record(rec)
                checkResourceKey(old, updated, at: idx)
                if needsFullReconcile && !structural && originalList == nil && originalRows[idx] == nil {
                    originalRows[idx] = old
                }
                list[idx] = updated
                keyIndex?.replace(at: idx, with: itemKey(updated, idx))
                patchIndex?.replace(old: itemKey(old, idx), new: itemKey(updated, idx), at: idx)
                if !needsFullReconcile { resolved.append(.update(at: idx, item: updated, changedFields: changedKeysList)) }
            }
        }

        let applied: Bool
        if !needsFullReconcile {
            applied = !resolved.isEmpty
        } else if let originalList {
            applied = list != originalList
        } else {
            applied = structural || originalRows.contains { list[$0.key] != $0.value }
        }

        let newListVal = Value.list(list)
        let newSlot: Value
        if var rec = recHolder {
            rec.putValue(newListVal, at: fieldIdx)
            newSlot = .record(rec)
        } else {
            newSlot = newListVal
        }
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil, !needsFullReconcile || applied {
            observeState(slot, newSlot, replacing: previousSlot)
        }
        #endif
        slots[slot] = newSlot
        if !needsFullReconcile { setBoundListValues(for: target, to: newListVal) }

        guard applied else { return false }
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }

        if needsFullReconcile {
            invalidateListState(slot: slot, fields: field.map { [$0] })
            return true
        }

        if var existing = pendingListOps.removeValue(forKey: target) {
            existing.ops.append(contentsOf: resolved)
            existing.rekeyedLists.formUnion(rekeyedLists)
            if structural { existing.structural = true }
            pendingListOps[target] = existing
        } else {
            pendingListOps[target] = PendingListOpBatch(oldCount: oldCount, ops: resolved, structural: structural, rekeyedLists: rekeyedLists)
        }

        let wasClean = changedSlots.isEmpty
        if let field {
            if changedSlots.contains(slot) {
                if var pending = changedFields[slot] {
                    if !pending.contains(field) { pending.append(field) }
                    changedFields[slot] = pending
                }
            } else {
                changedFields[slot] = [field]
            }
        } else {
            changedFields[slot] = nil
        }
        noteChangedSlot(slot)
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
        return true
    }

    private struct ListPatchIndex {
        private enum Match {
            case missing
            case unique(Int)
            case ambiguous
        }

        private var matches: [Value: Match] = [:]

        init(ops: [LoomListOp], list: [Value], keyOf: (Value, Int) -> Value) {
            matches.reserveCapacity(ops.count)
            for op in ops {
                switch op {
                case let .update(key, _, _), let .patch(key, _, _): matches[key] = .missing
                default: break
                }
            }
            for index in list.indices {
                let key = keyOf(list[index], index)
                switch matches[key] {
                case .missing?: matches[key] = .unique(index)
                case .unique?: matches[key] = .ambiguous
                default: break
                }
            }
        }

        func index(of key: Value, scan: () -> Int?) -> Int? {
            switch matches[key] {
            case let .unique(index)?: return index
            case .ambiguous?: return scan()
            default: return nil
            }
        }

        mutating func replace(old: Value, new: Value, at index: Int) {
            guard old != new else { return }
            if case .unique? = matches[old] { matches[old] = .missing }
            switch matches[new] {
            case .missing?: matches[new] = .unique(index)
            case .unique?: matches[new] = .ambiguous
            default: break
            }
        }
    }

    private func applyListOpsWithExpressionKey(slot: Int, field: String?, extractor: ListKeyExtractor, _ ops: [LoomListOp]) -> Bool {
        var list: [Value]
        if let field {
            guard case let .record(rec) = slots[slot], let cur = rec[field]?.asList else { return false }
            list = cur
        } else {
            guard case let .list(cur) = slots[slot] else { return false }
            list = cur
        }
        func itemKey(_ item: Value, _ index: Int) -> Value {
            extractor.key(of: item, index: index, eval: { x, locals in self.eval(x, locals) })
        }
        func findIndex(key: Value, hint: Int?) -> Int? {
            if let h = hint, h >= 0, h < list.count, itemKey(list[h], h) == key { return h }
            for idx in 0..<list.count where itemKey(list[idx], idx) == key { return idx }
            return nil
        }
        var applied = false
        for op in ops {
            switch op {
            case let .insert(at, record):
                guard list.count < VM.collectionLimit else { continue }
                list.insert(record, at: Swift.max(0, Swift.min(list.count, at)))
                applied = true
            case let .remove(key, at):
                guard let idx = findIndex(key: key, hint: at) else { continue }
                list.remove(at: idx)
                applied = true
            case let .move(key, to, from):
                guard let src = findIndex(key: key, hint: from), list.count > 1 else { continue }
                let dst = Swift.max(0, Swift.min(list.count - 1, to))
                guard src != dst else { continue }
                list.insert(list.remove(at: src), at: dst)
                applied = true
            case let .update(key, record, at):
                guard let idx = findIndex(key: key, hint: at), !LazyEdit.same(list[idx], record) else { continue }
                list[idx] = record
                applied = true
            case let .patch(key, fields, at):
                guard !fields.isEmpty, let idx = findIndex(key: key, hint: at), case var .record(rec) = list[idx] else { continue }
                var changed = false
                for (k, v) in fields {
                    if let cur = rec[k], LazyEdit.same(cur, v) { continue }
                    rec[k] = v
                    changed = true
                }
                if changed {
                    list[idx] = .record(rec)
                    applied = true
                }
            }
        }
        guard applied else { return false }
        if let field, case var .record(rec) = slots[slot] {
            rec[field] = .list(list)
            return set(slot: slot, .record(rec))
        }
        return set(slot: slot, .list(list))
    }

    static func changedKeys(_ old: LoomRecord, _ new: LoomRecord) -> [String] {
        if old.sameStorage(as: new) { return [] }
        var keys: [String] = []
        if old.shape === new.shape {
            let a = old.values, b = new.values
            for i in 0..<a.count where !LazyEdit.same(a[i], b[i]) { keys.append(old.shape.keys[i]) }
            return keys
        }
        for (k, v) in old where new[k].map({ !LazyEdit.same(v, $0) }) ?? true { keys.append(k) }
        for (k, _) in new where old[k] == nil { keys.append(k) }
        return keys
    }

    @inline(__always)
    private func affected(_ ex: Expr, _ x: Int32, _ changed: SlotSet) -> Bool {
        guard ex.deps.intersects(changed) else { return false }
        if !fieldsKnown { return true }
        if ex.wholeDeps.intersects(changed) { return !ex.refinable || refinedAffected(x, changed) }
        return fieldsAffected(ex, changed)
    }

    private func refinedAffected(_ x: Int32, _ changed: SlotSet) -> Bool {
        if refinedDeps.count != exprs.count { refinedDeps = [ExprFieldDeps?](repeating: nil, count: exprs.count) }
        guard x >= 0, Int(x) < refinedDeps.count else { return true }
        let deps: ExprFieldDeps
        if let known = refinedDeps[Int(x)] {
            deps = known
        } else {
            deps = argumentReads.slotDeps(x)
            refinedDeps[Int(x)] = deps
        }
        if deps.whole.intersects(changed) { return true }
        for f in deps.fields where changed.contains(f.slot) {
            guard f.slot < flushFields.count, let keys = flushFields[f.slot] else { return true }
            if keys.contains(f.name) { return true }
        }
        return false
    }

    @inline(__always)
    private func localAffected(_ ex: Expr, _ x: Int32) -> Bool {
        guard ex.usesLocals else { return false }
        if localPatchLocal < 0 { return true }
        if localPatchRecords.isEmpty { return localPatchMatches(ex) }
        return recordPatchMatches(x)
    }

    private func localReads(_ x: Int32) -> LocalReadSummary {
        if localReadSummaries.count != exprs.count { localReadSummaries = [LocalReadSummary?](repeating: nil, count: exprs.count) }
        guard x >= 0, Int(x) < localReadSummaries.count else { return LocalReadSummary(reads: nil) }
        if let known = localReadSummaries[Int(x)] { return known }
        let summary = LocalReadSummary(reads: argumentReads.localReads(x))
        localReadSummaries[Int(x)] = summary
        return summary
    }

    private func recordPatchMatches(_ x: Int32) -> Bool {
        guard let reads = localReads(x).reads else { return true }
        for (local, read) in reads {
            if localPatchWhole.contains(local) { return true }
            if local == localPatchLocal {
                if read.touches(localPatchFields) { return true }
                continue
            }
            for change in localPatchRecords where change.local == local {
                if read.touches(change.keys) { return true }
            }
        }
        return false
    }

    private func notePatchedLocal(_ local: Int, old: Value, new: Value) {
        if !localPatchWhole.contains(local), case let .record(a) = old, case let .record(b) = new {
            let keys = LoomRuntime.changedKeys(a, b)
            if let k = localPatchRecords.firstIndex(where: { $0.local == local }) {
                for key in keys where !localPatchRecords[k].keys.contains(key) { localPatchRecords[k].keys.append(key) }
            } else {
                localPatchRecords.append(LocalRecordChange(local: local, keys: keys, old: old))
            }
            return
        }
        localPatchRecords.removeAll { $0.local == local }
        localPatchWhole.insert(local)
    }

    @inline(__always)
    private func operandMatchesLocalPatch(_ op: Operand) -> Bool {
        switch op {
        case let .local(l):
            return l == localPatchLocal || localPatchWhole.contains(l)
        case let .localField(l, site):
            if localPatchWhole.contains(l) { return true }
            return l == localPatchLocal && localPatchFields.contains(site.name)
        default:
            return false
        }
    }

    private func localPatchMatches(_ ex: Expr) -> Bool {
        switch ex.fast {
        case let .operand(o):
            return operandMatchesLocalPatch(o)
        case let .binary(a, b, _):
            return operandMatchesLocalPatch(a) || operandMatchesLocalPatch(b)
        case .none:
            return codeMatchesLocalPatch(ex.code, depth: 0)
        }
    }

    private func codeMatchesLocalPatch(_ code: [Instr], depth: Int) -> Bool {
        let count = code.count
        var n = 0
        while n < count {
            switch code[n] {
            case let .local(l):
                let idx = Int(l)
                if localPatchWhole.contains(idx) { return true }
                if idx == localPatchLocal {
                    if n + 1 < count, case let .field(f) = code[n + 1] {
                        if localPatchFields.contains(f.name) { return true }
                    } else {
                        return true
                    }
                }
            case let .each(_, f, base):
                if depth < 8 && Int(f) < exprs.count && (localPatchLocal < Int(base) || !localPatchWhole.isEmpty) {
                    if codeMatchesLocalPatch(exprs[Int(f)].code, depth: depth + 1) { return true }
                }
            default:
                break
            }
            n += 1
        }
        return false
    }

    private func fieldsAffected(_ ex: Expr, _ changed: SlotSet) -> Bool {
        for f in ex.fieldDeps where changed.contains(f.slot) {
            guard f.slot < flushFields.count, let keys = flushFields[f.slot] else { return true }
            if keys.contains(f.name) { return true }
        }
        return false
    }

    @discardableResult
    public func handle(_ name: String, _ arguments: [Value] = [], directInput: Bool = false) -> Bool {
        guard !isPreparingLazyRowResource, let h = document.handlers.first(where: { $0.name == name }) else { return false }
        #if DEBUG || LOOM_DIAGNOSTICS
        observeEvent(name, arguments, handled: true)
        #endif
        let args = Array(arguments.prefix(h.parameters)) + Array(repeating: Value.null, count: max(0, h.parameters - arguments.count))
        perform(action: h.action, on: nil, arguments: args, directInput: directInput)
        return true
    }

    public private(set) var isHandlingDirectInput = false
    public private(set) var userActions: UInt64 = 0
    public private(set) var userActionUptime: Double = 0

    public func perform(action: Int32, on element: Element?, arguments: [Value] = [], directInput: Bool = false) {
        guard !isPreparingLazyRowResource, document.actions.indices.contains(Int(action)) else { return }
        #if DEBUG || LOOM_DIAGNOSTICS
        if let debugger = diagnostics?.actionDebugger {
            guard debugger.pausedAction == nil else { return }
            let hasElement = element != nil
            if debugger.intercept(action, resume: { [weak self, weak element] in
                guard !hasElement || element != nil else { return }
                self?.performNow(action: action, on: element, arguments: arguments)
            }) { return }
        }
        #endif
        let previous = isHandlingDirectInput
        isHandlingDirectInput = directInput
        if directInput {
            userActions &+= 1
            userActionUptime = ProcessInfo.processInfo.systemUptime
        }
        defer { isHandlingDirectInput = previous }
        performNow(action: action, on: element, arguments: arguments)
    }

    private func debugHandler(_ action: Int32, arguments: [Value]) -> Bool {
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics?.actionDebugger != nil {
            perform(action: action, on: nil, arguments: arguments)
            return true
        }
        #endif
        return false
    }

    private func performNow(action: Int32, on element: Element?, arguments: [Value]) {
        let act = document.actions[Int(action)]
        if act.isAsync {
            let initialLocals = (element.map { Array($0.scope) } ?? []) + arguments
            performAsync(action: action, on: element, initialLocals: initialLocals)
            return
        }
        meterEnter()
        defer { meterLeave() }
        let outer = running
        if !outer {
            running = true
            actionSteps = 0
            if trust < .app { beginRestrictedAction() }
        }
        var locals = (element.map { Array($0.scope) } ?? []) + arguments
        run(act.ops, locals: &locals)
        if !outer { running = false }
    }

    public static let actionStepLimit = 100_000
    private var running = false
    private var actionSteps = 0
    private var vmStack = VMValues()

    private func beginRestrictedAction() {
        actionWorkStart = work
        lastActionError = nil
    }

    private func actionCanProceed() -> Bool {
        if trust == .app { return actionSteps <= Self.actionStepLimit }
        if let exceeded { lastActionError = exceeded }
        if actionSteps > Self.actionStepLimit || work - actionWorkStart > LoomRuntimeLimits.actionWork {
            lastActionError = "action instruction limit"
        }
        return lastActionError == nil
    }

    @inline(__always)
    private func eval(_ e: Int32, _ scope: LocalScope) -> Value {
        scope.withValues { eval(e, $0) }
    }

    @inline(__always)
    private func eval(_ e: Int32, _ locals: [Value]) -> Value {
        eval(e, ValueBuffer(locals))
    }

    private func eval(_ e: Int32, _ locals: ValueBuffer) -> Value {
        if let profiler { return profiledEval(e, locals, profiler) }
        stats.evaluations += 1
        if trust < .app {
            if exceeded != nil || (running && !actionCanProceed()) { return .null }
            if !running && work - frameWorkStart > LoomRuntimeLimits.frameWork {
                exceeded = "frame instruction limit"
                return .null
            }
            if work >= nextCheck {
                nextCheck = work + 65_536
                if meterExpired {
                    exceeded = "evaluation ran longer than \(LoomRuntimeLimits.evaluationSeconds) s"
                    return .null
                }
            }
            let i = Int(e)
            guard exprs.indices.contains(i) else { return .null }
            let before = work
            if let value = runKernel(i, locals, allowance: VM.stepLimit) {
                if running {
                    guard actionCanProceed() else { return .null }
                }
                return value
            }
            noteInterpreted(i)
            var spent = 0
            var stack = VMValues()
            swap(&stack, &vmStack)
            let value = fusedExprs.isEmpty
                ? VM.eval(exprs[i], slots: slots, locals: locals, env: hostEnvironment ?? environment, program: exprs, work: &spent, stack: &stack)
                : VM.eval(fusedExprs[i], slots: slots, locals: locals, env: hostEnvironment ?? environment, program: fusedExprs, work: &spent, stack: &stack)
            swap(&stack, &vmStack)
            work += spent
            if running {
                if work - before > VM.stepLimit { lastActionError = "expression instruction limit" }
                guard actionCanProceed() else { return .null }
            }
            return value
        }
        let i = Int(e)
        guard i >= 0 && i < exprs.count else { return .null }
        if stats.evaluations > LoomRuntime.treeWarm {
            if treeState.isEmpty { treeState = [UInt8](repeating: 0, count: exprs.count) }
            let state = treeState[i]
            if state == LoomRuntime.treeReady, let t = trees[i] {
                var steps = 0
                let r = t.eval(slots, locals, t.usesEnvironment ? hostEnvironment ?? environment : nil, &steps)
                work += steps
                return r
            }
            if state < LoomRuntime.treeAfter {
                setTreeState(i, state + 1)
            } else if state == LoomRuntime.treeAfter {
                if let t = buildTree(i) {
                    var steps = 0
                    let r = t.eval(slots, locals, t.usesEnvironment ? hostEnvironment ?? environment : nil, &steps)
                    work += steps
                    return r
                }
                fuse(from: i)
            }
        }
        var steps = 1
        let fast: Value?
        switch exprs[i].fast {
        case let .operand(o): fast = o.value(slots, locals, &steps)
        case let .binary(a, b, op):
            let x = a.value(slots, locals, &steps), y = b.value(slots, locals, &steps)
            steps += VM.binaryCost(op, x, y)
            fast = VM.binary(op, x, y)
        case .none: fast = nil
        }
        if let v = fast {
            work += steps
            return v
        }
        if let value = runKernel(i, locals, allowance: LoomRuntimeLimits.appExpressionSteps) { return value }
        noteInterpreted(i)
        var spent = 0
        var stack = VMValues()
        swap(&stack, &vmStack)
        let value = fusedExprs.isEmpty
            ? VM.eval(exprs[i], slots: slots, locals: locals, env: hostEnvironment ?? environment, program: exprs, work: &spent, allowance: LoomRuntimeLimits.appExpressionSteps, stack: &stack)
            : VM.eval(fusedExprs[i], slots: slots, locals: locals, env: hostEnvironment ?? environment, program: fusedExprs, work: &spent, allowance: LoomRuntimeLimits.appExpressionSteps, stack: &stack)
        swap(&stack, &vmStack)
        work += spent
        return value
    }

    private lazy var callCancelAwaits: () -> Void = { [weak self] in
        self?.cancelPendingAwaits()
    }

    private lazy var callSend: (String, [Value]) -> Void = { [weak self] name, values in
        DispatchQueue.main.async { self?.handle(name, values) }
    }

    private func listCount(_ slot: Int) -> Int? {
        if case let .list(l) = slots[slot] { return l.count }
        return nil
    }

    private func listItem(_ slot: Int, _ index: Value) -> (Int, Value)? {
        guard case let .list(l) = slots[slot], let i = index.asInt, i >= 0, i < l.count else { return nil }
        return (i, l[i])
    }

    private func appendItem(slot: Int, eval: () -> Value) {
        guard let count = listCount(slot) else {
            let item = eval()
            let l = [item]
            if admitsEdit(item, .list(l)) { set(slot: slot, .list(l)) }
            return
        }
        guard count < VM.collectionLimit else { return }
        let item = eval()
        editList(slot: slot, written: item, removed: nil, added: item) { $0.append(item) }
    }

    private func removeItem(slot: Int, at index: Value) {
        guard let (i, old) = listItem(slot, index) else { return }
        editList(slot: slot, written: .null, removed: old, added: nil) { $0.remove(at: i) }
    }

    private func editItem(slot: Int, at index: Value, written: Value, _ edit: (inout Value) -> Bool) {
        guard let (i, old) = listItem(slot, index) else { return }
        var item = old
        guard edit(&item), item != old else { return }
        editList(slot: slot, written: written, removed: old, added: item) { $0[i] = item }
    }

    private func checkedCopy(_ slot: Int, _ mutate: (inout [Value]) -> Void) -> [Value] {
        guard case var .list(l) = slots[slot] else { return [] }
        mutate(&l)
        return l
    }

    private func editList(slot: Int, written: Value, removed: Value?, added: Value?, _ mutate: (inout [Value]) -> Void) {
        guard !isPreparingLazyRowResource, slot >= 0, slot < slots.count, listCount(slot) != nil else { return }
        #if DEBUG || LOOM_DIAGNOSTICS
        if diagnostics != nil {
            let l = checkedCopy(slot, mutate)
            if added == nil || admitsEdit(written, .list(l)) { set(slot: slot, .list(l)) }
            return
        }
        #endif
        var size = 0
        if trust < .app {
            guard !running || lastActionError == nil else { return }
            let before = removed.flatMap(LoomRuntimeLimits.itemSize) ?? 0
            guard let after = added.map(LoomRuntimeLimits.itemSize) ?? 0 else {
                if running { lastActionError = "state memory limit" }
                return
            }
            size = slotSizes[slot] - before + after
            guard size <= remainingStateBytes + slotSizes[slot] else {
                if running { lastActionError = "state memory limit" }
                return
            }
        }
        if let added, trust < .app || written.isCollection {
            let nodes = LoomRuntimeLimits.itemNodes(added)
            if let removed {
                if nodes > LoomRuntimeLimits.itemNodes(removed) {
                    guard LoomRuntimeLimits.admits(.list(checkedCopy(slot, mutate))) else { return }
                }
            } else {
                guard nodes < LoomRuntimeLimits.valueNodes,
                      LoomRuntimeLimits.consumed(slots[slot]) <= LoomRuntimeLimits.valueNodes - nodes else { return }
            }
        }
        var value = Value.null
        swap(&value, &slots[slot])
        guard case var .list(l) = value else {
            swap(&value, &slots[slot])
            return
        }
        value = .null
        mutate(&l)
        if trust < .app {
            remainingStateBytes += slotSizes[slot] - size
            slotSizes[slot] = size
        }
        if let mainState = offMainMain, !mainState.suppressInvalidation { invalidateOffMainSlot(slot, mainState) }
        let wasClean = changedSlots.isEmpty
        changedFields[slot] = nil
        invalidateListState(slot: slot, fields: nil)
        slots[slot] = .list(l)
        noteChangedSlot(slot)
        if wasClean { delegate?.loomRuntimeNeedsFlush(self) }
    }

    @inline(__always)
    private func admitsEdit(_ written: Value, _ result: @autoclosure () -> Value) -> Bool {
        if trust >= .app, !written.isCollection { return true }
        return LoomRuntimeLimits.admits(result())
    }

    private func runScheduled(_ ops: [ActionOp], locals: [Value]) {
        let previous = isHandlingDirectInput
        isHandlingDirectInput = false
        defer { isHandlingDirectInput = previous }
        meterEnter()
        defer { meterLeave() }
        let outer = running
        if !outer {
            running = true
            actionSteps = 0
            if trust < .app { beginRestrictedAction() }
        }
        var captured = locals
        run(ops, locals: &captured)
        if !outer { running = false }
        delegate?.loomRuntimeNeedsFlush(self)
    }

    private func schedule(_ kind: LoomTimerKind, key: Int32?, delay: Int32, target: LoomTimerTarget, ops: [ActionOp], locals: inout [Value]) {
        var result = LoomActionTimers.Scheduling.rejected
        let seconds = eval(delay, locals).asDouble
        let name = key.flatMap { eval($0, locals).asString }
        if let seconds, (key == nil || (name?.utf8.count ?? Int.max) <= 128),
           !retiredForTimers, Thread.isMainThread, trust == .app || LoomRuntimeLimits.admits(.list(locals)) {
            let scheduler = actionTimers ?? LoomActionTimers(clock: actionTimerClock)
            let snapshot = locals
            result = scheduler.schedule(kind, key: name, seconds: seconds, trust: trust) { [weak self] handle in
                guard let self else { return }
                var capture = snapshot
                target.storeLocally(handle, in: &capture)
                self.runScheduled(ops, locals: capture)
            }
            if case .scheduled = result, actionTimers == nil {
                actionTimers = scheduler
                delegate?.loomRuntimeWillScheduleActions(self)
            }
        }
        let handle: Value
        switch result {
        case let .scheduled(value): handle = value
        case .rejected:
            if trust < .app { lastActionError = "timer limit" }
            handle = .null
        case .suppressed:
            if case .bind = target { locals.append(.null) }
            return
        }
        if case let .state(index) = target { set(slot: Int(index), handle) }
        target.storeLocally(handle, in: &locals)
        if kind == .throttle, !handle.isNull {
            run(ops, locals: &locals)
        }
    }

    private func run(_ ops: [ActionOp], locals: inout [Value]) {
        guard locals.count <= LoomRuntimeLimits.actionLocals else { return }
        let scope = locals.count
        defer { if locals.count > scope { locals.removeLast(locals.count - scope) } }
        for op in ops {
            actionSteps += 1
            guard actionCanProceed() else { return }
            switch op {
            case let .set(s, e): assign(s, e, locals)
            case let .append(s, e):
                appendItem(slot: Int(s), eval: { eval(e, locals) })
            case let .remove(s, e):
                removeItem(slot: Int(s), at: eval(e, locals))
            case let .toggle(s): set(slot: Int(s), .bool(!slots[Int(s)].isTruthy))
            case let .emit(name, args):
                let values = args.map { eval($0, locals) }
                if handlerDepth < 8, let h = document.handlers.first(where: { $0.name == name }) {
                    #if DEBUG || LOOM_DIAGNOSTICS
                    observeEvent(name, values, handled: true)
                    #endif
                    handlerDepth += 1
                    let handlerArgs = Array(values.prefix(h.parameters)) + Array(repeating: Value.null, count: max(0, h.parameters - values.count))
                    let handlerAction = document.actions[Int(h.action)]
                    if !debugHandler(h.action, arguments: handlerArgs) {
                        if handlerAction.isAsync {
                            performAsync(action: h.action, on: nil, initialLocals: handlerArgs)
                        } else {
                            var handlerLocals = handlerArgs
                            run(handlerAction.ops, locals: &handlerLocals)
                        }
                    }
                    handlerDepth -= 1
                } else {
                    #if DEBUG || LOOM_DIAGNOSTICS
                    observeEvent(name, values, handled: false)
                    #endif
                    delegate?.loomRuntime(self, emitted: name, args: values)
                }
            case let .setField(s, i, f, e):
                let newValue = eval(e, locals)
                let index = eval(i, locals)
                switch listCount(Int(s)) != nil ? .null : slots[Int(s)] {
                case .null:
                    editItem(slot: Int(s), at: index, written: newValue) { item in
                        guard case var .record(r) = item else { return false }
                        item = .null
                        r[f] = newValue
                        item = .record(r)
                        return true
                    }
                case var .record(r):
                    r[f] = newValue
                    guard admitsEdit(newValue, .record(r)) else { break }
                    set(slot: Int(s), .record(r))
                default: break
                }
            case let .timer(kind, key, delay, target, inner):
                schedule(kind, key: key, delay: delay, target: target, ops: inner, locals: &locals)
            case let .cancelTimer(expr):
                actionTimers?.cancel(eval(expr, locals))
            case let .animate(d, inner):
                pendingAnimation = max(pendingAnimation, Double(d) / 1000)
                run(inner, locals: &locals)
            case let .ifElse(c, t, o):
                run(eval(c, locals).isTruthy ? t : o, locals: &locals)
            case let .setIndex(s, i, e):
                let newValue = eval(e, locals)
                let index = eval(i, locals)
                switch listCount(Int(s)) != nil ? .null : slots[Int(s)] {
                case .null:
                    editItem(slot: Int(s), at: index, written: newValue) { item in
                        item = newValue
                        return true
                    }
                case var .record(r):
                    r[index.text] = newValue
                    guard r.count <= VM.collectionLimit, admitsEdit(newValue, .record(r)) else { break }
                    set(slot: Int(s), .record(r))
                default: break
                }
            case let .bind(e):
                guard locals.count < LoomRuntimeLimits.actionLocals else { return }
                locals.append(eval(e, locals))
            case let .setLocal(i, e):
                setLocal(&locals, i, eval(e, locals))
            case let .host(f, args):
                guard Int(f) < hostActions.count, let body = hostActions[Int(f)] else { break }
                let values = args.map { eval($0, locals) }
                guard actionCanProceed() else { break }
                body(values, LoomCall(origin: delegate, trust: trust, cancelAwaits: callCancelAwaits, send: callSend))
            case .awaitHost, .awaitGroup, .jump:
                break
            }
        }
    }

    private enum AsyncStepResult {
        case finished
        case jump(Int32)
        case suspended
        case aborted
    }

    @inline(__always)
    private func setLocal(_ locals: inout [Value], _ index: Int32, _ value: Value) {
        let idx = Int(index)
        guard idx >= 0 && idx < LoomRuntimeLimits.actionLocals else { return }
        if idx < locals.count {
            locals[idx] = value
        } else {
            while locals.count < idx { locals.append(.null) }
            locals.append(value)
        }
    }

    private func performAsync(action: Int32, on element: Element?, initialLocals: [Value]) {
        guard Int(action) < document.actions.count else { return }
        guard initialLocals.count <= LoomRuntimeLimits.actionLocals, asyncState?.closed != true, replacement == nil else { return }
        let act = document.actions[Int(action)]
        let key: LoomExclusiveKey?
        if act.exclusive {
            let k = LoomExclusiveKey(action: action, element: element.map(ObjectIdentifier.init))
            let state = ensureAsyncState()
            if state.activeExclusive.contains(k) { return }
            state.activeExclusive.insert(k)
            key = k
        } else {
            key = nil
        }
        var locals = initialLocals
        runAsyncTrampoline(startAction: action, locals: &locals, exclusiveKey: key)
    }

    private func runAsyncTrampoline(startAction: Int32, locals: inout [Value], exclusiveKey: LoomExclusiveKey?, debugEntry: Bool = false) {
        meterEnter()
        defer { meterLeave() }
        let outer = running
        if !outer {
            running = true
            actionSteps = 0
            if trust < .app { beginRestrictedAction() }
        }
        defer { if !outer { running = false } }
        var current = startAction
        #if DEBUG || LOOM_DIAGNOSTICS
        var canPause = debugEntry
        #endif
        while current >= 0 && Int(current) < document.actions.count {
            if asyncState?.closed == true || replacement != nil {
                if let key = exclusiveKey { asyncState?.activeExclusive.remove(key) }
                return
            }
            #if DEBUG || LOOM_DIAGNOSTICS
            if canPause, let debugger = diagnostics?.actionDebugger {
                let snapshot = locals
                let action = current
                if debugger.intercept(action, resume: { [weak self] in
                    var restored = snapshot
                    self?.runAsyncTrampoline(startAction: action, locals: &restored, exclusiveKey: exclusiveKey)
                    if let self { self.delegate?.loomRuntimeNeedsFlush(self) }
                }) { return }
            }
            canPause = true
            #endif
            if trust == .app, compiledTiers { runLoopKernel(current, &locals) }
            let step = runAsyncOps(document.actions[Int(current)].ops, locals: &locals, exclusiveKey: exclusiveKey)
            switch step {
            case let .jump(next):
                actionSteps += 1
                guard actionCanProceed() else {
                    if let key = exclusiveKey { asyncState?.activeExclusive.remove(key) }
                    return
                }
                current = next
            case .suspended:
                return
            case .finished, .aborted:
                if let key = exclusiveKey { asyncState?.activeExclusive.remove(key) }
                return
            }
        }
        if let key = exclusiveKey { asyncState?.activeExclusive.remove(key) }
    }

    private func runAsyncOps(_ ops: [ActionOp], locals: inout [Value], exclusiveKey: LoomExclusiveKey?) -> AsyncStepResult {
        for op in ops {
            actionSteps += 1
            guard actionCanProceed() else { return .aborted }
            switch op {
            case let .set(s, e): assign(s, e, locals)
            case let .append(s, e):
                appendItem(slot: Int(s), eval: { eval(e, locals) })
            case let .remove(s, e):
                removeItem(slot: Int(s), at: eval(e, locals))
            case let .toggle(s): set(slot: Int(s), .bool(!slots[Int(s)].isTruthy))
            case let .emit(name, args):
                let values = args.map { eval($0, locals) }
                if handlerDepth < 8, let h = document.handlers.first(where: { $0.name == name }) {
                    handlerDepth += 1
                    let handlerArgs = Array(values.prefix(h.parameters)) + Array(repeating: Value.null, count: max(0, h.parameters - values.count))
                    let handlerAction = document.actions[Int(h.action)]
                    if !debugHandler(h.action, arguments: handlerArgs) {
                        if handlerAction.isAsync {
                            performAsync(action: h.action, on: nil, initialLocals: handlerArgs)
                        } else {
                            var handlerLocals = handlerArgs
                            run(handlerAction.ops, locals: &handlerLocals)
                        }
                    }
                    handlerDepth -= 1
                } else {
                    delegate?.loomRuntime(self, emitted: name, args: values)
                }
            case let .setField(s, i, f, e):
                let newValue = eval(e, locals)
                let index = eval(i, locals)
                switch listCount(Int(s)) != nil ? .null : slots[Int(s)] {
                case .null:
                    editItem(slot: Int(s), at: index, written: newValue) { item in
                        guard case var .record(r) = item else { return false }
                        item = .null
                        r[f] = newValue
                        item = .record(r)
                        return true
                    }
                case var .record(r):
                    r[f] = newValue
                    guard admitsEdit(newValue, .record(r)) else { break }
                    set(slot: Int(s), .record(r))
                default: break
                }
            case let .timer(kind, key, delay, target, inner):
                schedule(kind, key: key, delay: delay, target: target, ops: inner, locals: &locals)
            case let .cancelTimer(expr):
                actionTimers?.cancel(eval(expr, locals))
            case let .animate(d, inner):
                pendingAnimation = max(pendingAnimation, Double(d) / 1000)
                let base = locals.count
                let r = runAsyncOps(inner, locals: &locals, exclusiveKey: exclusiveKey)
                guard case .finished = r else { return r }
                locals.removeLast(locals.count - base)
            case let .ifElse(c, t, o):
                let base = locals.count
                let r = runAsyncOps(eval(c, locals).isTruthy ? t : o, locals: &locals, exclusiveKey: exclusiveKey)
                guard case .finished = r else { return r }
                locals.removeLast(locals.count - base)
            case let .setIndex(s, i, e):
                let newValue = eval(e, locals)
                let index = eval(i, locals)
                switch listCount(Int(s)) != nil ? .null : slots[Int(s)] {
                case .null:
                    editItem(slot: Int(s), at: index, written: newValue) { item in
                        item = newValue
                        return true
                    }
                case var .record(r):
                    r[index.text] = newValue
                    guard r.count <= VM.collectionLimit, admitsEdit(newValue, .record(r)) else { break }
                    set(slot: Int(s), .record(r))
                default: break
                }
            case let .bind(e):
                guard locals.count < LoomRuntimeLimits.actionLocals else { return .aborted }
                locals.append(eval(e, locals))
            case let .setLocal(i, e):
                setLocal(&locals, i, eval(e, locals))
            case let .host(f, args):
                guard Int(f) < hostActions.count, let body = hostActions[Int(f)] else { break }
                let values = args.map { eval($0, locals) }
                guard actionCanProceed() else { break }
                body(values, LoomCall(origin: delegate, trust: trust, cancelAwaits: callCancelAwaits, send: callSend))
            case let .jump(target):
                return .jump(target)
            case let .awaitHost(function, args, timeout, resultLocal, resume, catchLocal, onError):
                return dispatchAwait(
                    branches: [LoomAwaitBranch(function: function, args: args)],
                    race: nil,
                    timeout: timeout,
                    resultLocal: resultLocal,
                    resume: resume,
                    catchLocal: catchLocal,
                    onError: onError,
                    locals: &locals,
                    exclusiveKey: exclusiveKey
                )
            case let .awaitGroup(race, branches, timeout, resultLocal, resume, catchLocal, onError):
                return dispatchAwait(branches: branches, race: race, timeout: timeout, resultLocal: resultLocal, resume: resume,
                                     catchLocal: catchLocal, onError: onError, locals: &locals, exclusiveKey: exclusiveKey)
            }
        }
        return .finished
    }

    private func dispatchAwait(branches: [LoomAwaitBranch], race: Bool?, timeout: Int32, resultLocal: Int32, resume: Int32, catchLocal: Int32, onError: Int32, locals: inout [Value], exclusiveKey: LoomExclusiveKey?) -> AsyncStepResult {
        func failNow(_ message: String) -> AsyncStepResult {
            if onError >= 0 {
                if catchLocal >= 0 { setLocal(&locals, catchLocal, .string(message)) }
                return .jump(onError)
            }
            return .aborted
        }
        let arguments = branches.map { $0.args.map { eval($0, locals) } }
        guard actionCanProceed() else { return .aborted }
        if trust < .app, LoomRuntimeLimits.externalSize(.list(locals), byteLimit: 1 << 20) == nil { return failNow("limit") }
        let state = ensureAsyncState()
        let maxSeconds = LoomRuntimeLimits.maxAwaitTimeout(for: trust)
        let seconds: Double
        if timeout >= 0 {
            let tv = eval(timeout, locals)
            if tv == .null {
                seconds = min(state.defaultAwaitTimeout, maxSeconds)
            } else if let d = tv.asDouble, d.isFinite, d > 0 {
                seconds = min(d, maxSeconds)
            } else {
                return failNow("timeout")
            }
        } else {
            seconds = min(state.defaultAwaitTimeout, maxSeconds)
        }
        guard seconds.isFinite && seconds > 0 else { return failNow("timeout") }
        var bodies: [([Value], LoomCall) -> Void] = []
        for branch in branches {
            let index = Int(branch.function)
            guard state.hostAsyncAllowed.indices.contains(index), state.hostAsyncAllowed[index] else { return failNow("denied") }
            guard state.hostAsync.indices.contains(index), let body = state.hostAsync[index] else { return failNow("unimplemented") }
            bodies.append(body)
        }
        guard !state.closed && replacement == nil, actionCanProceed() else { return .aborted }
        guard !branches.isEmpty, state.pendingCost + branches.count <= LoomRuntimeLimits.maxPendingAwaits(for: trust) else { return failNow("limit") }
        guard state.takeRateToken(trust: trust, count: branches.count) else { return failNow("rate") }

        let callId = state.nextCallId
        state.nextCallId &+= 1
        let token = LoomCallToken { [weak self] result in
            self?.enqueueAsyncCompletion(id: callId, result: result, immediateOnMain: false)
        }
        let cont = LoomPendingAwait(
            id: callId,
            token: token,
            locals: locals,
            resultLocal: resultLocal,
            resume: resume,
            catchLocal: catchLocal,
            onError: onError,
            exclusiveKey: exclusiveKey,
            cost: branches.count
        )
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let ns = UInt64(min(seconds, 3600.0) * 1_000_000_000)
        timer.schedule(deadline: .now() + .nanoseconds(Int(min(ns, UInt64(Int.max)))))
        timer.setEventHandler { [weak self, weak token] in
            guard let self, let token, token.claimTimeout() else { return }
            self.enqueueAsyncCompletion(id: callId, result: .failure(LoomCallError(value: .string("timeout"))), immediateOnMain: true)
        }
        cont.timer = timer
        state.pending[callId] = cont
        timer.resume()

        let group = race.map { LoomAsyncGroup(parent: token, race: $0, count: branches.count) }
        for index in bodies.indices {
            if index > 0, token.isCancelled { break }
            let branchToken = group?.tokens[index] ?? token
            let call = LoomCall(id: callId, origin: delegate, trust: trust, token: branchToken, send: { [weak self] name, values in
                DispatchQueue.main.async {
                    guard !branchToken.isCancelled else { return }
                    self?.handle(name, values)
                }
            })
            bodies[index](arguments[index], call)
        }
        return .suspended
    }

    private func enqueueAsyncCompletion(id: UInt64, result: Result<Value, LoomCallError>, immediateOnMain: Bool) {
        guard let state = asyncState else { return }
        let shouldSchedule = state.enqueue(id: id, result: result)
        if immediateOnMain && Thread.isMainThread {
            drainAsyncCompletions()
        } else if shouldSchedule {
            DispatchQueue.main.async { [weak self] in
                self?.drainAsyncCompletions()
            }
        }
    }

    private func drainAsyncCompletions() {
        let previous = isHandlingDirectInput
        isHandlingDirectInput = false
        defer { isHandlingDirectInput = previous }
        guard let state = asyncState, !state.closed, replacement == nil else { return }
        var processed = 0
        while processed < 4096 {
            let batch = state.takeCompleted()
            if batch.isEmpty { break }
            for (callId, result) in batch {
                if state.closed || replacement != nil { return }
                guard let cont = state.pending.removeValue(forKey: callId) else { continue }
                cont.stopTimer()
                processed += 1
                let checked: Result<Value, LoomCallError>
                switch result {
                case let .success(value) where trust < .app && LoomRuntimeLimits.externalSize(value, byteLimit: 1 << 20) == nil:
                    checked = .failure(LoomCallError(value: .string("limit")))
                case let .failure(error) where trust < .app && LoomRuntimeLimits.externalSize(error.value, byteLimit: 1 << 20) == nil:
                    checked = .failure(LoomCallError(value: .string("limit")))
                default: checked = result
                }
                switch checked {
                case let .success(value):
                    if cont.resultLocal >= 0 { setLocal(&cont.locals, cont.resultLocal, value) }
                    runAsyncTrampoline(startAction: cont.resume, locals: &cont.locals, exclusiveKey: cont.exclusiveKey, debugEntry: true)
                case let .failure(err):
                    if cont.onError >= 0 {
                        if cont.catchLocal >= 0 { setLocal(&cont.locals, cont.catchLocal, err.value) }
                        runAsyncTrampoline(startAction: cont.onError, locals: &cont.locals, exclusiveKey: cont.exclusiveKey, debugEntry: true)
                    } else if let key = cont.exclusiveKey {
                        state.activeExclusive.remove(key)
                    }
                }
            }
        }
        if processed > 0 {
            delegate?.loomRuntimeNeedsFlush(self)
        }
        state.queueLock.lock()
        let more = !state.completed.isEmpty && !state.closed
        if more && !state.drainScheduled {
            state.drainScheduled = true
            state.queueLock.unlock()
            DispatchQueue.main.async { [weak self] in self?.drainAsyncCompletions() }
        } else {
            state.queueLock.unlock()
        }
    }

    public func writeBinding(_ element: Element, _ value: Value, newValue: Value? = nil) {
        guard let slot = element.storedStyle.binding else { return }
        set(slot: Int(slot), value)
        if let a = element.storedStyle.onChange { perform(action: a, on: element, arguments: [newValue ?? value]) }
    }

    public func writeChartRange(_ element: Element, _ range: ClosedRange<Double>) {
        let value: Value = .list([.double(range.lowerBound), .double(range.upperBound)])
        if let slot = element.storedStyle.chartRangeBinding {
            set(slot: Int(slot), value)
        }
        if let a = element.storedStyle.onChange { perform(action: a, on: element, arguments: [value]) }
    }

    public func writeChartVisible(_ element: Element, _ ids: [String]) {
        let value: Value = .list(ids.map { .string($0) })
        if let slot = element.storedStyle.chartVisibleBinding {
            set(slot: Int(slot), value)
        }
        if let a = element.storedStyle.onChange { perform(action: a, on: element, arguments: [value]) }
    }

    public func performChartZoom(_ element: Element, x: Double, index: Int) {
        guard let a = element.storedStyle.onZoom else { return }
        perform(action: a, on: element, arguments: [.double(x), .int(index)])
    }

    public func performChartZoomOut(_ element: Element) {
        guard let a = element.storedStyle.onZoomOut else { return }
        perform(action: a, on: element, arguments: [])
    }

    public var hasPendingChanges: Bool { !changedSlots.isEmpty || pending.needsLayout || !pending.changed.isEmpty }

    public func flush() -> UpdateResult {
        guard !isPreparingLazyRowResource else { return UpdateResult() }
        stats.flushes += 1
        if trust < .app { frameWorkStart = work }
        meterEnter()
        defer { meterLeave() }
        if sourcesStarted && !changedSlots.isEmpty && sourceDeps.intersects(changedSlots) {
            var pass = 0
            var before = SlotSet()
            while pass < 8 && changedSlots != before && sourceDeps.intersects(changedSlots) {
                before = changedSlots
                refreshSources(changedSlots)
                pass += 1
            }
        }
        if !changedSlots.isEmpty {
            var changed = SlotSet()
            swap(&changed, &changedSlots)
            if !changedFields.isEmpty {
                if flushFields.count != slots.count { flushFields = [[String]?](repeating: nil, count: slots.count) }
                for (slot, keys) in changedFields where slot < flushFields.count { flushFields[slot] = keys }
                fieldsKnown = true
                changedFields.removeAll(keepingCapacity: true)
            }
            if !pendingListOps.isEmpty {
                swap(&flushListOps, &pendingListOps)
                hasFlushListOps = true
            }
            let saved = beginMarks()
            runSelectors(changed)
            update(root, changed: changed, localsChanged: false)
            if hasFlushListOps {
                hasFlushListOps = false
                flushListOps.removeAll(keepingCapacity: true)
            }
            if fieldsKnown {
                fieldsKnown = false
                for i in flushFields.indices where flushFields[i] != nil { flushFields[i] = nil }
            }
            markEpoch = saved
            if !boundaries.isEmpty { handOffBoundaries() }
        }
        var result = UpdateResult()
        swap(&result, &pending)
        result.animation = pendingAnimation
        if var curve = pendingAnimationCurve, result.animation > 0 {
            curve.duration = result.animation
            result.animationCurve = curve
        }
        pendingAnimation = 0
        pendingAnimationCurve = nil
        return result
    }

    private func beginMarks() -> UInt32 {
        let saved = markEpoch
        if markCounter >= UInt32.max >> 1 {
            markCounter = 0
            func reset(_ e: Element) {
                e.markStamp = 0
                for c in e.children { reset(c) }
            }
            if let r = root { reset(r) }
            boundaryEpoch = 0
        }
        markCounter += 1
        markEpoch = markCounter
        return saved
    }

    private func mark(_ e: Element, _ d: Dirty, hiddenChanged: Bool = false, sameRowOrder: Bool = false) {
        #if DEBUG || LOOM_DIAGNOSTICS
        if !d.isEmpty, let trace = diagnostics?.onDirty { trace(LoomDiagnostics.label(e), d) }
        #endif
        if e.dirty.isSubset(of: .moved) { notePendingChanged(e) }
        e.dirty.formUnion(d)
        e.styleStamp &+= 1
        if e.styleStamp == .max { e.styleStamp = 0 }
        let layout = d.contains(.layout) || d.contains(.children)
        if layout {
            pending.needsLayout = true
            if d.contains(.children), !sameRowOrder, e.isLazy { e.lazyState.invalidateCreatedRange() }
            if d.contains(.children) || hiddenChanged {
                if d.contains(.children) {
                    hierarchyGeneration &+= 1
                    if scrollTargetBranches.contains(e.node) { scrollTargetGeneration &+= 1 }
                }
                e.cachedLayoutChildren = nil
                var q = e.parent
                while let x = q {
                    x.cachedLayoutChildren = nil
                    if !x.kind.isTransparent { break }
                    q = x.parent
                }
            }
        }
        let epoch = markEpoch
        if epoch == 0 {
            if layout { e.needsLayout = true }
            var t: Element? = e
            while let x = t {
                x.touched = true
                x.cullPlain = 0
                if layout {
                    x.measuredFor = nil
                    x.subtreeNeedsLayout = true
                }
                t = x.parent
            }
            return
        }
        let full = epoch << 1 | 1
        if layout {
            if boundaries.count < LayoutBoundary.limit {
                markLayout(e, full: full, hiddenChanged: hiddenChanged)
                e.needsLayout = true
                return
            }
            e.needsLayout = true
        }
        let want = layout ? full : epoch << 1
        var t: Element? = e
        while let x = t {
            let stamp = x.markStamp
            if stamp == full || stamp == want { break }
            x.touched = true
            x.cullPlain = 0
            if layout {
                x.measuredFor = nil
                x.subtreeNeedsLayout = true
            }
            x.markStamp = want
            t = x.parent
        }
    }

    private func markLayout(_ e: Element, full: UInt32, hiddenChanged: Bool) {
        var x = e
        var skip = hiddenChanged
        while true {
            if x.markStamp == full && !skip { return }
            x.touched = true
            x.cullPlain = 0
            let proposal = x.measuredFor
            let candidate = !skip && proposal != nil && LoomRuntime.mayBeLayoutBoundary(x)
            let textCandidate = !skip && !candidate && x.kind == .text && proposal?.width == .infinity
            x.measuredFor = nil
            x.subtreeNeedsLayout = true
            x.markStamp = full
            skip = false
            guard let up = x.parent else { return }
            if candidate, acceptBoundary(x, above: up, full: full) {
                boundaries.append(LayoutBoundary(element: x, proposal: proposal!))
                return
            }
            if textCandidate, acceptTextBoundary(x, above: up, full: full) {
                boundaries.append(LayoutBoundary(element: x, proposal: proposal!))
                return
            }
            x = up
        }
    }

    private func acceptTextBoundary(_ t: Element, above: Element, full: UInt32) -> Bool {
        if t.textBoundarySkips > 0 {
            t.textBoundarySkips -= 1
            return false
        }
        let lp = t.layoutParentKind
        guard lp == .hstack || lp == .zstack, !t.needsLayout, !t.storedStyle.hidden, t.frame.size == t.measured, LayoutEngine.naturalText(t), LayoutEngine.heightFree(t) else { return false }
        var h = above
        while h.kind.isTransparent {
            if h.markStamp == full { return false }
            guard let up = h.parent else { return false }
            h = up
        }
        if lp == .zstack {
            guard h.markStamp != full, !h.needsLayout, !h.storedStyle.hidden, h.measuredFor != nil, var z = h.parent else { return false }
            while z.kind.isTransparent {
                if z.markStamp == full { return false }
                guard let up = z.parent else { return false }
                z = up
            }
            guard z.kind == .hstack else { return false }
            h = z
        }
        guard h.markStamp != full, h.measuredFor != nil, LoomRuntime.mayBeLayoutBoundary(h), !h.baselineAligned, let up = h.parent else { return false }
        guard acceptBoundary(h, above: up, full: full) else { return false }
        let touchedOnly = full & ~1
        var y = above
        while true {
            y.touched = true
            y.markStamp = touchedOnly
            if y === h { break }
            y = y.parent!
        }
        return true
    }

    @inline(__always)
    static func mayBeLayoutBoundary(_ x: Element) -> Bool {
        !x.needsLayout && !x.kind.isTransparent && !x.storedStyle.hidden && x.storedStyle.layoutBox == nil && x.layoutParentKind == .vstack
    }

    private func acceptBoundary(_ c: Element, above: Element, full: UInt32) -> Bool {
        let cached = boundaryEpoch == full
        var y = above
        var via: Element? = nil
        while y.kind.isTransparent {
            if y.markStamp == full { return false }
            if cached && y === boundaryVia { return boundaryAllowed(c) }
            guard let up = y.parent else { return false }
            y.touched = true
            via = y
            y = up
        }
        if cached && y === boundaryParent { return boundaryAllowed(c) }
        guard !y.needsLayout, y.measuredFor != nil, y.markStamp != full else { return false }
        let first = y.layoutChildren.first
        if first === c && LoomRuntime.baselineReachable(y) { return false }
        boundaryEpoch = full
        boundaryParent = y
        boundaryVia = via
        boundaryFirst = first === c ? nil : first
        let touchedOnly = full & ~1
        var u: Element? = y
        while let z = u {
            let st = z.markStamp
            if st == full || st == touchedOnly { break }
            z.touched = true
            z.markStamp = touchedOnly
            u = z.parent
        }
        return true
    }

    @inline(__always)
    private func boundaryAllowed(_ c: Element) -> Bool {
        if c === boundaryFirst {
            if let p = boundaryParent, LoomRuntime.baselineReachable(p) { return false }
            boundaryFirst = nil
        }
        return true
    }

    private func handOffBoundaries() {
        boundaryEpoch = 0
        boundaryParent = nil
        boundaryVia = nil
        boundaryFirst = nil
        guard let r = root else {
            boundaries.removeAll()
            return
        }
        if r.boundaryCount + boundaries.count > LayoutBoundary.limit {
            var all: [LayoutBoundary] = []
            r.takeBoundaries(&all)
            all.append(contentsOf: boundaries)
            boundaries = []
            for b in all {
                var p: Element? = b.element.parent
                while let a = p {
                    a.measuredFor = nil
                    a.subtreeNeedsLayout = true
                    p = a.parent
                }
            }
            return
        }
        r.adoptBoundaries(&boundaries)
    }

    static func baselineReachable(_ e: Element) -> Bool {
        var x = e
        while let q = x.layoutParent {
            switch q.kind {
            case .hstack, .hlist, .button:
                if q.baselineAligned { return true }
            case .vstack, .zstack, .group, .list:
                break
            case .fits:
                let c = q.layoutChildren
                guard q.fitsChoice < c.count, c[q.fitsChoice] === x else { return false }
                x = q
                continue
            default:
                return false
            }
            guard q.layoutChildren.first === x else { return false }
            x = q
        }
        return false
    }

    public func clearDirty(_ e: Element) { e.dirty = [] }

    private func registerScrollTarget(_ element: Element) {
        var parent = element.parent
        while let ancestor = parent {
            if ancestor.kind == .conditional || ancestor.kind == .forEach {
                scrollTargetBranches.insert(ancestor.node)
            }
            parent = ancestor.parent
        }
    }

    private func instantiate(_ index: Int32, scope: LocalScope, parent: Element?) -> Element {
        let node = nodes[Int(index)]
        let e = Element(node: index, kind: node.kind, scope: node.kind == .bind ? LocalScope.make(capacity: Int(node.locals) + node.props.count) : scope)
        e.parent = parent
        if e.kind == .scroll { registerScrollTarget(e) }
        e.dirty = [.created, .paint, .layout]
        stats.elements += 1
        liveElements += 1
        if liveElements > maximumElements, trust < .app, exceeded == nil { exceeded = "more than \(maximumElements) elements" }
        if !isBuildingInitialTree { notePendingChanged(e) }
        if node.kind == .bind {
            evaluateBind(e, node: node, outer: scope, changed: nil, localsChanged: false)
        } else {
            evaluateProps(e, node: node, changed: nil)
        }
        if node.kind == .forEach, let binding = forEachBinding(index) {
            boundLists[binding.target, default: [:]][ObjectIdentifier(e)] = e
        }
        if exceeded == nil || trust == .app { buildChildren(e, node: node) }
        recomputeSubtree(e)
        return e
    }

    private func canAddElement() -> Bool {
        guard trust < .app, liveElements >= maximumElements else { return true }
        if exceeded == nil { exceeded = "more than \(maximumElements) elements" }
        return false
    }

    private func buildElements<S: Sequence>(_ elements: S, _ build: (S.Element) -> Element) -> [Element] {
        if trust == .app { return elements.map(build) }
        var result: [Element] = []
        for element in elements {
            guard canAddElement() else { break }
            result.append(build(element))
        }
        return result
    }

    private func buildChildren(_ e: Element, node: Node) {
        switch node.kind {
        case .conditional:
            let cond = structuralValue(e, node, .condition).isTruthy
            let branch = cond ? node.children.first : (node.children.count > 1 ? node.children[1] : nil)
            e.key = .bool(cond)
            let children = branch.map { nodes[Int($0)].kind == .group ? nodes[Int($0)].children : [$0] } ?? []
            e.children = buildElements(children) { instantiate($0, scope: e.scope, parent: e) }
        case .forEach:
            let items = forEachItems(e, node: node)
            if lazyAllowed && (e.layoutParent?.kind == .list || e.layoutParent?.kind == .hlist) {
                e.lazyRows = [Element?](repeating: nil, count: items.count)
                e.rowHeights = hintedHeights(e, items)
                e.children = []
                editLazyLists { $0.append(e) }
                let sticky = stickyTemplate(e.node, node).deps
                var merged = SlotSet()
                swap(&merged, &e.deps)
                merged.formUnion(sticky)
                swap(&merged, &e.deps)
                refreshSticky(e, node: node, items: items)
            } else {
                e.children = buildElements(eager(items, node).enumerated()) { i, item in makeRow(e, node: node, item: item, index: i) }
            }
        default:
            e.children = buildElements(node.children) { instantiate($0, scope: e.scope, parent: e) }
        }
    }

    private func hintedHeights(_ e: Element, _ items: [Value]) -> [CGFloat] {
        guard let hint = rowHeightHint else { return [CGFloat](repeating: 0, count: items.count) }
        return items.map { hint(e, $0).map(LayoutEngine.stored) ?? 0 }
    }

    @inline(__always)
    private func hintedHeight(_ e: Element, _ item: Value) -> CGFloat {
        rowHeightHint?(e, item).map(LayoutEngine.stored) ?? 0
    }

    public func rowTextSources(_ fe: Element, range: Range<Int>) -> (slots: [Value], rows: [[Value]])? {
        guard fe.isLazy else { return nil }
        let node = nodes[Int(fe.node)]
        let items = forEachItems(fe, node: node)
        var rows: [[Value]] = []
        for i in range where i >= 0 && i < items.count && fe.lazyRows?[i] == nil {
            rows.append(rowLocals(fe, node: node, item: items[i], index: i))
        }
        return (slots, rows)
    }

    public func rowKey(of row: Element) -> Value? {
        guard let fe = row.parent, fe.isLazy, row.scope.count >= 2 else { return nil }
        return rowKey(nodes[Int(fe.node)], scope: row.scope, item: row.scope[row.scope.count - 2])
    }

    public func lazyIndex(of key: Value, in fe: Element, hint: Int? = nil) -> Int? {
        guard fe.isLazy, let rows = fe.lazyRows else { return nil }
        if let h = hint, h >= 0, h < rows.count, let r = rows[h], rowKey(of: r) == key { return h }
        for r in fe.children where rowKey(of: r) == key { return r.locals.last?.asInt }
        let node = nodes[Int(fe.node)]
        let items = forEachItems(fe, node: node)
        for (i, item) in items.enumerated() where rows.count > i && rows[i] == nil {
            if rowKey(node, locals: rowLocals(fe, node: node, item: item, index: i), item: item) == key { return i }
        }
        return nil
    }

    public func textExpr(of e: Element) -> Expr? {
        guard e.kind == .text, let p = nodes[Int(e.node)].prop(.text), case let .expr(x) = p else { return nil }
        return exprs[Int(x)]
    }

    private func eager(_ items: [Value], _ node: Node) -> [Value] {
        guard trust < .app else { return items }
        let room = max(0, maximumElements - liveElements) / (1 + node.children.count)
        guard items.count > room else { return items }
        if exceeded == nil { exceeded = "more than \(maximumElements) elements" }
        return Array(items.prefix(room))
    }

    private func forEachItem(_ e: Element, node: Node, at i: Int) -> Value? {
        let v = structuralValue(e, node, .items)
        var at = i
        if !pendingListOps.isEmpty, let binding = forEachBinding(e.node), let batch = pendingListOps[binding.target] {
            guard let mapped = LoomRuntime.indexAfter(i, batch.ops) else { return nil }
            at = mapped
        }
        if let order = e.displayOrder {
            guard order.count == itemCount(of: v) else {
                e.displayOrder = nil
                return item(of: v, at: i)
            }
            guard i >= 0, i < order.count else { return nil }
            at = order[i]
        }
        return item(of: v, at: at)
    }

    private func item(of v: Value, at i: Int) -> Value? {
        guard i >= 0 else { return nil }
        if case let .list(l) = v { return i < l.count ? l[i] : nil }
        if let n = v.asInt, n > 0 { return i < min(n, VM.collectionLimit) ? .int(i) : nil }
        return nil
    }

    private func itemCount(of v: Value) -> Int {
        if case let .list(l) = v { return l.count }
        if let n = v.asInt, n > 0 { return min(n, VM.collectionLimit) }
        return 0
    }

    static func indexAfter(_ index: Int, _ ops: [ResolvedListOp]) -> Int? {
        var i = index
        for op in ops {
            switch op {
            case let .remove(at):
                if i == at { return nil }
                if i > at { i -= 1 }
            case let .insert(at, _):
                if i >= at { i += 1 }
            case let .move(from, to, _):
                if i == from {
                    i = to
                } else {
                    if i > from { i -= 1 }
                    if i >= to { i += 1 }
                }
            case .update:
                break
            }
        }
        return i
    }

    private func rawItems(_ e: Element, node: Node) -> [Value] {
        let v = structuralValue(e, node, .items)
        if case let .list(l) = v { return l }
        if let n = v.asInt, n > 0 { return (0..<min(n, VM.collectionLimit)).map { .int($0) } }
        return []
    }

    private func forEachItems(_ e: Element, node: Node) -> [Value] {
        let items = rawItems(e, node: node)
        guard let order = e.displayOrder else { return items }
        guard order.count == items.count else {
            e.displayOrder = nil
            return items
        }
        return order.map { items[$0] }
    }

    public func itemCount(_ e: Element) -> Int {
        guard e.kind == .forEach else { return 0 }
        return itemCount(of: structuralValue(e, nodes[Int(e.node)], .items))
    }

    @discardableResult
    public func moveRow(_ e: Element, from: Int, to: Int) -> Bool {
        guard !isPreparingLazyRowResource, e.kind == .forEach, from != to else { return false }
        let node = nodes[Int(e.node)]
        let count = itemCount(of: structuralValue(e, node, .items))
        guard from >= 0, to >= 0, from < count, to < count else { return false }
        var order = e.displayOrder ?? Array(0..<count)
        order.insert(order.remove(at: from), at: to)
        e.displayOrder = order.elementsEqual(0..<count) ? nil : order
        guard !e.isLazy, e.children.count == count else {
            reconcile(e, node: node, changed: SlotSet(), localsChanged: false)
            recomputeUp(e)
            return true
        }
        var rows = e.children
        rows.insert(rows.remove(at: from), at: to)
        e.children = rows
        for k in min(from, to)...max(from, to) {
            let row = rows[k]
            let last = row.scope.count - 1
            guard last >= 0, row.scope[last] != .int(k) else { continue }
            row.scope.set(last, .int(k))
            for c in row.children {
                update(c, changed: SlotSet(), localsChanged: true)
            }
            recomputeSubtree(row)
        }
        mark(e, .children)
        recomputeUp(e)
        return true
    }

    public func performMove(_ e: Element, from: Int, to: Int) {
        guard !isPreparingLazyRowResource, e.kind == .forEach, let a = e.storedStyle.onMove, Int(a) < document.actions.count else { return }
        let base = Int(nodes[Int(e.node)].locals)
        var locals = Array(e.locals.prefix(base))
        while locals.count < base { locals.append(.null) }
        locals += [.int(from), .int(to)]
        if document.actions[Int(a)].isAsync {
            performAsync(action: a, on: e, initialLocals: locals)
        } else {
            run(document.actions[Int(a)].ops, locals: &locals)
        }
    }

    private func rowLocals(_ e: Element, node: Node, item: Value, index: Int) -> [Value] {
        let base = Int(node.locals)
        var l: [Value] = []
        l.reserveCapacity(base + 2)
        l.append(contentsOf: e.locals.prefix(base))
        while l.count < base { l.append(.null) }
        l.append(item)
        l.append(.int(index))
        return l
    }

    private func rowKey(_ node: Node, locals: [Value], item: Value) -> Value {
        guard let p = node.prop(.key) else { return item }
        switch p {
        case let .expr(x): return eval(x, locals)
        case let .constant(v): return v
        default: return item
        }
    }

    private func rowKey(_ node: Node, scope: LocalScope, item: Value) -> Value {
        guard let p = node.prop(.key) else { return item }
        switch p {
        case let .expr(x): return eval(x, scope)
        case let .constant(v): return v
        default: return item
        }
    }

    private func rowScope(_ e: Element, node: Node, item: Value, index: Int) -> LocalScope {
        let base = Int(node.locals)
        let scope = LocalScope.make(capacity: base + 2)
        scope.copyPrefix(from: e.scope, count: base)
        scope.set(base, item)
        scope.set(base + 1, .int(index))
        return scope
    }

    private func makeRow(_ e: Element, node: Node, item: Value, index: Int, resources: LazyRowResources? = nil) -> Element {
        let scope = rowScope(e, node: node, item: item, index: index)
        let row = Element(node: e.node, kind: .group, scope: scope)
        row.parent = e
        row.key = rowKey(node, scope: scope, item: item)
        stats.elements += 1
        liveElements += 1
        if let resources, let binding = resources.bindings[ObjectIdentifier(e)], trust == .app, lazyAllowed {
            precondition(Thread.isMainThread)
            let lifetime = LoomLazyRowLifetime(key: row.key)
            resources.live[ObjectIdentifier(row)] = LazyRowResources.Lease(lifetime: lifetime, retire: binding.retire)
            resources.preparing = true
            binding.prepare(lifetime, item)
            resources.preparing = false
        }
        row.children = buildElements(node.children) { instantiate($0, scope: scope, parent: row) }
        recomputeSubtree(row)
        return row
    }

    public private(set) var geometryTargets: [LoomGeometryTarget] = []

    public func pruneGeometryTargets() {
        geometryTargets.removeAll { $0.element == nil }
    }

    private func updateLoadMore(_ e: Element, _ value: Value) {
        let wasInactive = e.storedStyle.loadMore == .null
        let inactive = value == .null
        e.updateStyle { $0.loadMore = value }
        if wasInactive != inactive {
            if !inactive { registerScrollTarget(e) }
            scrollTargetGeneration &+= 1
        }
    }

    private func updateTooltip(_ e: Element, _ value: Value) {
        let wasEmpty = e.storedStyle.tooltip.isEmpty
        let text = value.text
        e.updateStyle { $0.tooltip = text }
        if wasEmpty != text.isEmpty { realizedTooltipCount += wasEmpty ? 1 : -1 }
    }

    @inline(__always)
    private func applyProp(_ e: Element, _ i: Int, _ key: PropKey, _ v: Value, initial: Bool, dirty: inout Dirty, inherited: inout Bool, hiddenChanged: inout Bool) {
            if !initial && e.values[i] == v { return }
            if !e.values.isEmpty { e.setValue(i, v) }
            switch key {
            case .loadMore:
                updateLoadMore(e, v)
                if !initial { dirty.formUnion(.paint) }
            case .scrollBinding, .geometryBinding:
                e.updateStyle { $0.apply(key, v) }
            case .tooltip:
                updateTooltip(e, v)
                if !initial { dirty.formUnion(.paint) }
            case .condition, .items, .key:
                return
            case .binding:
                e.updateStyle { $0.apply(.value, v) }
                if e.kind == .textField || e.kind == .text {
                    e.updateStyle { $0.apply(.text, v) }
                    dirty.formUnion(.paintLayout)
                } else if e.kind.isFieldInput {
                    e.updateStyle { $0.apply(.text, v) }
                    dirty.formUnion(.paint)
                } else {
                    dirty.formUnion(hasPagers && e.isPager ? .paintLayout : .paint)
                }
            case .value where hasPagers && e.isPager:
                e.updateStyle { $0.apply(.value, v) }
                if !initial { dirty.formUnion(.paintLayout) }
            case .svg:
                let index = v.asInt ?? -1
                e.updateStyle { $0.vector = index >= 0 && index < document.vectors.count ? document.vectors[index] : nil }
                dirty.formUnion(.paintLayout)
            case .opacity:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.opacity) }
            case .hidden:
                e.updateStyle { $0.apply(key, v) }
                if !initial {
                    dirty.formUnion(.paintLayout)
                    hiddenChanged = true
                }
            case .value where e.kind == .image:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(e.storedStyle.checkmark.isEmpty ? .paint : .transform) }
            case .image where e.kind == .image && e.storedStyle.width != nil && e.storedStyle.height != nil:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.paint) }
            case .value where e.kind == .slider && e.storedStyle.linear != .null:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .linear where e.kind == .slider && e.storedStyle.linear != .null && v != .null:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .playback where e.kind == .slider && e.storedStyle.linear != .null:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .chartRange where e.kind == .chart || e.kind == .chartPreview:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .cube:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .scale, .scaleX, .scaleY, .rotation, .offsetX, .offsetY:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(key.affectsLayout ? .paintLayout : .transform) }
            case .font, .fontSize, .fontWeight, .monospaced, .fontDesign, .foreground:
                e.updateStyle { $0.apply(key, v) }
                if !initial {
                    dirty.formUnion(key.affectsLayout ? .paintLayout : .paint)
                    inherited = true
                }
            default:
                e.updateStyle { $0.apply(key, v) }
                if !initial { dirty.formUnion(key.affectsLayout ? .paintLayout : .paint) }
            }
            }

    private func updateProps(_ e: Element, changed: SlotSet, localsChanged: Bool) {
        let plan = propPlan(Int(e.node)).dynamic
        var dirty = Dirty(rawValue: 0)
        var inherited = false
        var hiddenChanged = false
        var k = 0
        while k < plan.count {
            let d = plan[k]
            let i = k
            k += 1
            let v: Value
            if d.binding {
                guard changed.contains(Int(d.source)) else { continue }
                v = slots[Int(d.source)]
                if d.key == .chartRange { e.updateStyle { $0.chartRangeBinding = d.source } }
                else if d.key == .chartVisible { e.updateStyle { $0.chartVisibleBinding = d.source } }
                else { e.storedStyle.binding = d.source }
            } else {
                let x = d.source
                let ex = exprs[Int(x)]
                guard refreshing || (localsChanged && localAffected(ex, x)) || affected(ex, x, changed) else { continue }
                if localsChanged, let sel = ex.selector, ex.deps.isOnly(sel.slot) {
                    unregister(e, slot: sel.slot)
                    register(e, slot: sel.slot, key: sel.key.value(slots, e.locals))
                }
                v = eval(x, e.locals)
            }
            applyProp(e, i, d.key, v, initial: false, dirty: &dirty, inherited: &inherited, hiddenChanged: &hiddenChanged)
        }
        if !dirty.isEmpty {
            mark(e, dirty, hiddenChanged: hiddenChanged)
            if inherited && !e.children.isEmpty {
                e.forEachDescendant { d in
                    if d.kind == .text || d.kind == .image || d.kind == .textField || d.kind == .svg { mark(d, [.paint, .layout]) }
                }
            }
        }
    }

    private func evaluateProps(_ e: Element, node: Node, changed: SlotSet?, localsChanged: Bool = false) {
        #if DEBUG || LOOM_DIAGNOSTICS
        let before = stats.evaluations
        defer {
            if let trace = diagnostics?.onEvaluation, stats.evaluations > before {
                trace(LoomDiagnostics.label(e), stats.evaluations - before)
            }
        }
        #endif
        let initial = changed == nil
        let changed = changed ?? SlotSet()
        var i = -1
        if initial && !node.props.isEmpty {
            let plan = initialPropPlan(Int(e.node))
            if !plan.dynamic.isEmpty { e.values = [Value](repeating: .null, count: plan.dynamic.count) }
            e.deps = plan.deps
            e.usesLocals = plan.usesLocals
            e.mayPaint = plan.mayPaint
            for selector in plan.selectors {
                register(e, slot: selector.slot, key: selector.key.value(slots, e.locals))
            }
            if plan.staticStyle != nil { i = shareStaticStyle(e, plan) }
        }
        var dirty = Dirty(rawValue: 0)
        var inherited = false
        var hiddenChanged = false
        let props = node.props
        var registeredGeometry = false
        var slot = -1
        while i + 1 < props.count {
            i += 1
            let p = props[i]
            let v: Value
            switch p.value {
            case let .action(a):
                if initial {
                    switch p.key {
                    case .onChange: e.updateStyle { $0.onChange = a }
                    case .onMenu: e.updateStyle { $0.onMenu = a }
                    case .onLink: e.updateStyle { $0.onLink = a }
                    case .onDrag: e.updateStyle { $0.onDrag = a }
                    case .onMove: e.updateStyle { $0.onMove = a }
                    case .onReveal: e.updateStyle { $0.onReveal = a }
                    case .onLongPress: e.updateStyle { $0.onLongPress = a }
                    case .onSwipe: e.updateStyle { $0.onSwipe = a }
                    case .onRemove: e.updateStyle { $0.onRemove = a }
                    case .onFocus: e.updateStyle { $0.onFocus = a }
                    case .onHover:
                        e.updateStyle { $0.onHover = a }
                        hoverHandlers = true
                    case .onScrub:
                        e.updateStyle { $0.onScrub = a }
                        scrubHandlers = true
                    case .onPage: e.updateStyle { $0.onPage = a }
                    case .onDrop:
                        e.updateStyle { $0.onDrop = a }
                        dropTargets = true
                    case .onDropHover:
                        e.updateStyle { $0.onDropHover = a }
                        dropTargets = true
                    case .onAccessibilityAction: e.updateStyle { $0.onAccessibilityAction = a }
                    case .onAccessibilityPress: e.updateStyle { $0.onAccessibilityPress = a }
                    case .onDoubleTap: e.updateStyle { $0.onDoubleTap = a }
                    case .onMagnify:
                        e.updateStyle { $0.onMagnify = a }
                        pinchHandlers = true
                    case .onRotate:
                        e.updateStyle { $0.onRotate = a }
                        pinchHandlers = true
                    case .onPress:
                        e.updateStyle { $0.onPress = a }
                        pressHandlers = true
                    case .onScroll:
                        e.updateStyle { $0.onScroll = a }
                        scrollHandlers = true
                    case .onLook:
                        e.updateStyle { $0.onLook = a }
                        lookHandlers = true
                    case .onZoom: e.updateStyle { $0.onZoom = a }
                    case .onZoomOut: e.updateStyle { $0.onZoomOut = a }
                    default: e.storedStyle.onTap = a
                    }
                }
                continue
            case let .constant(c):
                guard initial else { continue }
                v = c
            case let .expr(x):
                slot += 1
                let ex = exprs[Int(x)]
                guard initial || refreshing || (localsChanged && localAffected(ex, x)) || affected(ex, x, changed) else { continue }
                if !initial, localsChanged, let sel = ex.selector, ex.deps.isOnly(sel.slot) {
                    unregister(e, slot: sel.slot)
                    register(e, slot: sel.slot, key: sel.key.value(slots, e.locals))
                }
                v = eval(x, e.locals)
            case let .binding(s):
                slot += 1
                guard initial || changed.contains(Int(s)) else { continue }
                v = slots[Int(s)]
                if p.key == .chartRange { e.updateStyle { $0.chartRangeBinding = s } }
                else if p.key == .chartVisible { e.updateStyle { $0.chartVisibleBinding = s } }
                else { e.storedStyle.binding = s }
            }
            if case .constant = p.value {} else {
                if !initial && e.values[slot] == v { continue }
                if !e.values.isEmpty { e.setValue(slot, v) }
            }
            switch p.key {
            case .loadMore:
                updateLoadMore(e, v)
                if !initial { dirty.formUnion(.paint) }
            case .scrollBinding, .geometryBinding:
                e.updateStyle { $0.apply(p.key, v) }
                if initial && !registeredGeometry {
                    geometryTargets.append(LoomGeometryTarget(e))
                    registeredGeometry = true
                }
            case .tooltip:
                updateTooltip(e, v)
                if !initial { dirty.formUnion(.paint) }
            case .condition, .items, .key:
                continue
            case .binding:
                e.updateStyle { $0.apply(.value, v) }
                if e.kind == .textField || e.kind == .text {
                    e.updateStyle { $0.apply(.text, v) }
                    dirty.formUnion(.paintLayout)
                } else if e.kind.isFieldInput {
                    e.updateStyle { $0.apply(.text, v) }
                    dirty.formUnion(.paint)
                } else {
                    dirty.formUnion(hasPagers && e.isPager ? .paintLayout : .paint)
                }
            case .value where hasPagers && e.isPager:
                e.updateStyle { $0.apply(.value, v) }
                if !initial { dirty.formUnion(.paintLayout) }
            case .svg:
                let index = v.asInt ?? -1
                e.updateStyle { $0.vector = index >= 0 && index < document.vectors.count ? document.vectors[index] : nil }
                dirty.formUnion(.paintLayout)
            case .opacity:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(.opacity) }
            case .hidden:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial {
                    dirty.formUnion(.paintLayout)
                    hiddenChanged = true
                }
            case .value where e.kind == .image:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(e.storedStyle.checkmark.isEmpty ? .paint : .transform) }
            case .value where e.kind == .slider && e.storedStyle.linear != .null:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .linear where e.kind == .slider && e.storedStyle.linear != .null && v != .null:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .playback where e.kind == .slider && e.storedStyle.linear != .null:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .cube:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(.transform) }
            case .scale, .scaleX, .scaleY, .rotation, .offsetX, .offsetY:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(p.key.affectsLayout ? .paintLayout : .transform) }
            case .font, .fontSize, .fontWeight, .monospaced, .fontDesign, .foreground:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial {
                    dirty.formUnion(p.key.affectsLayout ? .paintLayout : .paint)
                    inherited = true
                }
            default:
                e.updateStyle { $0.apply(p.key, v) }
                if !initial { dirty.formUnion(p.key.affectsLayout ? .paintLayout : .paint) }
            }
        }
        if !initial && !dirty.isEmpty {
            mark(e, dirty, hiddenChanged: hiddenChanged)
            if inherited && !e.children.isEmpty {
                e.forEachDescendant { d in
                    if d.kind == .text || d.kind == .image || d.kind == .textField || d.kind == .svg { mark(d, [.paint, .layout]) }
                }
            }
        }
    }

    @discardableResult
    private func evaluateBind(_ e: Element, node: Node, outer: LocalScope?, changed: SlotSet?, localsChanged: Bool) -> Bool {
        #if DEBUG || LOOM_DIAGNOSTICS
        let before = stats.evaluations
        defer {
            if let trace = diagnostics?.onEvaluation, stats.evaluations > before {
                trace(LoomDiagnostics.label(e), stats.evaluations - before)
            }
        }
        #endif
        let initial = changed == nil
        let base = Int(node.locals)
        let scope = e.scope
        if initial || localsChanged { scope.copyPrefix(from: outer ?? scope, count: base) }
        if initial {
            e.values = [Value](repeating: .null, count: node.props.count)
            let plan = propPlan(Int(e.node))
            e.deps = plan.deps
            e.usesLocals = plan.usesLocals
        }
        var rebound = false
        var redo = localsChanged
        for (i, p) in node.props.enumerated() {
            var v = e.values[i]
            switch p.value {
            case let .constant(c): v = c
            case let .expr(x):
                let ex = exprs[Int(x)]
                if initial || refreshing || (redo && localAffected(ex, x)) || changed.map({ affected(ex, x, $0) }) ?? true {
                    scope.setCount(base + i)
                    v = eval(x, scope)
                }
            default: break
            }
            if !initial && v != e.values[i] {
                rebound = true
                redo = true
                if localPatchLocal >= 0 { notePatchedLocal(base + i, old: e.values[i], new: v) }
            }
            e.setValue(i, v)
            scope.set(base + i, v)
        }
        scope.setCount(base + node.props.count)
        return rebound
    }

    private func notePendingChanged(_ e: Element) {
        var list: [Element] = []
        swap(&list, &pending.changed)
        list.append(e)
        swap(&list, &pending.changed)
    }

    private func notePendingRemoved(_ e: Element) {
        var list: [Element] = []
        swap(&list, &pending.removed)
        list.append(e)
        swap(&list, &pending.removed)
    }

    private func notePendingMove(_ move: LoomLazyRowMove) {
        var list: [LoomLazyRowMove] = []
        swap(&list, &pending.lazyRowMoves)
        list.append(move)
        swap(&list, &pending.lazyRowMoves)
    }

    private func register(_ e: Element, slot: Int, key: Value) {
        var keys: [(slot: Int, key: Value)] = []
        swap(&keys, &e.selectorKeys)
        keys.append((slot, key))
        swap(&keys, &e.selectorKeys)
        selectors[slot, default: [:]][key, default: [:]][ObjectIdentifier(e)] = e
        if selectorSeen[slot] == nil { selectorSeen[slot] = slots[slot] }
    }

    private func unregister(_ e: Element, slot: Int) {
        var keys: [(slot: Int, key: Value)] = []
        swap(&keys, &e.selectorKeys)
        keys.removeAll { k in
            guard k.slot == slot else { return false }
            selectors[slot]?[k.key]?[ObjectIdentifier(e)] = nil
            return true
        }
        swap(&keys, &e.selectorKeys)
    }

    private func unregisterSubtree(_ e: Element) {
        if realizedTooltipCount > 0 && !e.storedStyle.tooltip.isEmpty { realizedTooltipCount -= 1 }
        var keys: [(slot: Int, key: Value)] = []
        swap(&keys, &e.selectorKeys)
        for k in keys { selectors[k.slot]?[k.key]?[ObjectIdentifier(e)] = nil }
        if e.kind == .forEach, let binding = forEachBinding(e.node) { boundLists[binding.target]?[ObjectIdentifier(e)] = nil }
        if !listProjections.isEmpty && e.kind == .forEach { _ = takeProjection(ObjectIdentifier(e)) }
        if e.isLazy, let i = lazyLists.firstIndex(where: { $0 === e }) { editLazyLists { _ = $0.remove(at: i) } }
        lazyRowResources?.unregister(e)
        for c in e.children { unregisterSubtree(c) }
    }

    private func runSelectors(_ changed: SlotSet) {
        for (slot, index) in selectors where changed.contains(slot) {
            let old = selectorSeen[slot] ?? .null
            let new = slots[slot]
            selectorSeen[slot] = new
            var hit: [Element] = []
            if let a = index[old] { hit += a.values }
            if old != new, let b = index[new] { hit += b.values }
            for e in hit where e.selectorKeys.contains(where: { $0.slot == slot }) {
                update(e, changed: SlotSet(slot), localsChanged: false, force: true)
            }
        }
    }

    private func structuralValue(_ e: Element, _ node: Node, _ key: PropKey) -> Value {
        var slot = 0
        for p in node.props {
            switch p.value {
            case let .constant(c):
                if p.key == key { return c }
            case .expr, .binding:
                if p.key == key { return slot < e.values.count ? e.values[slot] : .null }
                slot += 1
            case .action:
                if p.key == key { return .null }
            }
        }
        return .null
    }

    private func recomputeUp(_ e: Element) {
        if trust < .app, exceeded != nil || meterExpired {
            if exceeded == nil { exceeded = "evaluation ran longer than \(LoomRuntimeLimits.evaluationSeconds) s" }
            return
        }
        var p: Element? = e
        while let x = p {
            let before = x.subtreeDeps
            let beforeLocals = x.subtreeUsesLocals
            if x === e || x.kind != .forEach || !recomputeFromEdgeRows(x) {
                recomputeSubtree(x)
            }
            if x !== e && before == x.subtreeDeps && beforeLocals == x.subtreeUsesLocals { break }
            p = x.parent
        }
    }

    private var lastRowInputs: (node: Int32, deps: SlotSet, usesLocals: Bool)?

    private func rowInputs(_ id: Int32) -> (deps: SlotSet, usesLocals: Bool)? {
        if let last = lastRowInputs, last.node == id { return (last.deps, last.usesLocals) }
        var deps = SlotSet()
        var usesLocals = false
        var remaining = 32
        func collect(_ child: Int32) -> Bool {
            let index = Int(child)
            guard remaining > 0, nodes.indices.contains(index) else { return false }
            remaining -= 1
            let node = nodes[index]
            guard node.kind != .forEach else { return false }
            if !node.props.isEmpty {
                guard propPlans.indices.contains(index), let plan = propPlans[index] else { return false }
                deps.formUnion(plan.deps)
                usesLocals = usesLocals || plan.usesLocals
            }
            return node.children.allSatisfy(collect)
        }
        guard nodes[Int(id)].children.allSatisfy(collect) else { return nil }
        lastRowInputs = (id, deps, usesLocals)
        return (deps, usesLocals)
    }

    private func recomputeFromEdgeRows(_ list: Element) -> Bool {
        guard list.children.count >= 32, let first = list.children.first, let last = list.children.last,
              let inputs = rowInputs(list.node) else { return false }
        let usesLocals = list.usesLocals || first.subtreeUsesLocals || last.subtreeUsesLocals
        guard usesLocals || !inputs.usesLocals else { return false }
        var deps = list.deps
        deps.formUnion(first.subtreeDeps)
        deps.formUnion(last.subtreeDeps)
        var possible = deps
        possible.formUnion(inputs.deps)
        guard possible == deps else { return false }
        list.subtreeDeps = deps
        list.subtreeUsesLocals = usesLocals
        return true
    }

    private func addDepsUp(_ e: Element, from child: Element) {
        if trust < .app, exceeded != nil || meterExpired {
            if exceeded == nil { exceeded = "evaluation ran longer than \(LoomRuntimeLimits.evaluationSeconds) s" }
            return
        }
        let d = child.subtreeDeps, u = child.subtreeUsesLocals
        var p: Element? = e
        while let x = p {
            let before = x.subtreeDeps
            let beforeLocals = x.subtreeUsesLocals
            var merged = SlotSet()
            swap(&merged, &x.subtreeDeps)
            merged.formUnion(d)
            swap(&merged, &x.subtreeDeps)
            x.subtreeUsesLocals = beforeLocals || u
            if x !== e && before == x.subtreeDeps && beforeLocals == x.subtreeUsesLocals { break }
            p = x.parent
        }
    }

    private func recomputeSubtree(_ e: Element) {
        var d = e.deps
        var u = e.usesLocals
        Element.withEach(e.children) { c in
            d.formUnion(c.subtreeDeps)
            u = u || c.subtreeUsesLocals
        }
        e.subtreeDeps = d
        e.subtreeUsesLocals = u
    }

    private func remove(_ e: Element) {
        liveElements -= e.subtreeCount
        unregisterSubtree(e)
        if let resources = lazyRowResources {
            resources.removed(e)
            if !resources.isActive { lazyRowResources = nil }
        }
        e.parent = nil
        notePendingRemoved(e)
    }

    private func update(_ e: Element, changed: SlotSet, localsChanged: Bool, force: Bool = false) {
        guard refreshing || force || localsChanged || e.subtreeDeps.intersects(changed) else { return }
        updateElement(e, changed: changed, localsChanged: localsChanged, force: force)
    }

    private func updateElement(_ e: Element, changed: SlotSet, localsChanged: Bool, force: Bool) {
        let own = refreshing || force || e.deps.intersects(changed) || (localsChanged && e.usesLocals)
        if e.kind == .bind {
            let activePatch = localPatchLocal >= 0
            let savedWhole = activePatch ? localPatchWhole : SlotSet()
            let savedRecords = localPatchRecords
            let fresh = !activePatch && own && !localsChanged && !refreshing && !force
            if fresh {
                localPatchLocal = LoomRuntime.bindLocalsPatch
                localPatchWhole = SlotSet()
            }
            let rebound = (own || localsChanged) && evaluateBind(e, node: nodes[Int(e.node)], outer: e.parent?.scope, changed: changed, localsChanged: localsChanged)
            let childLocals = localsChanged || rebound
            Element.withEach(e.children) { c in
                update(c, changed: changed, localsChanged: childLocals)
            }
            if activePatch { localPatchWhole = savedWhole }
            localPatchRecords = savedRecords
            if fresh {
                localPatchLocal = -1
                localPatchWhole = SlotSet()
            }
            return
        }
        if hasFlushListOps && e.kind == .forEach, let binding = forEachBinding(e.node), let batch = flushListOps[binding.target] {
            updateForEachExtraProps(e, changed: changed, localsChanged: localsChanged)
            let node = nodes[Int(e.node)]
            let handled = e.isLazy
                ? applyLazyOps(e, node: node, target: binding.target, batch: batch, changed: changed, localsChanged: localsChanged)
                : applyEagerOps(e, node: node, target: binding.target, batch: batch, changed: changed, localsChanged: localsChanged)
            if handled { return }
            e.displayOrder = nil
            let savedLocal = localPatchLocal
            localPatchLocal = -1
            reconcile(e, node: node, changed: changed, localsChanged: localsChanged, previous: nil, edit: nil)
            localPatchLocal = savedLocal
            recomputeUp(e)
            return
        }
        var itemsChanged = false
        var previousItems: [Value]? = nil
        var precomputedEdit: LazyEdit? = nil
        var wholeList = false
        if own && e.kind != .group && e.kind != .forEach {
            updateProps(e, changed: changed, localsChanged: localsChanged)
        } else if own && e.kind == .forEach {
            let node = nodes[Int(e.node)]
            let before = structuralValue(e, node, .items)
            if (hasFlushListOps || !listProjections.isEmpty),
               let projected = projectedList(e, before: before, changed: changed, localsChanged: localsChanged) {
                updateForEachExtraProps(e, changed: changed, localsChanged: localsChanged)
                e.setValue(projected.index, projected.value)
            } else {
                evaluateProps(e, node: node, changed: changed, localsChanged: localsChanged)
            }
            do {
                let after = structuralValue(e, node, .items)
                if LazyEdit.identical(before, after) {
                    itemsChanged = false
                } else if case let .list(old) = before, case let .list(new) = after {
                    if LazyEdit.sameListStorage(old, new) {
                        itemsChanged = false
                    } else if e.isLazy, e.offsetsValid, e.displayOrder == nil, !old.isEmpty, !new.isEmpty, e.rowCount == old.count {
                        let edit = LazyEdit.find(old, new)
                        if edit.oldEnd == edit.start && edit.newEnd == edit.start {
                            itemsChanged = false
                        } else {
                            itemsChanged = true
                            previousItems = old
                            if (edit.oldEnd - edit.start) * 2 <= old.count && (edit.newEnd - edit.start) * 2 <= new.count {
                                precomputedEdit = edit
                            } else {
                                wholeList = true
                            }
                        }
                    } else {
                        itemsChanged = old != new
                        if itemsChanged { previousItems = old }
                    }
                } else {
                    itemsChanged = after != before
                    if itemsChanged, case let .list(l) = before { previousItems = l }
                }
            }
        }
        switch e.kind {
        case .conditional where own:
            let node = nodes[Int(e.node)]
            let cond = structuralValue(e, node, .condition).isTruthy
            if e.key != .bool(cond) {
                for c in e.children { remove(c) }
                let savedLocal = localPatchLocal
                localPatchLocal = -1
                buildChildren(e, node: node)
                localPatchLocal = savedLocal
                mark(e, .children)
                recomputeUp(e)
                return
            }
        case .forEach where itemsChanged:
            let node = nodes[Int(e.node)]
            let ordered = e.displayOrder == nil
            e.displayOrder = nil
            let savedLocal = localPatchLocal
            localPatchLocal = -1
            reconcile(e, node: node, changed: changed, localsChanged: localsChanged, previous: ordered && !wholeList ? previousItems : nil, edit: ordered ? precomputedEdit : nil)
            localPatchLocal = savedLocal
            recomputeUp(e)
            if let old = previousItems, old.count >= LazyEdit.discardMinimum { LazyEdit.discard(old) }
            return
        case .forEach where e.isLazy:
            let node = nodes[Int(e.node)]
            if e.sectionRows != nil && (refreshing || localsChanged || stickyInputsChanged(e, node: node, changed: changed)) {
                updateSticky(e, from: 0) { refreshSticky(e, node: node, items: forEachItems(e, node: node)) }
            }
        default:
            break
        }
        if force || e.children.isEmpty { return }
        let rows = e.kind == .forEach
        if !localsChanged && !refreshing {
            Element.withEach(e.children) { c in
                if c.subtreeDeps.intersects(changed) {
                    let before = stats.evaluations
                    updateElement(c, changed: changed, localsChanged: false, force: false)
                    if rows && stats.evaluations != before { stats.rowUpdates += 1 }
                }
            }
            return
        }
        let outerCount = localsChanged && rows ? Int(nodes[Int(e.node)].locals) : -1
        if outerCount >= 0 && !refreshing && (localPatchLocal < 0 || localPatchLocal == LoomRuntime.bindLocalsPatch) {
            updateRowsForOuterLocals(e, base: outerCount, changed: changed)
            return
        }
        Element.withEach(e.children) { c in
            if outerCount >= 0 && c.kind == .group { c.scope.copyPrefix(from: e.scope, count: outerCount) }
            let before = stats.evaluations
            updateElement(c, changed: changed, localsChanged: localsChanged, force: false)
            if rows && stats.evaluations != before { stats.rowUpdates += 1 }
        }
    }

    private func takeProjection(_ id: ObjectIdentifier) -> ListProjection? {
        var all: [ObjectIdentifier: ListProjection] = [:]
        swap(&all, &listProjections)
        let taken = all.removeValue(forKey: id)
        swap(&all, &listProjections)
        return taken
    }

    private func projectedList(_ element: Element, before: Value, changed: SlotSet, localsChanged: Bool) -> (index: Int, value: Value)? {
        let id = ObjectIdentifier(element)
        var projection = takeProjection(id)
        guard trust == .app, hasFlushListOps, !refreshing, !localsChanged,
              let prop = propPlan(Int(element.node)).dynamic.enumerated().first(where: { $0.element.key == .items && !$0.element.binding }) else { return nil }
        let expression = exprs[Int(prop.element.source)]
        let code = expression.code
        guard (code.count == 2 || code.count == 3), case let .slot(slot) = code[0],
              case let .each(operation, bodyIndex, base)? = code.last, operation == .filter || operation == .sortBy else { return nil }

        var source = slots[Int(slot)]
        var field: String?
        if code.count == 3 {
            guard case let .field(site) = code[1], case let .record(record) = source else { return nil }
            source = site.read(record)
            field = site.name
        }
        let target = ListTarget(slot: Int(slot), field: field)
        guard let batch = flushListOps[target], case let .list(items) = source else { return nil }

        let body = exprs[Int(bodyIndex)]
        guard body.code.allSatisfy({ instruction in
            switch instruction {
            case let .local(local): return local == Int32(base)
            case .slot, .push, .field, .unary, .binary, .jump, .jumpIfFalse: return true
            default: return false
            }
        }) else { return nil }
        var locals = [Value](repeating: .null, count: Int(base) + 2)
        func evaluate(_ item: Value) -> (Value, Int)? {
            locals[Int(base)] = item
            var steps = 0
            let value = VM.eval(body, slots: slots, locals: locals, env: nil, work: &steps)
            work += steps
            stats.evaluations += 1
            guard steps <= VM.stepLimit else { return nil }
            return (value, steps + 1 + VM.cost(value))
        }

        let result: [Value]
        if projection != nil, !affected(body, bodyIndex, changed), case let .list(previous) = before,
           let applied = projection?.apply(batch, to: previous, evaluate: evaluate), projection?.sourceCount == items.count {
            result = applied
        } else {
            projection = ListProjection(operation: operation, source: items, overhead: code.count, evaluate: evaluate)
            guard let projection else { return nil }
            result = projection.items(in: items)
        }
        var all: [ObjectIdentifier: ListProjection] = [:]
        swap(&all, &listProjections)
        all[id] = projection
        swap(&all, &listProjections)
        return (prop.offset, .list(result))
    }

    private func updateForEachExtraProps(_ e: Element, changed: SlotSet, localsChanged: Bool) {
        let plan = propPlan(Int(e.node)).dynamic
        var dirty = Dirty(rawValue: 0)
        var inherited = false
        var hiddenChanged = false
        var k = 0
        while k < plan.count {
            let d = plan[k]
            let i = k
            k += 1
            if d.key == .items || d.key == .key { continue }
            let v: Value
            if d.binding {
                guard changed.contains(Int(d.source)) else { continue }
                v = slots[Int(d.source)]
                if d.key == .chartRange { e.updateStyle { $0.chartRangeBinding = d.source } }
                else if d.key == .chartVisible { e.updateStyle { $0.chartVisibleBinding = d.source } }
                else { e.storedStyle.binding = d.source }
            } else {
                let x = d.source
                let ex = exprs[Int(x)]
                guard refreshing || (localsChanged && localAffected(ex, x)) || affected(ex, x, changed) else { continue }
                v = eval(x, e.locals)
            }
            applyProp(e, i, d.key, v, initial: false, dirty: &dirty, inherited: &inherited, hiddenChanged: &hiddenChanged)
        }
        if !dirty.isEmpty {
            mark(e, dirty, hiddenChanged: hiddenChanged)
        }
    }

    private func updateRowWithPatch(_ row: Element, itemSlot: Int, fields: [String]?, changed: SlotSet) {
        let savedLocal = localPatchLocal
        let savedFields = localPatchFields
        let savedWhole = localPatchWhole
        let savedRecords = localPatchRecords
        localPatchRecords = []
        if let fields {
            localPatchLocal = itemSlot
            localPatchFields = fields
            localPatchWhole = SlotSet()
        } else {
            localPatchLocal = -1
        }
        let before = stats.evaluations
        Element.withEach(row.children) { c in
            update(c, changed: changed, localsChanged: true)
        }
        localPatchLocal = savedLocal
        localPatchFields = savedFields
        localPatchWhole = savedWhole
        localPatchRecords = savedRecords
        if stats.evaluations != before { stats.rowUpdates += 1 }
        recomputeSubtree(row)
    }

    private struct RowTemplate {
        var reads = SlotSet()
        var scoped = false
    }

    private var rowTemplates: [Int32: RowTemplate] = [:]
    private static let outerLocalsPatch = Int.max
    private static let bindLocalsPatch = Int.max - 1

    private func rowTemplate(_ id: Int32, _ node: Node) -> RowTemplate {
        if let template = rowTemplates[id] { return template }
        var template = RowTemplate()
        let limit = Int32(node.locals) + 2
        func scan(_ x: Int32, depth: Int) {
            guard x >= 0, Int(x) < exprs.count, depth < 16 else {
                for local in 0..<Int(limit) { template.reads.insert(local) }
                return
            }
            for instruction in exprs[Int(x)].code {
                switch instruction {
                case let .local(local), let .localField(local, _), let .localIndex(local, _):
                    if local >= 0 && local < limit { template.reads.insert(Int(local)) }
                case let .each(_, body, _):
                    scan(body, depth: depth + 1)
                default:
                    break
                }
            }
        }
        func visit(_ id: Int32) {
            let child = nodes[Int(id)]
            if child.kind == .bind || child.kind == .forEach { template.scoped = true }
            for prop in child.props {
                if case let .expr(x) = prop.value { scan(x, depth: 0) }
            }
            for grandchild in child.children { visit(grandchild) }
        }
        for child in node.children { visit(child) }
        rowTemplates[id] = template
        return template
    }

    private struct OuterLocalChanges {
        private let outer: [Value]
        private var seen: [Value]
        private var known: [Bool]
        private var differs: [Bool]

        init<C: Collection>(_ values: C) where C.Element == Value {
            outer = Array(values)
            seen = [Value](repeating: .null, count: outer.count)
            known = [Bool](repeating: false, count: outer.count)
            differs = known
        }

        mutating func apply(to scope: LocalScope) -> SlotSet {
            var touched = SlotSet()
            let count = Swift.min(outer.count, scope.count)
            var k = 0
            while k < count {
                let old = scope[k]
                if !LazyEdit.identical(old, outer[k]) {
                    let changed: Bool
                    if known[k] && LazyEdit.identical(seen[k], old) {
                        changed = differs[k]
                    } else {
                        changed = !LazyEdit.same(old, outer[k])
                        seen[k] = old
                        known[k] = true
                        differs[k] = changed
                    }
                    scope.set(k, outer[k])
                    if changed { touched.insert(k) }
                }
                k += 1
            }
            return touched
        }
    }

    @discardableResult
    private func updateRowLocals(_ row: Element, template: RowTemplate, touched: SlotSet, changed: SlotSet, records: SlotSet = SlotSet()) -> Bool {
        guard touched.intersects(template.reads) else {
            if template.scoped && !touched.isEmpty { relocal(row, row.scope, slots: touched.slots) }
            Element.withEach(row.children) { c in update(c, changed: changed, localsChanged: false) }
            return false
        }
        let savedLocal = localPatchLocal
        let savedFields = localPatchFields
        let savedWhole = localPatchWhole
        let savedRecords = localPatchRecords
        localPatchLocal = LoomRuntime.outerLocalsPatch
        localPatchFields = []
        if records.isEmpty {
            localPatchWhole = touched
            localPatchRecords = []
        } else {
            localPatchWhole = touched.subtracting(records)
        }
        Element.withEach(row.children) { c in update(c, changed: changed, localsChanged: true) }
        localPatchLocal = savedLocal
        localPatchFields = savedFields
        localPatchWhole = savedWhole
        localPatchRecords = savedRecords
        return true
    }

    private func recordLocalsKept(_ scope: LocalScope) -> SlotSet {
        var kept = SlotSet()
        for change in localPatchRecords where change.local < scope.count && LazyEdit.identical(scope[change.local], change.old) {
            kept.insert(change.local)
        }
        return kept
    }

    @discardableResult
    private func updateMatchedRow(_ row: Element, template: RowTemplate, locals: [Value], outer: inout OuterLocalChanges, changed: SlotSet) -> Bool {
        let itemSlot = locals.count - 2
        let scope = row.scope
        guard itemSlot >= 0, scope.count == locals.count, LazyEdit.same(scope[itemSlot], locals[itemSlot]) else {
            let rowChanged = scope.adopt(locals)
            Element.withEach(row.children) { c in update(c, changed: changed, localsChanged: rowChanged) }
            return rowChanged
        }
        var touched = outer.apply(to: scope)
        if !LazyEdit.identical(scope[itemSlot], locals[itemSlot]) { scope.set(itemSlot, locals[itemSlot]) }
        if scope[itemSlot + 1] != locals[itemSlot + 1] {
            scope.set(itemSlot + 1, locals[itemSlot + 1])
            touched.insert(itemSlot + 1)
        }
        return updateRowLocals(row, template: template, touched: touched, changed: changed)
    }

    private func updateRowsForOuterLocals(_ e: Element, base: Int, changed: SlotSet) {
        let node = nodes[Int(e.node)]
        var outer = OuterLocalChanges(rowLocals(e, node: node, item: .null, index: 0).prefix(base))
        let template = rowTemplate(e.node, node)
        Element.withEach(e.children) { row in
            let before = stats.evaluations
            if row.kind == .group, row.scope !== e.scope, row.scope.count >= base + 2 {
                let records = localPatchRecords.isEmpty ? SlotSet() : recordLocalsKept(row.scope)
                updateRowLocals(row, template: template, touched: outer.apply(to: row.scope), changed: changed, records: records)
            } else {
                if row.kind == .group { row.scope.copyPrefix(from: e.scope, count: base) }
                updateElement(row, changed: changed, localsChanged: true, force: false)
            }
            if stats.evaluations != before { stats.rowUpdates += 1 }
        }
    }

    private func applyLazyOps(_ e: Element, node: Node, target: ListTarget, batch: PendingListOpBatch, changed: SlotSet, localsChanged: Bool) -> Bool {
        guard e.isLazy, e.offsetsValid, e.displayOrder == nil, !localsChanged, !refreshing, !rowKeyNeedsEval(node),
              !batch.rekeyedLists.contains(ObjectIdentifier(e)) else { return false }
        let oldCount = batch.oldCount
        guard oldCount > 0, case let .list(items) = structuralValue(e, node, .items), !items.isEmpty else { return false }
        let st = e.lazyState
        guard st.lazyRows?.count == oldCount, st.rowHeights.count == oldCount, st.rowOffsets.count == oldCount else { return false }
        if batch.structural && batch.ops.count * 2 > oldCount && batch.ops.count > 64 { return false }

        let base = Int(node.locals)
        let itemSlot = base
        let indexSlot = base + 1
        let otherChanged = !changed.isEmpty

        if !batch.structural {
            applyStickyOps(e, node: node, items: items, batch: batch, changed: changed)
            let estimate = e.estimatedRowHeight > 0 ? e.estimatedRowHeight : 44
            if batch.ops.count == 1, case let .update(idx, item, fields) = batch.ops[0], idx >= 0, idx < oldCount {
                var touchedId: ObjectIdentifier? = nil
                if let row = st.lazyRows?[idx] {
                    row.scope.set(itemSlot, item)
                    row.key = rowKey(node, scope: row.scope, item: item)
                    updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
                    if otherChanged { touchedId = ObjectIdentifier(row) }
                } else {
                    let oldH = st.rowHeights[idx]
                    let newH = hintedHeight(e, item)
                    if oldH.bitPattern != newH.bitPattern {
                        let oldEff = LayoutEngine.measured(oldH) ? oldH : estimate
                        let newEff = LayoutEngine.measured(newH) ? newH : estimate
                        st.setRowHeight(idx, newH)
                        if abs(oldEff - newEff) >= 0.5 {
                            e.reflowFrom = Swift.min(e.reflowFrom, idx)
                            e.reflowThrough = Swift.max(e.reflowThrough, idx)
                            mark(e, .layout)
                        }
                    }
                }
                if otherChanged {
                    Element.withEach(e.children) { row in
                        if ObjectIdentifier(row) != touchedId && row.subtreeDeps.intersects(changed) {
                            let before = stats.evaluations
                            updateElement(row, changed: changed, localsChanged: false, force: false)
                            if stats.evaluations != before { stats.rowUpdates += 1 }
                        }
                    }
                }
                recomputeUp(e)
                return true
            }

            var updatedFields: [ObjectIdentifier: [String]?] = [:]
            var updatedRows: [Element] = []
            for op in batch.ops {
                guard case let .update(idx, item, fields) = op, idx >= 0, idx < oldCount else { continue }
                if let row = st.lazyRows?[idx] {
                    row.scope.set(itemSlot, item)
                    row.key = rowKey(node, scope: row.scope, item: item)
                    let id = ObjectIdentifier(row)
                    if let existing = updatedFields[id] {
                        if var merged = existing, let fields {
                            for f in fields where !merged.contains(f) { merged.append(f) }
                            updatedFields[id] = .some(merged)
                        } else {
                            updatedFields[id] = .some(nil)
                        }
                    } else {
                        updatedFields[id] = .some(fields)
                        updatedRows.append(row)
                    }
                } else {
                    let oldH = st.rowHeights[idx]
                    let newH = hintedHeight(e, item)
                    if oldH.bitPattern != newH.bitPattern {
                        let oldEff = LayoutEngine.measured(oldH) ? oldH : estimate
                        let newEff = LayoutEngine.measured(newH) ? newH : estimate
                        st.setRowHeight(idx, newH)
                        if abs(oldEff - newEff) >= 0.5 {
                            e.reflowFrom = Swift.min(e.reflowFrom, idx)
                            e.reflowThrough = Swift.max(e.reflowThrough, idx)
                            mark(e, .layout)
                        }
                    }
                }
            }
            for row in updatedRows {
                let fields = updatedFields[ObjectIdentifier(row)] ?? nil
                updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
            }
            if otherChanged {
                Element.withEach(e.children) { row in
                    if updatedFields[ObjectIdentifier(row)] == nil && row.subtreeDeps.intersects(changed) {
                        let before = stats.evaluations
                        updateElement(row, changed: changed, localsChanged: false, force: false)
                        if stats.evaluations != before { stats.rowUpdates += 1 }
                    }
                }
            }
            recomputeUp(e)
            return true
        }

        let oldSpan = e.realizedSpan
        let oldFirst = oldSpan?.lowerBound ?? Int.max
        let oldLast = oldSpan?.upperBound ?? -1
        let estimate = e.estimatedRowHeight > 0 ? e.estimatedRowHeight : 44

        var rowsOpt: [Element?]? = nil
        swap(&rowsOpt, &st.lazyRows)
        guard var rows = rowsOpt else { return false }
        var heights: [CGFloat] = []
        var offsets: [CGFloat] = []
        swap(&heights, &st.rowHeights)
        swap(&offsets, &st.rowOffsets)

        var dirtyLo = Int.max
        var dirtyHi = -1
        var shiftLo = Int.max
        var shiftHi = -1
        var insertedLo = Int.max
        var insertedHi = -1
        var removedStash: [Value: [(row: Element, height: CGFloat)]] = [:]
        var updatedFields: [ObjectIdentifier: [String]?] = [:]
        var updatedRows: [Element] = []

        func noteRowUpdate(_ row: Element, fields: [String]?) {
            let id = ObjectIdentifier(row)
            if let existing = updatedFields[id] {
                if var merged = existing, let fields {
                    for f in fields where !merged.contains(f) { merged.append(f) }
                    updatedFields[id] = .some(merged)
                } else {
                    updatedFields[id] = .some(nil)
                }
            } else {
                updatedFields[id] = .some(fields)
                updatedRows.append(row)
            }
        }

        let extractor = keyExtractor(for: target)
        func recordRemoval(at idx: Int, row: Element?, height: CGFloat) {
            if let row { removedStash[row.key, default: []].append((row, height)) }
            if dirtyHi >= idx { dirtyHi -= 1 }
            dirtyLo = Swift.min(dirtyLo, idx)
            dirtyHi = Swift.max(dirtyHi, idx - 1)
            shiftLo = Swift.min(shiftLo, idx)
            shiftHi = Int.max
            if insertedLo <= insertedHi {
                if idx < insertedLo { insertedLo -= 1 }
                if idx <= insertedHi { insertedHi -= 1 }
            }
        }

        func recordInsertion(at idx: Int, item: Value) -> (Element?, CGFloat) {
            if dirtyHi >= idx { dirtyHi += 1 }
            dirtyLo = Swift.min(dirtyLo, idx)
            dirtyHi = Swift.max(dirtyHi, idx)
            shiftLo = Swift.min(shiftLo, idx + 1)
            shiftHi = Int.max
            if !removedStash.isEmpty {
                let k = extractor.key(of: item, index: idx, eval: { x, locals in self.eval(x, locals) })
                if var bucket = removedStash[k], !bucket.isEmpty {
                    let match = bucket.removeFirst()
                    if bucket.isEmpty { removedStash.removeValue(forKey: k) } else { removedStash[k] = bucket }
                    match.row.scope.set(itemSlot, item)
                    shiftLo = Swift.min(shiftLo, idx)
                    noteRowUpdate(match.row, fields: nil)
                    if insertedLo <= insertedHi {
                        if idx <= insertedLo { insertedLo += 1 }
                        if idx <= insertedHi { insertedHi += 1 }
                    }
                    return (match.row, match.height)
                }
            }
            if insertedLo <= insertedHi {
                if idx <= insertedLo { insertedLo += 1 }
                if idx <= insertedHi { insertedHi += 1 }
            }
            insertedLo = Swift.min(insertedLo, idx)
            insertedHi = Swift.max(insertedHi, idx)
            return (nil, hintedHeight(e, item))
        }

        var nextOp = 0
        while nextOp < batch.ops.count {
            let op = batch.ops[nextOp]
            nextOp += 1
            switch op {
            case let .remove(idx):
                recordRemoval(at: idx, row: rows[idx], height: heights[idx])
                var lower = idx, upper = idx + 1
                var descends = false
                while nextOp < batch.ops.count, case let .remove(next) = batch.ops[nextOp] {
                    if upper - lower == 1 { descends = next == idx - 1 }
                    guard next == (descends ? lower - 1 : idx) else { break }
                    let original = descends ? lower - 1 : upper
                    recordRemoval(at: next, row: rows[original], height: heights[original])
                    if descends { lower -= 1 } else { upper += 1 }
                    nextOp += 1
                }
                rows.removeSubrange(lower..<upper)
                heights.removeSubrange(lower..<upper)
                offsets.removeSubrange(lower..<upper)
            case let .insert(idx, item):
                let first = recordInsertion(at: idx, item: item)
                if nextOp < batch.ops.count, case let .insert(next, _) = batch.ops[nextOp], next == idx || next == idx + 1 {
                    let advances = next == idx + 1
                    var addedRows = [first.0]
                    var addedHeights = [first.1]
                    while nextOp < batch.ops.count, case let .insert(next, item) = batch.ops[nextOp],
                          next == (advances ? idx + addedRows.count : idx) {
                        let (row, height) = recordInsertion(at: next, item: item)
                        addedRows.append(row)
                        addedHeights.append(height)
                        nextOp += 1
                    }
                    if !advances {
                        addedRows.reverse()
                        addedHeights.reverse()
                    }
                    rows.insert(contentsOf: addedRows, at: idx)
                    heights.insert(contentsOf: addedHeights, at: idx)
                    offsets.insert(contentsOf: repeatElement(CGFloat(0), count: addedRows.count), at: idx)
                } else {
                    rows.insert(first.0, at: idx)
                    heights.insert(first.1, at: idx)
                    offsets.insert(0, at: idx)
                }
            case let .move(from, to, key):
                let r = rows.remove(at: from)
                rows.insert(r, at: to)
                let h = heights.remove(at: from)
                heights.insert(h, at: to)
                let o = offsets.remove(at: from)
                offsets.insert(o, at: to)
                notePendingMove(LoomLazyRowMove(list: e, key: key, row: r, oldOffset: o))
                let lo = Swift.min(from, to)
                let hi = Swift.max(from, to)
                dirtyLo = Swift.min(dirtyLo, lo)
                dirtyHi = Swift.max(dirtyHi, hi)
                shiftLo = Swift.min(shiftLo, lo)
                shiftHi = Swift.max(shiftHi, hi)
                if insertedLo <= insertedHi {
                    if from >= insertedLo && from <= insertedHi {
                        insertedLo = Swift.min(insertedLo, to)
                        insertedHi = Swift.max(insertedHi, to)
                    } else {
                        if from < insertedLo { insertedLo -= 1 }
                        if from <= insertedHi { insertedHi -= 1 }
                        if to <= insertedLo { insertedLo += 1 }
                        if to <= insertedHi { insertedHi += 1 }
                    }
                }
            case let .update(idx, item, fields):
                if let row = rows[idx] {
                    row.scope.set(itemSlot, item)
                    row.key = rowKey(node, scope: row.scope, item: item)
                    noteRowUpdate(row, fields: fields)
                } else {
                    let oldH = heights[idx]
                    let newH = hintedHeight(e, item)
                    if oldH.bitPattern != newH.bitPattern {
                        let oldEff = LayoutEngine.measured(oldH) ? oldH : estimate
                        let newEff = LayoutEngine.measured(newH) ? newH : estimate
                        heights[idx] = newH
                        if abs(oldEff - newEff) >= 0.5 {
                            dirtyLo = Swift.min(dirtyLo, idx)
                            dirtyHi = Swift.max(dirtyHi, idx)
                        }
                    }
                }
            }
        }

        let newCount = rows.count
        var rowsBack: [Element?]? = rows
        swap(&rowsBack, &st.lazyRows)
        swap(&heights, &st.rowHeights)
        swap(&offsets, &st.rowOffsets)
        st.realizedKnown = false

        if !removedStash.isEmpty {
            var dead = Set<ObjectIdentifier>()
            for bucket in removedStash.values {
                for (row, _) in bucket {
                    dead.insert(ObjectIdentifier(row))
                    remove(row)
                }
            }
            var ci = 0
            var children: [Element] = []
            swap(&children, &e.storedChildren)
            while ci < children.count {
                if dead.contains(ObjectIdentifier(children[ci])) {
                    children.swapAt(ci, children.count - 1)
                    children.removeLast()
                } else {
                    ci += 1
                }
            }
            swap(&children, &e.storedChildren)
        }

        if !e.children.isEmpty && shiftLo <= shiftHi {
            let hi = Swift.min(shiftHi, newCount - 1)
            let smallShift = hi >= shiftLo && hi - shiftLo + 1 <= 4
            let readsIndex = rowsReadIndex(e.node, node)
            let actionsReadIndex = !readsIndex && (smallShift || rowsActionsReadIndex(e.node, node))
            let stepCount = batch.ops.count
            var scanned = 0
            func syncRow(at idx: Int) {
                guard let row = st.lazyRows?[idx] else { return }
                scanned += 1
                guard row.scope[indexSlot] != .int(idx) else { return }
                row.scope.set(indexSlot, .int(idx))
                if readsIndex {
                    noteRowUpdate(row, fields: nil)
                } else if actionsReadIndex {
                    relocal(row, row.scope, count: indexSlot + 1)
                }
            }
            if hi >= shiftLo && hi - shiftLo + 1 <= e.children.count {
                var idx = shiftLo
                while idx <= hi {
                    syncRow(at: idx)
                    idx += 1
                }
            } else {
                let bandLo = Swift.max(0, Swift.min(oldFirst, dirtyLo) - stepCount)
                let bandHi = Swift.min(newCount - 1, Swift.max(oldLast, dirtyHi) + stepCount)
                if bandLo <= bandHi {
                    var idx = bandLo
                    while idx <= bandHi {
                        syncRow(at: idx)
                        idx += 1
                    }
                }
                if scanned < e.children.count {
                    var idx = 0
                    while idx < newCount {
                        if idx < bandLo || idx > bandHi { syncRow(at: idx) }
                        idx += 1
                    }
                }
            }
        }

        for row in updatedRows {
            guard row.parent === e else { continue }
            let fields = updatedFields[ObjectIdentifier(row)] ?? nil
            updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
        }
        if otherChanged {
            Element.withEach(e.children) { row in
                if updatedFields[ObjectIdentifier(row)] == nil && row.subtreeDeps.intersects(changed) {
                    let before = stats.evaluations
                    updateElement(row, changed: changed, localsChanged: false, force: false)
                    if stats.evaluations != before { stats.rowUpdates += 1 }
                }
            }
        }

        if dirtyLo <= newCount {
            e.reflowFrom = Swift.min(e.reflowFrom, dirtyLo)
            e.reflowThrough = Swift.max(e.reflowThrough, dirtyHi)
        }
        if insertedLo <= insertedHi {
            let span = e.realizedSpan
            let firstMatched = span?.lowerBound ?? Int.max
            let lastMatched = span?.upperBound ?? -1
            let lower = Swift.max(insertedLo, oldFirst == 0 ? 0 : firstMatched)
            let upper = Swift.min(insertedHi, oldLast == oldCount - 1 ? Int.max : lastMatched)
            e.insertedSpan = lower <= upper ? lower...upper : nil
        }
        applyStickyOps(e, node: node, items: items, batch: batch, changed: changed)
        mark(e, .children)
        recomputeUp(e)
        return true
    }

    private func applyEagerOps(_ e: Element, node: Node, target: ListTarget, batch: PendingListOpBatch, changed: SlotSet, localsChanged: Bool) -> Bool {
        guard !e.isLazy, e.displayOrder == nil, !localsChanged, !refreshing, !rowKeyNeedsEval(node) else { return false }
        guard e.children.count == batch.oldCount, maximumElements == LoomRuntimeLimits.elements || !batch.structural else { return false }
        guard case let .list(items) = structuralValue(e, node, .items) else { return false }
        if trust < .app && items.count > eager(items, node).count { return false }

        let base = Int(node.locals)
        let itemSlot = base
        let indexSlot = base + 1
        let otherChanged = !changed.isEmpty

        if !batch.structural {
            if batch.ops.count == 1, case let .update(idx, item, fields) = batch.ops[0], idx >= 0, idx < e.children.count {
                let row = e.children[idx]
                row.scope.set(itemSlot, item)
                row.key = rowKey(node, scope: row.scope, item: item)
                updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
                if otherChanged {
                    let touchedId = ObjectIdentifier(row)
                    Element.withEach(e.children) { c in
                        if ObjectIdentifier(c) != touchedId && c.subtreeDeps.intersects(changed) {
                            let before = stats.evaluations
                            updateElement(c, changed: changed, localsChanged: false, force: false)
                            if stats.evaluations != before { stats.rowUpdates += 1 }
                        }
                    }
                }
                recomputeUp(e)
                return true
            }

            var updatedFields: [ObjectIdentifier: [String]?] = [:]
            var updatedRows: [Element] = []
            for op in batch.ops {
                guard case let .update(idx, item, fields) = op, idx >= 0, idx < e.children.count else { continue }
                let row = e.children[idx]
                row.scope.set(itemSlot, item)
                row.key = rowKey(node, scope: row.scope, item: item)
                let id = ObjectIdentifier(row)
                if let existing = updatedFields[id] {
                    if var merged = existing, let fields {
                        for f in fields where !merged.contains(f) { merged.append(f) }
                        updatedFields[id] = .some(merged)
                    } else {
                        updatedFields[id] = .some(nil)
                    }
                } else {
                    updatedFields[id] = .some(fields)
                    updatedRows.append(row)
                }
            }
            for row in updatedRows {
                let fields = updatedFields[ObjectIdentifier(row)] ?? nil
                updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
            }
            if otherChanged {
                Element.withEach(e.children) { c in
                    if updatedFields[ObjectIdentifier(c)] == nil && c.subtreeDeps.intersects(changed) {
                        let before = stats.evaluations
                        updateElement(c, changed: changed, localsChanged: false, force: false)
                        if stats.evaluations != before { stats.rowUpdates += 1 }
                    }
                }
            }
            recomputeUp(e)
            return true
        }

        var children = e.children
        var removedStash: [Value: [Element]] = [:]
        var updatedFields: [ObjectIdentifier: [String]?] = [:]
        var updatedRows: [Element] = []
        var shiftLo = Int.max
        var shiftHi = -1

        func noteRowUpdate(_ row: Element, fields: [String]?) {
            let id = ObjectIdentifier(row)
            if let existing = updatedFields[id] {
                if var merged = existing, let fields {
                    for f in fields where !merged.contains(f) { merged.append(f) }
                    updatedFields[id] = .some(merged)
                } else {
                    updatedFields[id] = .some(nil)
                }
            } else {
                updatedFields[id] = .some(fields)
                updatedRows.append(row)
            }
        }

        let extractor = keyExtractor(for: target)
        for op in batch.ops {
            switch op {
            case let .remove(idx):
                let row = children.remove(at: idx)
                removedStash[row.key, default: []].append(row)
                shiftLo = Swift.min(shiftLo, idx)
                shiftHi = Int.max
            case let .insert(idx, item):
                shiftLo = Swift.min(shiftLo, idx + 1)
                shiftHi = Int.max
                var matched: Element? = nil
                if !removedStash.isEmpty {
                    let k = extractor.key(of: item, index: idx, eval: { x, locals in self.eval(x, locals) })
                    if var bucket = removedStash[k], !bucket.isEmpty {
                        matched = bucket.removeFirst()
                        if bucket.isEmpty { removedStash.removeValue(forKey: k) } else { removedStash[k] = bucket }
                    }
                }
                if let row = matched {
                    row.scope.set(itemSlot, item)
                    children.insert(row, at: idx)
                    shiftLo = Swift.min(shiftLo, idx)
                    noteRowUpdate(row, fields: nil)
                } else {
                    let savedLocal = localPatchLocal
                    localPatchLocal = -1
                    let row = makeRow(e, node: node, item: item, index: idx)
                    localPatchLocal = savedLocal
                    children.insert(row, at: idx)
                    updatedFields[ObjectIdentifier(row)] = .some([])
                }
            case let .move(from, to, _):
                children.insert(children.remove(at: from), at: to)
                shiftLo = Swift.min(shiftLo, Swift.min(from, to))
                shiftHi = Swift.max(shiftHi, Swift.max(from, to))
            case let .update(idx, item, fields):
                let row = children[idx]
                row.scope.set(itemSlot, item)
                row.key = rowKey(node, scope: row.scope, item: item)
                noteRowUpdate(row, fields: fields)
            }
        }

        for bucket in removedStash.values {
            for row in bucket { remove(row) }
        }

        if shiftLo <= shiftHi && !children.isEmpty {
            let hi = Swift.min(shiftHi, children.count - 1)
            let smallShift = hi >= shiftLo && hi - shiftLo + 1 <= 4
            let readsIndex = rowsReadIndex(e.node, node)
            let actionsReadIndex = !readsIndex && (smallShift || rowsActionsReadIndex(e.node, node))
            if shiftLo <= hi {
                for idx in shiftLo...hi {
                    let row = children[idx]
                    guard row.scope[indexSlot] != .int(idx) else { continue }
                    row.scope.set(indexSlot, .int(idx))
                    if readsIndex {
                        noteRowUpdate(row, fields: nil)
                    } else if actionsReadIndex {
                        relocal(row, row.scope, count: indexSlot + 1)
                    }
                }
            }
        }

        e.children = children
        for row in updatedRows {
            guard row.parent === e else { continue }
            let fields = updatedFields[ObjectIdentifier(row)] ?? nil
            updateRowWithPatch(row, itemSlot: itemSlot, fields: fields, changed: changed)
        }
        if otherChanged {
            Element.withEach(e.children) { row in
                if updatedFields[ObjectIdentifier(row)] == nil && row.subtreeDeps.intersects(changed) {
                    let before = stats.evaluations
                    updateElement(row, changed: changed, localsChanged: false, force: false)
                    if stats.evaluations != before { stats.rowUpdates += 1 }
                }
            }
        }
        mark(e, .children)
        recomputeUp(e)
        return true
    }

    private struct LazyRowQueue<Metadata> {
        private var first: (Element, Metadata)?
        private var rest: ArraySlice<(Element, Metadata)> = []

        mutating func append(_ row: Element, _ metadata: Metadata) {
            if first == nil {
                first = (row, metadata)
            } else {
                rest.append((row, metadata))
            }
        }

        mutating func popFirst() -> (Element, Metadata)? {
            guard let first else { return nil }
            self.first = rest.popFirst()
            return first
        }

        func forEachRemaining(_ visit: (Element) -> Void) {
            if let first { visit(first.0) }
            for (row, _) in rest { visit(row) }
        }
    }

    private func reconcileLazy(_ e: Element, node: Node, items: [Value], changed: SlotSet) {
        var old: [Value: LazyRowQueue<CGFloat>] = [:]
        var reusableCount = 0
        var oldFirst = Int.max, oldLast = -1
        let oldCount = e.rowCount
        for (i, r) in (e.lazyRows ?? []).enumerated() {
            if let row = r {
                old[row.key, default: LazyRowQueue()].append(row, e.rowHeights[i])
                reusableCount += 1
                oldFirst = min(oldFirst, i)
                oldLast = i
            }
        }
        var rows = [Element?](repeating: nil, count: items.count)
        var heights = hintedHeights(e, items)
        var children: [Element] = []
        if !old.isEmpty {
            var inserted = false
            var firstMatched = Int.max, lastMatched = -1
            var locals = rowLocals(e, node: node, item: .null, index: 0)
            let itemSlot = locals.count - 2
            var outer = OuterLocalChanges(locals.prefix(itemSlot))
            let template = rowTemplate(e.node, node)
            for (i, item) in items.enumerated() {
                locals[itemSlot] = item
                locals[itemSlot + 1] = .int(i)
                let key = rowKey(node, locals: locals, item: item)
                guard let index = old.index(forKey: key), let (row, h) = old.values[index].popFirst() else {
                    inserted = true
                    continue
                }
                let before = stats.evaluations
                let rowChanged = updateMatchedRow(row, template: template, locals: locals, outer: &outer, changed: changed)
                if stats.evaluations != before { stats.rowUpdates += 1 }
                recomputeSubtree(row)
                rows[i] = row
                if !rowChanged || rowHeightHint == nil { heights[i] = rowChanged ? 0 : h }
                children.append(row)
                firstMatched = min(firstMatched, i)
                lastMatched = i
                if children.count == reusableCount, i + 1 < items.count,
                   node.prop(.key) == nil || ListKeyExtractor.pure(node: node, exprs: exprs) != nil {
                    inserted = true
                    break
                }
            }
            if inserted {
                let lower = oldFirst == 0 ? 0 : firstMatched
                let upper = oldLast == oldCount - 1 ? Int.max : lastMatched
                e.insertedSpan = lower <= upper ? lower...upper : nil
            }
        }
        for queue in old.values { queue.forEachRemaining(remove) }
        e.lazyRows = rows
        e.rowHeights = heights
        e.children = children
        e.offsetsValid = false
        refreshSticky(e, node: node, items: items)
        mark(e, .children)
    }

    private struct StickyTemplate {
        var hasSticky = false
        var hasSection = false
        var hasHeaders: Bool { hasSticky || hasSection }
        var deps = SlotSet()
        var expressions: [Int32] = []
        var readsIndex = false
    }

    private var stickyTemplates: [Int32: StickyTemplate] = [:]
    private var headerBindings: [Int32: [Int]] = [:]

    private func stickyTemplate(_ id: Int32, _ node: Node) -> StickyTemplate {
        if let template = stickyTemplates[id] { return template }
        var template = StickyTemplate()
        func note(_ prop: PropValue?) {
            guard case let .expr(x)? = prop else { return }
            template.deps.formUnion(exprs[Int(x)].deps)
            template.expressions.append(x)
            template.readsIndex = template.readsIndex || expressionReadsLocal(x, index: Int32(node.locals) + 1)
        }
        func visit(_ id: Int32) -> Bool {
            let child = nodes[Int(id)]
            if child.kind == .conditional || child.kind == .group || child.kind == .bind {
                let first = template.expressions.count
                var hasHeaders = false
                for branch in child.children where visit(branch) { hasHeaders = true }
                guard hasHeaders else { return false }
                if child.kind == .conditional { note(child.prop(.condition)) }
                if child.kind == .bind {
                    var required: [Int] = []
                    for index in child.props.indices.reversed() {
                        let local = Int32(child.locals) + Int32(index)
                        if template.expressions[first...].contains(where: { expressionReadsLocal($0, index: local) }) {
                            required.append(index)
                            note(child.props[index].value)
                        }
                    }
                    headerBindings[id] = required.reversed()
                }
                return true
            }
            let sticky = child.prop(.sticky)
            let section = child.prop(.section)
            if sticky != nil { template.hasSticky = true }
            if section != nil { template.hasSection = true }
            note(sticky)
            note(section)
            return sticky != nil || section != nil
        }
        for child in node.children { _ = visit(child) }
        stickyTemplates[id] = template
        return template
    }

    private func stickyInputsChanged(_ e: Element, node: Node, changed: SlotSet) -> Bool {
        let template = stickyTemplate(e.node, node)
        return template.deps.intersects(changed) && template.expressions.contains { affected(exprs[Int($0)], $0, changed) }
    }

    private func revealRowField(_ node: Node) -> LoomFieldSite? {
        guard node.children.count == 1 else { return nil }
        let row = nodes[Int(node.children[0])]
        guard case let .expr(expression)? = row.prop(.id), exprs.indices.contains(Int(expression)),
              case let .operand(.localField(slot, field)) = exprs[Int(expression)].fast,
              slot == Int(node.locals) else { return nil }

        var remaining = 128
        func hasSingleID(_ node: Node, depth: Int) -> Bool {
            guard remaining > 0, depth < 32, depth == 0 || node.prop(.id) == nil else { return false }
            switch node.kind {
            case .conditional, .forEach, .bind, .fits:
                return false
            default:
                break
            }
            remaining -= 1
            return node.children.allSatisfy { hasSingleID(nodes[Int($0)], depth: depth + 1) }
        }
        return hasSingleID(row, depth: 0) ? field : nil
    }

    private func makeRevealRowOffsets(_ items: [Value], field: LoomFieldSite) -> [String: Int]? {
        var offsets: [String: Int] = [:]
        offsets.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            guard case let .record(record) = item else { return nil }
            let value = field.read(record)
            switch value {
            case .list, .record:
                return nil
            default:
                break
            }
            guard offsets.updateValue(index, forKey: value.text) == nil else { return nil }
        }
        return offsets
    }

    private func revealRowOffsets(_ list: Element, _ node: Node, _ items: [Value]) -> [String: Int]? {
        guard trust == .app, !running, !hasLazyRowResources, !hasFlushListOps, pendingListOps.isEmpty,
              list.displayOrder == nil, (256...65_536).contains(items.count) else { return nil }
        switch list.revealRowLookup {
        case let .indexed(offsets):
            return offsets
        case let .candidate(field):
            let offsets = makeRevealRowOffsets(items, field: field)
            list.revealRowLookup = offsets.map(RevealRowLookup.indexed) ?? .unavailable
            return offsets
        case .unavailable:
            return nil
        case nil:
            list.revealRowLookup = revealRowField(node).map(RevealRowLookup.candidate) ?? .unavailable
            return nil
        }
    }

    public func realizeRow(withId id: String, in only: Element? = nil) -> Element? {
        guard !isPreparingLazyRowResource else { return nil }
        func carries(_ i: Int32, _ locals: [Value], depth: Int) -> Bool {
            guard depth < 32 else { return false }
            let nd = nodes[Int(i)]
            switch nd.kind {
            case .conditional:
                let cond: Value
                switch nd.prop(.condition) {
                case let .constant(v)?: cond = v
                case let .expr(x)?: cond = eval(x, locals)
                default: cond = .null
                }
                guard let b = cond.isTruthy ? nd.children.first : (nd.children.count > 1 ? nd.children[1] : nil) else { return false }
                return carries(b, locals, depth: depth + 1)
            case .forEach:
                return false
            default:
                switch nd.prop(.id) {
                case let .constant(v)?: if v.text == id { return true }
                case let .expr(x)?: if eval(x, locals).text == id { return true }
                default: break
                }
                return nd.children.contains { carries($0, locals, depth: depth + 1) }
            }
        }
        for fe in only.map({ [$0] }) ?? lazyForEaches {
            guard let rows = fe.lazyRows else { continue }
            let node = nodes[Int(fe.node)]
            let items = forEachItems(fe, node: node)
            guard items.count == rows.count else { continue }
            if let offsets = revealRowOffsets(fe, node, items) {
                if let index = offsets[id], rows.indices.contains(index), rows[index] == nil { return realize(fe, row: index) }
                continue
            }
            var locals = rowLocals(fe, node: node, item: .null, index: 0)
            let itemSlot = locals.count - 2
            for i in 0..<items.count where rows[i] == nil {
                locals[itemSlot] = items[i]
                locals[itemSlot + 1] = .int(i)
                if node.children.contains(where: { carries($0, locals, depth: 0) }) { return realize(fe, row: i) }
            }
        }
        return nil
    }

    private func stickyValue(_ i: Int32, _ locals: [Value], _ key: PropKey = .sticky) -> Value? {
        let nd = nodes[Int(i)]
        func value(_ p: PropValue?) -> Value {
            switch p {
            case let .constant(v)?: return v
            case let .expr(x)?: return eval(x, locals)
            default: return .null
            }
        }
        switch nd.kind {
        case .conditional:
            let branch = value(nd.prop(.condition)).isTruthy ? nd.children.first : (nd.children.count > 1 ? nd.children[1] : nil)
            guard let b = branch else { return nil }
            return stickyValue(b, locals, key)
        case .bind:
            guard let required = headerBindings[i] else { return nil }
            guard let last = required.last else { fallthrough }
            let base = Int(nd.locals)
            var bound: [Value] = []
            bound.reserveCapacity(base + last + 1)
            bound.append(contentsOf: locals.prefix(base))
            for index in required {
                while bound.count < base + index { bound.append(.null) }
                switch nd.props[index].value {
                case let .expr(x): bound.append(eval(x, bound))
                case let .constant(v): bound.append(v)
                default: bound.append(.null)
                }
            }
            for child in nd.children { if let v = stickyValue(child, bound, key) { return v } }
            return nil
        case .group:
            for c in nd.children { if let v = stickyValue(c, locals, key) { return v } }
            return nil
        default:
            guard let p = nd.prop(key) else { return nil }
            return value(p)
        }
    }

    private struct StickyRows {
        var sticky: [Int] = []
        var sections: [Int] = []
        var fixed: [Int] = []

        mutating func replace(_ range: Range<Int>, with middle: StickyRows, newEnd: Int) {
            sticky = LoomRuntime.patched(sticky, start: range.lowerBound, oldEnd: range.upperBound, newEnd: newEnd, middle.sticky)
            sections = LoomRuntime.patched(sections, start: range.lowerBound, oldEnd: range.upperBound, newEnd: newEnd, middle.sections)
            fixed = LoomRuntime.patched(fixed, start: range.lowerBound, oldEnd: range.upperBound, newEnd: newEnd, middle.fixed)
        }

        mutating func reverse(in range: Range<Int>) {
            func mirrored(_ indices: [Int]) -> [Int] {
                indices.reversed().map { range.lowerBound + (range.upperBound - 1 - $0) }
            }
            sticky = mirrored(sticky)
            sections = mirrored(sections)
            fixed = mirrored(fixed)
        }

        mutating func move(from: Int, to: Int) {
            let moved = StickyRows(sticky: sticky.contains(from) ? [to] : [],
                                   sections: sections.contains(from) ? [to] : [],
                                   fixed: fixed.contains(from) ? [to] : [])
            replace(from..<(from + 1), with: StickyRows(), newEnd: from)
            replace(to..<to, with: moved, newEnd: to + 1)
        }
    }

    private func noteStickyRow(_ node: Node, template: StickyTemplate, index: Int, locals: [Value], rows: inout StickyRows) {
        if template.hasSticky {
            for child in node.children {
                guard let value = stickyValue(child, locals) else { continue }
                if value.isTruthy {
                    rows.sticky.append(index)
                    rows.sections.append(index)
                    if value == .string("fixed") { rows.fixed.append(index) }
                    return
                }
                break
            }
        }
        guard template.hasSection else { return }
        for child in node.children {
            guard let value = stickyValue(child, locals, .section) else { continue }
            if value.isTruthy { rows.sections.append(index) }
            break
        }
    }

    private func stickyRows(_ e: Element, node: Node, items: [Value], range: Range<Int>) -> StickyRows {
        let template = stickyTemplate(e.node, node)
        var rows = StickyRows()
        var locals = rowLocals(e, node: node, item: .null, index: 0)
        let itemSlot = locals.count - 2
        for index in range {
            locals[itemSlot] = items[index]
            locals[itemSlot + 1] = .int(index)
            noteStickyRow(node, template: template, index: index, locals: locals, rows: &rows)
        }
        return rows
    }

    private func setStickyRows(_ rows: StickyRows, on e: Element) {
        e.stickyRows = rows.sticky.isEmpty && !rows.sections.isEmpty ? nil : rows.sticky
        e.sectionRows = rows.sections
        e.fixedStickyRows = rows.fixed
    }

    private func refreshSticky(_ e: Element, node: Node, items: [Value]) {
        guard stickyTemplate(e.node, node).hasHeaders else { return }
        setStickyRows(stickyRows(e, node: node, items: items, range: items.indices), on: e)
    }

    private func updateSticky(_ e: Element, from index: Int, _ update: () -> Void) {
        let oldSections = e.sectionRows
        let oldSticky = e.stickyRows
        let oldFixed = e.stickyFixed
        update()
        if e.sectionRows != oldSections {
            for row in e.children { row.invalidateLayout() }
            e.reflowFrom = Swift.min(e.reflowFrom, index)
            e.reflowThrough = Int.max
            mark(e, .layout)
        } else if e.stickyRows != oldSticky || e.stickyFixed != oldFixed {
            mark(e, .paint)
        }
    }

    private func applyStickyOps(_ e: Element, node: Node, items: [Value], batch: PendingListOpBatch, changed: SlotSet) {
        guard let sections = e.sectionRows else { return }
        let template = stickyTemplate(e.node, node)
        if stickyInputsChanged(e, node: node, changed: changed) || (batch.structural && template.readsIndex) {
            if batch.structural {
                refreshSticky(e, node: node, items: items)
            } else {
                updateSticky(e, from: 0) { refreshSticky(e, node: node, items: items) }
            }
            return
        }

        var rows = StickyRows(sticky: e.stickyRows ?? [], sections: sections, fixed: e.fixedStickyRows)
        var locals = rowLocals(e, node: node, item: .null, index: 0)
        let itemSlot = locals.count - 2
        var first = Int.max
        func appendHeader(at index: Int, item: Value, to group: inout StickyRows, position: Int) {
            locals[itemSlot] = item
            locals[itemSlot + 1] = .int(index)
            noteStickyRow(node, template: template, index: position, locals: locals, rows: &group)
        }
        var nextOp = 0
        while nextOp < batch.ops.count {
            let op = batch.ops[nextOp]
            nextOp += 1
            switch op {
            case let .insert(index, item):
                var inserted = StickyRows()
                appendHeader(at: index, item: item, to: &inserted, position: index)
                var end = index + 1
                var prepending = false
                while nextOp < batch.ops.count, case let .insert(next, item) = batch.ops[nextOp] {
                    if end == index + 1 { prepending = next == index }
                    guard next == (prepending ? index : end) else { break }
                    appendHeader(at: next, item: item, to: &inserted, position: end)
                    end += 1
                    nextOp += 1
                }
                if prepending { inserted.reverse(in: index..<end) }
                rows.replace(index..<index, with: inserted, newEnd: end)
                first = min(first, index)
            case let .remove(index):
                var lower = index, upper = index + 1
                while nextOp < batch.ops.count, case let .remove(next) = batch.ops[nextOp] {
                    if next == lower { upper += 1 }
                    else if next == lower - 1 { lower -= 1 }
                    else { break }
                    nextOp += 1
                }
                rows.replace(lower..<upper, with: StickyRows(), newEnd: lower)
                first = min(first, lower)
            case let .move(from, to, _):
                rows.move(from: from, to: to)
                first = min(first, from, to)
            case let .update(index, item, _):
                var updated = StickyRows()
                appendHeader(at: index, item: item, to: &updated, position: index)
                rows.replace(index..<(index + 1), with: updated, newEnd: index + 1)
                first = min(first, index)
            }
        }
        if batch.structural {
            setStickyRows(rows, on: e)
        } else {
            updateSticky(e, from: first) { setStickyRows(rows, on: e) }
        }
    }

    private static func patched(_ s: [Int], start p: Int, oldEnd: Int, newEnd: Int, _ middle: [Int]) -> [Int] {
        func lower(_ x: Int) -> Int {
            var a = 0, b = s.count
            while a < b {
                let m = (a + b) / 2
                if s[m] < x { a = m + 1 } else { b = m }
            }
            return a
        }
        let lo = lower(p), hi = lower(oldEnd)
        let delta = newEnd - oldEnd
        if (delta == 0 || hi == s.count) && s[lo..<hi].elementsEqual(middle) { return s }
        var out = Array(s[..<lo])
        out.reserveCapacity(s.count + middle.count - (hi - lo))
        out += middle
        if delta == 0 { out += s[hi...] } else { for i in s[hi...] { out.append(i + delta) } }
        return out
    }

    private func patchSticky(_ e: Element, node: Node, items: [Value], previous: [Value], start p: Int, oldEnd: Int, newEnd: Int, aligned: (Value, Value) -> Bool) {
        guard let sections = e.sectionRows else { return }
        let template = stickyTemplate(e.node, node)
        var rows = StickyRows(sticky: e.stickyRows ?? [], sections: sections, fixed: e.fixedStickyRows)
        rows.replace(p..<oldEnd, with: stickyRows(e, node: node, items: items, range: p..<newEnd), newEnd: newEnd)
        let delta = newEnd - oldEnd
        var locals = rowLocals(e, node: node, item: .null, index: 0)
        let itemSlot = locals.count - 2
        func repatch(_ j: Int) {
            locals[itemSlot] = items[j]
            locals[itemSlot + 1] = .int(j)
            var header = StickyRows()
            noteStickyRow(node, template: template, index: j, locals: locals, rows: &header)
            rows.replace(j..<(j + 1), with: header, newEnd: j + 1)
        }
        for i in 0..<p where !aligned(previous[i], items[i]) { repatch(i) }
        for i in oldEnd..<previous.count where !aligned(previous[i], items[i + delta]) { repatch(i + delta) }
        setStickyRows(rows, on: e)
    }

    private func reconcileLazyEdit(_ e: Element, node: Node, items: [Value], previous: [Value], changed: SlotSet, localsChanged: Bool, precomputed: LazyEdit? = nil) -> Bool {
        let m = previous.count, n = items.count
        guard m > 0, n > 0, e.rowCount == m, e.rowHeights.count == m, e.rowOffsets.count == m, e.offsetsValid else { return false }
        let edit = precomputed ?? LazyEdit.find(previous, items)
        let p = edit.start, oldEnd = edit.oldEnd, newEnd = edit.newEnd
        let delta = n - m
        let base = Int(node.locals)
        let itemSlot = base, indexSlot = base + 1
        let outer = rowLocals(e, node: node, item: .null, index: 0).prefix(base)
        var outerChanges = OuterLocalChanges(outer)
        let template = rowTemplate(e.node, node)
        let keyNeedsEval = rowKeyNeedsEval(node)
        var kept: [(row: Element, from: Int, to: Int)] = []
        kept.reserveCapacity(e.children.count)
        var middle: [Value: LazyRowQueue<Int>] = [:]
        var oldFirst = Int.max, oldLast = -1
        var locals = rowLocals(e, node: node, item: .null, index: 0)
        for row in e.children {
            guard row.locals.count == indexSlot + 1, let i = row.locals[indexSlot].asInt, i >= 0, i < m, e.lazyRows?[i] === row else { return false }
            oldFirst = min(oldFirst, i)
            oldLast = max(oldLast, i)
            if i >= p && i < oldEnd {
                middle[row.key, default: LazyRowQueue()].append(row, i)
                continue
            }
            let j = i < p ? i : i + delta
            guard j >= 0, j < n else { return false }
            if keyNeedsEval || !LazyEdit.same(row.locals[itemSlot], items[j]) {
                locals[itemSlot] = items[j]
                locals[indexSlot] = .int(j)
                guard rowKey(node, locals: locals, item: items[j]) == row.key else { return false }
            }
            kept.append((row, i, j))
        }
        var middleRows = [Element?](repeating: nil, count: newEnd - p)
        var middleHeights = [CGFloat](repeating: 0, count: newEnd - p)
        var inserted = false
        if newEnd > p {
            if middle.isEmpty {
                inserted = true
                if rowHeightHint != nil { for j in p..<newEnd { middleHeights[j - p] = hintedHeight(e, items[j]) } }
            } else {
                for j in p..<newEnd {
                    locals[itemSlot] = items[j]
                    locals[indexSlot] = .int(j)
                    let key = rowKey(node, locals: locals, item: items[j])
                    guard let index = middle.index(forKey: key), let (row, i) = middle.values[index].popFirst() else {
                        inserted = true
                        middleHeights[j - p] = hintedHeight(e, items[j])
                        continue
                    }
                    kept.append((row, i, j))
                    middleRows[j - p] = row
                    let hinted = rowHeightHint != nil && !LazyEdit.same(row.locals[itemSlot], items[j]) ? hintedHeight(e, items[j]) : 0
                    middleHeights[j - p] = hinted > 0 ? hinted : e.rowHeights[i]
                }
            }
        }
        for queue in middle.values { queue.forEachRemaining(remove) }
        var firstMatched = Int.max, lastMatched = -1
        var children: [Element] = []
        children.reserveCapacity(kept.count)
        for (row, i, j) in kept {
            firstMatched = min(firstMatched, j)
            lastMatched = max(lastMatched, j)
            children.append(row)
            let item = items[j]
            let before = stats.evaluations
            defer { if stats.evaluations != before { stats.rowUpdates += 1 } }
            if !LazyEdit.same(row.locals[itemSlot], item) {
                row.scope.assign(outer)
                row.scope.set(itemSlot, item)
                row.scope.set(indexSlot, .int(j))
                Element.withEach(row.children) { c in
                    update(c, changed: changed, localsChanged: true)
                }
            } else {
                var touched = outerChanges.apply(to: row.scope)
                if !LazyEdit.identical(row.locals[itemSlot], item) { row.scope.set(itemSlot, item) }
                if i != j {
                    row.scope.set(indexSlot, .int(j))
                    touched.insert(indexSlot)
                }
                updateRowLocals(row, template: template, touched: touched, changed: changed)
            }
            recomputeSubtree(row)
        }
        if e.stickyRows != nil || e.sectionRows != nil {
            let aligned: (Value, Value) -> Bool = { LazyEdit.same($0, $1) || $0 == $1 }
            if !refreshing && !localsChanged && !stickyInputsChanged(e, node: node, changed: changed)
                && (delta == 0 || !stickyTemplate(e.node, node).readsIndex) {
                patchSticky(e, node: node, items: items, previous: previous, start: p, oldEnd: oldEnd, newEnd: newEnd, aligned: aligned)
            } else {
                refreshSticky(e, node: node, items: items)
            }
        }
        let placed = e.lazyState.rowsPlaced
        var replacedLo = Int.max, replacedHi = -1
        if delta == 0, let current = e.lazyRows {
            for j in p..<newEnd where middleRows[j - p] !== current[j] {
                replacedLo = min(replacedLo, j)
                replacedHi = max(replacedHi, j)
            }
        }
        e.lazyRows?.replaceSubrange(p..<oldEnd, with: middleRows)
        e.rowHeights.replaceSubrange(p..<oldEnd, with: middleHeights)
        if delta == 0 {
            e.lazyState.rowsPlaced = placed
        } else {
            e.rowOffsets.replaceSubrange(p..<oldEnd, with: repeatElement(CGFloat(0), count: newEnd - p))
        }
        if newEnd > p || oldEnd > p {
            e.reflowFrom = min(e.reflowFrom, p)
            e.reflowThrough = max(e.reflowThrough, newEnd - 1)
        }
        e.children = children
        if inserted {
            let lower = max(p, oldFirst == 0 ? 0 : firstMatched)
            let upper = min(newEnd - 1, oldLast == m - 1 ? Int.max : lastMatched)
            e.insertedSpan = lower <= upper ? lower...upper : nil
        }
        if delta == 0 {
            if replacedLo <= replacedHi { e.lazyState.excludeCreated(replacedLo..<(replacedHi + 1)) }
            mark(e, .children, sameRowOrder: true)
        } else {
            mark(e, .children)
        }
        return true
    }

    private func relocal(_ e: Element, _ scope: LocalScope, count: Int) {
        for c in e.children {
            if c.scope !== e.scope { c.scope.copyPrefix(from: scope, count: count) }
            relocal(c, scope, count: count)
        }
    }

    private func relocal(_ e: Element, _ scope: LocalScope, slots: [Int]) {
        for c in e.children {
            if c.scope !== e.scope {
                for slot in slots where slot < scope.count { c.scope.set(slot, scope[slot]) }
            }
            relocal(c, scope, slots: slots)
        }
    }

    private var indexReaders: [Int32: Bool] = [:]
    private var indexActionReaders: [Int32: Bool] = [:]

    private func rowsActionsReadIndex(_ id: Int32, _ node: Node) -> Bool {
        if let r = indexActionReaders[id] { return r }
        let index = Int32(Int(node.locals) + 1)
        func readsExpr(_ x: Int32, depth: Int = 0) -> Bool {
            guard Int(x) < exprs.count else { return false }
            let ex = exprs[Int(x)]
            guard ex.usesLocals else { return false }
            guard depth < 16 else { return true }
            for i in ex.code {
                switch i {
                case let .local(l) where l == index: return true
                case let .each(_, f, _) where Int(f) < exprs.count: if readsExpr(f, depth: depth + 1) { return true }
                default: break
                }
            }
            return false
        }
        var visited = Set<Int32>()
        func readsOps(_ ops: [ActionOp]) -> Bool {
            for op in ops {
                switch op {
                case let .set(_, e), let .append(_, e), let .remove(_, e), let .bind(e):
                    if readsExpr(e) { return true }
                case let .emit(_, args), let .host(_, args):
                    if args.contains(where: { readsExpr($0) }) { return true }
                case let .setField(_, i, _, e), let .setIndex(_, i, e):
                    if readsExpr(i) || readsExpr(e) { return true }
                case let .setLocal(l, e):
                    if l == index || readsExpr(e) { return true }
                case let .animate(_, inner):
                    if readsOps(inner) { return true }
                case let .ifElse(c, t, o):
                    if readsExpr(c) || readsOps(t) || readsOps(o) { return true }
                case let .timer(_, key, delay, _, inner):
                    if readsExpr(delay) || key.map({ readsExpr($0) }) == true || readsOps(inner) { return true }
                case let .cancelTimer(expr):
                    if readsExpr(expr) { return true }
                case .toggle:
                    break
                case let .awaitGroup(_, branches, timeout, _, resume, _, onError):
                    if branches.contains(where: { $0.args.contains(where: { readsExpr($0) }) }) || (timeout >= 0 && readsExpr(timeout)) { return true }
                    if resume >= 0, Int(resume) < document.actions.count, visited.insert(resume).inserted, readsOps(document.actions[Int(resume)].ops) { return true }
                    if onError >= 0, Int(onError) < document.actions.count, visited.insert(onError).inserted, readsOps(document.actions[Int(onError)].ops) { return true }
                case let .awaitHost(_, args, timeout, _, resume, _, onError):
                    if args.contains(where: { readsExpr($0) }) || (timeout >= 0 && readsExpr(timeout)) { return true }
                    if resume >= 0, Int(resume) < document.actions.count, visited.insert(resume).inserted, readsOps(document.actions[Int(resume)].ops) { return true }
                    if onError >= 0, Int(onError) < document.actions.count, visited.insert(onError).inserted, readsOps(document.actions[Int(onError)].ops) { return true }
                case let .jump(target):
                    if target >= 0, Int(target) < document.actions.count, visited.insert(target).inserted, readsOps(document.actions[Int(target)].ops) { return true }
                }
            }
            return false
        }
        func visit(_ i: Int32) -> Bool {
            let nd = nodes[Int(i)]
            for p in nd.props {
                if case let .action(a) = p.value, Int(a) < document.actions.count, readsOps(document.actions[Int(a)].ops) {
                    return true
                }
            }
            return nd.children.contains { visit($0) }
        }
        let r = node.children.contains { visit($0) }
        indexActionReaders[id] = r
        return r
    }

    private func expressionReadsLocal(_ x: Int32, index: Int32, depth: Int = 0) -> Bool {
        let ex = exprs[Int(x)]
        guard ex.usesLocals else { return false }
        guard depth < 16 else { return true }
        for instruction in ex.code {
            switch instruction {
            case let .local(local) where local == index: return true
            case let .each(_, body, base) where body >= 0 && Int(body) < exprs.count && index < Int32(base):
                if expressionReadsLocal(body, index: index, depth: depth + 1) { return true }
            default: break
            }
        }
        return false
    }

    private func rowsReadIndex(_ id: Int32, _ node: Node) -> Bool {
        if let r = indexReaders[id] { return r }
        let index = Int32(node.locals) + 1
        func visit(_ i: Int32) -> Bool {
            let nd = nodes[Int(i)]
            for p in nd.props { if case let .expr(x) = p.value, expressionReadsLocal(x, index: index) { return true } }
            return nd.children.contains { visit($0) }
        }
        let r = node.children.contains { visit($0) }
        indexReaders[id] = r
        return r
    }

    private func rowKeyNeedsEval(_ node: Node) -> Bool {
        guard let p = node.prop(.key) else { return false }
        guard case let .expr(x) = p else { return false }
        let ex = exprs[Int(x)]
        let index = Int32(Int(node.locals) + 1)
        return !ex.deps.isEmpty || ex.calls || ex.code.contains { if case let .local(l) = $0 { return l == index } else { return false } }
    }

    private func reconcile(_ e: Element, node: Node, changed: SlotSet, localsChanged: Bool, previous: [Value]? = nil, edit: LazyEdit? = nil) {
        let items = e.isLazy ? forEachItems(e, node: node) : eager(forEachItems(e, node: node), node)
        if e.isLazy {
            if let previous = previous, reconcileLazyEdit(e, node: node, items: items, previous: previous, changed: changed, localsChanged: localsChanged, precomputed: edit) { return }
            reconcileLazy(e, node: node, items: items, changed: changed)
            return
        }
        let current = e.children
        var next: [Element] = []
        next.reserveCapacity(items.count)
        var structural = items.count != current.count
        var first: [Value: Element] = [:]
        var duplicates: [Value: [Element]] = [:]
        var inOrder = true
        var locals = rowLocals(e, node: node, item: .null, index: 0)
        let itemSlot = locals.count - 2
        var outer = OuterLocalChanges(locals.prefix(itemSlot))
        let template = rowTemplate(e.node, node)
        for (i, item) in items.enumerated() {
            locals[itemSlot] = item
            locals[itemSlot + 1] = .int(i)
            let key = rowKey(node, locals: locals, item: item)
            var match: Element? = nil
            if inOrder {
                if i < current.count && current[i].key == key {
                    match = current[i]
                } else {
                    inOrder = false
                    for row in current[i...].reversed() {
                        if let later = first.updateValue(row, forKey: row.key) {
                            duplicates[row.key, default: []].append(later)
                        }
                    }
                }
            }
            if !inOrder {
                match = first.removeValue(forKey: key)
                if !duplicates.isEmpty, let later = duplicates[key]?.popLast() {
                    first[key] = later
                }
            }
            if let row = match {
                if !structural && (i >= current.count || current[i] !== row) { structural = true }
                let before = stats.evaluations
                updateMatchedRow(row, template: template, locals: locals, outer: &outer, changed: changed)
                if stats.evaluations != before { stats.rowUpdates += 1 }
                recomputeSubtree(row)
                next.append(row)
            } else if canAddElement() {
                structural = true
                next.append(makeRow(e, node: node, item: item, index: i))
            }
        }
        if inOrder {
            for row in current[min(items.count, current.count)...] { remove(row) }
        } else {
            for (key, row) in first {
                remove(row)
                if let rest = duplicates[key] {
                    for other in rest.reversed() { remove(other) }
                }
            }
        }
        e.children = next
        if structural { mark(e, .children) }
    }
}

struct LocalReadSummary {
    let reads: [(local: Int, reads: LoomReads)]?
}

struct LocalRecordChange {
    let local: Int
    var keys: [String]
    let old: Value
}

final class HostEnvironment: LoomEnvironment {
    var inner: LoomEnvironment?
    let pure: [(([Value]) -> Value)?]
    let regexPrograms = LoomRegex.ProgramCache()

    init(inner: LoomEnvironment?, pure: [(([Value]) -> Value)?]) {
        self.inner = inner
        self.pure = pure
    }

    func localized(_ key: String) -> String { inner?.localized(key) ?? key }

    var loomLocale: Locale { inner?.loomLocale ?? .current }
    var loomTimeZone: TimeZone { inner?.loomTimeZone ?? .current }
    func formatted(_ key: String, _ args: [Value]) -> String? { inner?.formatted(key, args) }

    func host(_ index: Int32, _ args: [Value]) -> Value {
        guard index >= 0, Int(index) < pure.count, let body = pure[Int(index)] else { return .null }
        return body(args)
    }
}

extension LoomRuntime {
    private func profiledEval(_ e: Int32, _ locals: ValueBuffer, _ profiler: LoomProfiler) -> Value {
        stats.evaluations += 1
        let i = Int(e)
        guard i >= 0 && i < exprs.count else { return .null }
        let failed = exceeded
        if trust < .app {
            if exceeded != nil || (running && !actionCanProceed()) { return .null }
            if !running && work - frameWorkStart > LoomRuntimeLimits.frameWork {
                exceeded = "frame instruction limit"
                profiler.record(LoomRuntimeFault(message: "frame instruction limit", frames: profiler.trace(.instructionLimit, frames: [e], arguments: [], document: document, redactor: redactor()).frames))
                return .null
            }
        }
        let probe = profiler.probe
        probe.prepare(exprs.count)
        let before = work
        var spent = 0
        var stack = VMValues()
        swap(&stack, &vmStack)
        stack.probe = probe
        probe.beginEvaluation(e)
        let value = VM.eval(exprs[i], slots: slots, locals: locals, env: hostEnvironment ?? environment, program: exprs, work: &spent,
                            allowance: trust < .app ? VM.stepLimit : LoomRuntimeLimits.appExpressionSteps, stack: &stack)
        let pending = probe.endEvaluation()
        stack.probe = nil
        swap(&stack, &vmStack)
        work += spent
        if let pending {
            profiler.record(profiler.trace(pending.fault, frames: pending.frames, arguments: pending.arguments, document: document, redactor: redactor()))
        }
        if trust < .app && running {
            if work - before > VM.stepLimit { lastActionError = "expression instruction limit" }
            guard actionCanProceed() else {
                if failed == nil, pending == nil, let message = exceeded ?? lastActionError {
                    profiler.record(LoomRuntimeFault(message: message, frames: profiler.trace(.instructionLimit, frames: [e], arguments: [], document: document, redactor: redactor()).frames))
                }
                return .null
            }
        }
        return value
    }
}
