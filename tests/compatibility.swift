// Interactive macOS smoke tests. Run with `swift tests/compatibility.swift ...`.
import Carbon
import Cocoa

let system = AXUIElementCreateSystemWide()
let workspace = NSWorkspace.shared
let fm = FileManager.default
let args = Set(CommandLine.arguments.dropFirst())
let supported: Set<String> = [
  "finder", "safari", "chrome", "settings", "spotlight", "textedit", "office", "chats",
]
let marker = "Keyloom-\(UUID().uuidString)"
let folder = fm.temporaryDirectory.appendingPathComponent(marker, isDirectory: true)
let abc = "com.apple.keylayout.ABC"
let russian = "com.apple.keylayout.Russian"
struct Scenario {
  let input: String
  let expected: String
  let keys: [CGKeyCode]
  let from: String
  let to: String
}
let cases = [
  "ru": Scenario(
    input: "ghbdtn ", expected: "привет ", keys: [5, 4, 11, 2, 17, 45, 49], from: abc, to: russian),
  "uk": Scenario(
    input: "прывит ", expected: "привіт ", keys: [5, 4, 1, 2, 11, 45, 49], from: russian,
    to: "com.apple.keylayout.Ukrainian"),
  "en": Scenario(
    input: "руддщ ", expected: "hello ", keys: [4, 14, 37, 37, 31, 49], from: russian, to: abc),
  "keep": Scenario(
    input: "hello ", expected: "hello ", keys: [4, 14, 37, 37, 31, 49], from: abc, to: abc),
]
let scenario = cases[args.intersection(cases.keys).first ?? "ru"]!
let layouts = TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
let clock = ProcessInfo.processInfo
var rows = [String]()
var failures = 0

func layout(_ source: TISInputSource) -> String {
  let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!
  return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
}

func current() -> String { layout(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) }
func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func ax(_ e: AXUIElement, _ key: String) -> AnyObject? {
  var v: CFTypeRef?
  AXUIElementCopyAttributeValue(e, key as CFString, &v)
  return v
}

func focus(_ pid: pid_t) -> AXUIElement? {
  guard let v = ax(system, "AXFocusedUIElement") else { return nil }
  let e = v as! AXUIElement
  var owner: pid_t = 0
  guard AXUIElementGetPid(e, &owner) == .success, owner == pid else { return nil }
  return e
}

func value(_ e: AXUIElement) -> String? {
  guard ax(e, "AXSubrole") as? String != "AXSecureTextField",
    ax(e, "AXProtectedContent") as? Bool != true
  else { return nil }
  if ax(e, "AXIdentifier") as? String == "TokenizedSearchBar_TextView",
    let n = ax(e, "AXNumberOfCharacters") as? Int, n <= 40
  {
    if n == 0 { return "" }
    var r = CFRangeMake(0, n)
    var v: CFTypeRef?
    AXUIElementCopyParameterizedAttributeValue(
      e, "AXStringForRange" as CFString, AXValueCreate(.cfRange, &r)!, &v)
    if v as? String == "\u{200e}Search" { return "" }
    return (v as? String)?.replacingOccurrences(of: "\u{200e}", with: "")
  }
  return (ax(e, "AXValue") as? String)?.replacingOccurrences(of: "\u{a0}", with: " ")
    .trimmingCharacters(in: CharacterSet(charactersIn: "\u{200b}\n"))
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.flags = flags
    event.post(tap: .cghidEventTap)
  }
}

func record(_ name: String, _ status: String, _ detail: String, _ ms: Int? = nil) {
  if status != "PASS" { failures += 1 }
  let row = "| \(name) | \(status) | \(detail) | \(ms.map(String.init) ?? "—") |"
  print(row)
  rows.append(row)
}

func activate(_ bundle: String) -> NSRunningApplication? {
  guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
  else { return nil }
  app.activate(options: [])
  wait(0.5)
  return app.isActive ? app : nil
}

// Only send the fixture string to the original empty field in our window.
// Never include the contents of a field in a report.
@discardableResult
func test(_ name: String, _ pid: pid_t, search: Bool = false, selected: String? = nil) -> Bool {
  var candidate = focus(pid)
  for _ in 0..<12 where candidate == nil {
    wait(0.1)
    candidate = focus(pid)
  }
  guard let field = candidate else {
    record(name, "SKIP", "No system focus")
    return false
  }
  let role = ax(field, "AXRole") as? String ?? "unknown"
  let subrole = ax(field, "AXSubrole") as? String ?? ""
  let kind = subrole.isEmpty ? role : "\(role) \(subrole)"
  if args.contains("debug") {
    print(
      "length", value(field)?.count ?? -1, "selected",
      (ax(field, "AXSelectedText") as? String)?.count ?? -1,
      "readonly", ax(field, "AXReadOnly") as? Bool ?? false, "enabled",
      ax(field, "AXEnabled") as? Bool ?? true)
    var attributes: CFArray?
    AXUIElementCopyParameterizedAttributeNames(field, &attributes)
    print(
      name, "parameters",
      (attributes as? [String] ?? []).filter { $0.contains("ForRange") || $0.contains("Replace") })
    for key in [
      "AXSelectedTextRange", "AXSelectedText", "AXValue", "AXReadOnly", "AXNumberOfCharacters",
    ] {
      var flag = DarwinBoolean(false)
      let err = AXUIElementIsAttributeSettable(field, key as CFString, &flag)
      print(key, err.rawValue, flag.boolValue)
    }
  }
  func slackSearch() -> Bool {
    guard name == "Slack search", role == "AXComboBox",
      let parent = ax(field, "AXParent"), let group = ax(parent as! AXUIElement, "AXParent"),
      let classes = ax(group as! AXUIElement, "AXDOMClassList") as? [String]
    else { return false }
    return classes.contains("c-search__input_box__texty_wrapper")
  }
  let isSearch =
    subrole == "AXSearchField" || role == "AXSearchField" || slackSearch()
    || (role == "AXTextField" && ax(field, "AXDescription") as? String == "Search...")
  guard
    ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
      || (role == "AXStaticText" && isSearch && name == "WhatsApp search"),
    !search || isSearch,
    let initial = value(field),
    selected.map({ initial.contains($0) && (ax(field, "AXSelectedText") as? String) == initial })
      ?? initial.isEmpty
  else {
    record(name, "SKIP", "\(kind): unexpected initial state")
    return false
  }
  guard let source = layouts.first(where: { layout($0) == scenario.from }),
    TISSelectInputSource(source) == noErr
  else {
    record(name, "SKIP", "Source layout missing")
    return false
  }
  wait(0.18)
  func same() -> Bool { focus(pid).map { CFEqual(field, $0) } ?? false }
  // Omnibox suggestions are selected by the browser and are not typed text.
  func typed() -> String? {
    guard let full = value(field) else { return nil }
    if name.hasSuffix(" address"), let suffix = ax(field, "AXSelectedText") as? String,
      !suffix.isEmpty, full.hasSuffix(suffix)
    {
      return String(full.dropLast(suffix.count))
    }
    return full
  }
  var prefix = ""
  var start = clock.systemUptime
  let idle = args.contains("idle") && isSearch
  let expected = idle ? String(scenario.expected.dropLast()) : scenario.expected
  for (code, ch) in zip(scenario.keys, scenario.input) {
    if idle && code == 49 { break }
    guard !IsSecureEventInputEnabled(), same(), current() == scenario.from,
      prefix.isEmpty ? value(field) == initial : typed() == prefix
    else {
      record(name, "FAIL", "\(kind): changed during typing")
      return false
    }
    start = clock.systemUptime
    key(code)
    prefix.append(ch)
    if code != 49 { wait(0.075) }
  }
  // TextEdit may capitalize the first word of a new paragraph on Space.
  func correctText(_ text: String?) -> Bool {
    text == expected
      || (name == "TextEdit" && text == expected.prefix(1).uppercased() + expected.dropFirst())
  }
  var elapsed: Int?
  while clock.systemUptime - start < 0.8 && same() {
    wait(0.01)
    if correctText(typed()) && current() == scenario.to {
      elapsed = Int((clock.systemUptime - start) * 1000)
      break
    }
  }
  wait(scenario.input == expected ? 0.35 : 0.12)
  // Spotlight can briefly return no element while populating suggestions.
  // Never send another key during a gap or if another field has focus.
  if focus(pid) == nil { wait(0.1) }
  guard same() else {
    record(name, "FAIL", "\(kind): focus lost")
    return false
  }
  var result = typed()
  if args.contains("debug") {
    print(
      "cursor", ax(field, "AXSelectedTextRange") ?? "nil" as NSString, "length",
      result?.count ?? -1, "layout", current())
  }
  let ok = correctText(result) && current() == scenario.to
  let reason =
    result == prefix
    ? "unchanged"
    : correctText(result)
      ? "layout"
      : (result?.count ?? 0) > expected.count
        ? "extra text" : (result?.count ?? 0) < expected.count ? "missing text" : "text mismatch"
  let detail = ok && result != expected ? "\(kind) (capitalized)" : kind
  record(name, ok ? "PASS" : "FAIL", ok ? detail : "\(kind): \(reason)", elapsed)
  if ok && args.contains("undo") && scenario.input != scenario.expected && same() {
    key(6, [.maskControl, .maskAlternate])
    wait(0.7)
    guard same() else {
      record(name + " undo", "FAIL", "Focus lost")
      return false
    }
    result = typed()
    let restored = result == prefix && current() == scenario.from
    record(
      name + " undo", restored ? "PASS" : "FAIL",
      result == prefix ? "Text restored" : "Text mismatch")
  }
  if selected == nil && (correctText(result) || result == prefix) {
    key(0, .maskCommand)
    wait(0.08)
    if same(),
      (ax(field, "AXSelectedText") as? String)?.replacingOccurrences(of: "\u{a0}", with: " ")
        == result
    {
      key(51)
      wait(0.1)
    }
  }
  return ok
}

func apple(_ code: String) -> String? {
  var error: NSDictionary?
  let result = NSAppleScript(source: code)?.executeAndReturnError(&error)
  return error == nil ? result?.stringValue : nil
}

func finder() {
  let file = folder.appendingPathComponent("fixture")
  guard fm.createFile(atPath: file.path, contents: Data()),
    let id = apple(
      """
      tell application "Finder"
        set w to make new Finder window to (POSIX file "\(folder.path)" as alias)
        activate
        select (POSIX file "\(file.path)" as alias)
        return (id of w) as text
      end tell
      """), Int(id) != nil
  else {
    record("Finder", "SKIP", "Automation unavailable")
    return
  }
  defer { _ = apple("tell application \"Finder\" to close Finder window id \(id)") }
  wait(0.6)
  func inWindow() -> Bool {
    apple("tell application \"Finder\" to return (id of front Finder window) as text") == id
  }
  guard let app = activate("com.apple.finder"), inWindow() else {
    record("Finder", "SKIP", "Fixture not active")
    return
  }
  let path = apple(
    "tell application \"Finder\" to return POSIX path of (item 1 of (get selection) as alias)")
  if path.map({ URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
    == file.resolvingSymlinksInPath().path
  {
    key(36)
    wait(0.35)
    test("Finder rename", app.processIdentifier, selected: "fixture")
    if app.isActive && inWindow() {
      key(53)
      wait(0.2)
    }
  } else {
    record("Finder rename", "SKIP", "Selection unavailable")
  }
  guard app.isActive && inWindow() else {
    record("Finder search", "SKIP", "Focus lost")
    return
  }
  key(3, .maskCommand)
  wait(0.45)
  test("Finder search", app.processIdentifier, search: true)
}

func browser(_ name: String, _ bundle: String) {
  let url = folder.appendingPathComponent("\(name).html")
  let diagnostics = """
    <script>
      const input = document.querySelector("input");
      let last = 0;
      input.addEventListener("input", e => {
        const value = input.value.toLowerCase();
        const state = value === "\(scenario.input)" ? "original" :
          value === "\(scenario.expected)" ? "expected" : "other";
        if (state !== "other" || e.inputType === "insertReplacementText")
          document.title += ` | ${e.inputType}:${state}:${Math.round(e.timeStamp-last)}ms`;
        last = e.timeStamp;
      });
    </script>
    """
  let html = """
    <!doctype html><meta charset="utf-8"><title>\(marker)</title>
    <input aria-label="Keyloom input" autofocus><input aria-label="Keyloom plain" autocorrect="off" spellcheck="false">
    <textarea aria-label="Keyloom textarea"></textarea>
    <input aria-label="Keyloom search" type="search"><div aria-label="Keyloom contenteditable" role="textbox" contenteditable="true"></div>
    \(args.contains("debug") ? diagnostics : "")
    """
  guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundle),
    (try? html.write(to: url, atomically: true, encoding: .utf8)) != nil
  else {
    record(name, "SKIP", "Browser unavailable")
    return
  }
  workspace.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
  wait(2.5)
  guard let app = activate(bundle) else {
    record(name, "SKIP", "Browser not active")
    return
  }
  let root = AXUIElementCreateApplication(app.processIdentifier)
  func inTab() -> Bool {
    guard app.isActive, let window = ax(root, "AXFocusedWindow") else { return false }
    return (ax(window as! AXUIElement, "AXTitle") as? String)?.contains(marker) == true
  }
  for _ in 0..<20 where !inTab() { wait(0.2) }
  defer {
    if inTab() {
      key(13, .maskCommand)
      wait(0.25)
    }
  }
  let labels = ["input", "plain", "textarea", "search", "contenteditable"]
  func activeLabel() -> String? {
    guard let field = focus(app.processIdentifier) else { return nil }
    for key in ["AXDescription", "AXTitle", "AXLabel"] {
      if let text = ax(field, key) as? String, text.hasPrefix("Keyloom ") {
        return String(text.dropFirst(8))
      }
    }
    return nil
  }
  for label in labels {
    guard inTab() else {
      record(name, "SKIP", "Fixture tab not active")
      return
    }
    if activeLabel() != label {
      key(48)
      wait(0.3)
    }
    guard activeLabel() == label else {
      record("\(name) \(label)", "SKIP", "Unexpected field")
      continue
    }
    test("\(name) \(label)", app.processIdentifier)
    if args.contains("debug"), label == "input", inTab(), let window = ax(root, "AXFocusedWindow") {
      print("input events", ax(window as! AXUIElement, "AXTitle") ?? "nil" as NSString)
    }
  }
  guard inTab() else {
    record("\(name) address", "SKIP", "Focus lost")
    return
  }
  key(37, .maskCommand)
  wait(0.25)
  test("\(name) address", app.processIdentifier, selected: marker)
  if inTab() {
    key(53)
    wait(0.15)
  }
}

func textEdit() {
  let url = folder.appendingPathComponent("\(marker).txt")
  guard fm.createFile(atPath: url.path, contents: Data()),
    let appURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
  else {
    record("TextEdit", "SKIP", "Cannot create fixture")
    return
  }
  workspace.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
  wait(1.25)
  guard let app = activate("com.apple.TextEdit"),
    let w = ax(AXUIElementCreateApplication(app.processIdentifier), "AXFocusedWindow"),
    (ax(w as! AXUIElement, "AXTitle") as? String)?.contains(marker) == true
  else {
    record("TextEdit", "SKIP", "Fixture not active")
    return
  }
  test("TextEdit", app.processIdentifier)
  _ = apple(
    """
    tell application "TextEdit"
        repeat with d in documents
            if name of d starts with "\(marker)" then
                close d saving no
                exit repeat
            end if
        end repeat
    end tell
    """)
}

func settings() {
  guard let app = activate("com.apple.systempreferences") else {
    record("System Settings", "SKIP", "Open Settings first")
    return
  }
  key(3, .maskCommand)
  wait(0.5)
  test("System Settings search", app.processIdentifier, search: true)
}

func spotlight() {
  for bundle in ["com.apple.campo", "com.apple.Spotlight"] {
    if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).contains(where: {
      focus($0.processIdentifier) != nil
    }) {
      record("Spotlight", "SKIP", "Close existing search first")
      return
    }
  }
  key(49, .maskCommand)
  wait(0.55)
  guard let f = ax(system, "AXFocusedUIElement") else {
    record("Spotlight", "SKIP", "No focus")
    return
  }
  var pid: pid_t = 0
  AXUIElementGetPid(f as! AXUIElement, &pid)
  guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
    ["com.apple.campo", "com.apple.Spotlight"].contains(id)
  else {
    record("Spotlight", "SKIP", "Check Cmd+Space")
    return
  }
  test("Spotlight", pid, search: true)
  if let field = focus(pid), value(field) == "" {
    key(53)
    wait(0.25)
  }
}

func office(_ name: String) {
  let template =
    name == "Keynote" ? "document theme:first theme" : "document template:first template"
  guard
    let id = apple(
      """
      tell application "\(name)"
        set d to make new document with properties {\(template)}
        activate
        return id of d as text
      end tell
      """), UUID(uuidString: id) != nil || Int(id) != nil
  else {
    record(name, "SKIP", "No document ID")
    return
  }
  defer { _ = apple("tell application \"\(name)\" to close document id \"\(id)\" saving no") }
  wait(1)
  guard let app = activate("com.apple.iWork." + name),
    apple("tell application \"\(name)\" to return id of front document as text") == id
  else {
    record(name, "SKIP", "Document not active")
    return
  }
  if name == "Pages" { test("Pages body", app.processIdentifier) }
  guard app.isActive,
    apple("tell application \"\(name)\" to return id of front document as text") == id
  else { return }
  key(3, .maskCommand)
  wait(0.5)
  test(name + " find", app.processIdentifier, search: true)
}

func chats() {
  for (name, bundle) in [
    ("Telegram", "ru.keepcoder.Telegram"), ("WhatsApp", "net.whatsapp.WhatsApp"),
    ("Viber", "com.viber.osx"), ("Slack", "com.tinyspeck.slackmacgap"),
  ] {
    if NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
      let url = workspace.urlForApplication(withBundleIdentifier: bundle)
    {
      workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
      wait(3)
    }
    guard let app = activate(bundle) else {
      record(name, "SKIP", "Unavailable")
      continue
    }
    key(name == "Slack" ? 5 : 3, .maskCommand)
    wait(0.7)
    test(name + " search", app.processIdentifier, search: true)
    if let f = focus(app.processIdentifier), ax(f, "AXSubrole") as? String == "AXSearchField",
      value(f) == ""
    {
      key(53)
    }
  }
}

guard !args.isDisjoint(with: supported),
  args.isSubset(of: supported.union(cases.keys).union(["debug", "idle", "undo"])),
  args.intersection(cases.keys).count <= 1
else {
  print(
    "Usage: swift tests/compatibility.swift [ru|uk|en|keep] [idle] [undo] finder safari chrome textedit settings spotlight office chats"
  )
  exit(2)
}
guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
  !NSRunningApplication.runningApplications(withBundleIdentifier: "com.gravitsapa.keyloom.dev")
    .isEmpty,
  layouts.contains(where: { layout($0) == scenario.to })
else {
  print("Requires Accessibility, Keyloom Dev, target layout and Secure Input off")
  exit(2)
}
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
let previous = workspace.frontmostApplication
let initialLayout = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
if args.contains("office") {
  let find = NSPasteboard(name: .find)
  let saved = find.string(forType: .string)
  if saved != nil
    && find.types?.allSatisfy({ $0 == .string || $0.rawValue == "NSStringPboardType" }) == true
  {
    find.clearContents()
    find.setString("", forType: .string)
  }
  ["Pages", "Numbers", "Keynote"].forEach(office)
  if let saved, (find.string(forType: .string) ?? "").isEmpty {
    find.clearContents()
    find.setString(saved, forType: .string)
  }
}
if args.contains("chats") { chats() }
if args.contains("finder") { finder() }
if args.contains("safari") { browser("Safari", "com.apple.Safari") }
if args.contains("chrome") { browser("Chrome", "com.google.Chrome") }
if args.contains("textedit") { textEdit() }
if args.contains("settings") { settings() }
if args.contains("spotlight") { spotlight() }
previous?.activate(options: [])
wait(0.25)
TISSelectInputSource(initialLayout)
try fm.removeItem(at: folder)
let report = """
  # Keyloom compatibility — \(clock.operatingSystemVersionString)

  `\(scenario.input)` → `\(scenario.expected)` + \(scenario.to). Time includes layout switch.
  Search without Space: \(args.contains("idle")). Undo: \(args.contains("undo")).

  | Field | Result | AX / reason | ms |
  |---|---|---|---:|
  \(rows.joined(separator:"\n"))

  """
let stamp = Int(Date().timeIntervalSince1970)
try report.write(toFile: "outputs/compatibility-\(stamp).md", atomically: true, encoding: .utf8)
exit(failures == 0 ? 0 : 1)
