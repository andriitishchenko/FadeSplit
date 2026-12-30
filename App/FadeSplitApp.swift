import SwiftUI

@main
struct FadeSplitApp: App {
    @State private var model: SplitModel

    init() {
        let model = SplitModel()
        _model = State(initialValue: model)
        if CommandLine.arguments.contains("--mcp") {
            Task { await MCPServer(model: model).run() }
        } else {
            // Not for an MCP client: a question on the screen would hold up its requests.
            Updates.shared.check(atLaunch: true)
        }
    }

    var body: some Scene {
        Window("FadeSplit", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 620, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updates.shared.check() }.disabled(Updates.shared.isBusy)
            }
        }
    }
}
