import AppCore
import Foundation

// The MCP helper that other AI tools start. It relays to the running app,
// which performs every check itself; on its own it can do nothing.
// Messages are English unless `--lang zh-Hans` is passed.

let chinese = zip(CommandLine.arguments, CommandLine.arguments.dropFirst())
    .contains { $0 == "--lang" && AppLanguage(storedValue: $1) == .simplifiedChinese }

let message =
    chinese
    ? "\(Brand.helperName)：\(Brand.appName) 需要正在运行。请打开 \(Brand.appName)，并在设置里允许其他 AI 工具使用它。\n"
    : "\(Brand.helperName): \(Brand.appName) must be running. Open \(Brand.appName) and allow other AI tools to use it in Settings.\n"
FileHandle.standardError.write(Data(message.utf8))
exit(69)  // EX_UNAVAILABLE
