import SwiftUI

@main
@MainActor struct LDUPdfApp: App {
    @NSApplicationDelegateAdaptor(ReaderApplicationDelegate.self) private var delegate
    @State private var application = ReaderApplicationState()

    var body: some Scene {
        WindowGroup("LDUPdf", id: "reader") {
            ContentView(application: application)
                .onAppear { delegate.application = application }
        }
        .defaultSize(width: 1100, height: 760)
        .windowResizability(.contentMinSize)
        .commands { DocumentCommands(application: application) }
    }
}
