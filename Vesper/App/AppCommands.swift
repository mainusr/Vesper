import SwiftUI

/// The app's top-level tabs, shared between `RootView` and the Go menu.
enum AppTab: Hashable { case discover, library, settings, search }

/// The front window's way to move between its tabs, for menu bar commands.
struct AppNavigation {
    let go: (AppTab) -> Void
}

extension FocusedValues {
    @Entry var appNavigation: AppNavigation?
}

/// The Go menu: in the iPadOS menu bar and in the list of shortcuts shown by holding ⌘ on a
/// hardware keyboard.
struct AppCommands: Commands {
    @FocusedValue(\.appNavigation) private var navigation

    var body: some Commands {
        CommandMenu("Go") {
            item("Discover", .discover, key: "1")
            item("Library", .library, key: "2")
            item("Settings", .settings, key: "3")
            Divider()
            item("Search", .search, key: "f")
        }
    }

    private func item(_ title: String, _ tab: AppTab, key: KeyEquivalent) -> some View {
        Button(title) { navigation?.go(tab) }
            .keyboardShortcut(key, modifiers: .command)
            .disabled(navigation == nil)
    }
}
