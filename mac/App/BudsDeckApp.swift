import SwiftUI

@main
struct BudsDeckApp: App {
    @StateObject private var buds = BudsModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(buds)
        } label: {
            MenuBarLabel().environmentObject(buds)
        }
        .menuBarExtraStyle(.window)

        Window("Buds Deck", id: "settings") {
            SettingsView().environmentObject(buds)
        }
        .windowResizability(.contentSize)
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var buds: BudsModel
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: buds.state == .connected ? "earbuds" : "earbuds")
                .symbolRenderingMode(.hierarchical)
                .opacity(buds.state == .connected ? 1 : 0.5)
            if buds.state == .connected, let p = buds.menuBarPercent { Text("\(p)%") }
        }
    }
}
