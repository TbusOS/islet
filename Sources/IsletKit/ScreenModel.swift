import Foundation

/// A very small terminal screen model, only to answer "is there text in the input box that someone typed but hasn't sent?".
///
/// Why not just use the text from `terminal.read`: in an empty input box Claude Code 2.1.353 draws a placeholder in dim (SGR 2)
/// (`Try "create a util logging.py that…"`), and after a turn it also draws a suggested next message in dim
/// (such as "reply with just 5"). In plain text both look the same as a real draft (tested end to end in step 1,
/// logs/probe/screen-3-cleared.txt, screen-6-approved.txt). So we need to know whether each cell is dim.
///
/// Implements only what Claude Code really uses: cursor movement, erasing, dim in SGR, REP, scroll regions, scrolling on line feed,
/// the alternate screen. Colours, bold and so on aren't recorded. Wide characters take two cells, by the usual East Asian wide ranges.
public final class ScreenModel: @unchecked Sendable {
    public struct Cell: Equatable {
        public var ch: Character = " "
        public var dim = false
        /// Second half of a wide character
        public var cont = false
    }

    public private(set) var cols: Int
    public private(set) var rows: Int
    public private(set) var cursorRow = 0
    public private(set) var cursorCol = 0
    private var grid: [[Cell]]
    private var altGrid: [[Cell]]?
    private var savedCursor = (0, 0)
    private var dim = false
    private var wrapPending = false
    private var top = 0
    private var bottom: Int
    private var lastChar: Character?

    // Parser state
    private enum St { case ground, esc, escSkip1, csi, osc, oscEsc, str, strEsc }
    private var st = St.ground
    private var params = ""
    private var marker: UInt8 = 0
    private var utf8 = [UInt8]()
    private var utf8Need = 0

    public init(cols: Int, rows: Int) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        grid = Self.blank(max(1, cols), max(1, rows))
        bottom = max(1, rows) - 1
    }

    /// Clear the screen, cursor to the top left, attributes reset (used when attaching again)
    public func reset() {
        grid = Self.blank(cols, rows)
        altGrid = nil
        cursorRow = 0
        cursorCol = 0
        dim = false
        wrapPending = false
        top = 0
        bottom = rows - 1
        st = .ground
        utf8.removeAll()
        utf8Need = 0
    }

    static func blank(_ c: Int, _ r: Int) -> [[Cell]] { Array(repeating: Array(repeating: Cell(), count: c), count: r) }

    /// Resize: keeps the content at the top left and clamps the cursor to the new size. The program usually redraws the whole screen afterwards.
    public func resize(cols c: Int, rows r: Int) {
        let c = max(1, c), r = max(1, r)
        guard c != cols || r != rows else { return }
        var g = Self.blank(c, r)
        for y in 0 ..< min(r, rows) {
            for x in 0 ..< min(c, cols) { g[y][x] = grid[y][x] }
        }
        grid = g
        if altGrid != nil { altGrid = Self.blank(c, r) }
        cols = c
        rows = r
        top = 0
        bottom = r - 1
        cursorRow = min(cursorRow, r - 1)
        cursorCol = min(cursorCol, c - 1)
        wrapPending = false
    }

    /// Text on the screen. With `hideDim` true, dim cells count as spaces (placeholder and suggestion disappear).
    public func text(hideDim: Bool = false) -> String {
        grid.map { row in
            var s = ""
            for cell in row where !cell.cont {
                s.append(hideDim && cell.dim ? " " : cell.ch)
            }
            while s.hasSuffix(" ") { s.removeLast() }
            return s
        }.joined(separator: "\n")
    }

    /// For development in step 4: row and starting cell of this text on the screen (in cells, a wide character takes two). nil if not found
    public func locate(_ needle: String) -> (row: Int, col: Int)? {
        guard !needle.isEmpty else { return nil }
        for (y, row) in grid.enumerated() {
            var chars: [Character] = []
            var colOf: [Int] = []
            for (x, cell) in row.enumerated() where !cell.cont {
                chars.append(cell.ch)
                colOf.append(x)
            }
            let line = String(chars)
            guard let r = line.range(of: needle) else { continue }
            let i = line.distance(from: line.startIndex, to: r.lowerBound)
            return (y, colOf[i])
        }
        return nil
    }

    /// Step 4, ⌘-click: the run without spaces at `row`, `col` (from 0; the second half of a wide character counts too), minus brackets, quotes and
    /// closing punctuation at both ends. nil on a space or out of range. Paths with spaces or wrapped onto two lines aren't fully recognised
    public func token(row: Int, col: Int) -> String? {
        guard row >= 0, row < grid.count, col >= 0 else { return nil }
        var chars: [Character] = []
        var colOf: [Int] = []
        for (x, cell) in grid[row].enumerated() where !cell.cont {
            chars.append(cell.ch)
            colOf.append(x)
        }
        guard let i = colOf.lastIndex(where: { $0 <= col }), chars[i] != " " else { return nil }
        var a = i, b = i
        while a > 0, chars[a - 1] != " " { a -= 1 }
        while b + 1 < chars.count, chars[b + 1] != " " { b += 1 }
        var t = Substring(String(chars[a ... b]))
        // l10n-ignore-begin: Chinese punctuation around paths; not shown to users
        let open: Set<Character> = ["\"", "'", "`", "(", "[", "{", "<", "「", "『", "（", "【"]
        let close: Set<Character> = ["\"", "'", "`", ")", "]", "}", ">", "」", "』", "）", "】", ",", ".", ";", ":", "!", "?", "。", "，", "；", "：", "！", "？", "、"]
        // l10n-ignore-end
        while let f = t.first, open.contains(f) { t = t.dropFirst() }
        while let l = t.last, close.contains(l) { t = t.dropLast() }
        return t.isEmpty ? nil : String(t)
    }

    public func feed(_ data: Data) {
        for b in data { byte(b) }
    }

    /// How far down the content reaches (rows from 1, 0 if empty): the last row with text, or the one right below if the cursor is there (input line).
    /// In split view the input bar covers the bottom of the pane; the screen only moves up if content would be covered (DESIGN.md §19, item 7)
    public func contentRows() -> Int {
        var last = -1
        for r in stride(from: rows - 1, through: 0, by: -1) where grid[r].contains(where: { $0.ch != " " }) {
            last = r
            break
        }
        let withCursor = cursorRow == last + 1 ? cursorRow : last
        return max(last, withCursor) + 1
    }

    // MARK: - Bytes

    private func byte(_ b: UInt8) {
        switch st {
        case .ground: ground(b)
        case .esc: escape(b)
        case .escSkip1: st = .ground
        case .csi: csi(b)
        case .osc:
            if b == 0x07 { st = .ground } else if b == 0x1B { st = .oscEsc }
        case .oscEsc: st = b == UInt8(ascii: "\\") ? .ground : .osc
        case .str:
            if b == 0x1B { st = .strEsc }
        case .strEsc: st = b == UInt8(ascii: "\\") ? .ground : .str
        }
    }

    private func ground(_ b: UInt8) {
        if utf8Need > 0 {
            if b & 0xC0 == 0x80 {
                utf8.append(b)
                utf8Need -= 1
                if utf8Need == 0 {
                    if let s = String(bytes: utf8, encoding: .utf8), let ch = s.first { put(ch) }
                    utf8.removeAll()
                }
                return
            }
            utf8.removeAll()
            utf8Need = 0
        }
        switch b {
        case 0x1B:
            st = .esc
        case 0x0D:
            cursorCol = 0
            wrapPending = false
        case 0x0A, 0x0B, 0x0C:
            lineFeed()
        case 0x08:
            if cursorCol > 0 { cursorCol -= 1 }
            wrapPending = false
        case 0x09:
            cursorCol = min(cols - 1, (cursorCol / 8 + 1) * 8)
        case 0x00 ..< 0x20, 0x7F:
            break
        case 0x20 ..< 0x7F:
            put(Character(UnicodeScalar(b)))
        case 0xC0 ..< 0xE0:
            utf8 = [b]
            utf8Need = 1
        case 0xE0 ..< 0xF0:
            utf8 = [b]
            utf8Need = 2
        case 0xF0 ..< 0xF8:
            utf8 = [b]
            utf8Need = 3
        default:
            break
        }
    }

    private func escape(_ b: UInt8) {
        st = .ground
        switch b {
        case UInt8(ascii: "["):
            st = .csi
            params = ""
            marker = 0
        case UInt8(ascii: "]"):
            st = .osc
        case UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
            st = .str
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "#"), UInt8(ascii: "%"):
            st = .escSkip1
        case UInt8(ascii: "7"):
            savedCursor = (cursorRow, cursorCol)
        case UInt8(ascii: "8"):
            (cursorRow, cursorCol) = savedCursor
            wrapPending = false
        case UInt8(ascii: "D"):
            lineFeed()
        case UInt8(ascii: "E"):
            cursorCol = 0
            lineFeed()
        case UInt8(ascii: "M"):
            if cursorRow == top { scrollDown(1) } else if cursorRow > 0 { cursorRow -= 1 }
        case UInt8(ascii: "c"):
            grid = Self.blank(cols, rows)
            cursorRow = 0
            cursorCol = 0
            dim = false
            top = 0
            bottom = rows - 1
        default:
            break
        }
    }

    private func csi(_ b: UInt8) {
        switch b {
        case 0x30 ... 0x3B:
            params.append(Character(UnicodeScalar(b)))
        case 0x3C ... 0x3F:
            if params.isEmpty, marker == 0 { marker = b } else { params.append(Character(UnicodeScalar(b))) }
        case 0x20 ... 0x2F:
            marker = marker == 0 ? b : marker // intermediate byte: treat it as having a marker; below, only sequences without one are handled
        case 0x40 ... 0x7E:
            st = .ground
            dispatch(b)
        case 0x18, 0x1A:
            st = .ground
        case 0x1B:
            st = .esc
        default:
            break
        }
    }

    private func nums() -> [Int] {
        params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0.split(separator: ":").first ?? "") ?? 0 }
    }

    private func n(_ i: Int = 0, _ def: Int = 1) -> Int {
        let a = nums()
        guard i < a.count, a[i] != 0 else { return def }
        return a[i]
    }

    private func dispatch(_ f: UInt8) {
        // DECSTR (ESC [ ! p): soft reset. The first frame of every hc attach starts with it (logs/probe/attach-islet-s1.raw, after the first 4 bytes)
        if marker == UInt8(ascii: "!"), f == UInt8(ascii: "p") {
            dim = false
            top = 0
            bottom = rows - 1
            wrapPending = false
            return
        }
        if marker == UInt8(ascii: "?") {
            if f == UInt8(ascii: "h") || f == UInt8(ascii: "l") {
                for m in nums() where m == 1049 || m == 1047 || m == 47 { altScreen(f == UInt8(ascii: "h")) }
            }
            return
        }
        guard marker == 0 else { return }
        wrapPending = false
        switch f {
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            cursorRow = clampR(n(0) - 1)
            cursorCol = clampC(n(1) - 1)
        case UInt8(ascii: "G"), UInt8(ascii: "`"):
            cursorCol = clampC(n() - 1)
        case UInt8(ascii: "d"):
            cursorRow = clampR(n() - 1)
        case UInt8(ascii: "A"):
            cursorRow = max(cursorRow >= top ? top : 0, cursorRow - n())
        case UInt8(ascii: "B"), UInt8(ascii: "e"):
            cursorRow = min(cursorRow <= bottom ? bottom : rows - 1, cursorRow + n())
        case UInt8(ascii: "C"), UInt8(ascii: "a"):
            cursorCol = clampC(cursorCol + n())
        case UInt8(ascii: "D"):
            cursorCol = clampC(cursorCol - n())
        case UInt8(ascii: "E"):
            cursorRow = clampR(cursorRow + n())
            cursorCol = 0
        case UInt8(ascii: "F"):
            cursorRow = clampR(cursorRow - n())
            cursorCol = 0
        case UInt8(ascii: "K"):
            switch n(0, 0) {
            case 0: clear(row: cursorRow, from: cursorCol, to: cols)
            case 1: clear(row: cursorRow, from: 0, to: cursorCol + 1)
            default: clear(row: cursorRow, from: 0, to: cols)
            }
        case UInt8(ascii: "J"):
            switch n(0, 0) {
            case 0:
                clear(row: cursorRow, from: cursorCol, to: cols)
                for r in (cursorRow + 1) ..< max(cursorRow + 1, rows) { clear(row: r, from: 0, to: cols) }
            case 1:
                for r in 0 ..< cursorRow { clear(row: r, from: 0, to: cols) }
                clear(row: cursorRow, from: 0, to: cursorCol + 1)
            default:
                for r in 0 ..< rows { clear(row: r, from: 0, to: cols) }
            }
        case UInt8(ascii: "X"):
            clear(row: cursorRow, from: cursorCol, to: min(cols, cursorCol + n()))
        case UInt8(ascii: "P"):
            let k = min(n(), cols - cursorCol)
            grid[cursorRow].removeSubrange(cursorCol ..< cursorCol + k)
            grid[cursorRow].append(contentsOf: Array(repeating: Cell(), count: k))
        case UInt8(ascii: "@"):
            let k = min(n(), cols - cursorCol)
            grid[cursorRow].insert(contentsOf: Array(repeating: Cell(), count: k), at: cursorCol)
            grid[cursorRow].removeLast(k)
        case UInt8(ascii: "L"):
            if (top ... bottom).contains(cursorRow) { scrollDown(n(), from: cursorRow) }
        case UInt8(ascii: "M"):
            if (top ... bottom).contains(cursorRow) { scrollUp(n(), from: cursorRow) }
        case UInt8(ascii: "S"):
            scrollUp(n())
        case UInt8(ascii: "T"):
            scrollDown(n())
        case UInt8(ascii: "b"):
            if let c = lastChar { for _ in 0 ..< min(n(), cols * rows) { put(c) } }
        case UInt8(ascii: "m"):
            sgr()
        case UInt8(ascii: "r"):
            let a = nums()
            let t = (a.first ?? 0) == 0 ? 1 : a[0]
            let bt = a.count > 1 && a[1] != 0 ? a[1] : rows
            if t < bt, bt <= rows {
                top = t - 1
                bottom = bt - 1
                cursorRow = 0
                cursorCol = 0
            }
        case UInt8(ascii: "s"):
            savedCursor = (cursorRow, cursorCol)
        case UInt8(ascii: "u"):
            (cursorRow, cursorCol) = savedCursor
        default:
            break
        }
    }

    private func sgr() {
        let a: [String] = params.isEmpty ? ["0"] : params.split(separator: ";", omittingEmptySubsequences: false).map { $0.isEmpty ? "0" : String($0) }
        var i = 0
        while i < a.count {
            // The form with colons (38:2::r:g:b) is one item as a whole
            if a[i].contains(":") {
                i += 1
                continue
            }
            let v = Int(a[i]) ?? -1
            switch v {
            case 0: dim = false
            case 2: dim = true
            case 22: dim = false
            case 38, 48, 58:
                if i + 1 < a.count, a[i + 1] == "5" { i += 2 } else if i + 1 < a.count, a[i + 1] == "2" { i += 4 }
            default: break
            }
            i += 1
        }
    }

    // MARK: - Writing cells

    private func clampR(_ r: Int) -> Int { min(max(0, r), rows - 1) }
    private func clampC(_ c: Int) -> Int { min(max(0, c), cols - 1) }

    private func clear(row: Int, from: Int, to: Int) {
        guard row >= 0, row < rows, from < to else { return }
        for x in max(0, from) ..< min(cols, to) { grid[row][x] = Cell() }
    }

    private func put(_ ch: Character) {
        let w = Self.width(ch)
        if w == 0 { return }
        lastChar = ch
        if wrapPending {
            cursorCol = 0
            lineFeed()
            wrapPending = false
        }
        if w == 2, cursorCol == cols - 1 {
            grid[cursorRow][cursorCol] = Cell()
            cursorCol = 0
            lineFeed()
        }
        // When overwriting half of a wide character, clear the other half too
        if grid[cursorRow][cursorCol].cont, cursorCol > 0 { grid[cursorRow][cursorCol - 1] = Cell() }
        grid[cursorRow][cursorCol] = Cell(ch: ch, dim: dim, cont: false)
        if w == 2, cursorCol + 1 < cols {
            grid[cursorRow][cursorCol + 1] = Cell(ch: " ", dim: dim, cont: true)
        } else if cursorCol + 1 < cols, grid[cursorRow][cursorCol + 1].cont {
            grid[cursorRow][cursorCol + 1] = Cell()
        }
        if cursorCol + w >= cols {
            cursorCol = cols - 1
            wrapPending = true
        } else {
            cursorCol += w
        }
    }

    private func lineFeed() {
        if cursorRow == bottom { scrollUp(1) } else if cursorRow < rows - 1 { cursorRow += 1 }
    }

    private func scrollUp(_ k: Int, from: Int? = nil) {
        let t = from ?? top
        for _ in 0 ..< min(k, bottom - t + 1) {
            grid.remove(at: t)
            grid.insert(Array(repeating: Cell(), count: cols), at: bottom)
        }
    }

    private func scrollDown(_ k: Int, from: Int? = nil) {
        let t = from ?? top
        for _ in 0 ..< min(k, bottom - t + 1) {
            grid.remove(at: bottom)
            grid.insert(Array(repeating: Cell(), count: cols), at: t)
        }
    }

    private func altScreen(_ on: Bool) {
        if on, altGrid == nil {
            altGrid = grid
            grid = Self.blank(cols, rows)
        } else if !on, let g = altGrid {
            grid = g
            altGrid = nil
        }
    }

    /// Cells per character: common East Asian wide characters and emoji 2, combining characters 0, everything else 1
    public static func width(_ ch: Character) -> Int {
        guard let v = ch.unicodeScalars.first?.value else { return 1 }
        switch v {
        case 0x0300 ... 0x036F, 0x200B ... 0x200F, 0xFE00 ... 0xFE0F: return 0
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF,
             0xA000 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE4F, 0xFF00 ... 0xFF60,
             0xFFE0 ... 0xFFE6, 0x1F300 ... 0x1F64F, 0x1F900 ... 0x1F9FF, 0x20000 ... 0x3FFFD:
            return 2
        default: return 1
        }
    }
}

public extension ClaudeScreen {
    /// Reads the input box from the screen model: the dim placeholder and suggestion don't count as a draft
    static func inputDraft(_ model: ScreenModel) -> String? {
        inputDraft(model.text(hideDim: true))
    }

    /// Reads the permission mode from the screen model (dim text isn't hidden: some versions draw the mode line in dim)
    static func permissionMode(_ model: ScreenModel) -> ModeReading? {
        permissionMode(model.text())
    }
}
