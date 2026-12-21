import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep our memory footprint small: tight URL cache for artwork.
        URLCache.shared = URLCache(memoryCapacity: 8 * 1024 * 1024,
                                   diskCapacity: 64 * 1024 * 1024)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing windows never quits Velvet — playback continues; quit only via
        // Cmd-Q / Dock → Quit. (Zero windows after exiting PiP read as a crash.)
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Dock click brings the hidden main window back.
        AppDelegate.showMainWindow()
        return false
    }

    /// Re-show the (hidden, not closed) main window.
    static func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where !(window is NSPanel) && window.contentViewController != nil {
            window.makeKeyAndOrderFront(nil)
            return
        }
    }
}

/// Retained target that turns the red close button into "hide": the window
/// stays alive (playback and state intact) and comes back from the Dock.
final class WindowHider: NSObject {
    static let shared = WindowHider()
    @objc func hideWindow(_ sender: Any?) {
        (sender as? NSView)?.window?.orderOut(nil)
    }
}

@main
struct VelvetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup {
            MainView()
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands { PlaybackCommands() }
    }
}

/// The Playback menu: transport, shuffle, like, and the focused view,
/// all keyboard-first. Space is the play/pause key, like every player.
struct PlaybackCommands: Commands {
    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play/Pause") {
                // Space must still type a space while a text field is
                // editing — re-insert it there instead of toggling.
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                   editor.isFieldEditor {
                    editor.insertText(" ", replacementRange: editor.selectedRange())
                } else {
                    PlayerService.shared.togglePlay()
                }
            }
            .keyboardShortcut(.space, modifiers: [])

            Button("Next") { PlayerService.shared.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous") { PlayerService.shared.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)

            Divider()

            Button("Toggle Shuffle") { PlayerService.shared.toggleShuffle() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Toggle Liked") {
                if let track = PlayerService.shared.current {
                    Task { await LikesStore.shared.toggle(track) }
                }
            }
            .keyboardShortcut("l", modifiers: .command)

            Divider()

            Button("Volume Up") {
                let p = PlayerService.shared
                p.setVolume(min(p.volume + 0.1, 1))
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Volume Down") {
                let p = PlayerService.shared
                p.setVolume(max(p.volume - 0.1, 0))
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Divider()

            Button("Show Now Playing") {
                let p = PlayerService.shared
                if p.current != nil { p.showNowPlaying.toggle() }
            }
            .keyboardShortcut("y", modifiers: .command)
        }
    }
}
