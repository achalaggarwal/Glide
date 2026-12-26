import Foundation
import ServiceManagement

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// macOS owns this preference. Refreshing the UI must never register Glide.
struct LaunchAtLogin {
    private let service: any LoginItemService
    private var status: SMAppService.Status = .notRegistered
    var isEnabled: Bool { status == .enabled }

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
    }

    mutating func refresh() {
        status = service.status
    }

    enum ChangeError: Error { case requiresApproval, unchanged }

    mutating func setEnabled(_ enabled: Bool) throws {
        refresh()
        guard enabled != isEnabled else { return }
        var failure: Error?
        do {
            if enabled {
                if status != .requiresApproval { try service.register() }
            } else {
                try service.unregister()
            }
        } catch {
            failure = error
        }
        refresh()
        guard isEnabled == enabled else {
            if status == .requiresApproval { throw ChangeError.requiresApproval }
            throw failure ?? ChangeError.unchanged
        }
    }
}
