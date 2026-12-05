import XCTest
import CoreLocation
@testable import SignalQuest

/// Coches d'identification des points d'antenne (planche commune du 05/12, #1745) : la
/// valeur servie, le seuil du zoom 12, les couleurs de la planche et ce que lit VoiceOver.
final class AntennaIdentificationTests: XCTestCase {
    func testServedValuesAndUnknownOnes() throws {
        XCTAssertEqual(AntennaIdentification(served: "enb"), .enb)
        XCTAssertEqual(AntennaIdentification(served: " ENB_GNB "), .enbGnb)
        XCTAssertEqual(AntennaIdentification(served: "gnb"), .gnb)
        XCTAssertNil(AntennaIdentification(served: "pci"), "le PCI et le Cell ID ne comptent pas")
        XCTAssertNil(AntennaIdentification(served: nil))

        let tile = try JSONDecoder().decode([AndroidAntennaMarker].self, from: Data("""
        [{"id":"900001","lat":45.76,"lng":4.83,"operator":"ORANGE","hasEnb":true,"hasGnb":true,"identification":"enb_gnb",
          "identifiedEnbs":["900001"],"identifiedGnbs":["900002"]},
         {"id":"900003","lat":45.76,"lng":4.84,"operator":"SFR","hasEnb":true}]
        """.utf8))
        XCTAssertEqual(tile.map(\.identification), [.enbGnb, nil], "sans le champ, aucune coche")

        let rows = try JSONDecoder().decode([AntennaSite].self, from: Data("""
        [{"id":"900004","lat":45.76,"lng":4.85,"operators":["BOUYGUES"],"identification":"gnb"},
         {"id":"900005","lat":45.76,"lng":4.86,"operators":["FREE"]}]
        """.utf8))
        XCTAssertEqual(rows.map(\.identification), [.gnb, nil])
    }

    func testNothingBelowZoomTwelve() {
        XCTAssertNil(AntennaIdentification.shown(.enb, zoom: 11.9))
        XCTAssertEqual(AntennaIdentification.shown(.enb, zoom: 12), .enb, "dès le zoom 12 (décision du 05/12)")
        XCTAssertEqual(AntennaIdentification.shown(.enb, zoom: 13), .enb)
        XCTAssertEqual(AntennaIdentification.shown(.gnb, zoom: 16), .gnb)
        XCTAssertNil(AntennaIdentification.shown(nil, zoom: 16))
    }

    /// Les hex de la planche, pastille · coche · liseré, dans les trois thèmes.
    func testColoursFollowTheCommonSheet() {
        func hex(_ color: UIColor) -> String {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        let expected: [(AntennaIdentification, AntennaIdentification.Theme, [String])] = [
            (.enb, .light, ["1B8A3F", "FFFFFF", "FFFFFF"]), (.enb, .dark, ["7BD89A", "0F1312", "181D1B"]),
            (.enb, .sun, ["116B32", "FFFFFF", "1C201E"]),
            (.enbGnb, .light, ["D29A1E", "1C201E", "FFFFFF"]), (.enbGnb, .dark, ["D9A441", "0F1312", "181D1B"]),
            (.enbGnb, .sun, ["C08A12", "1C201E", "1C201E"]),
            (.gnb, .light, ["6D28D9", "FFFFFF", "FFFFFF"]), (.gnb, .dark, ["9F7AEA", "0F1312", "181D1B"]),
            (.gnb, .sun, ["5B21B6", "FFFFFF", "1C201E"]),
        ]
        for (identification, theme, hexes) in expected {
            let colors = identification.colors(theme)
            XCTAssertEqual([hex(colors.fill), hex(colors.tick), hex(colors.outline)], hexes,
                           "\(identification.rawValue) \(theme.rawValue)")
        }
        XCTAssertEqual(AntennaIdentification.theme(dark: true, fieldMode: true), .sun, "plein soleil l'emporte")
        XCTAssertEqual(AntennaIdentification.theme(dark: true, fieldMode: false), .dark)
        XCTAssertEqual(AntennaIdentification.theme(dark: false, fieldMode: false), .light)
    }

    @MainActor
    func testVoiceOverReadsWhatIsIdentified() {
        var payload = MapAnnotationPayload(
            id: "antenna-1", kind: .antenna, title: "Site 900001", subtitle: "Orange · 5G/4G",
            coordinate: CLLocationCoordinate2D(latitude: 45.76, longitude: 4.83),
            metric: nil, backendId: "900001", details: nil, antennaId: "900001",
            clusterCount: nil, azimuths: [], showsAzimuths: false
        )
        XCTAssertFalse(payload.accessibilityLabel.contains("identifi"))
        payload.identification = .enbGnb
        XCTAssertTrue(payload.accessibilityLabel.hasSuffix(String(localized: "eNB et gNB identifiés")),
                      payload.accessibilityLabel)
    }
}
