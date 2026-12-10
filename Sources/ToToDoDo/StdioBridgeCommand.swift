import Foundation

enum StdioBridgeCommand {
    static func run() {
        FileHandle.standardError.write(Data("mcp-stdio: not implemented yet\n".utf8))
        exit(1)
    }
}
