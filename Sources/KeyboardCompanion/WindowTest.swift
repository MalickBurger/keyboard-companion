import AppKit
import CompanionCore
import SwiftUI

/// Clicks through the app's window with sample data: every section, the filters, and typing in
/// Practice. The window is a real one, off-screen, and it never takes the keyboard from you.
@MainActor
enum WindowTest {
    static func run(pictures: String?) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = CompanionModel(demo: true)
        let practice = PracticeModel(demo: true)
        let host = NSHostingView(rootView: MainView().environmentObject(model).environmentObject(practice).environmentObject(FirmwareUpdater()))
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -6000, y: 0))
        window.orderFrontRegardless()
        func spin(_ seconds: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        spin(0.5)

        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            print("  \(ok ? "PASS" : "FAIL")  \(what)")
            if !ok { failed += 1 }
        }
        /// A click at a place counted from the window's top left.
        func click(_ x: CGFloat, _ y: CGFloat) {
            let at = NSPoint(x: x, y: window.contentLayoutRect.height > 0 ? window.frame.height - y : y)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: kind, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                }
                spin(0.03)
            }
            spin()
        }
        func picture(_ name: String) {
            guard let pictures, let frame = window.contentView?.superview,
                  let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pictures).appendingPathComponent("\(name).png"))
        }

        let size = window.frame.size
        // Where the rows are: 48 points of title bar, 32 a row, 36 for a group's title.
        var y: CGFloat = 48
        var rows: [(AppSection, CGFloat)] = []
        for group in AppSection.groups {
            if group.title != nil { y += 36 }
            for section in group.sections { rows.append((section, y + 16)); y += 32 }
        }
        for (section, y) in rows.dropFirst() + rows.prefix(1) {
            click(90, y)
            check(model.section == section, "\(section.rawValue) opens from the sidebar")
            check(window.frame.size == size, "the window keeps its size on \(section.rawValue)")
        }
        picture("window-keymap")

        let content = KeymapContent(model: model)
        check(content.answers(to: "copy").first?.steps == "Hold the right inner thumb, then press C", "searching for copy says to hold Enter")
        check(content.answers(to: "undo").first?.steps == "Hold the right inner thumb, then press Z", "and so for undo")
        check(content.answers(to: "paste").first?.steps == "Hold the right inner thumb, then press V" && content.answers(to: "talk").first?.steps == "Hold the right outer thumb a moment",
              "what a key does when held says to hold it")

        let toucan = KeymapContent(model: model, board: .toucan), fun = "Hold the left middle thumb and the right middle thumb, then press "
        check(toucan.answers(to: "device 2").map(\.steps) == [fun + "J"] && toucan.answers(to: "the cable").map(\.steps) == [fun + "U"],
              "the Toucan2 picks its computer with one press on Fun")
        check(toucan.answers(to: "forget").map(\.steps) == [fun + "P. Let go, then press Z"], "and forgets one on Boot, saying how to get there")
        check(content.answers(to: "bluetooth").isEmpty, "and the Piantor has none")

        check(content.answers(to: "previous app").map(\.steps) == ["Press F + J together"], "searching for the previous app says to press F and J")
        check(content.answers(to: "claude").map(\.steps) == ["Press D + K together"], "and for Claude to press D and K")

        let presses = { (board: Keyboard?) in model.totals(board).totals(.week, holds: false, source: .all).values.joined().reduce(0, +) }
        check(presses(.piantor) > presses(.toucan) && presses(.toucan) > 0 && presses(nil) == presses(.piantor) + presses(.toucan), "the stats are about one keyboard or both together")
        check(model.source(.away, of: .toucan) == .away && model.source(.away, of: .toucan, watched: true) == .all, "what a page doesn't have falls back to all Macs")
        check(model.isReady && !model.lacks(\.hasPicker) && model.inUse == .piantor, "both keyboards are known")

        let updated = FirmwareUpdater(preview: .done("It is on the keyboard."))
        check(updated.shown(.piantor, .same) == .done("It is on the keyboard.") && updated.shown(.piantor, .different) == .idle, "Firmware says Updated only until the keymap changes again")
        check(updated.shown(.toucan, .same) == .idle, "and only for the keyboard it was about")

        click(90, rows.first { $0.0 == .practice }!.1)
        spin(0.4)
        click(560, 200)
        let before = practice.current
        if let text = before?.text {
            for character in text {
                for kind in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: String(character),
                                                    charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0) {
                        window.sendEvent(event)
                    }
                }
                spin(0.05)
            }
            let right = if case .correct = practice.feedback { true } else { false }
            check(right, "typing the symbol in Practice counts as right")
        } else {
            check(false, "Practice shows a symbol")
        }
        picture("window-practice")

        // The mark for a right answer shows for a moment before the next symbol comes.
        let hasty = PracticeModel(demo: true)
        hasty.begin(keymap: model.shownKeymap)
        let answered = hasty.current?.text ?? ""
        hasty.type(answered)
        hasty.type("x")
        check(hasty.streak == 1 && !hasty.showHint, "a key pressed while Practice still says it was right isn't a miss")
        hasty.type(answered)
        check(hasty.records[answered]?.tries == 1 && hasty.records[answered]?.misses == 0, "and the same symbol doesn't count twice")
        hasty.choice = .numbers
        let fresh = hasty.current
        spin(0.6)
        check(hasty.current == fresh, "choosing Numbers just then doesn't skip its first symbol")
        window.orderOut(nil)
        print(failed == 0 ? "window test: all passed" : "window test: \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
