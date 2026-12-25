import Foundation

/// Corps du PATCH de visibilité d'un speedtest déjà envoyé.
struct SpeedtestVisibilityUpdate: Encodable, Sendable {
    let isVisibleOnMap: Bool
    let shareExactLocation: Bool
}

enum SpeedtestPublishError: LocalizedError {
    /// Test antérieur à la mémorisation de l'id serveur, ou jamais envoyé.
    case unknownServerId

    var errorDescription: String? {
        switch self {
        case .unknownServerId:
            return String(localized: "Ce test ne peut pas être publié : il a été enregistré avant que l'app ne mémorise sa référence serveur.")
        }
    }
}

enum SpeedtestDownloadTarget: String, Codable, CaseIterable, Identifiable {
    case hybridAuto = "hybrid_auto"
    // OVH proof
    case rbx = "rbx"
    case sbg = "sbg"
    case gra = "gra"
    case bom = "bom"
    /// Legacy : OVH n'expose plus à Beauharnois que 5208/5209, et ces daemons
    /// acceptent le TCP sans jamais répondre au handshake iPerf3 — POP retiré du
    /// catalogue, migre vers Auto.
    case bhs = "bhs"
    case us = "us"
    // Bouygues Telecom iPerf (BBR / CUBIC) — poi.cubic retiré du sélecteur (host down)
    case bytelParisBbr = "bytel_paris_bbr"
    case bytelParisCubic = "bytel_paris_cubic"
    case bytelMrsBbr = "bytel_mrs_bbr"
    case bytelMrsCubic = "bytel_mrs_cubic"
    case bytelLyoBbr = "bytel_lyo_bbr"
    case bytelLyoCubic = "bytel_lyo_cubic"
    case bytelTlsBbr = "bytel_tls_bbr"
    case bytelTlsCubic = "bytel_tls_cubic"
    case bytelStrBbr = "bytel_str_bbr"
    case bytelStrCubic = "bytel_str_cubic"
    case bytelPoiBbr = "bytel_poi_bbr"
    /// Legacy : host `poi.cubic` non joignable — migre vers Auto.
    case bytelPoiCubic = "bytel_poi_cubic"
    case bytelRenBbr = "bytel_ren_bbr"
    case bytelRenCubic = "bytel_ren_cubic"
    // Scaleway / online.net public iPerf (ports 5200–5209)
    case onlineNet = "online_net"
    case onlineNet6 = "online_net6"
    case onlineNet90ms = "online_net_90ms"
    case onlineNet6_90ms = "online_net6_90ms"
    // MilkyWan (AS2027) — iPerf3 public, même plage de ports que Bouygues
    case milkywan = "milkywan_cbo"
    // POP iPerf3 publics France & Europe (vérifiés vivants juil. 2026 : handshake
    // iPerf3 réel). Serveurs mono-slot → toujours enregistrer la PLAGE de ports.
    case mojiParis = "moji_paris"          // iperf3.moji.fr, Paris, 41 ports (top FR)
    case clouviderFra = "clouvider_fra"    // fra.speedtest.clouvider.net, Francfort
    case clouviderAms = "clouvider_ams"    // ams.speedtest.clouvider.net, Amsterdam
    case clouviderLon = "clouvider_lon"    // lon.speedtest.clouvider.net, Londres
    case clouviderMan = "clouvider_man"    // man.speedtest.clouvider.net, Manchester
    case leasewebFra = "leaseweb_fra"      // speedtest.fra1.de.leaseweb.net, Francfort
    // Ajoutés au catalogue le 2026-08-10 pour combler le trou nord-américain
    // (`proof.ovh.us` mort, `proof.ovh.ca` retiré), mais oubliés ICI : ils
    // n'existaient que côté Android, donc iOS les reléguait dans « Catalogue »
    // au lieu de leur groupe fournisseur. Même catalogue, deux rangements.
    case clouviderAsh = "clouvider_ash"    // ash.speedtest.clouvider.net, Ashburn
    case leasewebMtl = "leaseweb_mtl"      // speedtest.mtl2.ca.leaseweb.net, Montréal
    case init7 = "init7_ch"                // speedtest.init7.net, Suisse (FAI premium)
    // Cloudflare — moteur HTTPS anycast (couverture mondiale, DL/UL/ping même edge)
    case cloudflare = "cloudflare_edge"
    // LibreSpeed — moteur HTTPS (garbage.php/empty.php) sur le POP LibreSpeed le
    // plus proche ; licence LGPL propre, aucune contrainte Ookla.
    case libreSpeed = "librespeed_auto"
    // POP iPerf3 choisi dans le CATALOGUE servi par l'API, désigné par
    // `SpeedtestRunSettings.iperfServerId`. Sans ce cas, seuls les POPs listés
    // en dur ci-dessus seraient sélectionnables : un serveur ajouté côté serveur
    // resterait invisible tant que l'app n'aurait pas été mise à jour.
    // Symétrique de `.libreSpeed`, qui fonctionne déjà ainsi.
    case iperfCatalog = "iperf_catalog"

    // Legacy cases left for soft migration or parsing safely:
    case cloudflareR2 = "cloudflare_r2"
    case awsCloudFront = "aws_cloudfront"
    case vpsInternal = "vps_internal"

    var id: String { rawValue }

    /// Cases proposés à l'utilisateur (réglages).
    static var selectableCases: [SpeedtestDownloadTarget] {
        [.hybridAuto]
            + ovhCases
            + bouyguesCases
            + scalewayCases
            + milkywanCases
            + publicEuropeCases
            + publicAmericaCases
            + cloudflareCases
            + [.libreSpeed]
    }

    /// Hosts OVH sains (Beauharnois exclu du sélecteur : TCP ouvert, iPerf3 muet).
    static var ovhCases: [SpeedtestDownloadTarget] {
        // `.us` retiré : `proof.ovh.us` (Ashburn) ne répond plus sur AUCUN port de
        // sa plage, vérifié par handshake le 2026-08-10. Le case reste défini pour
        // décoder une préférence existante — `migrated` l'envoie sur Auto, comme
        // Android le fait déjà via LEGACY_MIGRATED_TARGET_IDS.
        [.rbx, .sbg, .gra, .bom]
    }

    /// Hosts Bouygues sains (poi.cubic exclu du sélecteur).
    static var bouyguesCases: [SpeedtestDownloadTarget] {
        [
            .bytelParisBbr, .bytelParisCubic,
            .bytelMrsBbr, .bytelMrsCubic,
            .bytelLyoBbr, .bytelLyoCubic,
            .bytelTlsBbr, .bytelTlsCubic,
            .bytelStrBbr, .bytelStrCubic,
            .bytelPoiBbr,
            .bytelRenBbr, .bytelRenCubic,
        ]
    }

    static var scalewayCases: [SpeedtestDownloadTarget] {
        // Les variantes « +90 ms » (latence artificielle) sont des cibles de DEBUG :
        // elles faussent volontairement la mesure et ne doivent pas être proposées à
        // l'utilisateur (INT-02). Les cases restent définies pour la compat de décodage
        // d'une sélection persistée éventuelle.
        [.onlineNet, .onlineNet6]
    }

    static var milkywanCases: [SpeedtestDownloadTarget] {
        [.milkywan]
    }

    /// POP iPerf3 publics FR/EU vérifiés (Moji Paris + Clouvider/Leaseweb/Init7).
    static var publicEuropeCases: [SpeedtestDownloadTarget] {
        [.mojiParis, .clouviderFra, .clouviderAms, .clouviderLon, .clouviderMan, .leasewebFra, .init7]
    }

    /// POPs nord-américains. Un groupe à part plutôt qu'un ajout à
    /// `publicEuropeCases`, dont le nom deviendrait faux.
    static var publicAmericaCases: [SpeedtestDownloadTarget] {
        [.clouviderAsh, .leasewebMtl]
    }

    static var cloudflareCases: [SpeedtestDownloadTarget] {
        [.cloudflare]
    }

    /// Toujours visibles dans le sélecteur : ce sont des moteurs (auto,
    /// edge anycast mondial), pas des POP d'un fournisseur.
    static var ungroupedCases: [SpeedtestDownloadTarget] {
        [.hybridAuto, .cloudflare, .libreSpeed]
    }

    /// Accordéons du sélecteur, par fournisseur. Source unique : la vue
    /// dérive ses groupes d'ici, sinon un serveur ajouté au catalogue reste
    /// invisible dans l'UI.
    static var pickerGroups: [(region: String, targets: [SpeedtestDownloadTarget])] {
        [
            ("OVH", ovhCases),
            ("Bouygues Telecom", bouyguesCases),
            ("Scaleway", scalewayCases),
            ("MilkyWan", milkywanCases),
            ("iPerf3 · France & Europe", publicEuropeCases),
            (String(localized: "iPerf3 · Amérique du Nord"), publicAmericaCases),
        ]
    }

    /// Migration douce : CDN legacy + host bytel mort → « Auto ».
    var migrated: SpeedtestDownloadTarget {
        switch self {
        case .cloudflareR2, .awsCloudFront, .vpsInternal, .bytelPoiCubic, .bhs, .us,
             .onlineNet90ms, .onlineNet6_90ms:
            return .hybridAuto
        default:
            return self
        }
    }

    /// Serveurs Bouygues déclinés en BBR et CUBIC (réglage TCP côté serveur).
    var isCongestionVariant: Bool {
        switch self {
        case .bytelParisBbr, .bytelParisCubic, .bytelMrsBbr, .bytelMrsCubic,
             .bytelLyoBbr, .bytelLyoCubic, .bytelTlsBbr, .bytelTlsCubic,
             .bytelStrBbr, .bytelStrCubic, .bytelPoiBbr, .bytelPoiCubic,
             .bytelRenBbr, .bytelRenCubic:
            return true
        default:
            return false
        }
    }

    /// Libellé court (cartes, badges, historique).
    var displayName: String {
        switch self {
        case .hybridAuto: return "Auto"
        case .rbx: return "Roubaix"
        case .sbg: return "Strasbourg"
        case .gra: return "Gravelines"
        case .bom: return "Mumbai"
        case .bhs: return "Beauharnois"
        case .us: return "Ashburn"
        case .clouviderAsh: return "Ashburn (Clouvider)"
        case .leasewebMtl: return String(localized: "Montréal")
        case .bytelParisBbr: return "Paris · BBR"
        case .bytelParisCubic: return "Paris · CUBIC"
        case .bytelMrsBbr: return "Marseille · BBR"
        case .bytelMrsCubic: return "Marseille · CUBIC"
        case .bytelLyoBbr: return "Lyon · BBR"
        case .bytelLyoCubic: return "Lyon · CUBIC"
        case .bytelTlsBbr: return "Toulouse · BBR"
        case .bytelTlsCubic: return "Toulouse · CUBIC"
        case .bytelStrBbr: return "Strasbourg · BBR"
        case .bytelStrCubic: return "Strasbourg · CUBIC"
        case .bytelPoiBbr: return "Poitiers · BBR"
        case .bytelPoiCubic: return "Poitiers · CUBIC"
        case .bytelRenBbr: return "Rennes · BBR"
        case .bytelRenCubic: return "Rennes · CUBIC"
        case .onlineNet: return "Paris · Scaleway"
        case .onlineNet6: return "Paris · Scaleway IPv6"
        case .onlineNet90ms: return "Paris · +90 ms"
        case .onlineNet6_90ms: return "Paris · IPv6 +90 ms"
        case .milkywan: return "Croissy-Beaubourg"
        case .mojiParis: return "Paris · Moji"
        case .clouviderFra: return String(localized: "Francfort · Clouvider")
        case .clouviderAms: return "Amsterdam · Clouvider"
        case .clouviderLon: return String(localized: "Londres · Clouvider")
        case .clouviderMan: return "Manchester · Clouvider"
        case .leasewebFra: return String(localized: "Francfort · Leaseweb")
        case .init7: return String(localized: "Suisse · Init7")
        case .cloudflare: return "Cloudflare"
        case .libreSpeed: return "LibreSpeed"
        case .iperfCatalog: return "Catalogue"
        case .cloudflareR2: return "Cloudflare"
        case .awsCloudFront: return "AWS CloudFront"
        case .vpsInternal: return "VPS OVH Gravelines"
        }
    }

    /// Sous-titre pour le sélecteur (ville / région).
    var subtitle: String {
        switch self {
        case .hybridAuto: return String(localized: "Sélection mesurée · iPerf3 ou Cloudflare")
        case .rbx: return "OVH · RBX · France"
        case .sbg: return "OVH · SBG · France"
        case .gra: return "OVH · GRA · France"
        case .bom: return "OVH · YNM · Inde"
        case .bhs: return "OVH · BHS · Canada"
        case .us: return String(localized: "OVH · US-EAST · États-Unis")
        case .bytelParisBbr: return "Bouygues · paris.bbr · :9200–9240"
        case .bytelParisCubic: return "Bouygues · paris.cubic · :9200–9240"
        case .bytelMrsBbr: return "Bouygues · mrs.bbr · :9200–9240"
        case .bytelMrsCubic: return "Bouygues · mrs.cubic · :9200–9240"
        case .bytelLyoBbr: return "Bouygues · lyo.bbr · :9200–9240"
        case .bytelLyoCubic: return "Bouygues · lyo.cubic · :9200–9240"
        case .bytelTlsBbr: return "Bouygues · tls.bbr · :9200–9240"
        case .bytelTlsCubic: return "Bouygues · tls.cubic · :9200–9240"
        case .bytelStrBbr: return "Bouygues · str.bbr · :9200–9240"
        case .bytelStrCubic: return "Bouygues · str.cubic · :9200–9240"
        case .bytelPoiBbr: return "Bouygues · poi.bbr · :9200–9240"
        case .bytelPoiCubic: return "Bouygues · poi.cubic · indisponible"
        case .bytelRenBbr: return "Bouygues · ren.bbr · :9200–9240"
        case .bytelRenCubic: return "Bouygues · ren.cubic · :9200–9240"
        case .onlineNet: return "Scaleway · ping.online.net · :5200–5209"
        case .onlineNet6: return "Scaleway · ping6.online.net · :5200–5209"
        case .onlineNet90ms: return "Scaleway · latence artificielle +90 ms (test)"
        case .onlineNet6_90ms: return "Scaleway · IPv6 · latence artificielle +90 ms (test)"
        case .milkywan: return "MilkyWan · speedtest.milkywan.fr · :9200–9240"
        case .mojiParis: return "Moji · iperf3.moji.fr · :5200–5240"
        case .clouviderFra: return "Clouvider · fra.speedtest.clouvider.net · :5200–5209"
        case .clouviderAsh: return "Clouvider · ash.speedtest.clouvider.net · :5200–5209"
        case .leasewebMtl: return "Leaseweb · speedtest.mtl2.ca.leaseweb.net · :5201–5210"
        case .clouviderAms: return "Clouvider · ams.speedtest.clouvider.net · :5200–5209"
        case .clouviderLon: return "Clouvider · lon.speedtest.clouvider.net · :5200–5209"
        case .clouviderMan: return "Clouvider · man.speedtest.clouvider.net · :5200–5209"
        case .leasewebFra: return "Leaseweb · speedtest.fra1.de.leaseweb.net · :5201–5210"
        case .init7: return "Init7 · speedtest.init7.net · :5201–5204"
        case .cloudflare: return String(localized: "Edge anycast mondial · HTTPS · DL/UL/ping même serveur")
        case .libreSpeed: return String(localized: "Serveur LibreSpeed le plus proche")
        case .iperfCatalog: return String(localized: "Serveur iPerf3 du catalogue")
        case .cloudflareR2: return "CDN Cloudflare"
        case .awsCloudFront: return "CDN AWS"
        case .vpsInternal: return "VPS SignalQuest"
        }
    }

    /// Groupe collapsible du sélecteur.
    var regionLabel: String {
        switch self {
        case .hybridAuto: return String(localized: "Recommandé")
        case .rbx, .sbg, .gra, .bom, .bhs, .us: return "OVH"
        case .bytelParisBbr, .bytelParisCubic,
             .bytelMrsBbr, .bytelMrsCubic,
             .bytelLyoBbr, .bytelLyoCubic,
             .bytelTlsBbr, .bytelTlsCubic,
             .bytelStrBbr, .bytelStrCubic,
             .bytelPoiBbr, .bytelPoiCubic,
             .bytelRenBbr, .bytelRenCubic:
            return "Bouygues Telecom"
        case .onlineNet, .onlineNet6, .onlineNet90ms, .onlineNet6_90ms:
            return "Scaleway"
        case .milkywan: return "MilkyWan"
        case .mojiParis, .clouviderFra, .clouviderAms, .clouviderLon, .clouviderMan, .leasewebFra, .init7:
            return "iPerf3 · France & Europe"
        case .clouviderAsh, .leasewebMtl:
            return String(localized: "iPerf3 · Amérique du Nord")
        case .cloudflare, .libreSpeed: return "Mondial"
        // Section propre, alimentée par l'API : son contenu varie d'un lancement à
        // l'autre, il ne peut donc pas être rattaché à un groupe figé.
        case .iperfCatalog: return "Catalogue"
        case .cloudflareR2, .awsCloudFront, .vpsInternal: return "Legacy"
        }
    }

    /// SF Symbol du sélecteur.
    var systemImage: String {
        switch self {
        case .hybridAuto: return "location.magnifyingglass"
        case .rbx, .sbg, .gra: return "building.2.fill"
        case .bhs: return "leaf.fill"
        case .us: return "globe.americas.fill"
        case .bom: return "globe.asia.australia.fill"
        case .bytelParisBbr, .bytelParisCubic,
             .bytelMrsBbr, .bytelMrsCubic,
             .bytelLyoBbr, .bytelLyoCubic,
             .bytelTlsBbr, .bytelTlsCubic,
             .bytelStrBbr, .bytelStrCubic,
             .bytelPoiBbr, .bytelPoiCubic,
             .bytelRenBbr, .bytelRenCubic:
            return "antenna.radiowaves.left.and.right"
        case .onlineNet, .onlineNet90ms: return "server.rack"
        case .onlineNet6, .onlineNet6_90ms: return "network"
        case .milkywan: return "server.rack"
        case .mojiParis, .clouviderFra, .clouviderAms, .clouviderLon, .clouviderMan, .leasewebFra, .init7,
             .clouviderAsh, .leasewebMtl: return "server.rack"
        case .cloudflare: return "globe"
        case .libreSpeed: return "speedometer"
        case .iperfCatalog: return "server.rack"
        case .cloudflareR2, .awsCloudFront, .vpsInternal: return "server.rack"
        }
    }
}

struct SpeedtestRunSettings: Codable, Equatable {
    var downloadTarget: SpeedtestDownloadTarget
    var durationSeconds: Int
    /// 0 sélectionne Auto. Les anciens profils à valeur unique gardent
    /// leur plafond commun et leur échelle de repli en envoi (nil).
    var streams: Int
    var uploadStreams: Int?
    var reliabilityMode: Bool
    /// Serveur LibreSpeed choisi manuellement (hostname du catalogue). `nil` =
    /// le plus proche automatiquement. Ignoré si `downloadTarget != .libreSpeed`.
    var libreSpeedHost: String?
    /// POP iPerf3 choisi manuellement, par son id de CATALOGUE. Symétrique de
    /// `libreSpeedHost`, et c'est ce qui permet de sélectionner un serveur que
    /// l'API a introduit mais que cette version de l'app ne connaît pas en dur.
    /// Ignoré si `downloadTarget != .iperfCatalog`.
    var iperfServerId: String?

    // Rétro-compat de décodage : `libreSpeedHost` absent des réglages persistés
    // avant l'ajout du choix manuel LibreSpeed, `iperfServerId` avant le catalogue
    // distant. Les deux se décodent donc en optionnel.
    enum CodingKeys: String, CodingKey {
        case downloadTarget, durationSeconds, streams, uploadStreams, reliabilityMode, libreSpeedHost, iperfServerId
    }
    init(
        downloadTarget: SpeedtestDownloadTarget,
        durationSeconds: Int,
        streams: Int,
        uploadStreams: Int? = nil,
        reliabilityMode: Bool,
        libreSpeedHost: String? = nil,
        iperfServerId: String? = nil
    ) {
        self.downloadTarget = downloadTarget
        self.durationSeconds = durationSeconds
        self.streams = streams
        self.uploadStreams = uploadStreams
        self.reliabilityMode = reliabilityMode
        self.libreSpeedHost = libreSpeedHost
        self.iperfServerId = iperfServerId
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        downloadTarget = try c.decode(SpeedtestDownloadTarget.self, forKey: .downloadTarget)
        durationSeconds = try c.decode(Int.self, forKey: .durationSeconds)
        streams = try c.decode(Int.self, forKey: .streams)
        uploadStreams = try c.decodeIfPresent(Int.self, forKey: .uploadStreams)
        reliabilityMode = try c.decode(Bool.self, forKey: .reliabilityMode)
        libreSpeedHost = try c.decodeIfPresent(String.self, forKey: .libreSpeedHost)
        iperfServerId = try c.decodeIfPresent(String.self, forKey: .iperfServerId)
    }

    static let androidDefault = SpeedtestRunSettings(
        downloadTarget: .hybridAuto,
        durationSeconds: 10,
        streams: 16,
        reliabilityMode: true
    )
}

/// Preuve radio brute jointe a une mesure. Toutes les identites sont explicites :
/// `localCellId` n'est jamais promu en ECI/NCI et aucun gNB n'est derive d'un ECI.
struct SpeedtestRadioEvidence: Codable, Equatable, Sendable {
    var observedPlmn: String?
    let rat: String?
    let is5gNsa: Bool?
    let is5gSa: Bool?
    let enb: String?
    let gnb: String?
    let eci: String?
    let nci: String?
    let eciSource: String?
    let nciSource: String?
    let localCellId: String?
    let pci: Int?
    let tac: String?
    let earfcn: Int?
    let nrarfcn: Int?
    let timingAdvance: Int?
    let timingAdvanceSourceTechnology: String?
    let timingAdvanceSourceCellId: String?
    let radioAgeMs: Int?
    let locationAgeMs: Int?
    let locationAccuracyMeters: Double?
    let radioObservedAt: Date?

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    init(
        observedPlmn: String? = nil,
        rat: String? = nil,
        is5gNsa: Bool? = nil,
        is5gSa: Bool? = nil,
        enb: String? = nil,
        gnb: String? = nil,
        eci: String? = nil,
        nci: String? = nil,
        eciSource: String? = nil,
        nciSource: String? = nil,
        localCellId: String? = nil,
        pci: Int? = nil,
        tac: String? = nil,
        earfcn: Int? = nil,
        nrarfcn: Int? = nil,
        timingAdvance: Int? = nil,
        timingAdvanceSourceTechnology: String? = nil,
        timingAdvanceSourceCellId: String? = nil,
        radioAgeMs: Int? = nil,
        locationAgeMs: Int? = nil,
        locationAccuracyMeters: Double? = nil,
        radioObservedAt: Date? = nil
    ) {
        self.observedPlmn = RadioLogPlmn.split(observedPlmn).map { $0.mcc + $0.mnc }
        self.rat = rat
        self.is5gNsa = is5gNsa
        self.is5gSa = is5gSa
        self.enb = Self.cleaned(enb)
        self.gnb = Self.cleaned(gnb)
        self.eci = Self.cleaned(eci)
        self.nci = Self.cleaned(nci)
        self.eciSource = Self.cleaned(eciSource)
        self.nciSource = Self.cleaned(nciSource)
        self.localCellId = Self.cleaned(localCellId)
        self.pci = pci
        self.tac = Self.cleaned(tac)
        self.earfcn = earfcn
        self.nrarfcn = nrarfcn
        self.timingAdvance = timingAdvance
        self.timingAdvanceSourceTechnology = Self.cleaned(timingAdvanceSourceTechnology)
        self.timingAdvanceSourceCellId = Self.cleaned(timingAdvanceSourceCellId)
        self.radioAgeMs = radioAgeMs
        self.locationAgeMs = locationAgeMs
        self.locationAccuracyMeters = locationAccuracyMeters
        self.radioObservedAt = radioObservedAt
    }

    /// Snapshot limite aux informations que les API publiques iOS exposent.
    /// Les identifiants modem restent nil plutot que d'etre reconstruits.
    static func technologySnapshot(
        technology: CellularRadioTechnology?,
        observedAt: Date,
        location: Coordinates?
    ) -> SpeedtestRadioEvidence? {
        guard let technology else { return nil }
        let rat: String
        switch technology {
        case .twoG: rat = "GERAN"
        case .threeG: rat = "UTRAN"
        case .fourG: rat = "LTE"
        case .fiveGNSA, .fiveGSA: rat = "NR"
        }
        let locationAgeMs = (location?.observedAt).map {
            max(0, Int(observedAt.timeIntervalSince($0) * 1_000))
        }
        return SpeedtestRadioEvidence(
            rat: rat,
            is5gNsa: technology == .fiveGNSA,
            is5gSa: technology == .fiveGSA,
            radioAgeMs: 0,
            locationAgeMs: locationAgeMs,
            locationAccuracyMeters: location?.accuracy,
            radioObservedAt: observedAt
        )
    }
}

struct SpeedtestPhysicalSiteAssociation: Codable, Equatable, Sendable {
    struct FullCellIdentity: Codable, Equatable, Sendable {
        let value: String
        let kind: String
        let source: String
    }

    let physicalSiteId: String?
    let status: String
    let method: String?
    let distanceMeters: Double?
    let resolverVersion: String
    let resolvedAt: Date
    let fullCellIdentity: FullCellIdentity?
}

struct SpeedtestRunResult: Codable, Identifiable, Equatable {
    private(set) var runOrigin: String? = nil
    private(set) var automationId: String? = nil

    func withDriveTestContext(runID: UUID) -> Self {
        var copy = self
        copy.runOrigin = "drive_test"
        copy.automationId = runID.uuidString.lowercased()
        return copy
    }

    let id: UUID
    let label: String
    let downloadMbps: Double
    let downloadAverageMbps: Double
    let downloadMaxMbps: Double
    let downloadP90Mbps: Double?
    let downloadP95Mbps: Double?
    let uploadMbps: Double?
    let uploadAverageMbps: Double?
    let uploadMaxMbps: Double?
    let uploadP90Mbps: Double?
    let uploadP95Mbps: Double?
    let pingMs: Double?
    let pingMedianMs: Double?
    let pingMinMs: Double?
    let pingMaxMs: Double?
    let jitterMs: Double?
    let pingDlMs: Double?
    let jitterDlMs: Double?
    let pingUlMs: Double?
    let jitterUlMs: Double?
    let pingProtocol: String?
    let durationSeconds: Double
    let connectionType: NetworkConnectionKind
    /// Génération vue pendant le téléchargement (IOS-063), celle du départ à défaut.
    var cellularTechnology: CellularRadioTechnology?
    let networkOperatorName: String?
    let networkOperatorMcc: Int?
    let networkOperatorMnc: Int?
    /// Preuve explicite du réseau servant, absente sur iOS tant qu'aucune API
    /// publique ne l'expose. Ne jamais la reconstruire depuis la SIM ou un nom.
    let observedPlmn: String?
    /// PLMN de la SIM, secondaire et conservé en chaîne pour garder `001`.
    let simPlmn: String?
    let isRoaming: Bool?
    let networkIdentitySource: String?
    /// Réécrite avec la génération du téléchargement (IOS-063).
    var radioEvidence: SpeedtestRadioEvidence?
    let marketCode: String?
    let operatorKey: String?
    /// Nom brut de la SIM. Un MVNO reste ici secondaire au réseau hôte porté
    /// par `operatorKey`; il ne remplace jamais MCC/MNC.
    let carrierName: String?
    let mvnoKey: String?
    let mvnoName: String?
    /// MVNO-1 r3 : marque servie par l'API pour un test relu (`operatorDisplay.brand`).
    /// AIRMOB-1 : une mesure de l'iPhone la remplit aussi, en cellulaire, quand
    /// `/api/speedtest/operator` reconnaît un MVNO multi-réseaux sans réseau (« Airmob »).
    /// Affichage seul : jamais envoyée (voir `displayOperatorName`).
    let servedBrand: String?
    /// Fournisseur de la box d'un test en Wi-Fi ou en Ethernet, reconnu à l'adresse IP (« Free »).
    /// Affichage seul, jamais envoyé : dans `networkOperatorName`, le serveur compterait ce test
    /// parmi ceux du réseau mobile de cet opérateur.
    var accessProviderName: String?
    /// iPhone à l'étranger avec la SIM de chez lui : le réseau visité est inconnu, le nom affiché est
    /// celui de la SIM (choix d'Alexandre du 25/12). Dit par le serveur, jamais deviné ici.
    var roamsWithoutNetwork: Bool?
    let wifiSSID: String?
    let city: String?
    /// Adresse (rue + commune) reverse-géocodée du point de mesure. Envoyée au
    /// backend pour situer le test ; volontairement sans numéro de voirie pour
    /// rester cohérent avec la minimisation des coordonnées (RGPD art. 5.1.c).
    let address: String?
    let coordinate: Coordinates?
    /// Serveur de MESURE (VPS sélectionné par la session). C'est lui qui réalise
    /// l'upload et sert de référence pour la latence/le partage.
    let serverName: String?
    /// Origine des octets de download (ex. CDN CloudFront) quand elle diffère du
    /// serveur de mesure. Distinct de `serverName` pour ne plus afficher « AWS »
    /// comme serveur de test.
    let downloadServerName: String?
    /// Id de catalogue du serveur de download (`rbx`, `bytel_paris_bbr`,
    /// `cloudflare_CDG`…) + code POP court. Ces deux valeurs partent en base et
    /// sont communes à Android : elles doivent rester stables dans le temps.
    let downloadServerId: String?
    let downloadServerCode: String?
    /// Hôte et port réellement mesurés — l'id n'étant qu'un alias, eux seuls
    /// permettent de savoir a posteriori quel POP a produit la mesure, et sur
    /// quel port (le port-walk le fait varier d'un test à l'autre).
    let downloadServerHost: String?
    let downloadServerPort: Int?
    /// Moteur ayant RÉELLEMENT produit la mesure (`iperf3`, `cloudflare`,
    /// `librespeed`), raison du repli le cas échéant, et cible demandée AVANT
    /// bascule. `downloadServerId` porte le serveur OBTENU : c'est l'écart entre
    /// les deux qui rend une bascule lisible a posteriori.
    let engine: String?
    let engineFallbackReason: String?
    let requestedServerId: String?
    let createdAt: Date
    let downloadSeriesMbps: [Double]?
    let uploadSeriesMbps: [Double]?
    /// Nombre de fenêtres de GRÂCE (warm-up/omit) en tête des séries — le
    /// renderer distingue visuellement la montée en charge du régime établi.
    /// nil/0 = pas de segment de grâce (ex. moteur Cloudflare, historique).
    let downloadGraceWindowCount: Int?
    let uploadGraceWindowCount: Int?
    let uploadMeasurementSource: String?
    let deviceModel: String?
    let osVersion: String?
    let measurementTrace: SpeedtestMeasurementTrace?
    let methodologyVersion: Int?
    let ownerScopeId: String?
    let pingServerHost: String?
    let pingServerPort: Int?
    let uploadServerHost: String?
    let uploadServerPort: Int?
    /// IOS-037 : lus sur la fiche d'un test relu (Android ou iOS) ; `nil` sur un résultat local
    /// ou un serveur antérieur. Optionnels : l'historique déjà en cache se relit sans eux.
    var uploadServerName: String? = nil
    var networkChangedDuringTest: Bool? = nil
    var servedBufferbloatGrade: String? = nil
    var servedBufferbloatDeltaMs: Double? = nil
    var packetLossPct: Double? = nil
    var pingSampleCount: Int? = nil
    /// Connexions parallèles du test, servies par la fiche (comme Android « Connexions parallèles »).
    var streamCount: Int? = nil
    /// Profil du transfert montant réussi, uniquement dans l’historique local.
    var uploadStreamCount: Int? = nil
    /// Raison pour laquelle l'envoi n'a pas été mesuré alors que la réception l'est
    /// (`SpeedtestUploadFailure`). Historique local seulement : jamais envoyée au serveur.
    var uploadFailureReason: String? = nil
    // « >= 6 » et jamais « == 6 » : la v7 ne change que la gigue.
    var primaryPingMs: Double? { (methodologyVersion ?? 0) >= 6 ? pingMinMs : pingMs }

    init(
        id: UUID = UUID(),
        label: String,
        downloadMbps: Double,
        downloadAverageMbps: Double,
        downloadMaxMbps: Double,
        downloadP90Mbps: Double? = nil,
        downloadP95Mbps: Double? = nil,
        uploadMbps: Double? = nil,
        uploadAverageMbps: Double? = nil,
        uploadMaxMbps: Double? = nil,
        uploadP90Mbps: Double? = nil,
        uploadP95Mbps: Double? = nil,
        pingMs: Double? = nil,
        pingMedianMs: Double? = nil,
        pingMinMs: Double? = nil,
        pingMaxMs: Double? = nil,
        jitterMs: Double? = nil,
        pingDlMs: Double? = nil,
        jitterDlMs: Double? = nil,
        pingUlMs: Double? = nil,
        jitterUlMs: Double? = nil,
        pingProtocol: String? = nil,
        durationSeconds: Double,
        connectionType: NetworkConnectionKind,
        cellularTechnology: CellularRadioTechnology? = nil,
        networkOperatorName: String? = nil,
        networkOperatorMcc: Int? = nil,
        networkOperatorMnc: Int? = nil,
        observedPlmn: String? = nil,
        simPlmn: String? = nil,
        isRoaming: Bool? = nil,
        networkIdentitySource: String? = nil,
        radioEvidence: SpeedtestRadioEvidence? = nil,
        marketCode: String? = nil,
        operatorKey: String? = nil,
        carrierName: String? = nil,
        mvnoKey: String? = nil,
        mvnoName: String? = nil,
        wifiSSID: String? = nil,
        city: String? = nil,
        address: String? = nil,
        coordinate: Coordinates? = nil,
        serverName: String? = nil,
        downloadServerName: String? = nil,
        downloadServerId: String? = nil,
        downloadServerCode: String? = nil,
        downloadServerHost: String? = nil,
        downloadServerPort: Int? = nil,
        engine: String? = nil,
        engineFallbackReason: String? = nil,
        requestedServerId: String? = nil,
        createdAt: Date = Date(),
        downloadSeriesMbps: [Double]? = nil,
        uploadSeriesMbps: [Double]? = nil,
        downloadGraceWindowCount: Int? = nil,
        uploadGraceWindowCount: Int? = nil,
        uploadMeasurementSource: String? = nil,
        deviceModel: String? = nil,
        osVersion: String? = nil,
        measurementTrace: SpeedtestMeasurementTrace? = nil,
        methodologyVersion: Int? = nil,
        ownerScopeId: String? = nil,
        pingServerHost: String? = nil,
        pingServerPort: Int? = nil,
        uploadServerHost: String? = nil,
        uploadServerPort: Int? = nil,
        servedBrand: String? = nil
    ) {
        self.id = id
        self.label = label
        self.downloadMbps = downloadMbps
        self.downloadAverageMbps = downloadAverageMbps
        self.downloadMaxMbps = downloadMaxMbps
        self.downloadP90Mbps = downloadP90Mbps
        self.downloadP95Mbps = downloadP95Mbps
        self.uploadMbps = uploadMbps
        self.uploadAverageMbps = uploadAverageMbps
        self.uploadMaxMbps = uploadMaxMbps
        self.uploadP90Mbps = uploadP90Mbps
        self.uploadP95Mbps = uploadP95Mbps
        self.pingMs = pingMs
        self.pingMedianMs = pingMedianMs
        self.pingMinMs = pingMinMs
        self.pingMaxMs = pingMaxMs
        self.jitterMs = jitterMs
        self.pingDlMs = pingDlMs
        self.jitterDlMs = jitterDlMs
        self.pingUlMs = pingUlMs
        self.jitterUlMs = jitterUlMs
        self.pingProtocol = pingProtocol
        self.durationSeconds = durationSeconds
        self.connectionType = connectionType
        self.cellularTechnology = cellularTechnology
        self.networkOperatorName = networkOperatorName
        self.networkOperatorMcc = networkOperatorMcc
        self.networkOperatorMnc = networkOperatorMnc
        self.observedPlmn = observedPlmn
        self.simPlmn = simPlmn
        self.isRoaming = isRoaming
        self.networkIdentitySource = networkIdentitySource
        self.radioEvidence = radioEvidence
        self.marketCode = marketCode
        self.operatorKey = operatorKey
        self.carrierName = carrierName
        self.mvnoKey = mvnoKey
        self.mvnoName = mvnoName
        self.servedBrand = servedBrand
        self.wifiSSID = wifiSSID
        self.city = city
        self.address = address
        self.coordinate = coordinate
        self.serverName = serverName
        self.downloadServerName = downloadServerName
        self.downloadServerId = downloadServerId
        self.downloadServerCode = downloadServerCode
        self.downloadServerHost = downloadServerHost
        self.downloadServerPort = downloadServerPort
        self.engine = engine
        self.engineFallbackReason = engineFallbackReason
        self.requestedServerId = requestedServerId
        self.createdAt = createdAt
        self.downloadSeriesMbps = downloadSeriesMbps
        self.uploadSeriesMbps = uploadSeriesMbps
        self.downloadGraceWindowCount = downloadGraceWindowCount
        self.uploadGraceWindowCount = uploadGraceWindowCount
        self.uploadMeasurementSource = uploadMeasurementSource
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.measurementTrace = measurementTrace
        self.methodologyVersion = methodologyVersion
        self.ownerScopeId = ownerScopeId
        self.pingServerHost = pingServerHost
        self.pingServerPort = pingServerPort
        self.uploadServerHost = uploadServerHost
        self.uploadServerPort = uploadServerPort
    }

    /// Le nom d'opérateur à afficher : le réseau reconnu, sinon, en cellulaire, la marque
    /// servie sans réseau (AIRMOB-1 : « Airmob », reconnu à son AS). Affichage seul : l'envoi
    /// lit `networkOperatorName`, jamais cette marque, qui ne désigne aucun réseau.
    var displayOperatorName: String? {
        if networkOperatorName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return networkOperatorName
        }
        guard connectionType == .cellular,
              let brand = servedBrand?.trimmingCharacters(in: .whitespacesAndNewlines), !brand.isEmpty
        else { return nil }
        return brand
    }

    /// « Free Mobile · itinérance » pour un test fait à l'étranger, le nom seul sinon.
    func withRoaming(_ name: String) -> String {
        roamsWithoutNetwork == true ? SpeedtestServedOperatorDisplay.roamingLabel(name) : name
    }

    /// Le nom complet du fournisseur d'un test fait sur une box : celui servi pour un test relu,
    /// sinon celui que l'iPhone a reconnu. Nil en cellulaire et sous VPN.
    var accessOperatorName: String? {
        guard connectionType == .wifi || connectionType == .wired else { return nil }
        return [networkOperatorName, accessProviderName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            .map(SQBrand.accessProviderName)
    }

    /// Les mots du pays du réseau mesuré : le PLMN observé, sinon le marché du test (position ou
    /// serveur). Jamais `networkOperatorMcc`, qui vient de la SIM sur un test fait ici.
    var networkVocabulary: NetworkVocabulary { NetworkVocabulary(marketCode: marketCode, mcc: observedPlmn) }

    var networkDisplayName: String {
        switch connectionType {
        case .wifi:
            return "Wi‑Fi"
        case .cellular:
            return cellularTechnology?.displayName(in: networkVocabulary) ?? String(localized: "Cellulaire")
        case .wired:
            return "Ethernet"
        case .other:
            return String(localized: "Autre")
        }
    }

    var networkShareDisplayName: String { withRoaming(networkNameWithoutRoaming) }

    private var networkNameWithoutRoaming: String {
        switch connectionType {
        case .wifi:
            // Affiche le FAI (résolu par IP) plutôt
            // que le SSID — plus parlant et évite d'exposer le nom du réseau privé.
            if let fai = accessOperatorName {
                return "Wi‑Fi · \(fai)"
            }
            return "Wi‑Fi"
        case .cellular:
            let technology = cellularTechnology?.displayName(in: networkVocabulary)
            // MVNO-1 r3 : « <marque> · réseau <réseau> » quand l'API sert une marque.
            if let brand = servedBrand?.trimmingCharacters(in: .whitespacesAndNewlines), !brand.isEmpty {
                let network = networkOperatorName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = network.flatMap { $0.isEmpty ? nil : String(localized: "\(brand) · réseau \($0)") } ?? brand
                return technology.map { "\(label) \($0)" } ?? label
            }
            let simName = mvnoName ?? carrierName
            let operatorDisplay = [networkOperatorName, simName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .reduce(into: [String]()) { labels, value in
                    if !labels.contains(where: { Self.namesSameOperator($0, value) }) {
                        labels.append(value)
                    }
                }
                .enumerated()
                .map { $0.offset == 0 ? $0.element : "SIM \($0.element)" }
                .joined(separator: " · ")
            if let technology {
                return operatorDisplay.isEmpty ? technology : "\(operatorDisplay) \(technology)"
            }
            return operatorDisplay.isEmpty ? String(localized: "Cellulaire") : operatorDisplay
        case .wired, .other:
            return networkDisplayName
        }
    }

    /// Deux noms du même opérateur : identiques, ou nom long et nom court d'un opérateur connu
    /// (« Bouygues » servi, « Bouygues Telecom » de la SIM ; séance iPhone du 24/11). Une
    /// marque distincte (« RED by SFR ») reste une autre SIM.
    static func namesSameOperator(_ a: String, _ b: String) -> Bool {
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        guard let full = SQBrand.operatorName(a), full == SQBrand.operatorName(b) else { return false }
        let names = [full, SQBrand.operatorShortName(a)].compactMap { $0 }
        return [a, b].allSatisfy { value in names.contains { $0.caseInsensitiveCompare(value) == .orderedSame } }
    }

    var speedtestConnectionType: String {
        switch connectionType {
        case .cellular:
            return cellularTechnology?.displayName ?? connectionType.rawValue
        default:
            return connectionType.rawValue
        }
    }

    static let empty = SpeedtestRunResult(
        id: UUID(),
        label: "iOS speedtest — métriques radio non disponibles",
        downloadMbps: 0,
        downloadAverageMbps: 0,
        downloadMaxMbps: 0,
        downloadP90Mbps: nil,
        downloadP95Mbps: nil,
        uploadMbps: nil,
        uploadAverageMbps: nil,
        uploadMaxMbps: nil,
        uploadP90Mbps: nil,
        uploadP95Mbps: nil,
        pingMs: nil,
        pingMedianMs: nil,
        pingMinMs: nil,
        pingMaxMs: nil,
        jitterMs: nil,
        pingDlMs: nil,
        jitterDlMs: nil,
        pingUlMs: nil,
        jitterUlMs: nil,
        pingProtocol: nil,
        durationSeconds: 0,
        connectionType: .other,
        cellularTechnology: nil,
        networkOperatorName: nil,
        networkOperatorMcc: nil,
        networkOperatorMnc: nil,
        marketCode: nil,
        operatorKey: nil,
        carrierName: nil,
        mvnoKey: nil,
        mvnoName: nil,
        wifiSSID: nil,
        city: nil,
        coordinate: nil,
        serverName: nil,
        downloadServerName: nil,
        downloadServerId: nil,
        downloadServerCode: nil,
        createdAt: Date(),
        downloadSeriesMbps: nil,
        uploadSeriesMbps: nil,
        downloadGraceWindowCount: nil,
        uploadGraceWindowCount: nil,
        uploadMeasurementSource: nil,
        deviceModel: nil,
        osVersion: nil
    )
}

enum NetworkConnectionKind: String, Codable, Equatable, CaseIterable, Sendable {
    case cellular = "CELLULAR"
    case wifi = "WIFI"
    case wired = "WIRED"
    case other = "OTHER"
}

struct Coordinates: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    /// Precision du fix utilise pour la mesure. L'horodatage reste local et sert
    /// uniquement a calculer `radioEvidence.locationAgeMs`.
    let accuracy: Double?
    let observedAt: Date?

    init(latitude: Double, longitude: Double, accuracy: Double? = nil, observedAt: Date? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.observedAt = observedAt
    }

    enum CodingKeys: String, CodingKey { case latitude, longitude, accuracy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        accuracy = try c.decodeIfPresent(Double.self, forKey: .accuracy)
        observedAt = nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(latitude, forKey: .latitude)
        try c.encode(longitude, forKey: .longitude)
        try c.encodeIfPresent(accuracy, forKey: .accuracy)
    }
}

struct DeviceInfo: Codable, Equatable {
    let type: String
    let model: String
}

struct SpeedtestSubmission: Encodable, Equatable {
    let clientSubmissionId: String
    let downloadSpeed: Double
    let averageSpeed: Double
    let maxSpeed: Double?
    let uploadSpeed: Double?
    let uploadAvg: Double?
    let uploadMax: Double?
    let downloadAvg: Double
    let downloadP90: Double?
    let downloadP95: Double?
    let downloadPeakMbps: Double?
    let downloadMax: Double?
    let uploadP90: Double?
    let uploadP95: Double?
    let uploadPeakMbps: Double?
    let ping: Double?
    let pingAvg: Double?
    let pingMedian: Double?
    let pingMin: Double?
    let pingMax: Double?
    let pingProtocol: String?
    let jitter: Double?
    let pingDl: Double?
    let jitterDl: Double?
    let pingUl: Double?
    let jitterUl: Double?
    let testDuration: Double
    let streams: Int
    let connectionType: String
    let networkType: String
    let coordinates: Coordinates?
    let city: String?
    let address: String?
    let mobileOperator: String?
    let mcc: Int?
    let mnc: Int?
    let observedPlmn: String?
    let simPlmn: String?
    let isRoaming: Bool?
    let networkIdentitySource: String?
    let radioEvidence: SpeedtestRadioEvidence?
    let marketCode: String?
    let operatorKey: String?
    let carrierName: String?
    let mvnoKey: String?
    let mvnoName: String?
    let device: DeviceInfo
    let deviceType: String
    let deviceModel: String
    let isVisibleOnMap: Bool
    let shareExactLocation: Bool
    let guestDeleteToken: String?
    /// Id LOCAL de la session Drive Test en cours (UUID) quand ce speedtest est lancé
    /// pendant un drive. Le backend rattache le speedtest à la session de couverture via
    /// cet id (résolu par `CoverageSession.sourceSessionId`, ou backfill à l'import).
    /// `nil` pour un speedtest manuel hors drive.
    let sessionId: String?
    let runOrigin: String?
    let automationId: String?
    let server: String?
    let downloadServerName: String?
    let downloadServerId: String?
    let downloadServerCode: String?
    let downloadServerHost: String?
    let downloadServerPort: Int?
    /// Moteur ayant RÉELLEMENT produit la mesure (`iperf3`, `cloudflare`,
    /// `librespeed`), raison du repli le cas échéant, et cible demandée AVANT
    /// bascule. `downloadServerId` porte le serveur OBTENU : c'est l'écart entre
    /// les deux qui rend une bascule lisible a posteriori.
    let engine: String?
    let engineFallbackReason: String?
    let requestedServerId: String?

    var measurementTrace: SpeedtestMeasurementTrace? = nil
    var methodologyVersion: Int = 5
    /// Heure de FIN de la mesure, horloge du téléphone (MEASURED-AT-1 r1, figé le
    /// 09/11) : ISO UTC « Z » à 3 décimales. `timestamp` reste l'heure d'arrivée
    /// posée par le serveur ; hors bornes, le serveur garde le test et ignore ce champ.
    var measuredAt: String? = nil
    var pingServerHost: String? = nil
    var pingServerPort: Int? = nil
    var uploadServerHost: String? = nil
    var uploadServerPort: Int? = nil
    /// IOS-037 : nom du Wi-Fi, que le serveur ne rend qu'au propriétaire du test (vérifié le 24/11,
    /// choix d'Alexandre : envoyé à cette condition) ; jamais en cellulaire.
    var wifiSsid: String? = nil
    var uploadServerName: String? = nil
    var bufferbloatGrade: String? = nil
    var bufferbloatDeltaMs: Double? = nil
    var pingMeasuredOnTestServer: Bool? = nil
    var packetLossPct: Double? = nil
    var pingSampleCount: Int? = nil
    /// Génération radio changée pendant le téléchargement ou l'envoi (IOS-063). Absent hors cellulaire.
    var radioTechChangedDuringTest: Bool? = nil

    /// Version de la méthodologie de mesure, commune aux deux plateformes.
    ///
    /// iOS ne l'envoyait pas du tout : filtrer les agrégats dessus aurait donc
    /// exclu 100 % du corpus iOS, ce qui explique que le champ n'ait jamais été
    /// exploité côté serveur. À partir de 4, le même numéro garantit la MÊME
    /// méthodologie ici et sur Android (même définition de la gigue de part et d'autre) —
    /// c'est ce qui rend un agrégat tous téléphones confondus légitime.
    /// Contrat lu par `apps/web/lib/speedtest-comparability.ts`.
    ///
    /// **5** — le débit crête passe du « max des fenêtres d'1 s » à la moyenne de
    /// la meilleure fenêtre glissante couvrant 30 % de la durée, définition de
    /// nPerf. `downloadMax`/`uploadMax` BAISSENT donc à partir de cette version,
    /// d'autant plus que le lien est instable (~+14 % d'écart en cellulaire,
    /// jusqu'à +88 % sur une rafale courte, mesuré en simulation). Sans ce
    /// numéro, la rupture dans la série historique serait inexplicable et se
    /// lirait comme une dégradation du réseau. Moyenne, p90 et p95 sont
    /// INCHANGÉES : seul le max est concerné.
    ///
    /// **7** — la gigue (au repos et sous charge) devient la moyenne des écarts
    /// absolus entre pings successifs (RFC 3550), au lieu de l'écart-type : voir
    /// `SpeedMetricCalculator.jitter`. Les lectures testent `>= 6`, jamais `== 6`.
    static let currentMethodologyVersion = SpeedtestMethodology.current

    enum CodingKeys: String, CodingKey {
        case measurementTrace, pingServerHost, pingServerPort, uploadServerHost, uploadServerPort
        case clientSubmissionId, downloadSpeed, averageSpeed, maxSpeed, uploadSpeed, uploadAvg, uploadMax, downloadAvg, downloadP90, downloadP95, downloadPeakMbps, downloadMax, uploadP90, uploadP95, uploadPeakMbps, ping, pingAvg, pingMedian, pingMin, pingMax, pingProtocol, jitter, testDuration, streams, connectionType, networkType, coordinates, city, address, mobileOperator, mcc, mnc, observedPlmn, simPlmn, isRoaming, networkIdentitySource, radioEvidence, marketCode, operatorKey, carrierName, mvnoKey, mvnoName, device, deviceType, deviceModel, isVisibleOnMap, shareExactLocation, guestDeleteToken, sessionId, runOrigin, automationId, server, downloadServerName, downloadServerId, downloadServerCode, downloadServerHost, downloadServerPort, methodologyVersion, measuredAt, engine, engineFallbackReason, requestedServerId
        case rsrp, rsrq, snr, cellId, pci, tac, enb, gnb, earfcn, nrarfcn, timingAdvance, timingAdvanceSourceTechnology, timingAdvanceSourceCellId, radioSnapshots
        case pingDl, jitterDl, pingUl, jitterUl
        case wifi, uploadServerName, bufferbloatGrade, bufferbloatDeltaMs, pingMeasuredOnTestServer, packetLossPct, pingSampleCount
        case radioTechChangedDuringTest
    }

    private enum WifiKeys: String, CodingKey { case ssid }

    /// Réduit la précision des coordonnées avant tout envoi au backend, pour
    /// respecter la minimisation (RGPD art. 5.1.c). Même grille que la couverture
    /// (`CoveragePointUpload.minimizedCoordinates`) : les deux DOIVENT rester
    /// alignées, sinon un speedtest et le point de couverture pris au même endroit
    /// atterrissent sur deux positions différentes de la carte.
    static func minimizedCoordinates(_ coordinate: Coordinates?) -> Coordinates? {
        guard let coordinate else { return nil }
        return Coordinates(
            latitude: CoordinateGrid.snap(coordinate.latitude),
            longitude: CoordinateGrid.snap(coordinate.longitude),
            accuracy: coordinate.accuracy,
            observedAt: coordinate.observedAt
        )
    }

    static func iosPayload(
        from result: SpeedtestRunResult,
        streams: Int,
        deviceModel: String,
        mobileOperator: String? = nil,
        isVisibleOnMap: Bool = true,
        shareExactLocation: Bool = true,
        guestDeleteToken: String? = nil,
        sessionId: String? = nil
    ) -> SpeedtestSubmission {
        // La preuve imbriquee v2 prime si elle porte un PLMN exact. Les champs
        // plats restent alignes dessus pour qu'une meme mesure ne puisse jamais
        // etre resolue sur deux reseaux differents selon le lecteur backend.
        let servingPlmn = RadioLogPlmn.split(result.radioEvidence?.observedPlmn)
            ?? RadioLogPlmn.split(result.observedPlmn)
        var normalizedRadioEvidence = result.radioEvidence
        normalizedRadioEvidence?.observedPlmn = servingPlmn.map { $0.mcc + $0.mnc }
        var payload = SpeedtestSubmission(
            clientSubmissionId: result.id.uuidString,
            downloadSpeed: result.downloadAverageMbps,
            averageSpeed: result.downloadAverageMbps,
            // `maxSpeed` (champ legacy backend) reçoit délibérément le P90, pas le
            // pic réel : c'est un « max robuste » qui écrête les rafales aberrantes
            // pour l'affichage. Le vrai maximum instantané est transmis à part dans
            // `downloadMax`/`downloadPeakMbps` (TEL-14).
            maxSpeed: (result.methodologyVersion ?? 0) >= 6 ? result.downloadP90Mbps : (result.downloadP90Mbps ?? result.downloadAverageMbps),
            uploadSpeed: result.uploadAverageMbps,
            uploadAvg: result.uploadAverageMbps,
            uploadMax: result.uploadMaxMbps,
            downloadAvg: result.downloadAverageMbps,
            downloadP90: result.downloadP90Mbps,
            downloadP95: result.downloadP95Mbps,
            downloadPeakMbps: result.downloadMaxMbps,
            downloadMax: result.downloadMaxMbps,
            uploadP90: result.uploadP90Mbps,
            uploadP95: result.uploadP95Mbps,
            uploadPeakMbps: result.uploadMaxMbps,
            ping: result.primaryPingMs,
            pingAvg: result.pingMs,
            pingMedian: result.pingMedianMs,
            pingMin: result.pingMinMs,
            pingMax: result.pingMaxMs,
            pingProtocol: result.pingProtocol,
            jitter: result.jitterMs,
            pingDl: result.pingDlMs,
            jitterDl: result.jitterDlMs,
            pingUl: result.pingUlMs,
            jitterUl: result.jitterUlMs,
            // La colonne serveur est entière et tronque (24,6 s → 24) ; la fiche locale arrondit (25) :
            // envoyée arrondie, la durée est la même des deux côtés (séance iPhone du 24/11).
            testDuration: result.durationSeconds.rounded(),
            // Les connexions réellement ouvertes ; le réglage seulement pour un ancien résultat.
            streams: result.streamCount ?? (streams > 0 ? streams : 16),
            connectionType: result.speedtestConnectionType,
            networkType: result.connectionType.rawValue,
            coordinates: shareExactLocation ? result.coordinate : minimizedCoordinates(result.coordinate),
            city: result.city,
            address: result.address,
            mobileOperator: result.carrierName ?? mobileOperator ?? result.networkOperatorName,
            mcc: servingPlmn.flatMap { Int($0.mcc) },
            mnc: servingPlmn.flatMap { Int($0.mnc) },
            observedPlmn: servingPlmn.map { $0.mcc + $0.mnc },
            simPlmn: RadioLogPlmn.split(result.simPlmn).map { $0.mcc + $0.mnc },
            isRoaming: result.isRoaming,
            networkIdentitySource: result.networkIdentitySource,
            radioEvidence: normalizedRadioEvidence,
            marketCode: result.marketCode,
            operatorKey: result.operatorKey,
            carrierName: result.carrierName,
            mvnoKey: result.mvnoKey,
            mvnoName: result.mvnoName,
            device: DeviceInfo(type: "iPhone", model: deviceModel),
            deviceType: "iPhone",
            deviceModel: deviceModel,
            isVisibleOnMap: isVisibleOnMap,
            shareExactLocation: shareExactLocation,
            guestDeleteToken: guestDeleteToken,
            sessionId: sessionId,
            runOrigin: result.runOrigin,
            automationId: result.automationId,
            server: result.serverName,
            downloadServerName: result.downloadServerName ?? result.serverName,
            downloadServerId: result.downloadServerId,
            downloadServerCode: result.downloadServerCode,
            downloadServerHost: result.downloadServerHost,
            downloadServerPort: result.downloadServerPort,
            engine: result.engine,
            engineFallbackReason: result.engineFallbackReason,
            requestedServerId: result.requestedServerId
        )
        payload.pingServerHost = result.pingServerHost
        payload.pingServerPort = result.pingServerPort
        payload.uploadServerHost = result.uploadServerHost
        payload.uploadServerPort = result.uploadServerPort
        payload.measurementTrace = result.measurementTrace
        payload.methodologyVersion = result.methodologyVersion ?? 5
        payload.measuredAt = Self.measuredAtString(result.measurementEndedAt)
        if result.connectionType == .wifi,
           let ssid = result.wifiSSID?.trimmingCharacters(in: .whitespacesAndNewlines), !ssid.isEmpty {
            payload.wifiSsid = String(ssid.prefix(100))
        }
        payload.uploadServerName = result.uploadServerName ?? SpeedtestLoadedLatencyGrade.sameServerName(result)
        if let grade = SpeedtestLoadedLatencyGrade.of(result) {
            payload.bufferbloatGrade = grade.letter
            payload.bufferbloatDeltaMs = Double(grade.deltaMs)
        }
        payload.pingMeasuredOnTestServer = SpeedtestLoadedLatencyGrade.measuredOnTestServer(result)
        payload.packetLossPct = result.packetLossPct
        payload.pingSampleCount = result.pingSampleCount
        // IOS-063 : changement 4G ↔ 5G vu pendant la mesure ; rien hors cellulaire.
        payload.radioTechChangedDuringTest = result.connectionType == .cellular ? result.networkChangedDuringTest : nil
        return payload
    }

    /// `2026-11-09T12:34:56.789Z` : UTC, millisecondes tronquées. Jamais de
    /// décalage (`+01:00`), que le contrat traite comme illisible.
    static func measuredAtString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clientSubmissionId, forKey: .clientSubmissionId)
        try c.encode(downloadSpeed, forKey: .downloadSpeed)
        try c.encode(averageSpeed, forKey: .averageSpeed)
        try c.encode(maxSpeed, forKey: .maxSpeed)
        try c.encodeIfPresent(uploadSpeed, forKey: .uploadSpeed)
        try c.encodeIfPresent(uploadAvg, forKey: .uploadAvg)
        try c.encodeIfPresent(uploadMax, forKey: .uploadMax)
        try c.encode(downloadAvg, forKey: .downloadAvg)
        try c.encodeIfPresent(downloadP90, forKey: .downloadP90)
        try c.encodeIfPresent(downloadP95, forKey: .downloadP95)
        try c.encodeIfPresent(downloadPeakMbps, forKey: .downloadPeakMbps)
        try c.encodeIfPresent(downloadMax, forKey: .downloadMax)
        try c.encodeIfPresent(uploadP90, forKey: .uploadP90)
        try c.encodeIfPresent(uploadP95, forKey: .uploadP95)
        try c.encodeIfPresent(uploadPeakMbps, forKey: .uploadPeakMbps)
        try c.encodeIfPresent(ping, forKey: .ping)
        try c.encodeIfPresent(pingAvg, forKey: .pingAvg)
        try c.encodeIfPresent(pingMedian, forKey: .pingMedian)
        try c.encodeIfPresent(pingMin, forKey: .pingMin)
        try c.encodeIfPresent(pingMax, forKey: .pingMax)
        try c.encodeIfPresent(pingProtocol, forKey: .pingProtocol)
        try c.encodeIfPresent(jitter, forKey: .jitter)
        try c.encodeIfPresent(pingDl, forKey: .pingDl)
        try c.encodeIfPresent(jitterDl, forKey: .jitterDl)
        try c.encodeIfPresent(pingUl, forKey: .pingUl)
        try c.encodeIfPresent(jitterUl, forKey: .jitterUl)
        try c.encode(testDuration, forKey: .testDuration)
        try c.encode(streams, forKey: .streams)
        try c.encode(connectionType, forKey: .connectionType)
        try c.encode(networkType, forKey: .networkType)
        try c.encodeIfPresent(coordinates, forKey: .coordinates)
        try c.encodeIfPresent(city, forKey: .city)
        try c.encodeIfPresent(address, forKey: .address)
        try c.encodeIfPresent(mobileOperator, forKey: .mobileOperator)
        try c.encodeIfPresent(mcc, forKey: .mcc)
        try c.encodeIfPresent(mnc, forKey: .mnc)
        try c.encodeIfPresent(observedPlmn, forKey: .observedPlmn)
        try c.encodeIfPresent(simPlmn, forKey: .simPlmn)
        try c.encodeIfPresent(isRoaming, forKey: .isRoaming)
        try c.encodeIfPresent(networkIdentitySource, forKey: .networkIdentitySource)
        try c.encodeIfPresent(radioEvidence, forKey: .radioEvidence)
        try c.encodeIfPresent(marketCode, forKey: .marketCode)
        try c.encodeIfPresent(operatorKey, forKey: .operatorKey)
        try c.encodeIfPresent(carrierName, forKey: .carrierName)
        try c.encodeIfPresent(mvnoKey, forKey: .mvnoKey)
        try c.encodeIfPresent(mvnoName, forKey: .mvnoName)
        try c.encode(device, forKey: .device)
        try c.encode(deviceType, forKey: .deviceType)
        try c.encode(deviceModel, forKey: .deviceModel)
        try c.encode(isVisibleOnMap, forKey: .isVisibleOnMap)
        try c.encode(shareExactLocation, forKey: .shareExactLocation)
        try c.encodeIfPresent(guestDeleteToken, forKey: .guestDeleteToken)
        try c.encodeIfPresent(sessionId, forKey: .sessionId)
        try c.encodeIfPresent(runOrigin, forKey: .runOrigin)
        try c.encodeIfPresent(automationId, forKey: .automationId)
        try c.encodeIfPresent(server, forKey: .server)
        try c.encodeIfPresent(downloadServerName, forKey: .downloadServerName)
        try c.encodeIfPresent(downloadServerId, forKey: .downloadServerId)
        try c.encodeIfPresent(downloadServerCode, forKey: .downloadServerCode)
        try c.encodeIfPresent(downloadServerHost, forKey: .downloadServerHost)
        try c.encode(methodologyVersion, forKey: .methodologyVersion)
        try c.encodeIfPresent(measuredAt, forKey: .measuredAt)
        try c.encodeIfPresent(measurementTrace, forKey: .measurementTrace)
        try c.encodeIfPresent(pingServerHost, forKey: .pingServerHost)
        try c.encodeIfPresent(pingServerPort, forKey: .pingServerPort)
        try c.encodeIfPresent(uploadServerHost, forKey: .uploadServerHost)
        try c.encodeIfPresent(uploadServerPort, forKey: .uploadServerPort)
        try c.encodeIfPresent(engine, forKey: .engine)
        try c.encodeIfPresent(engineFallbackReason, forKey: .engineFallbackReason)
        try c.encodeIfPresent(requestedServerId, forKey: .requestedServerId)
        try c.encodeIfPresent(downloadServerPort, forKey: .downloadServerPort)
        try c.encodeNil(forKey: .rsrp)
        try c.encodeNil(forKey: .rsrq)
        try c.encodeNil(forKey: .snr)
        try c.encode(radioEvidence?.localCellId, forKey: .cellId)
        try c.encode(radioEvidence?.pci, forKey: .pci)
        try c.encode(radioEvidence?.tac, forKey: .tac)
        try c.encode(radioEvidence?.enb, forKey: .enb)
        try c.encode(radioEvidence?.gnb, forKey: .gnb)
        try c.encode(radioEvidence?.earfcn, forKey: .earfcn)
        try c.encode(radioEvidence?.nrarfcn, forKey: .nrarfcn)
        try c.encode(radioEvidence?.timingAdvance, forKey: .timingAdvance)
        try c.encode(radioEvidence?.timingAdvanceSourceTechnology, forKey: .timingAdvanceSourceTechnology)
        try c.encode(radioEvidence?.timingAdvanceSourceCellId, forKey: .timingAdvanceSourceCellId)
        try c.encodeNil(forKey: .radioSnapshots)
        if let wifiSsid {
            var wifi = c.nestedContainer(keyedBy: WifiKeys.self, forKey: .wifi)
            try wifi.encode(wifiSsid, forKey: .ssid)
        }
        try c.encodeIfPresent(uploadServerName, forKey: .uploadServerName)
        try c.encodeIfPresent(bufferbloatGrade, forKey: .bufferbloatGrade)
        try c.encodeIfPresent(bufferbloatDeltaMs, forKey: .bufferbloatDeltaMs)
        try c.encodeIfPresent(pingMeasuredOnTestServer, forKey: .pingMeasuredOnTestServer)
        try c.encodeIfPresent(packetLossPct, forKey: .packetLossPct)
        try c.encodeIfPresent(pingSampleCount, forKey: .pingSampleCount)
        try c.encodeIfPresent(radioTechChangedDuringTest, forKey: .radioTechChangedDuringTest)
    }
}

/// Hausse de latence en charge et sa note (IOS-037 ; choix d'Alexandre du 24/11 : comme Android,
/// à grandeur égale). Moyenne en charge du pire sens contre moyenne au repos (iOS ne mesure pas de
/// médiane en charge), barème du serveur et d'Android : A ≤ 5, B ≤ 30, C ≤ 60, D ≤ 200 ms, F au-delà.
/// Seulement si la latence a visé le serveur du test : entre deux machines, l'écart ne dit rien de
/// la charge. La même lettre sert l'envoi, la fiche, l'écran de résultat et l'image de partage.
enum SpeedtestLoadedLatencyGrade {
    static func of(_ result: SpeedtestRunResult) -> (deltaMs: Int, letter: String)? {
        guard measuredOnTestServer(result) == true,
              let idle = result.pingMs, idle.isFinite, idle > 0 else { return nil }
        let loaded = [result.pingDlMs, result.pingUlMs].compactMap { $0 }.filter { $0.isFinite && $0 > 0 }
        guard let worst = loaded.max() else { return nil }
        let delta = Int(max(0, worst - idle).rounded())
        return (delta, letter(deltaMs: delta))
    }

    static func letter(deltaMs: Int) -> String {
        switch deltaMs {
        case ...5: "A"
        case ...30: "B"
        case ...60: "C"
        case ...200: "D"
        default: "F"
        }
    }

    /// La latence a-t-elle visé le serveur de réception ? `nil` sans hôte de latence connu.
    static func measuredOnTestServer(_ result: SpeedtestRunResult) -> Bool? {
        guard let ping = result.pingServerHost?.trimmingCharacters(in: .whitespacesAndNewlines), !ping.isEmpty else { return nil }
        guard let download = result.downloadServerHost?.trimmingCharacters(in: .whitespacesAndNewlines), !download.isEmpty else {
            return true
        }
        return download.caseInsensitiveCompare(ping) == .orderedSame
    }

    /// Nom du serveur d'envoi quand l'envoi part vers le serveur de réception (même hôte).
    static func sameServerName(_ result: SpeedtestRunResult) -> String? {
        guard let upload = result.uploadServerHost?.trimmingCharacters(in: .whitespacesAndNewlines), !upload.isEmpty,
              let download = result.downloadServerHost?.trimmingCharacters(in: .whitespacesAndNewlines),
              upload.caseInsensitiveCompare(download) == .orderedSame,
              let name = (result.downloadServerName ?? result.serverName)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }
}

struct SpeedtestSaveResponse: Codable {
    let success: Bool
    let id: String?
    let data: JSONValue?
    let requestId: String?
    /// Renvoyé uniquement à la création anonyme. Le serveur n'en conserve que le hash.
    let deleteToken: String?
    let physicalSiteAssociation: SpeedtestPhysicalSiteAssociation?

    /// Le backend historique renvoie `data.id` lors de la création et `id` lors
    /// d'un rejeu idempotent. Accepter les deux évite de perdre le reçu invité
    /// précisément lorsque le premier POST a réussi.
    var resolvedID: String? {
        if let id, !id.isEmpty { return id }
        guard case .object(let object) = data,
              case .string(let nestedID) = object["id"],
              !nestedID.isEmpty else { return nil }
        return nestedID
    }

    private var responseObject: [String: JSONValue]? {
        guard case .object(let object) = data else { return nil }
        return object
    }

    private func responseString(_ key: String) -> String? {
        guard case .string(let value) = responseObject?[key], !value.isEmpty else { return nil }
        return value
    }

    var resolvedOperatorKey: String? { responseString("operatorKey") }
    var resolvedMvnoKey: String? { responseString("mvnoKey") }
    var resolvedMvnoName: String? { responseString("mvnoName") }

    /// Le serveur a rangé ce test dans le pays visité, sans réseau connu.
    var roamsWithoutNetwork: Bool {
        guard case .object(let display)? = responseObject?["operatorDisplay"] else { return false }
        func text(_ key: String) -> String? {
            guard case .string(let value)? = display[key] else { return nil }
            return value
        }
        return SpeedtestServedOperatorDisplay(brand: text("brand"), network: text("network"), networkKey: text("networkKey"),
                                              brandSource: text("brandSource")).roamsWithoutNetwork
    }
}

/// MVNO-1 r3 : l'opérateur d'un speedtest servi en PARTIES par l'API (jamais une phrase).
/// `networkKey` nul veut dire que le serveur n'a reconnu aucun réseau : `network` porte
/// alors le nom brut reçu à l'envoi (un nom d'AS comme « Cloudflare, Inc. »), qui n'est
/// pas un opérateur.
struct SpeedtestServedOperatorDisplay: Codable, Equatable {
    let brand: String?
    let network: String?
    let networkKey: String?
    var brandSource: String? = nil

    /// iPhone à l'étranger : la SIM seule est connue (PR backend #2292). Avec un réseau, c'est
    /// l'itinérance d'Android, qui nomme les deux.
    var roamsWithoutNetwork: Bool {
        brandSource == "sim-roaming" && brand?.isEmpty == false && network?.isEmpty != false
    }

    static func roamingLabel(_ brand: String) -> String { String(localized: "\(brand) · itinérance") }
}

struct SpeedtestDetail: Decodable, Identifiable, Equatable {
    let id: String
    let timestamp: Date?
    /// Heure de mesure (MEASURED-AT-1) : `null` pour les tests d'avant le 09/11.
    /// À afficher en `measuredAt ?? timestamp`.
    var measuredAt: Date? = nil
    let createdAt: Date?
    let downloadSpeed: Double?
    let maxSpeed: Double?
    let averageSpeed: Double?
    let downloadAvg: Double?
    let downloadP90: Double?
    let downloadP95: Double?
    let downloadMax: Double?
    let downloadPeakMbps: Double?
    let testDuration: Double?
    let streams: Int?
    let uploadSpeed: Double?
    let uploadAvg: Double?
    let uploadMax: Double?
    let uploadP90: Double?
    let uploadP95: Double?
    let uploadPeakMbps: Double?
    let ping: Double?
    let pingAvg: Double?
    let pingMedian: Double?
    let pingMin: Double?
    let pingMax: Double?
    let pingProtocol: String?
    let jitter: Double?
    let pingDl: Double?
    let jitterDl: Double?
    let pingUl: Double?
    let jitterUl: Double?
    let server: String?
    let downloadServerId: String?
    let downloadServerName: String?
    let connectionType: String?
    /// Classement serveur de `connectionType` (contrat CONN-KIND v1, liste fermée).
    let connectionKind: String?
    let networkType: String?
    let mobileOperator: String?
    /// MVNO-1 r3, absent d'un serveur antérieur.
    let operatorDisplay: SpeedtestServedOperatorDisplay?
    let mcc: Int?
    let mnc: Int?
    /// Marché du test, servi par le détail : il choisit les mots du réseau (« LTE » au Canada).
    let marketCode: String?
    let latitude: Double?
    let longitude: Double?
    let address: String?
    let locationBlurred: Bool?
    let deviceType: String?
    let deviceModel: String?
    let isPublic: Bool?
    let isVisibleOnMap: Bool?
    let shareExactLocation: Bool?
    let isOwner: Bool?
    let rsrp: Double?
    let rsrq: Double?
    let snr: Double?
    let timingAdvance: Double?
    let measurementTrace: SpeedtestMeasurementTrace?
    let methodologyVersion: Int?
    let pingServerHost: String?
    let pingServerPort: Int?
    let uploadServerHost: String?
    let uploadServerPort: Int?
    let uploadMeasurementSource: String?
    /// Commune du point de mesure, moteur et serveur de réception : servis par le
    /// détail, jusqu'ici non lus (revue du détail, choix d'Alexandre du 22/11).
    let city: String?
    let engine: String?
    let engineFallbackReason: String?
    let requestedServerId: String?
    let downloadServerHost: String?
    let downloadServerPort: Int?
    /// Porteuses de la cellule servante (QA-045), la principale d'abord. Absent
    /// d'un serveur antérieur ; `[]` en Wi-Fi ou sans relevé. Un test iOS n'en a
    /// jamais : iOS ne lit pas les bandes radio.
    let carriers: [SpeedtestServingCarrier]?
    /// IOS-037 : servis par la fiche (le nom du Wi-Fi au seul propriétaire).
    let uploadServerName: String?
    let wifiSsid: String?
    let transportChangedDuringTest: Bool?
    let radioTechChangedDuringTest: Bool?
    let bufferbloatGrade: String?
    let bufferbloatDeltaMs: Double?
    let packetLossPct: Double?
    let pingSampleCount: Int?

    enum CodingKeys: String, CodingKey {
        case uploadServerName, wifiSsid, transportChangedDuringTest, radioTechChangedDuringTest
        case bufferbloatGrade, bufferbloatDeltaMs, packetLossPct, pingSampleCount
        case city, engine, engineFallbackReason, requestedServerId, downloadServerHost, downloadServerPort, carriers
        case measurementTrace, methodologyVersion, pingServerHost, pingServerPort, uploadServerHost, uploadServerPort, uploadMeasurementSource
        case id, timestamp, measuredAt, createdAt, downloadSpeed, maxSpeed, averageSpeed, downloadAvg, downloadP90, downloadP95, downloadMax, downloadPeakMbps, testDuration, streams, uploadSpeed, uploadAvg, uploadMax, uploadP90, uploadP95, uploadPeakMbps, ping, pingAvg, pingMedian, pingMin, pingMax, pingProtocol, jitter, server, downloadServerId, downloadServerName, connectionType, connectionKind, networkType, mobileOperator, operatorDisplay, mcc, mnc, latitude, longitude, address, locationBlurred, deviceType, deviceModel, isPublic, isVisibleOnMap, shareExactLocation, isOwner, rsrp, rsrq, snr, timingAdvance
        case pingDl, jitterDl, pingUl, jitterUl, marketCode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engineFallbackReason = try? c.decodeIfPresent(String.self, forKey: .engineFallbackReason)
        requestedServerId = try? c.decodeIfPresent(String.self, forKey: .requestedServerId)
        pingServerHost = try c.decodeIfPresent(String.self, forKey: .pingServerHost)
        pingServerPort = try c.decodeIfPresent(Int.self, forKey: .pingServerPort)
        uploadServerHost = try c.decodeIfPresent(String.self, forKey: .uploadServerHost)
        uploadServerPort = try c.decodeIfPresent(Int.self, forKey: .uploadServerPort)
        uploadMeasurementSource = try c.decodeIfPresent(String.self, forKey: .uploadMeasurementSource)
        measurementTrace = try c.decodeIfPresent(SpeedtestMeasurementTrace.self, forKey: .measurementTrace)
        methodologyVersion = try c.decodeIfPresent(Int.self, forKey: .methodologyVersion)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        timestamp = try? c.decodeIfPresent(Date.self, forKey: .timestamp)
        measuredAt = try? c.decodeIfPresent(Date.self, forKey: .measuredAt)
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        downloadSpeed = try? c.decodeIfPresent(Double.self, forKey: .downloadSpeed)
        maxSpeed = try? c.decodeIfPresent(Double.self, forKey: .maxSpeed)
        averageSpeed = try? c.decodeIfPresent(Double.self, forKey: .averageSpeed)
        downloadAvg = try? c.decodeIfPresent(Double.self, forKey: .downloadAvg)
        downloadP90 = try? c.decodeIfPresent(Double.self, forKey: .downloadP90)
        downloadP95 = try? c.decodeIfPresent(Double.self, forKey: .downloadP95)
        downloadMax = try? c.decodeIfPresent(Double.self, forKey: .downloadMax)
        downloadPeakMbps = try? c.decodeIfPresent(Double.self, forKey: .downloadPeakMbps)
        testDuration = try? c.decodeIfPresent(Double.self, forKey: .testDuration)
        streams = try? c.decodeIfPresent(Int.self, forKey: .streams)
        uploadSpeed = try? c.decodeIfPresent(Double.self, forKey: .uploadSpeed)
        uploadAvg = try? c.decodeIfPresent(Double.self, forKey: .uploadAvg)
        uploadMax = try? c.decodeIfPresent(Double.self, forKey: .uploadMax)
        uploadP90 = try? c.decodeIfPresent(Double.self, forKey: .uploadP90)
        uploadP95 = try? c.decodeIfPresent(Double.self, forKey: .uploadP95)
        uploadPeakMbps = try? c.decodeIfPresent(Double.self, forKey: .uploadPeakMbps)
        ping = try? c.decodeIfPresent(Double.self, forKey: .ping)
        pingAvg = try? c.decodeIfPresent(Double.self, forKey: .pingAvg)
        pingMedian = try? c.decodeIfPresent(Double.self, forKey: .pingMedian)
        pingMin = try? c.decodeIfPresent(Double.self, forKey: .pingMin)
        pingMax = try? c.decodeIfPresent(Double.self, forKey: .pingMax)
        pingProtocol = c.decodeFlexibleString(forKey: .pingProtocol)
        jitter = try? c.decodeIfPresent(Double.self, forKey: .jitter)
        pingDl = try? c.decodeIfPresent(Double.self, forKey: .pingDl)
        jitterDl = try? c.decodeIfPresent(Double.self, forKey: .jitterDl)
        pingUl = try? c.decodeIfPresent(Double.self, forKey: .pingUl)
        jitterUl = try? c.decodeIfPresent(Double.self, forKey: .jitterUl)
        server = c.decodeFlexibleString(forKey: .server)
        downloadServerId = c.decodeFlexibleString(forKey: .downloadServerId)
        downloadServerName = c.decodeFlexibleString(forKey: .downloadServerName)
        connectionType = c.decodeFlexibleString(forKey: .connectionType)
        connectionKind = c.decodeFlexibleString(forKey: .connectionKind)
        networkType = c.decodeFlexibleString(forKey: .networkType)
        mobileOperator = c.decodeFlexibleString(forKey: .mobileOperator)
        // Tolérant : une forme inattendue ne fait pas échouer tout le détail.
        operatorDisplay = (try? c.decodeIfPresent(SpeedtestServedOperatorDisplay.self, forKey: .operatorDisplay)) ?? nil
        mcc = try? c.decodeIfPresent(Int.self, forKey: .mcc)
        mnc = try? c.decodeIfPresent(Int.self, forKey: .mnc)
        marketCode = c.decodeFlexibleString(forKey: .marketCode)
        latitude = try? c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try? c.decodeIfPresent(Double.self, forKey: .longitude)
        address = c.decodeFlexibleString(forKey: .address)
        locationBlurred = try? c.decodeIfPresent(Bool.self, forKey: .locationBlurred)
        deviceType = c.decodeFlexibleString(forKey: .deviceType)
        deviceModel = c.decodeFlexibleString(forKey: .deviceModel)
        isPublic = try? c.decodeIfPresent(Bool.self, forKey: .isPublic)
        isVisibleOnMap = try? c.decodeIfPresent(Bool.self, forKey: .isVisibleOnMap)
        shareExactLocation = try? c.decodeIfPresent(Bool.self, forKey: .shareExactLocation)
        isOwner = try? c.decodeIfPresent(Bool.self, forKey: .isOwner)
        rsrp = try? c.decodeIfPresent(Double.self, forKey: .rsrp)
        rsrq = try? c.decodeIfPresent(Double.self, forKey: .rsrq)
        snr = try? c.decodeIfPresent(Double.self, forKey: .snr)
        timingAdvance = try? c.decodeIfPresent(Double.self, forKey: .timingAdvance)
        city = c.decodeFlexibleString(forKey: .city)
        engine = c.decodeFlexibleString(forKey: .engine)
        downloadServerHost = c.decodeFlexibleString(forKey: .downloadServerHost)
        downloadServerPort = try? c.decodeIfPresent(Int.self, forKey: .downloadServerPort)
        // Tolérant : une forme inattendue ne fait pas échouer tout le détail.
        carriers = (try? c.decodeIfPresent([SpeedtestServingCarrier].self, forKey: .carriers)) ?? nil
        uploadServerName = c.decodeFlexibleString(forKey: .uploadServerName)
        wifiSsid = c.decodeFlexibleString(forKey: .wifiSsid)
        transportChangedDuringTest = try? c.decodeIfPresent(Bool.self, forKey: .transportChangedDuringTest)
        radioTechChangedDuringTest = try? c.decodeIfPresent(Bool.self, forKey: .radioTechChangedDuringTest)
        bufferbloatGrade = c.decodeFlexibleString(forKey: .bufferbloatGrade)
            .flatMap { ["A", "B", "C", "D", "F"].contains($0) ? $0 : nil }
        bufferbloatDeltaMs = try? c.decodeIfPresent(Double.self, forKey: .bufferbloatDeltaMs)
        packetLossPct = (try? c.decodeIfPresent(Double.self, forKey: .packetLossPct))
            .flatMap { $0 }.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        pingSampleCount = try? c.decodeIfPresent(Int.self, forKey: .pingSampleCount)
    }
}

/// Une porteuse de la cellule servante (contrat QA-045, liste et détail) :
/// `tech` LTE ou NR, `band` de 1 à 1024, `role` primary ou secondary.
struct SpeedtestServingCarrier: Decodable, Equatable, Sendable {
    let tech: String
    let band: Int
    let role: String
}

enum SpeedtestPhase: Equatable {
    case idle
    case ping
    case download
    case upload
    case saving
    case finished
    case failed(String)
}

/// Latence au repos d'un moteur dont les sondes peuvent toutes échouer : sans
/// réponse, chaque valeur est absente plutôt qu'à 0 ms.
struct IdleLatencySummary: Equatable {
    let averageMs: Double?
    let medianMs: Double?
    let minMs: Double?
    let maxMs: Double?
    let jitterMs: Double?

    /// Comme Android (`LatencyMetricsCalculator.calculate`) : dès 6 valeurs, la moyenne et la
    /// médiane écartent 5 % (au moins une) de chaque côté ; minimum, maximum et gigue restent
    /// ceux de la série brute. Le ping principal est le minimum, donc inchangé.
    static let trimMinimumSamples = 6
    static let trimRatio = 0.05
    /// Nombre minimal de réponses pour publier une latence HTTPS, celui d'Android
    /// (`PingReachabilityProbe.MIN_VALID_SAMPLES`).
    static let minimumValidSamples = 3

    init(_ values: [Double]) {
        let kept = Self.trimmed(values)
        averageMs = kept.isEmpty ? nil : SpeedMetricCalculator.average(kept)
        medianMs = SpeedMetricCalculator.median(kept)
        minMs = values.min()
        maxMs = values.max()
        jitterMs = SpeedMetricCalculator.jitter(values)
    }

    static func trimmed(_ values: [Double]) -> [Double] {
        guard values.count >= trimMinimumSamples else { return values }
        let sorted = values.sorted()
        let count = max(1, Int(Double(sorted.count) * trimRatio))
        return Array(sorted[count..<(sorted.count - count)])
    }
}

struct SpeedMetricCalculator {
    static func mbps(bytes: Int, seconds: TimeInterval) -> Double {
        guard seconds > 0 else { return 0 }
        return (Double(bytes) * 8.0 / 1_000_000.0) / seconds
    }

    static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    /// Gigue = moyenne des écarts absolus entre pings SUCCESSIFS (IPDV, famille
    /// RFC 3550, comme Cloudflare), arrondie à 0,1 ms ; nil sous 2 valeurs. Règle
    /// commune web, iOS et Android depuis le 20/10, pour la gigue au repos comme
    /// sous charge (`jitterDl`, `jitterUl`).
    ///
    /// Elle remplace l'écart-type : sous charge, la latence MONTE pendant la phase,
    /// et l'écart-type comptait cette montée comme de la gigue. L'IPDV ne retient que
    /// la variation d'un ping au suivant. Les tests antérieurs gardent l'ancienne
    /// valeur : rupture de série acceptée.
    ///
    /// Les échantillons expirés sont absents de la série : deux pings qui encadrent
    /// un trou se comparent directement. Les autres plateformes font de même.
    static func jitter(_ pings: [Double]) -> Double? {
        guard pings.count > 1 else { return nil }
        let deltas = zip(pings.dropFirst(), pings).map { abs($0 - $1) }
        let mean = deltas.reduce(0, +) / Double(deltas.count)
        return (mean * 10).rounded() / 10
    }

    static func percentile(_ values: [Double], percentile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let clamped = min(max(percentile, 0), 1)
        let index = Int((Double(sorted.count - 1) * clamped).rounded())
        return sorted[index]
    }
}

/// Pourquoi l'envoi d'un test n'a pas de valeur (SPD-10). Court, sans vocabulaire de protocole.
enum SpeedtestUploadFailure: String, Sendable {
    /// Aucun octet n'est passé pendant la mesure (règle « envoi figé »).
    case stalled
    /// La connexion ou le serveur a coupé l'envoi.
    case interrupted
    /// Trop peu d'octets confirmés pour en tirer un débit.
    case tooLittleData

    var message: String {
        switch self {
        case .stalled: return String(localized: "Envoi non mesuré : il s’est figé pendant le test.")
        case .interrupted: return String(localized: "Envoi non mesuré : la connexion s’est interrompue.")
        case .tooLittleData: return String(localized: "Envoi non mesuré : trop peu de données ont passé.")
        }
    }
}

/// Sous ce volume reçu, un test n'a rien de fiable seul : un serveur cassé ressemble à un réseau très
/// lent. Un premier résultat sous le seuil déclenche un seul autre essai (SPD-1).
enum SpeedtestSlowFloor {
    static let bytes = 100_000
}

extension SpeedtestRunResult {
    /// Réception mesurée mais sous 100 Ko : le réseau était très lent (SPD-1). `false` sans trace.
    var isVerySlowDownload: Bool {
        guard let bytes = measurementTrace?.phases.first(where: { $0.phase == "download" })?.measuredBytes else { return false }
        return bytes > 0 && bytes <= Int64(SpeedtestSlowFloor.bytes)
    }

    /// « Envoi non mesuré » et sa raison, quand la réception est mesurée et l'envoi absent
    /// par échec (et non parce qu'un autre appareil n'en a pas fait).
    var uploadNotMeasuredMessage: String? {
        guard downloadAverageMbps > 0, (uploadAverageMbps ?? 0) <= 0,
              let reason = uploadFailureReason.flatMap(SpeedtestUploadFailure.init(rawValue:)) else { return nil }
        return reason.message
    }

    /// Fin de la mesure (MEASURED-AT-1 : « heure de fin de mesure du
    /// téléphone ») : `createdAt` est posé au début du test, `durationSeconds`
    /// en est la durée sur l'horloge monotone.
    var measurementEndedAt: Date { createdAt.addingTimeInterval(max(0, durationSeconds)) }
}
