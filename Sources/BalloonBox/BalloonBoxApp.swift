import SwiftUI

@main
enum BalloonBoxEntry {
    @MainActor
    static func main() async {
        #if BALLOONBOX_OFFSCREEN
        if await OffscreenCommands.run(CommandLine.arguments) { return }
        #endif
        BalloonBoxApp.main()
    }
}

struct BalloonBoxApp: App {
    @NSApplicationDelegateAdaptor(WorkspaceDocumentOpenEvents.self) private var documentOpenEvents

    var body: some Scene {
        Window("BalloonBox", id: "workspace") {
            BalloonWorkspaceView(documentOpenEvents: documentOpenEvents)
                .frame(minWidth: 850, minHeight: 560)
        }
        .defaultSize(width: 1200, height: 780)
        // The viewport takes the whole window; the traffic lights stay over it and the controls float (BX-48).
        .windowStyle(.hiddenTitleBar)
        .commands {
            WorkspaceUndoCommands(documentOpenEvents: documentOpenEvents)
            WorkspaceFocusCommands(documentOpenEvents: documentOpenEvents)
            WorkspaceProjectFileCommands(documentOpenEvents: documentOpenEvents)
            CommandGroup(after: .windowList) {
                Button("显示工作区") { documentOpenEvents.workspace?.showWorkspace() }
            }
        }

        Settings {
            WorkspaceNavigationSettings()
        }
    }
}
