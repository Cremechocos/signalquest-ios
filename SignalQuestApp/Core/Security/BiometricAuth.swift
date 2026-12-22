import Foundation
import LocalAuthentication
import os

/// Interface étroite pour vérifier les choix de politique et l'annulation sans
/// solliciter un capteur ou une invite système pendant les tests unitaires.
@MainActor
protocol DeviceAuthenticationContext: AnyObject, Sendable {
    func canEvaluate(_ policy: LAPolicy) -> Bool
    func evaluate(_ policy: LAPolicy, reason: String) async -> Bool
    func invalidate()
}

@MainActor
private final class SystemDeviceAuthenticationContext: DeviceAuthenticationContext {
    private let context = LAContext()

    func canEvaluate(_ policy: LAPolicy) -> Bool {
        context.canEvaluatePolicy(policy, error: nil)
    }

    func evaluate(_ policy: LAPolicy, reason: String) async -> Bool {
        await withCheckedContinuation { continuation in
            context.evaluatePolicy(policy, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    func invalidate() { context.invalidate() }
}

/// Façade LocalAuthentication pour Face ID / Touch ID — verrouillage de l'app et
/// déverrouillage des secrets E2EE. Aucune dépendance backend.
enum BiometricAuth {
    enum Kind {
        case faceID, touchID, none

        /// Libellé utilisateur (« Face ID », « Touch ID »).
        var label: String {
            switch self {
            case .faceID: return "Face ID"
            case .touchID: return "Touch ID"
            case .none: return String(localized: "la biométrie")
            }
        }

        var systemImage: String {
            switch self {
            case .faceID: return "faceid"
            case .touchID: return "touchid"
            case .none: return "lock.shield"
            }
        }
    }

    /// Ce que le système dit de l'appareil. La lecture (`canEvaluatePolicy`) coûte
    /// plusieurs ms et les écrans la demandaient à chaque reconstruction : elle est
    /// gardée, relue au retour au premier plan et après chaque invite (PRF-6).
    struct Capability: Equatable, Sendable {
        var kind: Kind
        var canAuthenticateDeviceOwner: Bool
    }

    /// Mémoire de la capacité ; la lecture est injectable pour compter les appels au système.
    final class CapabilityCache: Sendable {
        private let value = OSAllocatedUnfairLock<Capability?>(initialState: nil)
        private let read: @Sendable () -> Capability

        init(read: @escaping @Sendable () -> Capability) { self.read = read }

        /// La valeur gardée ; une seule lecture, la première fois.
        var current: Capability {
            if let kept = value.withLock({ $0 }) { return kept }
            return reload()
        }

        /// Relit le système et remplace la valeur gardée.
        @discardableResult
        func reload() -> Capability {
            let fresh = read()
            value.withLock { $0 = fresh }
            return fresh
        }

        /// Comme `reload()`, hors du fil appelant.
        func reloadOffMain() async -> Capability {
            await Task.detached(priority: .userInitiated) { self.reload() }.value
        }
    }

    private static func readSystemCapability() -> Capability {
        let context = LAContext()
        let kind: Kind
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) {
            switch context.biometryType {
            case .faceID: kind = .faceID
            case .touchID: kind = .touchID
            default: kind = .none
            }
        } else {
            kind = .none
        }
        return Capability(
            kind: kind,
            canAuthenticateDeviceOwner: LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        )
    }

    static let capabilityCache = CapabilityCache(read: { readSystemCapability() })

    /// Relecture hors du fil principal : au retour au premier plan, et après une invite
    /// (un verrouillage de la biométrie change la réponse).
    @discardableResult
    static func reloadCapability() async -> Capability {
        await capabilityCache.reloadOffMain()
    }

    /// Type de biométrie disponible sur l'appareil, sans déclencher d'invite.
    static var kind: Kind { capabilityCache.current.kind }

    static var isAvailable: Bool { kind != .none }

    /// Capacité du verrou de l'app, distincte de la biométrie seule utilisée par
    /// les secrets E2EE : un appareil avec code, sans Face ID, reste compatible.
    static var canAuthenticateDeviceOwner: Bool { capabilityCache.current.canAuthenticateDeviceOwner }

    /// Demande une authentification biométrique. Avec `allowPasscode`, le système
    /// propose le code de l'appareil en repli si la biométrie échoue/indisponible.
    /// Retourne `true` uniquement si l'utilisateur s'authentifie.
    @MainActor
    static func authenticate(reason: String, allowPasscode: Bool = true) async -> Bool {
        let result = await authenticate(reason: reason, allowPasscode: allowPasscode,
            context: SystemDeviceAuthenticationContext())
        Task { await reloadCapability() }
        return result
    }

    @MainActor
    static func authenticate(
        reason: String,
        allowPasscode: Bool = true,
        context: any DeviceAuthenticationContext
    ) async -> Bool {
        let policy: LAPolicy = allowPasscode ? .deviceOwnerAuthentication : .deviceOwnerAuthenticationWithBiometrics
        guard !Task.isCancelled, context.canEvaluate(policy) else { return false }
        let result = await withTaskCancellationHandler {
            // Le code appareil reste proposé par le système lorsque la biométrie
            // seule est absente ou en lockout. Aucun repli ne contourne la preuve.
            await context.evaluate(policy, reason: reason)
        } onCancel: {
            Task { @MainActor in
                context.invalidate()
            }
        }
        return result && !Task.isCancelled
    }
}
