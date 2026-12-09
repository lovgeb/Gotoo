import Darwin
import Foundation
import GotooAI
import GotooCore

@main
enum GotooEntry {
    static func main() {
        if CommandLine.arguments.contains("--mcp-stdio") {
            let sem = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                await MCPServerBridge.runDefaultStdio()
                sem.signal()
            }
            sem.wait()
            Darwin.exit(0)
        }

        MainActor.assumeIsolated {
            GotooLauncher.run()
        }
    }
}
