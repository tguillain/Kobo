import Foundation
import Observation

@MainActor
@Observable
public final class SelfUpdater {
    public private(set) var status: UpdateStatus = .unknown
    @ObservationIgnored public var onUpdateFound: ((AvailableUpdate) -> Void)?
    @ObservationIgnored public var onQuitRequested: (() -> Void)?
    @ObservationIgnored private let channel: any UpdateChannel
    @ObservationIgnored private var announcedUpdate: String?
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?

    public init(channel: any UpdateChannel) {
        self.channel = channel
    }

    public convenience init(
        repository: URL,
        installedCommit: @escaping @Sendable () -> String?,
        runner: any CommandRunner = ProcessCommandRunner()
    ) {
        self.init(channel: GitCheckoutChannel(repository: repository, installedCommit: installedCommit, runner: runner))
    }

    public var availableUpdate: AvailableUpdate? {
        if case .available(let update) = status {
            return update
        }
        return nil
    }

    public func startChecking(every interval: Duration, after delay: Duration) {
        guard scheduleTask == nil else {
            return
        }
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopChecking() {
        scheduleTask?.cancel()
        scheduleTask = nil
    }

    public func check() async {
        guard status != .checking, status != .installing else {
            return
        }
        status = .checking
        do {
            guard let update = try await channel.latestUpdate() else {
                status = .upToDate
                return
            }
            status = .available(update)
            if announcedUpdate != update.identifier {
                announcedUpdate = update.identifier
                onUpdateFound?(update)
            }
        } catch {
            status = .failed(Self.message(for: error, fallback: "Couldn't check for updates"))
        }
    }

    public func install(logFile: URL) async {
        guard let update = availableUpdate else {
            return
        }
        status = .installing
        do {
            if try await channel.install(update, logFile: logFile) == .needsQuit {
                onQuitRequested?()
            }
        } catch {
            status = .failed(Self.message(for: error, fallback: "The update failed"))
        }
    }

    private static func message(for error: Error, fallback: String) -> String {
        switch error {
        case let failure as UpdateFailure:
            failure.message
        case let failure as CommandFailure:
            failure.output.isEmpty ? fallback : failure.output
        default:
            error.localizedDescription
        }
    }
}
