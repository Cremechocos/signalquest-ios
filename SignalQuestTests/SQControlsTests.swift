import XCTest
@testable import SignalQuest

/// Lot UI 3 : le curseur Halo (`SQSlider`) calcule lui-même la valeur sous le doigt,
/// là où `Slider` le faisait pour nous. Bornes, pas et arrondis doivent tomber juste.
final class SQControlsTests: XCTestCase {
    func testTheSliderValueFollowsTheRail() {
        XCTAssertEqual(SQSlider.value(at: 0, in: 5...30, step: 1), 5)
        XCTAssertEqual(SQSlider.value(at: 1, in: 5...30, step: 1), 30)
        XCTAssertEqual(SQSlider.value(at: 0.2, in: 5...30, step: 1), 10)
        XCTAssertEqual(SQSlider.value(at: 0.5, in: 0...100, step: 0), 50)
    }

    func testTheSliderValueStaysInBoundsAndOnItsStep() {
        XCTAssertEqual(SQSlider.value(at: -0.4, in: 5...30, step: 1), 5)
        XCTAssertEqual(SQSlider.value(at: 1.7, in: 5...30, step: 1), 30)
        // Redresser : ±15° au demi-degré.
        XCTAssertEqual(SQSlider.value(at: 0.51, in: -15...15, step: 0.5), 0.5, accuracy: 1e-9)
        // Rayon d'une zone privée : par 100 m.
        XCTAssertEqual(SQSlider.value(at: 0.33, in: 200...2_000, step: 100), 800, accuracy: 1e-9)
        // Un dernier pas plus court que les autres ne dépasse pas la borne.
        XCTAssertEqual(SQSlider.value(at: 0.99, in: 0...10, step: 3), 9, accuracy: 1e-9)
    }
}
