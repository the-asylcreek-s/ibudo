import Foundation
import IbudoCommands

@main
enum SchemaCommand {
  static func main() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count == 2, ["--write", "--check"].contains(arguments[0]) else {
      fail("Usage: ibudo-keymap-schema (--write|--check) <schema-path>")
    }
    let registry = try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
    let generated = try KeymapJSONSchema.data(registry: registry)
    let destination = URL(fileURLWithPath: arguments[1])
    if arguments[0] == "--check" {
      guard (try? Data(contentsOf: destination)) == generated else {
        fail("Keymap schema is missing or stale. Run just keymap-schema-generate.")
      }
      print("Keymap schema matches the action registry.")
    } else {
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try generated.write(to: destination, options: .atomic)
      print("Wrote \(destination.path)")
    }
  }

  private static func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
  }
}
