import Foundation
import CoreLocation

/// Cadence des mesures du Drive Test (MES-03).
///
/// La DISTANCE déclenche les mesures : c'est elle qui répartit les points sur le
/// trajet. Le temps ne sert plus que de repli tant qu'aucune position n'a été
/// reçue — sans ce repli, une session sans GPS ne mesurerait jamais. À l'arrêt
/// prolongé, la session se met en pause au lieu d'enchaîner un test toutes les
/// 30 s, qui consommait plusieurs Go par heure au même endroit.
enum DriveTestCadence {
    enum Decision: Equatable {
        /// Lancer une mesure maintenant.
        case testNow
        /// Attendre de parcourir encore `metersRemaining` mètres.
        case waitForDistance(metersRemaining: Int)
        /// Distance parcourue, mais le test précédent est trop récent.
        case waitForSpacing(secondsRemaining: Int)
        /// Aucune position reçue : la prochaine mesure part dans `secondsRemaining` s.
        case waitForTime(secondsRemaining: Int)
        /// À l'arrêt depuis trop longtemps : plus de mesure jusqu'au prochain déplacement.
        case pausedStationary
    }

    /// Écart minimal entre deux mesures, même en roulant vite : à 130 km/h, 500 m
    /// passent en 14 s, soit moins que la durée d'un test.
    static let minimumSecondsBetweenTests = 20
    /// Repli sans aucune position : une mesure au plus toutes les 30 s.
    static let secondsBetweenTestsWithoutFix = 30
    /// Pause automatique après 3 minutes sans s'éloigner de l'ancre.
    static let stationarySecondsBeforePause = 180
    /// Arrêt du trajet après 30 minutes sans s'éloigner de l'ancre (AG5-1) : un trajet
    /// oublié ne garde plus le GPS allumé sans fin.
    static let stationarySecondsBeforeAutoStop = 1_800
    /// Fréquence de la vérification de l'arrêt automatique.
    static let autoStopCheckSeconds = 30
    /// Pause « à l'arrêt » : la boucle d'attente se réveille moins souvent (AG5-1).
    static let pausedPollSeconds = 3

    /// Délai avant de réévaluer la cadence : une seconde en roulant, plus long à l'arrêt.
    static func pollSeconds(after decision: Decision) -> Int {
        decision == .pausedStationary ? pausedPollSeconds : 1
    }

    /// Faut-il arrêter le trajet parce qu'il est resté à l'arrêt ? Jamais pendant un
    /// test de débit en cours : il se termine d'abord. Vaut aussi pour la pause Wi-Fi.
    static func mustStopForInactivity(stationarySeconds: Int?, testRunning: Bool) -> Bool {
        guard !testRunning, let stationarySeconds else { return false }
        return stationarySeconds >= stationarySecondsBeforeAutoStop
    }

    /// Heure de fin d'un trajet arrêté à l'arrêt : le dernier mouvement, pas l'instant
    /// de la vérification. Jamais avant le départ, jamais dans le futur.
    static func inactivityEndDate(stationarySince: Date?, startedAt: Date?, now: Date) -> Date {
        var end = min(stationarySince ?? now, now)
        if let startedAt { end = max(end, startedAt) }
        return end
    }

    /// Rayon autour de l'ancre en deçà duquel l'appareil est considéré immobile :
    /// un téléphone posé dérive de quelques mètres, et le suivi ne livre plus
    /// rien sous 8 m (filtre de distance).
    static let stationaryRadiusMeters: CLLocationDistance = 50

    /// - Parameters:
    ///   - secondsSinceLastTest: temps écoulé depuis la fin du test précédent.
    ///   - metersMoved: distance entre le point du test précédent et la dernière
    ///     position reçue ; `nil` si l'une des deux manque.
    ///   - stationarySeconds: temps passé sans s'éloigner de l'ancre ; `nil` tant
    ///     qu'aucune position n'a été reçue.
    static func decide(
        testCount: Int,
        secondsSinceLastTest: Int,
        metersMoved: Double?,
        stationarySeconds: Int?,
        intervalMeters: Double
    ) -> Decision {
        if testCount == 0 { return .testNow }
        guard let metersMoved, metersMoved.isFinite, let stationarySeconds else {
            let remaining = secondsBetweenTestsWithoutFix - secondsSinceLastTest
            return remaining <= 0 ? .testNow : .waitForTime(secondsRemaining: remaining)
        }
        if stationarySeconds >= stationarySecondsBeforePause { return .pausedStationary }
        guard metersMoved >= intervalMeters else {
            return .waitForDistance(metersRemaining: max(1, Int((intervalMeters - metersMoved).rounded(.up))))
        }
        let spacing = minimumSecondsBetweenTests - secondsSinceLastTest
        return spacing <= 0 ? .testNow : .waitForSpacing(secondsRemaining: spacing)
    }

    /// Point autour duquel on mesure l'immobilité. Il suit l'appareil dès que
    /// celui-ci s'en éloigne de plus de `stationaryRadiusMeters` ; le temps
    /// passé depuis ce dernier déplacement est la durée d'arrêt.
    ///
    /// L'arrêt se mesure au déplacement, pas à la vitesse : beaucoup de
    /// positions n'ont pas de vitesse valide, et sans mouvement le suivi ne
    /// livre plus de position du tout — on ne peut donc pas attendre un fix
    /// « lent » pour conclure à l'arrêt.
    struct StationaryAnchor {
        private(set) var location: CLLocation?

        /// `paused` : le GPS est détendu, un écart plus petit que l'imprécision du fix n'est pas un départ.
        mutating func update(with fix: CLLocation, paused: Bool = false) {
            let radius = max(DriveTestCadence.stationaryRadiusMeters, paused ? fix.horizontalAccuracy : 0)
            guard let location, location.distance(from: fix) < radius else {
                self.location = fix
                return
            }
        }

        /// `nil` tant qu'aucune position n'a été reçue.
        func stationarySeconds(now: Date) -> Int? {
            location.map { max(0, Int(now.timeIntervalSince($0.timestamp))) }
        }

        mutating func reset() { location = nil }
    }
}

/// Plafond de données STRICT du Drive Test : un test dont le volume attendu ne
/// tient plus dans ce qui reste n'est pas lancé, et un test en cours est coupé
/// dès que le plafond est atteint. Décisions pures, indépendantes du moteur.
enum DriveTestDataCap {
    /// Volume attendu du prochain test : la moyenne des tests déjà mesurés dans
    /// la session. 0 avant le premier test — seule la coupure en cours de test
    /// protège alors le plafond.
    static func estimatedTestBytes(previousTests: [Int]) -> Int {
        let measured = previousTests.filter { $0 > 0 }
        guard !measured.isEmpty else { return 0 }
        return Int((Double(measured.reduce(0, +)) / Double(measured.count)).rounded(.up))
    }

    /// Peut-on lancer un test de plus ? `capBytes == nil` = illimité.
    static func canStartTest(sessionBytes: Int, estimatedTestBytes: Int, capBytes: Int?) -> Bool {
        guard let capBytes else { return true }
        return sessionBytes < capBytes && sessionBytes + max(0, estimatedTestBytes) <= capBytes
    }

    /// Faut-il couper le test en cours ?
    static func mustStopRunningTest(sessionBytes: Int, capBytes: Int?) -> Bool {
        guard let capBytes else { return false }
        return sessionBytes >= capBytes
    }
}
