import AppKit
import GlideCore

extension Control {
    func label(hasClickpad: Bool) -> String {
        if hasClickpad && self == .menu { return "Back" }
        if hasClickpad && self == .click { return "Center" }
        return label
    }

    func symbol(hasClickpad: Bool) -> String {
        if hasClickpad && self == .menu { return "chevron.left" }
        if hasClickpad && self == .click { return "circle.inset.filled" }
        return symbol
    }

    var label: String {
        switch self {
        case .click: "Trackpad click"
        case .menu: "Menu"
        case .tv: "TV"
        case .siri: "Siri"
        case .playPause: "Play / Pause"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .mute: "Mute"
        case .power: "Power"
        case .ringUp: "Up"
        case .ringDown: "Down"
        case .ringLeft: "Left"
        case .ringRight: "Right"
        case .swipeUp: "Swipe up"
        case .swipeDown: "Swipe down"
        case .swipeLeft: "Swipe left"
        case .swipeRight: "Swipe right"
        }
    }

    var symbol: String {
        switch self {
        case .click: "hand.tap"
        case .menu: "line.3.horizontal"
        case .tv: "tv"
        case .siri: "mic"
        case .playPause: "playpause"
        case .volumeUp: "plus"
        case .volumeDown: "minus"
        case .mute: "speaker.slash"
        case .power: "power"
        case .ringUp: "chevron.up.circle"
        case .ringDown: "chevron.down.circle"
        case .ringLeft: "chevron.left.circle"
        case .ringRight: "chevron.right.circle"
        case .swipeUp: "arrow.up"
        case .swipeDown: "arrow.down"
        case .swipeLeft: "arrow.left"
        case .swipeRight: "arrow.right"
        }
    }
}

extension MouseButton {
    var label: String {
        switch self {
        case .left: "Left click"
        case .right: "Right click"
        case .middle: "Middle click"
        }
    }
}

extension MediaKey {
    var label: String {
        switch self {
        case .playPause: "Play / Pause"
        case .next: "Next track"
        case .previous: "Previous track"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .mute: "Mute"
        case .brightnessUp: "Brightness up"
        case .brightnessDown: "Brightness down"
        }
    }
}

extension KeyChord {
    static let keys: [UInt16: String] = [
        0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",10:"§",11:"B",12:"Q",13:"W",
        14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",
        27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"Return",37:"L",38:"J",39:"’",
        40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"Tab",49:"Space",50:"`",51:"Delete",
        53:"Escape",57:"Caps Lock",64:"F17",65:"Keypad .",67:"Keypad ×",69:"Keypad +",71:"Clear",75:"Keypad /",
        76:"Enter",78:"Keypad −",79:"F18",80:"F19",81:"Keypad =",82:"Keypad 0",83:"Keypad 1",84:"Keypad 2",
        85:"Keypad 3",86:"Keypad 4",87:"Keypad 5",88:"Keypad 6",89:"Keypad 7",90:"F20",91:"Keypad 8",92:"Keypad 9",
        96:"F5",97:"F6",98:"F7",99:"F3",100:"F8",101:"F9",103:"F11",105:"F13",106:"F16",107:"F14",109:"F10",
        111:"F12",113:"F15",114:"Help",115:"Home",116:"Page Up",117:"Forward Delete",118:"F4",119:"End",
        120:"F2",121:"Page Down",122:"F1",123:"←",124:"→",125:"↓",126:"↑"
    ]
    var keyName: String { modifier?.name ?? Self.keys[code] ?? "Key \(code)" }
    var label: String {
        let flags = CGEventFlags(rawValue: flags)
        var prefix = ""
        for key in ModifierKey.all where key.id != code {
            if flags.contains(key.bit) {
                prefix += key.shortName
            } else if !key.right && flags.contains(key.flag) && !flags.contains(key.peer) && modifier?.flag != key.flag {
                prefix += key.symbol
            }
        }
        return prefix + keyName
    }
}

extension ModifierKey {
    private var display: (name: String, symbol: String) {
        switch flag {
        case .maskCommand: ("Command", "⌘")
        case .maskAlternate: ("Option", "⌥")
        case .maskShift: ("Shift", "⇧")
        case .maskControl: ("Control", "⌃")
        default: ("fn", "fn")
        }
    }

    var symbol: String { display.symbol }
    var name: String { peer.isEmpty ? display.name : (right ? "Right " : "Left ") + display.name }
    var shortName: String { peer.isEmpty ? symbol : (right ? "R" : "L") + symbol }
}

extension Action {
    var label: String {
        switch self {
        case .none: "None"
        case .mouse(let button): button.label
        case .key(let key): key.label
        case .media(let media): media.label
        case .toggleMode: "Toggle pointer / scroll"
        case .open(let target): target.hasPrefix("/") ? URL(fileURLWithPath: target).lastPathComponent : target
        case .shortcut(let name): name
        case .text: "Type text"
        case .shell: "Shell command"
        }
    }
}
