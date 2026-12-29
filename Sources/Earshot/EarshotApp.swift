import EarshotCore
import SwiftUI

@main
struct EarshotApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuView().environment(delegate.model)
        } label: {
            Image(systemName: "earbuds").opacity(delegate.model.place == .inUse ? 1 : 0.5)
        }
        .menuBarExtraStyle(.window)

        Settings { SettingsView().environment(delegate.model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        ControlServer.start { [model] words in
            guard let command = Command(words: words) else { return (false, "Unknown command.") }
            do { return (true, try await model.answer(command)) } catch { return (false, AppModel.describe(error)) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for command in urls.compactMap(Command.init(url:)) { Task { await model.run(command) } }
    }
}

/// Answers the command-line tool.
enum ControlServer {
    static func start(answer: @escaping @MainActor ([String]) async -> (succeeded: Bool, text: String)) {
        guard let listener = ControlSocket.listen() else { return }
        Thread.detachNewThread {
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                DispatchQueue.global().async {
                    guard let words = ControlSocket.readRequest(from: client) else { close(client); return }
                    Task {
                        let reply = await answer(words)
                        ControlSocket.write((reply.succeeded ? "0" : "1") + reply.text, to: client)
                        close(client)
                    }
                }
            }
        }
    }
}
