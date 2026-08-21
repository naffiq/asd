import ASDCore
import Foundation
import Observation

/// Drives the onboarding screen: run the checks, apply a remedy, run them again.
@Observable
@MainActor
public final class OnboardingModel {
    public private(set) var report: EnvironmentDoctor.Report?
    public private(set) var isChecking = false
    /// The `id` of the check whose remedy is currently running, if any.
    public private(set) var runningRemedyID: String?
    /// Output from the last remedy that failed, keyed by check id. Cleared on success.
    public private(set) var remedyFailures: [String: String] = [:]

    private let doctor: EnvironmentDoctor
    private let remedyRunner: any ProcessRunning
    private let openURL: @MainActor (URL) -> Void

    public init(
        doctor: EnvironmentDoctor,
        // An install can take minutes; the default 30-second timeout would kill it halfway.
        remedyRunner: any ProcessRunning = SystemProcessRunner(timeout: .seconds(600)),
        openURL: @escaping @MainActor (URL) -> Void = { _ in }
    ) {
        self.doctor = doctor
        self.remedyRunner = remedyRunner
        self.openURL = openURL
    }

    public var isReady: Bool { report?.isReady ?? false }

    /// `nil` until the first run finishes, so the UI can tell "not checked yet" from "all good".
    public var entries: [EnvironmentDoctor.Report.Entry] { report?.entries ?? [] }

    public func refresh() async {
        isChecking = true
        defer { isChecking = false }
        report = await doctor.report()
    }

    /// Runs the remedy attached to a check and re-runs the checks afterwards.
    ///
    /// Only `.run` remedies do work here; `.openURL` hands off to the browser and `.instructions`
    /// are text for the user, so neither re-runs the checks on its own.
    public func applyRemedy(for entryID: String) async {
        guard let remedy = report?[entryID]?.result.remedy else { return }

        switch remedy.action {
        case .openURL(let url):
            openURL(url)

        case .instructions:
            break

        case .run(let invocation):
            guard runningRemedyID == nil else { return }   // one install at a time
            runningRemedyID = entryID
            remedyFailures[entryID] = nil
            defer { runningRemedyID = nil }

            do {
                let result = try await remedyRunner.run(invocation)
                if !result.isSuccess {
                    remedyFailures[entryID] = result.standardError.isEmpty
                        ? result.standardOutput
                        : result.standardError
                }
            } catch {
                remedyFailures[entryID] = "\(error)"
            }

            await refresh()
        }
    }
}
