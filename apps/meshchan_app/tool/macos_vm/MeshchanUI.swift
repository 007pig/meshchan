// Guest-only UI driver. Invoke as a child of the authorized GUI-session executor.
import Cocoa
import ApplicationServices
import Carbon
import Darwin

func refuse(_ message: String) -> Never { fputs(message + "\n", stderr); exit(65) }
func pump(_ seconds: Double = 0.15) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func emit(_ value: Any) { print(String(data: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), encoding: .utf8)!) }
func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}
func text(_ e: AXUIElement, _ name: String) -> String { attr(e, name) as? String ?? "" }
func walk(_ e: AXUIElement) -> [AXUIElement] { [e] + (attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { walk($0) } }
func geometry(_ e: AXUIElement) -> [String: Any] {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return ["x": p.x, "y": p.y, "width": s.width, "height": s.height]
}
var model = [CChar](repeating: 0, count: 128), length = 128
guard sysctlbyname("hw.model", &model, &length, nil, 0) == 0, String(cString: model).hasPrefix("VirtualMac") else { refuse("Refused: this driver only runs in a VirtualMac") }
let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
guard args.count >= 2, let pid = Int32(args[0]),
      let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "org.meshchan.meshchan",
      let base = env["MESHCHAN_VM_PRODUCT_ROOT"], let fixture = env["MESHCHAN_GUI_FIXTURE"],
      base.hasPrefix(NSHomeDirectory() + "/utm-ui-isolation/products/"),
      URL(fileURLWithPath: base).resolvingSymlinksInPath().path == base,
      fixture == base + "/fixture", app.bundleURL?.path == base + "/Meshchan.app" else { refuse("Refused: exact owned product/PID/fixture required") }
let ps = Process(), pipe = Pipe()
ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-p", String(pid), "-o", "command="]; ps.standardOutput = pipe
try! ps.run(); ps.waitUntilExit()
let command = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!.trimmingCharacters(in: .whitespacesAndNewlines)
let verificationArgument = env["MESHCHAN_VM_BLE_PASSIVE"] == "1"
    ? " --meshchan-ble-passive-check" : ""
guard command == base + "/Meshchan.app/Contents/MacOS/Meshchan --data-dir=" + fixture + verificationArgument else {
    refuse("Refused: process argv differs from owned fixture")
}
guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { refuse("Existing executor input permissions unavailable") }
let root = AXUIElementCreateApplication(pid)
AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
pump()
if ["activate", "restore-window"].contains(args[1]) { app.activate(options: [.activateAllWindows]); pump(0.5) }
guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { refuse("Fixture lost foreground; no activation or input attempted") }
let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
guard let window = windows.first(where: { text($0, kAXTitleAttribute) == "Meshchan" }) else { refuse("Fixture has no Meshchan window") }
func foreground(_ requireField: Bool = false) {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { refuse("Fixture lost foreground") }
    guard let focus = attr(root, kAXFocusedUIElementAttribute) else { refuse("No focused product control") }
    var owner: pid_t = 0; AXUIElementGetPid(focus as! AXUIElement, &owner)
    guard owner == pid else { refuse("Focus belongs to another process") }
    if requireField { guard [kAXTextFieldRole, kAXTextAreaRole].contains(text(focus as! AXUIElement, kAXRoleAttribute)) else { refuse("Expected an actual focused text field") } }
}
func click(_ e: AXUIElement) {
    foreground()
    let g = geometry(e)
    let p = CGPoint(x: (g["x"] as! CGFloat) + (g["width"] as! CGFloat)/2, y: (g["y"] as! CGFloat) + (g["height"] as! CGFloat)/2)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap) }
    pump()
}
let keys: [String: CGKeyCode] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,"return":36,"l":37,"j":38,"k":40,"n":45,"m":46,"tab":48,"space":49,"delete":51,"escape":53,"left":123,"right":124,"down":125,"up":126,"/":44,".":47,"-":27,",":43,";":41]
func key(_ name: String, _ flags: CGEventFlags = []) {
    foreground()
    guard let code = keys[name] else { refuse("Unsupported key") }
    let source = CGEventSource(stateID: .hidSystemState)
    // Flutter's hardware keyboard state needs modifier transitions as well as
    // NSEvent flags; TextEdit accepting flagged key events alone is insufficient.
    let modifiers: [(CGEventFlags, CGKeyCode)] = [(.maskCommand,55),(.maskControl,59),(.maskAlternate,58),(.maskShift,56)]
    var nativeFlags = flags
    for (flag, bit) in [(CGEventFlags.maskCommand,UInt64(8)),(.maskControl,1),(.maskAlternate,32),(.maskShift,2)] where flags.contains(flag) { nativeFlags.insert(CGEventFlags(rawValue: bit)) }
    for (flag, code) in modifiers where flags.contains(flag) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)!; e.type = .flagsChanged; e.flags = nativeFlags; e.post(tap: .cghidEventTap); pump(0.1)
    }
    for down in [true,false] { let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!; e.flags = nativeFlags; e.post(tap: .cghidEventTap); pump(0.04) }
    for (flag, code) in modifiers.reversed() where flags.contains(flag) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)!; e.type = .flagsChanged; e.flags = []; e.post(tap: .cghidEventTap); pump(0.1)
    }
    pump()
}
let tree = walk(window)
let fields = tree.filter { [kAXTextFieldRole,kAXTextAreaRole].contains(text($0,kAXRoleAttribute)) }
func button(_ label: String) -> AXUIElement {
    guard let e = tree.last(where: { [kAXButtonRole,kAXMenuItemRole,kAXCheckBoxRole].contains(text($0,kAXRoleAttribute)) && [text($0,kAXTitleAttribute),text($0,kAXDescriptionAttribute)].contains(label) }) else { refuse("Product button missing: " + label) }; return e
}
switch args[1] {
case "activate": break
case "restore-window":
    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    pump(0.5)
case "snapshot":
    emit(tree.map { element -> [String: Any] in
        var attributes: [String: Any] = [
            "role": text(element, kAXRoleAttribute),
            "title": text(element, kAXTitleAttribute),
            "description": text(element, kAXDescriptionAttribute),
            "value": text(element, kAXValueAttribute),
        ]
        if let enabled = attr(element, kAXEnabledAttribute) as? Bool {
            attributes["enabled"] = enabled
        }
        return attributes
    })
case "geometry": emit(["window":geometry(window),"fields":fields.map { geometry($0) }])
case "size":
    var s = CGSize(width: Double(args[2])!, height: Double(args[3])!); AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!); pump()
case "menu":
    guard args.count == 4 else { refuse("Menu and item required") }
    guard let bar = attr(root, kAXMenuBarAttribute) else { refuse("No menu bar") }
    let menuBar = bar as! AXUIElement
    guard let top = walk(menuBar).first(where: { text($0,kAXTitleAttribute) == args[2] }) else { refuse("Menu missing") }
    AXUIElementPerformAction(top, kAXPressAction as CFString); pump()
    guard let item = walk(menuBar).first(where: { text($0,kAXTitleAttribute) == args[3] }) else { refuse("Menu item missing") }
    emit(["title":text(item,kAXTitleAttribute), "enabled":attr(item,kAXEnabledAttribute) as? Bool ?? false])
    AXUIElementPerformAction(item, kAXPressAction as CFString); pump()
    // Dismiss a disabled item's menu without committing text.
    if attr(item,kAXEnabledAttribute) as? Bool != true {
      for menu in walk(menuBar).reversed() where text(menu,kAXRoleAttribute) == kAXMenuRole {
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
      }
    }
case "close-window":
    guard let close = attr(window, kAXCloseButtonAttribute) else { refuse("No Close button") }
    AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString); pump()
case "click": AXUIElementPerformAction(button(args[2]), kAXPressAction as CFString); pump()
case "pointer": click(button(args[2]))
case "pointer-in-window":
    foreground()
    guard args.count == 4, let dx = Double(args[2]), let dy = Double(args[3]) else { refuse("Window-relative pointer coordinates required") }
    let bounds = geometry(window)
    guard dx >= 0, dy >= 0, CGFloat(dx) < (bounds["width"] as! CGFloat), CGFloat(dy) < (bounds["height"] as! CGFloat) else { refuse("Pointer outside owned window") }
    let point = CGPoint(x: (bounds["x"] as! CGFloat) + CGFloat(dx), y: (bounds["y"] as! CGFloat) + CGFloat(dy))
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!.post(tap: .cghidEventTap) }
    pump()
case "text-geometry":
    guard let element = tree.first(where: { text($0, kAXRoleAttribute) == kAXStaticTextRole && text($0, kAXValueAttribute) == args[2] }) else { refuse("Product text missing") }
    var elementAtLevel = element
    var frames: [[String: Any]] = []
    for _ in 0..<4 {
        frames.append(["role":text(elementAtLevel,kAXRoleAttribute),"frame":geometry(elementAtLevel)])
        guard let parent = attr(elementAtLevel,kAXParentAttribute) else { break }
        elementAtLevel = parent as! AXUIElement
    }
    emit(frames)
case "pointer-text":
    guard let element = tree.first(where: { text($0, kAXRoleAttribute) == kAXStaticTextRole && text($0, kAXValueAttribute) == args[2] }) else { refuse("Visible product text missing") }
    foreground()
    let frame = geometry(element)
    let point = CGPoint(x: (frame["x"] as! CGFloat) + 24, y: (frame["y"] as! CGFloat) + (frame["height"] as! CGFloat)/2)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!.post(tap: .cghidEventTap) }
    pump()
case "nav":
    guard let e = tree.first(where: { text($0,kAXValueAttribute).hasPrefix(args[2] + "\nTab ") }) else { refuse("Navigation destination missing") }; click(e)
case "field":
    guard let i = Int(args[2]), i >= 0, i < fields.count else { refuse("Product field missing") }
    click(fields[i]); foreground(true)
case "key":
    var flags: CGEventFlags = []
    if args.count > 3 { for f in args[3].split(separator: ",") { switch f { case "command": flags.insert(.maskCommand); case "control": flags.insert(.maskControl); case "option": flags.insert(.maskAlternate); case "shift": flags.insert(.maskShift); default: refuse("Unsupported modifier") } } }
    key(args[2], flags)
case "type":
    foreground(true)
    for c in args[2] {
        let value = String(c)
        if value == ":" { key(";", .maskShift) }
        else if value != value.lowercased() { key(value.lowercased(), .maskShift) }
        else { key(value) }
    }
case "paste-owned":
    foreground(true)
    guard args.count == 3 else { refuse("Owned text required") }
    let board = NSPasteboard.general
    let previous: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
      item.types.map { type in
        guard let data = item.data(forType: type) else { refuse("Cannot preserve clipboard type") }
        return (type, data)
      }
    }
    board.clearContents()
    board.setString(args[2], forType: .string)
    let ownedChange = board.changeCount
    key("v", .maskCommand)
    if board.changeCount == ownedChange {
      board.clearContents()
      let items = previous.map { values -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (type, data) in values { item.setData(data, forType: type) }
        return item
      }
      if !items.isEmpty { board.writeObjects(items) }
    }
    emit(["ownedPaste": true])
case "scroll":
    foreground()
    guard let lines = Int32(args[2]) else { refuse("Scroll requires integer lines") }
    let g = geometry(window)
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!
    event.location = CGPoint(x: (g["x"] as! CGFloat) + (g["width"] as! CGFloat) * 0.8, y: (g["y"] as! CGFloat) + (g["height"] as! CGFloat) * 0.6)
    event.post(tap: .cghidEventTap); pump(0.5)
case "focus":
    foreground(true)
    let e = attr(root,kAXFocusedUIElementAttribute) as! AXUIElement
    var owner: pid_t = 0; AXUIElementGetPid(e, &owner)
    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let sourceID = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(source,kTISPropertyInputSourceID)).takeUnretainedValue() as String
    var range = CFRange(location: 0,length: 0)
    if let selected = attr(e,kAXSelectedTextRangeAttribute) { AXValueGetValue(selected as! AXValue,.cfRange,&range) }
    emit(["foregroundPID":pid,"focusOwnerPID":owner,"bundleID":app.bundleIdentifier!,"role":text(e,kAXRoleAttribute),"value":text(e,kAXValueAttribute),"selectedRange":[range.location,range.length],"sourceID":sourceID,"arm64":app.executableArchitecture == Int(CPU_TYPE_ARM64)])
case "screenshot":
    guard args[2].hasPrefix(base + "/") else { refuse("Screenshot must stay in owned product fixture") }
    let p = Process(); p.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture"); p.arguments = ["-x",args[2]]; try! p.run(); p.waitUntilExit(); guard p.terminationStatus == 0 else { refuse("Screenshot failed") }
default: refuse("Unknown product action")
}
