import Foundation
@testable import SystemCommandsKit

struct FakeError: Error, Equatable { let code: Int }

/// Records every action; performs nothing.
actor FakeSystemControl: SystemControl {
    private(set) var calls: [SystemAction] = []
    private let error: FakeError?
    init(throwing error: FakeError? = nil) { self.error = error }
    func perform(_ action: SystemAction) async throws {
        calls.append(action)
        if let error { throw error }
    }
}

actor FakeConfirmer: SystemCommandConfirming {
    private(set) var requests: [SystemCommandConfirmationRequest] = []
    private let answer: Bool
    private let onAsk: (@Sendable () -> Void)?
    init(answer: Bool, onAsk: (@Sendable () -> Void)? = nil) {
        self.answer = answer
        self.onAsk = onAsk
    }
    func confirm(_ request: SystemCommandConfirmationRequest) async -> Bool {
        requests.append(request)
        onAsk?()
        return answer
    }
}

actor FakeStateQuery: SystemStateQuery {
    private(set) var asked: [SystemRequirement] = []
    private var satisfied: Set<SystemRequirement>
    init(satisfied: Set<SystemRequirement>) { self.satisfied = satisfied }
    func set(_ satisfied: Set<SystemRequirement>) { self.satisfied = satisfied }
    func isSatisfied(_ requirement: SystemRequirement) async -> Bool {
        asked.append(requirement)
        return satisfied.contains(requirement)
    }
}

/// Says "yes, available" but cancels the calling task while answering.
struct CancellingStateQuery: SystemStateQuery {
    func isSatisfied(_ requirement: SystemRequirement) async -> Bool {
        withUnsafeCurrentTask { $0?.cancel() }
        return true
    }
}

actor FakeExecutor: SystemMechanismExecutor {
    private(set) var executed: [SystemMechanism] = []
    private let failOn: SystemMechanism?
    init(failOn: SystemMechanism? = nil) { self.failOn = failOn }
    func execute(_ mechanism: SystemMechanism) async throws {
        executed.append(mechanism)
        if mechanism == failOn { throw FakeError(code: 7) }
    }
}

/// A fresh directory under the process temp directory, removed on deinit.
final class TempDirectory: Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SystemCommandsKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
