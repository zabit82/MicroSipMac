import AppKit
import Foundation
import Network

public enum NetworkEvent: Equatable, Sendable {
    case pathChanged(isSatisfied: Bool)
    case systemWillSleep
    case systemDidWake
}

public final class NetworkMonitor: @unchecked Sendable {
    private struct PathFingerprint: Equatable {
        let isSatisfied: Bool
        let interfaceNames: [String]
        let isExpensive: Bool
        let isConstrained: Bool
    }

    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "com.microsipmac.network.monitor")
    private var continuations: [UUID: AsyncStream<NetworkEvent>.Continuation] = [:]
    private var pathMonitor: NWPathMonitor?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastPathFingerprint: PathFingerprint?
    private var isStarted = false

    public init() {}

    deinit {
        stop()
        let activeContinuations = lock.withLock { () -> [AsyncStream<NetworkEvent>.Continuation] in
            let values = Array(continuations.values)
            continuations.removeAll()
            return values
        }
        for continuation in activeContinuations {
            continuation.finish()
        }
    }

    public var networkEvents: AsyncStream<NetworkEvent> {
        let id = UUID()
        return AsyncStream { [weak self] continuation in
            guard let self else {
                continuation.finish()
                return
            }
            self.lock.withLock {
                self.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock {
                    _ = self.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func start() {
        let shouldStart = lock.withLock { () -> Bool in
            guard !isStarted else { return false }
            isStarted = true
            lastPathFingerprint = nil
            return true
        }
        guard shouldStart else { return }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handlePathUpdate(path)
        }
        monitor.start(queue: monitorQueue)

        let center = NSWorkspace.shared.notificationCenter
        let willSleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.emit(.systemWillSleep)
        }
        let didWakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.emit(.systemDidWake)
        }

        lock.withLock {
            pathMonitor = monitor
            workspaceObservers = [willSleepObserver, didWakeObserver]
        }
    }

    public func stop() {
        let resources = lock.withLock { () -> (NWPathMonitor?, [NSObjectProtocol]) in
            let currentMonitor = pathMonitor
            let currentObservers = workspaceObservers
            pathMonitor = nil
            workspaceObservers = []
            lastPathFingerprint = nil
            isStarted = false
            return (currentMonitor, currentObservers)
        }

        resources.0?.pathUpdateHandler = nil
        resources.0?.cancel()

        let center = NSWorkspace.shared.notificationCenter
        for observer in resources.1 {
            center.removeObserver(observer)
        }
    }

    private func handlePathUpdate(_ path: NWPath) {
        let fingerprint = PathFingerprint(
            isSatisfied: path.status == .satisfied,
            interfaceNames: path.availableInterfaces.map(\.name).sorted(),
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )

        let shouldEmit = lock.withLock { () -> Bool in
            guard isStarted else { return false }
            defer { lastPathFingerprint = fingerprint }
            guard let previous = lastPathFingerprint else {
                // Baseline snapshot captured at start; emit only on subsequent transitions.
                return false
            }
            return previous != fingerprint
        }

        if shouldEmit {
            emit(.pathChanged(isSatisfied: fingerprint.isSatisfied))
        }
    }

    private func emit(_ event: NetworkEvent) {
        let activeContinuations = lock.withLock { Array(continuations.values) }
        for continuation in activeContinuations {
            continuation.yield(event)
        }
    }
}
