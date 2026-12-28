/// 按 HIToolbox/Events.h 的虚拟键码保存物理位置，避免输入法和 Shift 改变绑定。
public enum KeyMap {
    private static let keys: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        10: "§", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[",
        34: "i", 35: "p", 36: "return", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 48: "tab", 49: "space", 50: "`",
        64: "f17", 65: "pad.", 67: "pad*", 69: "pad+", 71: "padclear", 75: "pad/", 76: "padenter",
        78: "pad-", 79: "f18", 80: "f19", 81: "pad=", 82: "pad0", 83: "pad1", 84: "pad2",
        85: "pad3", 86: "pad4", 87: "pad5", 88: "pad6", 89: "pad7", 90: "f20", 91: "pad8",
        92: "pad9", 93: "¥", 94: "_", 95: "pad,", 96: "f5", 97: "f6", 98: "f7",
        99: "f3", 100: "f8", 101: "f9", 103: "f11", 105: "f13", 106: "f16", 107: "f14",
        109: "f10", 111: "f12", 113: "f15", 115: "home", 116: "pageup", 117: "delete",
        118: "f4", 119: "end", 120: "f2", 121: "pagedown", 122: "f1",
        123: "left", 124: "right", 125: "down", 126: "up"
    ]
    private static let codes = Dictionary(uniqueKeysWithValues: keys.map { ($0.value, $0.key) })
    private static let labels = [
        "return": "↩", "tab": "⇥", "space": "Space", "home": "↖", "end": "↘",
        "pageup": "⇞", "pagedown": "⇟", "delete": "⌦", "backspace": "⌫",
        "escape": "Esc", "left": "←", "right": "→", "down": "↓", "up": "↑",
        "padenter": "Num ⌤", "padclear": "Num ⌧"
    ]

    public static func key(for code: UInt16) -> String? { keys[code] }
    public static func code(for key: String) -> UInt16? { codes[key] }
    public static func label(for key: String) -> String {
        if let label = labels[key] { return label }
        return key.hasPrefix("pad") ? "Num " + key.dropFirst(3) : key.uppercased()
    }
}
