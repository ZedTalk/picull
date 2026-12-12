import AppKit
import SwiftUI

@main
enum Main {
    @MainActor
    static func main() {
        Kilter.register()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            let root = URL(fileURLWithPath: args[i + 1])
            let main = SelfTest.run(in: root)
            let xmp = XMPSelfTest.run(in: root)
            let photos = PhotosSelfTest.run(in: root)
            exit(main && xmp && photos ? 0 : 1)
        }
        PhotoRaterApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        debugSnapshotIfAsked()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--photosdemo"), i + 3 < args.count {
            let log = args[i + 1], source = args[i + 2], shots = args[i + 3]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Task { @MainActor in await PhotosDemoShots.run(log: log, source: source, shots: shots) }
            }
        }
        // Debug aid: `--settings-snapshot out.png` saves a picture of the Settings window and quits.
        if let i = args.firstIndex(of: "--settings-snapshot"), i + 1 < args.count {
            let out = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                // Draw the Settings view in its own window, the same as Picull > Settings shows it.
                let host = NSHostingView(rootView: SettingsView())
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: out)
                    }
                    exit(0)
                }
            }
        }
        if let i = args.firstIndex(of: "--photosraw"), i + 1 < args.count {
            let path = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Task { @MainActor in await PhotosRawCheck.run(log: path) }
            }
        }
        if let i = args.firstIndex(of: "--photosparts"), i + 2 < args.count {
            let path = args[i + 1], shots = args[i + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Task { @MainActor in await PhotosPartsLiveTest.run(log: path, shots: shots) }
            }
        }
        if let i = args.firstIndex(of: "--photostest"), i + 1 < args.count {
            let path = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Task { @MainActor in await PhotosLiveTest.run(log: path) }
            }
        }
    }

    /// Debug aid: `--snapshot out.png [--keys "c>z"]` presses those keys
    /// (< and > are the arrows), saves a picture of the window, and quits.
    private func debugSnapshotIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let out = URL(fileURLWithPath: args[i + 1])
        let keys = args.firstIndex(of: "--keys").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for c in keys {
                switch c {
                case "<": Library.current?.handle(.left)
                case ">": Library.current?.handle(.right)
                default: Library.current?.handle(.char(c))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                if let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: out)
                }
                exit(0)
            }
        }
    }
}

struct PhotoRaterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var lib = Library()

    var body: some Scene {
        Window("Picull", id: "main") {
            ContentView()
                .environmentObject(lib)
                .environmentObject(lib.zoom)
                .onAppear {
                    // `--open <folder>` on the command line opens that folder.
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
                        lib.open(URL(fileURLWithPath: args[i + 1]))
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { lib.chooseFolder() }.keyboardShortcut("o")
                Button("Open from Photos…") { lib.showPhotosPicker = true }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Next Part") { lib.nextPart() }.keyboardShortcut("]")
                Button("Previous Part") { lib.previousPart() }.keyboardShortcut("[")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { lib.undo() }.keyboardShortcut("z")
            }
            CommandMenu("Review") {
                Button("Compare Side by Side (C)") { lib.toggleCompare() }
                Button("Pick Winner From Burst (W)") { lib.startShowdown() }
                Divider()
                Button("Finish…") { if !lib.items.isEmpty { lib.showFinish = true } }
                    .keyboardShortcut(.return, modifiers: .command)
                Divider()
                Button("Show Keys (?)") { lib.showHelp = true }
            }
            // Tip jar link. Not for a Mac App Store build: Apple rejects apps with tip links.
            CommandGroup(after: .help) {
                Button("Tip Jar…") { NSWorkspace.shared.open(URL(string: "https://ko-fi.com/zedtalk")!) }
            }
        }
        Settings { SettingsView() }
    }
}
