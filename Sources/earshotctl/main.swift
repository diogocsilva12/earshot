import EarshotCore
import Foundation

let words = Array(CommandLine.arguments.dropFirst())
guard Command(words: words) != nil else {
    print(Command.help)
    exit(words.isEmpty || words == ["help"] || words == ["--help"] ? 0 : 2)
}
guard let reply = ControlSocket.request(words) else {
    FileHandle.standardError.write(Data("Earshot is not running. Open the app first.\n".utf8))
    exit(1)
}
if reply.succeeded { print(reply.text) } else { FileHandle.standardError.write(Data((reply.text + "\n").utf8)) }
exit(reply.succeeded ? 0 : 1)
