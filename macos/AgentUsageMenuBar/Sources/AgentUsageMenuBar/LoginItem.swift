import Combine
import ServiceManagement

/// Whether macOS opens the app at login. The system owns this state, so it is read back from there
/// after every change.
final class LoginItem: ObservableObject {
    enum Status { case enabled, disabled, needsApproval }

    @Published private(set) var status: Status
    @Published private(set) var problem: String?

    private let read: () -> Status
    private let write: (Bool) throws -> Void

    init(read: @escaping () -> Status, write: @escaping (Bool) throws -> Void) {
        self.read = read
        self.write = write
        status = read()
    }

    static func system() -> LoginItem {
        LoginItem(read: {
            switch SMAppService.mainApp.status {
            case .enabled: return .enabled
            case .requiresApproval: return .needsApproval
            default: return .disabled
            }
        }, write: { enable in
            if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        })
    }

    var isEnabled: Bool { status == .enabled }

    func reload() { status = read() }

    func setEnabled(_ enabled: Bool) {
        problem = nil
        do {
            try write(enabled)
        } catch {
            problem = error.localizedDescription
        }
        reload()
        if enabled, status == .needsApproval {
            problem = "Allow Agent Usage in System Settings, General, Login Items."
        }
    }
}
