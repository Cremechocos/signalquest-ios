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
        /// Plusieurs tests de suite sans position valable : plus de mesure tant que le GPS n'est pas revenu.
        case pausedNoGPS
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
    /// Tests de suite sans position valable avant la pause « GPS introuvable » (TRJ-4).
    static let testsWithoutFixBeforePause = 3

    /// Délai avant de réévaluer la cadence : une seconde en roulant, plus long en pause.
    static func pollSeconds(after decision: Decision) -> Int {
        decision == .pausedStationary || decision == .pausedNoGPS ? pausedPollSeconds : 1
    }

    /// Le GPS est-il introuvable ? Après quelques tests de suite sans position valable.
    static func isGPSLost(testsWithoutFix: Int) -> Bool {
        testsWithoutFix >= testsWithoutFixBeforePause
    }

    /// Faut-il arrêter le trajet parce qu'il est resté à l'arrêt ? Jamais pendant un
    /// test de débit en cours : il se termine d'abord. Vaut aussi pour la pause Wi-Fi.
    /// Jamais non plus quand le GPS est introuvable : l'immobilité n'est alors pas mesurable.
    static func mustStopForInactivity(stationarySeconds: Int?, testRunning: Bool, gpsLost: Bool = false) -> Bool {
        guard !testRunning, !gpsLost, let stationarySeconds else { return false }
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
    ///   - gpsLost: plusieurs tests de suite sans position valable (`isGPSLost`).
    static func decide(
        testCount: Int,
        secondsSinceLastTest: Int,
        metersMoved: Double?,
        stationarySeconds: Int?,
        intervalMeters: Double,
        gpsLost: Bool = false
    ) -> Decision {
        if testCount == 0 { return .testNow }
        if gpsLost { return .pausedNoGPS }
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

/// Tri des positions d'un trajet (TRJ-3) : seules les positions fiables servent à la distance,
/// au tracé, à l'immobilité et au départ d'un test. La carte et le point de l'utilisateur gardent
/// toutes les positions.
struct DriveTripFixFilter {
    enum Verdict: Equatable {
        /// Position retenue.
        case accepted
        /// Position écartée : trop imprécise, ou plus ancienne que la dernière retenue.
        case ignored
        /// Saut impossible depuis la dernière position retenue : écartée.
        case jump
        /// Après plusieurs sauts qui s'accordent entre eux, le départ a vraiment changé de place
        /// (tunnel, ferry, vol) : position retenue comme nouveau départ, sans distance ajoutée.
        case rebased
    }

    /// Au-delà, la position est ignorée.
    static let maximumAccuracyMeters: CLLocationAccuracy = 100
    /// Un TGV à 320 km/h fait 89 m/s, un avion au décollage 80 m/s : seul ce qui dépasse
    /// 150 m/s (540 km/h) est écarté.
    static let maximumSpeedMetersPerSecond: CLLocationSpeed = 150
    /// Sauts de suite, cohérents entre eux, avant de changer de départ.
    static let jumpsBeforeRebase = 3

    private(set) var reference: CLLocation?
    private var candidate: CLLocation?
    private var candidateCount = 0

    /// Seul un déplacement qui dépasse l'incertitude des deux positions compte comme saut.
    static func isImpossibleJump(from previous: CLLocation, to fix: CLLocation) -> Bool {
        let distance = previous.distance(from: fix)
        guard distance > previous.horizontalAccuracy + fix.horizontalAccuracy else { return false }
        let seconds = max(1, fix.timestamp.timeIntervalSince(previous.timestamp))
        return distance / seconds > maximumSpeedMetersPerSecond
    }

    /// Distance à ajouter au trajet pour un déplacement entre deux positions retenues : le bruit
    /// du GPS (sous 8 m ou sous l'imprécision de la position) n'ajoute rien.
    static func countedDistance(_ moved: CLLocationDistance, accuracy: CLLocationAccuracy) -> CLLocationDistance {
        guard moved.isFinite, moved >= max(8, accuracy.isFinite ? accuracy : 0) else { return 0 }
        return moved
    }

    mutating func evaluate(_ fix: CLLocation) -> Verdict {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= Self.maximumAccuracyMeters,
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return .ignored }
        guard let reference else {
            self.reference = fix
            return .accepted
        }
        guard fix.timestamp > reference.timestamp else { return .ignored }
        guard Self.isImpossibleJump(from: reference, to: fix) else {
            self.reference = fix
            candidate = nil
            candidateCount = 0
            return .accepted
        }
        if let current = candidate, !Self.isImpossibleJump(from: current, to: fix) {
            candidateCount += 1
        } else {
            candidateCount = 1
        }
        candidate = fix
        if candidateCount >= Self.jumpsBeforeRebase {
            self.reference = fix
            candidate = nil
            candidateCount = 0
            return .rebased
        }
        return .jump
    }

    mutating func reset() {
        reference = nil
        candidate = nil
        candidateCount = 0
    }
}

/// Batterie faible pendant un trajet (TRJ-8) : un avis à 10 %, l'arrêt propre à 5 %, jamais en
/// charge, et un seul avis de chaque sorte même si le niveau oscille.
struct DriveTestBatteryWatch {
    enum Action: Equatable {
        case none
        case warn
        case stop
    }

    static let warningPercent = 10
    static let stopPercent = 5

    private let startPercent: Int?
    private var warned = false
    private var stopped = false

    /// `startPercent` : niveau au départ. Un trajet lancé sous 5 % ne s'arrête qu'à un niveau encore
    /// plus bas : le préflight a déjà prévenu, et l'arrêter à la seconde même serait absurde.
    init(startPercent: Int?) {
        self.startPercent = startPercent
    }

    /// `percent` : `nil` quand iOS ne donne pas le niveau (simulateur) : rien n'est déduit.
    mutating func evaluate(percent: Int?, isCharging: Bool) -> Action {
        guard let percent, !isCharging, !stopped else { return .none }
        if percent <= Self.stopPercent {
            if let startPercent, startPercent <= Self.stopPercent, percent >= startPercent { return .none }
            stopped = true
            return .stop
        }
        if percent <= Self.warningPercent, !warned {
            warned = true
            return .warn
        }
        return .none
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
