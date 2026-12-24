import Foundation
import GameController

/// Exact QEMU 10.0.12 QKeyCode indices extracted from `qapi/ui.json`.
enum QKeyCode: Int32 {
    case unmapped = 0
    case shift = 1
    case shiftR = 2
    case alt = 3
    case altR = 4
    case ctrl = 5
    case ctrlR = 6
    case menu = 7
    case esc = 8
    case key1 = 9
    case key2 = 10
    case key3 = 11
    case key4 = 12
    case key5 = 13
    case key6 = 14
    case key7 = 15
    case key8 = 16
    case key9 = 17
    case key0 = 18
    case minus = 19
    case equal = 20
    case backspace = 21
    case tab = 22
    case q = 23
    case w = 24
    case e = 25
    case r = 26
    case t = 27
    case y = 28
    case u = 29
    case i = 30
    case o = 31
    case p = 32
    case bracketLeft = 33
    case bracketRight = 34
    case ret = 35
    case a = 36
    case s = 37
    case d = 38
    case f = 39
    case g = 40
    case h = 41
    case j = 42
    case k = 43
    case l = 44
    case semicolon = 45
    case apostrophe = 46
    case graveAccent = 47
    case backslash = 48
    case z = 49
    case x = 50
    case c = 51
    case v = 52
    case b = 53
    case n = 54
    case m = 55
    case comma = 56
    case dot = 57
    case slash = 58
    case spc = 60
    case capsLock = 61
    case f1 = 62
    case f2 = 63
    case f3 = 64
    case f4 = 65
    case f5 = 66
    case f6 = 67
    case f7 = 68
    case f8 = 69
    case f9 = 70
    case f10 = 71
    case f11 = 92
    case f12 = 93
    case home = 95
    case pgup = 96
    case pgdn = 97
    case end = 98
    case left = 99
    case up = 100
    case down = 101
    case right = 102
    case insert = 103
    case delete = 104
    case metaL = 117
    case metaR = 118

    static func from(hid: GCKeyCode) -> QKeyCode? {
        switch hid {
        case .keyA: return .a
        case .keyB: return .b
        case .keyC: return .c
        case .keyD: return .d
        case .keyE: return .e
        case .keyF: return .f
        case .keyG: return .g
        case .keyH: return .h
        case .keyI: return .i
        case .keyJ: return .j
        case .keyK: return .k
        case .keyL: return .l
        case .keyM: return .m
        case .keyN: return .n
        case .keyO: return .o
        case .keyP: return .p
        case .keyQ: return .q
        case .keyR: return .r
        case .keyS: return .s
        case .keyT: return .t
        case .keyU: return .u
        case .keyV: return .v
        case .keyW: return .w
        case .keyX: return .x
        case .keyY: return .y
        case .keyZ: return .z
        case .one: return .key1
        case .two: return .key2
        case .three: return .key3
        case .four: return .key4
        case .five: return .key5
        case .six: return .key6
        case .seven: return .key7
        case .eight: return .key8
        case .nine: return .key9
        case .zero: return .key0
        case .returnOrEnter: return .ret
        case .escape: return .esc
        case .deleteOrBackspace: return .backspace
        case .tab: return .tab
        case .spacebar: return .spc
        case .hyphen: return .minus
        case .equalSign: return .equal
        case .openBracket: return .bracketLeft
        case .closeBracket: return .bracketRight
        case .backslash: return .backslash
        case .semicolon: return .semicolon
        case .quote: return .apostrophe
        case .graveAccentAndTilde: return .graveAccent
        case .comma: return .comma
        case .period: return .dot
        case .slash: return .slash
        case .capsLock: return .capsLock
        case .F1: return .f1
        case .F2: return .f2
        case .F3: return .f3
        case .F4: return .f4
        case .F5: return .f5
        case .F6: return .f6
        case .F7: return .f7
        case .F8: return .f8
        case .F9: return .f9
        case .F10: return .f10
        case .F11: return .f11
        case .F12: return .f12
        case .insert: return .insert
        case .home: return .home
        case .pageUp: return .pgup
        case .deleteForward: return .delete
        case .end: return .end
        case .pageDown: return .pgdn
        case .rightArrow: return .right
        case .leftArrow: return .left
        case .downArrow: return .down
        case .upArrow: return .up
        case .leftControl: return .ctrl
        case .rightControl: return .ctrlR
        case .leftShift: return .shift
        case .rightShift: return .shiftR
        case .leftAlt: return .alt
        case .rightAlt: return .altR
        case .leftGUI: return .metaL
        case .rightGUI: return .metaR
        default: return nil
        }
    }

    static func sequence(for character: Character) -> [(QKeyCode, Bool)] {
        let lower = String(character).lowercased()
        let isUpper = character.isUppercase
        switch lower {
        case "a": return [(.a, isUpper)]
        case "b": return [(.b, isUpper)]
        case "c": return [(.c, isUpper)]
        case "d": return [(.d, isUpper)]
        case "e": return [(.e, isUpper)]
        case "f": return [(.f, isUpper)]
        case "g": return [(.g, isUpper)]
        case "h": return [(.h, isUpper)]
        case "i": return [(.i, isUpper)]
        case "j": return [(.j, isUpper)]
        case "k": return [(.k, isUpper)]
        case "l": return [(.l, isUpper)]
        case "m": return [(.m, isUpper)]
        case "n": return [(.n, isUpper)]
        case "o": return [(.o, isUpper)]
        case "p": return [(.p, isUpper)]
        case "q": return [(.q, isUpper)]
        case "r": return [(.r, isUpper)]
        case "s": return [(.s, isUpper)]
        case "t": return [(.t, isUpper)]
        case "u": return [(.u, isUpper)]
        case "v": return [(.v, isUpper)]
        case "w": return [(.w, isUpper)]
        case "x": return [(.x, isUpper)]
        case "y": return [(.y, isUpper)]
        case "z": return [(.z, isUpper)]
        case "0": return [(.key0, false)]
        case "1": return [(.key1, false)]
        case "2": return [(.key2, false)]
        case "3": return [(.key3, false)]
        case "4": return [(.key4, false)]
        case "5": return [(.key5, false)]
        case "6": return [(.key6, false)]
        case "7": return [(.key7, false)]
        case "8": return [(.key8, false)]
        case "9": return [(.key9, false)]
        case " ": return [(.spc, false)]
        case "\n": return [(.ret, false)]
        case "-": return [(.minus, false)]
        case "_": return [(.minus, true)]
        case "=": return [(.equal, false)]
        case "+": return [(.equal, true)]
        case ".": return [(.dot, false)]
        case ",": return [(.comma, false)]
        case "/": return [(.slash, false)]
        case "\\": return [(.backslash, false)]
        case ":": return [(.semicolon, true)]
        case ";": return [(.semicolon, false)]
        case "'": return [(.apostrophe, false)]
        case "\"": return [(.apostrophe, true)]
        case "!": return [(.key1, true)]
        case "@": return [(.key2, true)]
        case "#": return [(.key3, true)]
        case "$": return [(.key4, true)]
        case "%": return [(.key5, true)]
        case "^": return [(.key6, true)]
        case "&": return [(.key7, true)]
        case "*": return [(.key8, true)]
        case "(": return [(.key9, true)]
        case ")": return [(.key0, true)]
        case "[": return [(.bracketLeft, false)]
        case "{": return [(.bracketLeft, true)]
        case "]": return [(.bracketRight, false)]
        case "}": return [(.bracketRight, true)]
        case "|": return [(.backslash, true)]
        case "?": return [(.slash, true)]
        case "<": return [(.comma, true)]
        case ">": return [(.dot, true)]
        case "`": return [(.graveAccent, false)]
        case "~": return [(.graveAccent, true)]
        case "\t": return [(.tab, false)]
        default: return []
        }
    }
}
