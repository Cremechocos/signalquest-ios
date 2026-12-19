import XCTest
@testable import SignalQuest

/// Échelle de repli de l'upload.
///
/// iOS plafonnait à 8 flux montants là où Android en utilise 16 — les débits des deux
/// apps n'étaient donc pas comparables. En montant iOS à 16, le point de vigilance
/// devient le REPLI : certains POP publics (Scaleway, Bouygues) coupent la connexion à
/// 16 flux, et l'ancienne échelle `[16, 4]` les aurait fait tomber directement à 4 —
/// soit une mesure plus basse qu'avant le changement. D'où le palier à 8.
final class SpeedtestUploadStreamLadderTests: XCTestCase {

    private func ladder(_ requested: Int) -> [Int] {
        speedtestUploadStreamLadder(requested: requested, hardMax: 16, fallback: 8, last: 4)
    }

    /// Le cas nominal : trois barreaux, du plus ambitieux au plus prudent.
    func testFullLadderFromTheCap() {
        XCTAssertEqual(ladder(16), [16, 8, 4])
    }

    /// Le barreau intermédiaire est la raison d'être de ce test : sans lui, un POP qui
    /// refuse 16 flux mesurerait à 4 et le passage de 8 à 16 aurait DÉGRADÉ le résultat.
    func testTheIntermediateRungExists() {
        XCTAssertTrue(ladder(16).contains(8), "Le palier à 8 est ce qui rend la montée à 16 sûre")
    }

    /// L'échelle ne doit jamais remonter : chaque essai est une tentative plus prudente
    /// que la précédente.
    func testLadderIsStrictlyDecreasing() {
        for requested in 1...16 {
            let rungs = ladder(requested)
            XCTAssertEqual(rungs, rungs.sorted(by: >), "Échelle non décroissante pour \(requested) : \(rungs)")
            XCTAssertEqual(Set(rungs).count, rungs.count, "Palier répété pour \(requested) : \(rungs)")
        }
    }

    /// Une demande sous le plafond ne doit pas être dépassée — sinon on essaierait plus
    /// de flux que ce que l'utilisateur ou le profil a demandé.
    func testNeverExceedsTheRequestedCount() {
        XCTAssertEqual(ladder(8), [8, 4])
        XCTAssertEqual(ladder(4), [4])
        for requested in 1...16 {
            XCTAssertLessThanOrEqual(ladder(requested).first ?? 0, requested)
        }
    }

    /// Demander 4 flux donnait naïvement `[4, 8, 4]` : au-dessus de la demande, puis le
    /// même palier rejoué. Une seule tentative suffit.
    func testASmallRequestCollapsesToASingleAttempt() {
        XCTAssertEqual(ladder(4), [4])
        XCTAssertEqual(ladder(1), [1])
    }

    /// Le plafond borne toujours, même si l'appelant demande davantage.
    func testCapsAnOversizedRequest() {
        XCTAssertEqual(ladder(64), [16, 8, 4])
    }

    /// Aucune valeur absurde ne doit sortir : une demande nulle ou négative reste une
    /// tentative valide plutôt qu'une échelle vide, qui annulerait la phase d'upload.
    func testDegenerateRequestsStayUsable() {
        XCTAssertEqual(ladder(0), [1])
        XCTAssertEqual(ladder(-3), [1])
        XCTAssertFalse(ladder(0).isEmpty, "Une échelle vide supprimerait la mesure d'upload")
    }

    func testIncompleteReceiptCannotTurnBufferedWritesIntoUploadThroughput() throws {
        let partial: [String: Any] = ["streams": [["bytes": 400_000], ["id": 3]]]
        XCTAssertNil(iperf3ExtractStreamBytes(from: partial))
        XCTAssertNil(iperf3ExtractStreamBytes(from: ["streams": [["bytes": -1]]]))
        XCTAssertNil(iperf3ExtractStreamBytes(from: ["streams": [["bytes": 1.5]]]))
        XCTAssertNil(iperf3ExtractStreamBytes(from: ["end": ["sum_sent": ["bytes": 500_000]]]))
        let data = Data(#"{"streams":[{"bytes":500000,"start_time":0,"end_time":true}]}"#.utf8)
        let boolTime = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNil(iperf3ExtractServerMeasurement(from: boolTime))
        XCTAssertThrowsError(try iperf3UploadReceipt(from: boolTime ?? [:], expectedStreams: 1))
        let duplicate = ["streams": [["id": 1, "bytes": 500_000], ["id": 1, "bytes": 500_000]]]
        XCTAssertThrowsError(try iperf3UploadReceipt(from: duplicate, expectedStreams: 2))
        let rejected: [String: Any] = ["error": "rejected", "streams": [["id": 1, "bytes": 500_000]]]
        XCTAssertThrowsError(try iperf3UploadReceipt(from: rejected, expectedStreams: 1))
    }

    func testUploadRequiresAReceiverCountFromEveryRequestedStream() throws {
        let legacy: [String: Any] = ["streams": [["bytes": 500_000]]]
        XCTAssertThrowsError(try iperf3UploadReceipt(from: legacy, expectedStreams: 2))
        XCTAssertThrowsError(try iperf3UploadReceipt(from: ["streams": [["bytes": 0]]], expectedStreams: 1))
        XCTAssertThrowsError(try iperf3UploadReceipt(from: [:], expectedStreams: 1))
        // Sans horloge du récepteur, le repli garde le compteur ET la durée du client.
        let receipt = try iperf3UploadReceipt(from: legacy, expectedStreams: 1)
        XCTAssertNil(receipt)

        let streams = [["bytes": 500_000, "start_time": 0.0, "end_time": 2.0] as [String: Any],
                       ["bytes": 750_000, "start_time": 0.0, "end_time": 1.5]]
        let server = try iperf3UploadReceipt(from: ["streams": streams], expectedStreams: 2)
        let result = iperf3SelectMeasurement(clientBytes: 1_600_000, clientDuration: 1.5, wallDuration: 3.5,
                                             isDownload: false, server: server)
        XCTAssertTrue(result.serverBytesUsed)
        XCTAssertEqual(result.averageMbps, 5)
        XCTAssertEqual(result.clientDuration, 1.5)
    }

    func testTimedServerReceiptCanConfirmUploadWhenAllWritesCompletedDuringWarmup() throws {
        let receipt: [String: Any] = ["streams": [["id": 1, "bytes": 2_097_152, "start_time": 0.0, "end_time": 5.0]]]
        func exchange(_ json: [String: Any], total: Int, download: Bool = false) throws -> IPerf3Result {
            try iperf3ExchangeResult(clientBytes: 0, totalBytes: total, clientDuration: 5, wallDuration: 7,
                                     isDownload: download, streams: 1, serverResults: json)
        }
        let upload = try exchange(receipt, total: 4_194_304)
        XCTAssertEqual(upload.clientBytes, 0)
        XCTAssertTrue(upload.serverBytesUsed)
        XCTAssertEqual(upload.measuredBytes, 2_097_152)
        XCTAssertEqual(upload.finalServerMeasurement?.durationMs, 5_000)
        XCTAssertThrowsError(try exchange(receipt, total: 0))
        XCTAssertThrowsError(try exchange(receipt, total: 4_194_304, download: true))
        XCTAssertThrowsError(try exchange(["streams": [["bytes": 2_097_152]]], total: 4_194_304))
    }

    func testUploadOpensEveryRequestedStreamOnceInSmallBatches() {
        let batches = iperf3StreamBatches(count: 16, isDownload: false)
        XCTAssertEqual(batches.map(\.count), [4, 4, 4, 4])
        XCTAssertEqual(batches.flatMap { $0 }, Array(0..<16))
        XCTAssertEqual(iperf3StreamBatches(count: 6, isDownload: false), [0..<4, 4..<6])
        // Le repli RTT des connexions descendantes reste séquentiel.
        XCTAssertEqual(iperf3StreamBatches(count: 3, isDownload: true), [0..<1, 1..<2, 2..<3])
    }

    func testSamplerRespectsZeroOmitAndShortFinalTick() {
        XCTAssertNil(iperf3NextTickDelay(now: 5, deadline: 5))
        XCTAssertNil(iperf3NextTickDelay(now: 6, deadline: 5))
        XCTAssertEqual(iperf3NextTickDelay(now: 5, deadline: 7), 0.15)
        XCTAssertEqual(iperf3NextTickDelay(now: 6.875, deadline: 7), 0.125)
    }
}
