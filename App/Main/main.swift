import AppKit

let app = NSApplication.shared
// Developer tool for scripts/shots.sh: render the island off screen and quit.
if CommandLine.arguments.contains("--island-shots") {
    app.setActivationPolicy(.prohibited)
    exit(MainActor.assumeIsolated { IslandShots.run(arguments: CommandLine.arguments) })
}
// Developer tool for scripts/onboarding-shots.sh: render onboarding off screen and quit.
if CommandLine.arguments.contains("--onboarding-shots") {
    app.setActivationPolicy(.prohibited)
    exit(MainActor.assumeIsolated { OnboardingShots.run(arguments: CommandLine.arguments) })
}
// Developer tool for scripts/settings-shots.sh: render the settings off screen and quit.
if CommandLine.arguments.contains("--settings-shots") {
    app.setActivationPolicy(.prohibited)
    exit(MainActor.assumeIsolated { SettingsShots.run(arguments: CommandLine.arguments) })
}
// Developer tool for scripts/history-shots.sh: render the history window off screen and quit.
if CommandLine.arguments.contains("--history-shots") {
    app.setActivationPolicy(.prohibited)
    exit(MainActor.assumeIsolated { HistoryShots.run(arguments: CommandLine.arguments) })
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
