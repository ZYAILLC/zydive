import AppCore
import Foundation

/// One bench run for one model: calibration, the acceptance tasks, speed.
public enum BenchRunner {
    /// Runs every part the options ask for and returns the report.
    /// `progress` hears a short line per step (fixed English, for the terminal).
    public static func run(
        _ options: BenchOptions, model: any BenchModel, environment: any FixtureEnvironment,
        clock: any SessionClock = SystemSessionClock(), now: Date = Date(), voice: SpokenRequests? = nil,
        progress: @Sendable (String) -> Void = { _ in }
    ) async -> BenchReport {
        // 1. Calibration, on the built-in picture only.
        var calibration: CalibrationResult?
        var calibrationSkipped: String?
        if options.skip.contains(.calibration) {
            calibrationSkipped = "--skip calibration"
        } else {
            progress("calibration")
            calibration = await Calibration.run(model.calibrationPlanner(), clock: clock)
        }
        let coordinates = calibration?.space.coordinates ?? model.info.coordinates

        // 2. The tasks, in FixtureApp only.
        var runs: [TaskRunRecord] = []
        var tasksSkipped: String?
        let unavailable = await environment.unavailableReason()
        if options.skip.contains(.tasks) {
            tasksSkipped = "--skip tasks"
        } else if let unavailable {
            tasksSkipped = unavailable
        } else {
            for id in options.tasks {
                let task = AcceptanceTask.task(id)
                for language in options.languages {
                    for n in 1...options.runs {
                        progress("\(id.rawValue) \(language.rawValue) \(n)/\(options.runs)")
                        var request = task.request(language)
                        var spoken: SpokenCheck?
                        if let voice {
                            // Said aloud and heard: the task gets what was heard.
                            switch await voice.hear(request, language) {
                            case .success(let check):
                                spoken = check
                                request = check.heard
                            case .failure(let failure):
                                runs.append(.notRun(task, language, run: n, reason: "voice: \(failure)"))
                                continue
                            }
                        }
                        let planner = model.taskPlanner(task, language, coordinates: coordinates)
                        var record = await environment.run(task, language, run: n, planner: planner, request: request)
                        record.spoken = spoken
                        runs.append(record)
                    }
                }
            }
        }

        // 3. Speed: instant commands, then what the task runs measured.
        var instant: [Double] = []
        var speedSkipped: String?
        if options.skip.contains(.speed) {
            speedSkipped = "--skip speed"
        } else if let unavailable {
            speedSkipped = unavailable
        } else if options.instantCount > 0 {
            progress("instant commands")
            instant = await environment.instantLatencies(count: options.instantCount)
        }

        return BenchReport(
            date: ISO8601DateFormatter().string(from: now),
            model: BenchReport.Model(
                argument: model.choice.label, vendor: model.info.vendor, model: model.info.model,
                displayName: model.info.displayName),
            fixture: environment.kind, voice: voice?.source, calibration: calibration, calibrationSkipped: calibrationSkipped, tasks: runs,
            tasksSkipped: tasksSkipped, summary: runs.isEmpty ? nil : TaskSummary(runs),
            speed: SpeedReport(instant: options.skip.contains(.speed) ? [] : instant, runs: options.skip.contains(.speed) ? [] : runs),
            speedSkipped: speedSkipped)
    }
}
