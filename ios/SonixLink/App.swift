import SwiftUI

@main
struct SonixLinkApp: App {
    @StateObject private var model = SonixLinkModel()

    var body: some Scene {
        WindowGroup {
            RootContentView(model: model)
                .tint(model.accentColor)
                .alert(
                    Text(L10n.string("SonixLink")),
                    isPresented: Binding(
                        get: { model.alertMessage != nil },
                        set: { if !$0 { model.dismissAlert() } }
                    )
                ) {
                    Button(L10n.string("OK"), role: .cancel) { model.dismissAlert() }
                } message: {
                    Text(model.alertMessage ?? "")
                }
        }
    }
}

private struct RootContentView: View {
    @ObservedObject var model: SonixLinkModel

    @ViewBuilder
    var body: some View {
        switch model.screen {
        case .discovery:
            DiscoveryView(model: model)
        case .sync:
            SyncView(model: model)
        case .library:
            LibraryHomeView(model: model)
        }
    }
}
