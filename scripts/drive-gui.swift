// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// drive-gui.swift. The AX reader behind scripts/drive-gui.sh: every query a
/// real Accessibility consumer makes, read through AXUIElement directly.
///
/// Why not System Events for the reads (measured 12-19, the same day this file
/// shipped): its `name` maps to AXTitle, and a SwiftUI button's label lives in
/// AXDescription — `name` answers "missing value" for every app button while
/// AXUIElementCopyAttributeValue(kAXDescriptionAttribute) answers 允许本次 /
/// 拒绝 / 附加文件 verbatim. A driver built on `name` sees an app with no
/// labels anywhere and convicts the wrong component; this file is the shape
/// that reads what VoiceOver reads.
///
/// Commands (pid always first):
///   doctor <pid>            "OK windows=N title=…" · AX_BLIND · NO_PROCESS
///   dump <pid>              role|desc|value tree of the main window
///   texts <pid>             every AXStaticText value, one per line (the turn's signature)
///   focus-field <pid>       AXFocused=true on the composer; prints FOCUS_OK / the focused role
///   field-value <pid>       AXValue of the focused element (the paste readback)
///   press <pid> <label>     AXPress the first AXButton whose AXDescription == label; PRESS_OK / PRESS_ABSENT
///   pick <pid> <menu> <item>  open the AXMenuButton (by AXDescription), AXPick the menu item by title
///   nav <pid> <label>       AXSelected=true on the sidebar row whose subtree holds that static text
///
/// The main window is the largest one: an active input source owns transient
/// candidate windows that take window 1's slot (measured 12-19, a 77×28 pinyin
/// panel held the slot and starved every scan).
///
/// Exit codes: 0 on the expected answer for the command · 1 otherwise. Text
/// arguments arrive via argv: CJK never lives inside AppleScript source
/// (measured unsafe) and needs no escaping here.

import ApplicationServices
import Foundation

func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success else { return nil }
    return v
}
func str(_ e: AXUIElement, _ a: String) -> String? { attr(e, a) as? String }
func kids(_ e: AXUIElement) -> [AXUIElement] {
    (attr(e, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
}
func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute as String) ?? "?" }

/// Largest-area window, skipping windows whose size cannot be read (a
/// transient candidate panel can vanish mid-scan).
func mainWindow(_ app: AXUIElement) -> AXUIElement? {
    guard let wins = attr(app, kAXWindowsAttribute as String) as? [AXUIElement], !wins.isEmpty else { return nil }
    var best: AXUIElement?
    var bestArea = 0.0
    for w in wins {
        // CF downcasts need the type-id check first (the Swift cast alone always
        // succeeds); a wrong-typed attribute would trap unsafeDowncast.
        guard let size = attr(w, kAXSizeAttribute as String), CFGetTypeID(size) == AXValueGetTypeID()
        else { continue }
        var sz = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &sz) else { continue }
        let area = Double(sz.width * sz.height)
        if area > bestArea {
            bestArea = area
            best = w
        }
    }
    return best
}

func focusedElement(_ app: AXUIElement) -> AXUIElement? {
    guard let v = attr(app, kAXFocusedUIElementAttribute as String),
          CFGetTypeID(v) == AXUIElementGetTypeID()
    else { return nil }
    return unsafeDowncast(v, to: AXUIElement.self)
}

func walk(_ e: AXUIElement, _ depth: Int, _ visit: (AXUIElement, Int) -> Void) {
    visit(e, depth)
    for c in kids(e) { walk(c, depth + 1, visit) }
}

func indent(_ d: Int) -> String { String(repeating: "  ", count: d) }

let argv = CommandLine.arguments
guard argv.count > 2, let pid = Int32(argv[2]) else {
    print("usage: drive-gui <cmd> <pid> [args]")
    exit(2)
}
let cmd = argv[1]
let appEl = AXUIElementCreateApplication(pid)

switch cmd {
case "doctor":
    guard let wins = attr(appEl, kAXWindowsAttribute as String) as? [AXUIElement], !wins.isEmpty,
          let w = mainWindow(appEl)
    else {
        print("AX_BLIND")
        exit(1)
    }
    print("OK windows=\(wins.count) role=\(role(w)) title=\(str(w, kAXTitleAttribute as String) ?? "")")
case "dump":
    guard let w = mainWindow(appEl) else { print("AX_BLIND"); exit(1) }
    walk(w, 0) { e, d in
        let desc = str(e, kAXDescriptionAttribute as String) ?? ""
        let val = str(e, kAXValueAttribute as String) ?? ""
        print("\(indent(d))\(role(e)) |\(desc)| \(val)")
    }
case "texts":
    guard mainWindow(appEl) != nil else { print("AX_BLIND"); exit(1) }
    walk(appEl, 0) { e, _ in
        if role(e) == "AXStaticText", let v = str(e, kAXValueAttribute as String) {
            print(v)
        }
    }
case "focus-field":
    guard let w = mainWindow(appEl) else { print("AX_BLIND"); exit(1) }
    var fields: [AXUIElement] = []
    walk(w, 0) { e, _ in if role(e) == "AXTextField" { fields.append(e) } }
    guard let f = fields.last else { print("NO_TEXTFIELD"); exit(1) }
    let r = AXUIElementSetAttributeValue(f, "AXFocused" as CFString, kCFBooleanTrue!)
    guard r == .success else { print("FOCUS_SET_FAILED \(r.rawValue)"); exit(1) }
    usleep(400_000)
    guard let fu = focusedElement(appEl) else { print("NO_FOCUS"); exit(1) }
    print(role(fu) == "AXTextField" ? "FOCUS_OK" : "WRONG_FOCUS \(role(fu))")
case "field-value":
    guard let fu = focusedElement(appEl) else { print("NO_FOCUS"); exit(1) }
    print(str(fu, kAXValueAttribute as String) ?? "")
case "press":
    guard argv.count > 3 else { print("usage: press <pid> <label>"); exit(2) }
    let label = argv[3]
    guard let w = mainWindow(appEl) else { print("AX_BLIND"); exit(1) }
    var hit: AXUIElement?
    walk(w, 0) { e, _ in
        if hit == nil, role(e) == "AXButton", str(e, kAXDescriptionAttribute as String) == label {
            hit = e
        }
    }
    guard let b = hit else { print("PRESS_ABSENT"); exit(1) }
    let r = AXUIElementPerformAction(b, kAXPressAction as CFString)
    print(r == .success ? "PRESS_OK \(label)" : "PRESS_FAILED \(r.rawValue)")
    exit(r == .success ? 0 : 1)
case "nav":
    guard argv.count > 3 else { print("usage: nav <pid> <label>"); exit(2) }
    let label = argv[3]
    guard let w = mainWindow(appEl) else { print("AX_BLIND"); exit(1) }
    func subtreeHas(_ e: AXUIElement, _ label: String) -> Bool {
        if role(e) == "AXStaticText", (str(e, kAXValueAttribute as String) ?? "") == label { return true }
        return kids(e).contains { subtreeHas($0, label) }
    }
    var hit: AXUIElement?
    walk(w, 0) { e, _ in
        if hit == nil, role(e) == "AXRow", subtreeHas(e, label) { hit = e }
    }
    guard let row = hit else { print("NAV_NO_ROW \(label)"); exit(1) }
    // Measured 12-15: a List row exposes no AXPress; AXSelected is the route.
    let r = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue!)
    print(r == .success ? "NAV_OK \(label)" : "NAV_FAILED \(r.rawValue)")
    exit(r == .success ? 0 : 1)
case "pick":
    // pick <pid> <menu-button AXDescription> <item title>
    // A SwiftUI Menu opens as its own window; menu rows expose AXPick, not AXPress
    // (measured 12-15). Match on AXTitle, fall back to AXValue/AXDescription.
    guard argv.count > 4 else { print("usage: pick <pid> <menu> <item>"); exit(2) }
    let menuDesc = argv[3], itemTitle = argv[4]
    guard let w = mainWindow(appEl) else { print("AX_BLIND"); exit(1) }
    var menu: AXUIElement?
    walk(w, 0) { e, _ in
        if menu == nil, role(e) == "AXMenuButton", str(e, kAXDescriptionAttribute as String) == menuDesc {
            menu = e
        }
    }
    guard let mb = menu else { print("MENU_ABSENT \(menuDesc)"); exit(1) }
    guard AXUIElementPerformAction(mb, kAXPressAction as CFString) == .success else {
        print("MENU_OPEN_FAILED"); exit(1)
    }
    usleep(700_000)
    var seen: [String] = []
    var hit: AXUIElement?
    if let wins = attr(appEl, kAXWindowsAttribute as String) as? [AXUIElement] {
        for win in wins {
            walk(win, 0) { e, _ in
                guard role(e) == "AXMenuItem" || role(e) == "AXStaticText" else { return }
                let t = str(e, kAXTitleAttribute as String) ?? str(e, kAXValueAttribute as String)
                    ?? str(e, kAXDescriptionAttribute as String) ?? ""
                if !t.isEmpty { seen.append(t) }
                if hit == nil, t == itemTitle { hit = e }
            }
        }
    }
    guard let mi = hit else { print("PICK_ABSENT \(itemTitle) seen=\(seen.joined(separator: " | "))"); exit(1) }
    let r = AXUIElementPerformAction(mi, "AXPick" as CFString)
    print(r == .success ? "PICK_OK \(itemTitle)" : "PICK_FAILED \(r.rawValue)")
    exit(r == .success ? 0 : 1)
default:
    print("unknown cmd \(cmd)")
    exit(2)
}
