import CoreGraphics
import XCTest

/// Logica dell'interfaccia che non dipende da Foto né dalle finestre: conteggi del lotto,
/// ricostruzione della prova locale, lotti completati, geometria del confronto.
final class InterfaceLogicTests: XCTestCase {
    private func job(_ id: String, _ s: JobState, batch: String, bytes: Int64 = 100, new: Int64? = 40,
                     copy: String? = nil, orig: String? = nil, at t: TimeInterval = 0, test: Bool = false) -> Job {
        var j = Job(originalId: id, filename: "\(id).MOV", originalBytes: bytes, isTest: test, batch: batch)
        j.state = s; j.newBytes = new; j.localCopyPath = copy; j.localOriginalPath = orig
        j.updatedAt = Date(timeIntervalSince1970: t); return j
    }

    // MARK: - lotto

    /// Nella prova locale i video verificati sono `checkedLocally`: la barra d'avanzamento deve contarli.
    func testProgressCountsLocalTestCopies() {
        let p = BatchProgress(jobs: [job("a", .checkedLocally, batch: "b"), job("b", .checkedLocally, batch: "b"),
                                     job("c", .skipped, batch: "b", new: nil), job("d", .failed, batch: "b", new: nil),
                                     job("e", .pending, batch: "b", new: nil), job("f", .running, batch: "b", new: nil)])
        XCTAssertEqual(p.total, 6); XCTAssertEqual(p.done, 4); XCTAssertEqual(p.compressed, 2)
        XCTAssertEqual(p.skipped, 1); XCTAssertEqual(p.failed, 1); XCTAssertEqual(p.savedBytes, 120)
        XCTAssertEqual(p.fraction, 4.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(BatchProgress(jobs: []).fraction, 0)
    }

    /// La sezione Prova è l'ultimo lotto di prova i cui file sono ancora nella cartella, saltati e falliti compresi.
    func testLastLocalTestIsTheNewestBatchWithFiles() {
        let all = [job("old", .checkedLocally, batch: "B1", copy: "/x/old-c", orig: "/x/old-o", at: 10, test: true),
                   job("n1", .checkedLocally, batch: "B2", copy: "/x/n1-c", orig: "/x/n1-o", at: 20, test: true),
                   job("n3", .failed, batch: "B2", new: nil, at: 22, test: true),
                   job("n2", .skipped, batch: "B2", new: nil, at: 21, test: true),
                   job("def", .verified, batch: "B3", at: 30)]
        let present: Set = ["/x/n1-c", "/x/n1-o"]
        let r = LastLocalTest.jobs(in: all, fileExists: present.contains)
        XCTAssertEqual(r.map(\.originalId), ["n1", "n2", "n3"])   // ordine per nome file
    }

    /// Un video della prova con un file sparito (cancellato a mano, cartella svuotata) esce dalla Prova.
    func testLastLocalTestSkipsJobsWithMissingFiles() {
        let all = [job("a", .checkedLocally, batch: "B", copy: "/x/a-c", orig: "/x/a-o", test: true),
                   job("b", .checkedLocally, batch: "B", copy: "/x/b-c", orig: "/x/b-o", test: true)]
        let present: Set = ["/x/a-c", "/x/a-o", "/x/b-c"]
        XCTAssertEqual(LastLocalTest.jobs(in: all, fileExists: present.contains).map(\.originalId), ["a"])
        XCTAssertTrue(LastLocalTest.jobs(in: all, fileExists: { _ in false }).isEmpty)
    }

    /// Una prova in cui nessun video è stato compresso (tutti saltati) resta visibile con i motivi,
    /// invece delle istruzioni iniziali; la prova in corso conta solo con video conclusi.
    func testLastLocalTestWithoutCopiesShowsTheSkippedOnes() {
        let all = [job("old", .checkedLocally, batch: "B1", copy: "/x/old-c", orig: "/x/old-o", at: 10, test: true),
                   job("s2", .skipped, batch: "B2", new: nil, at: 21, test: true),
                   job("s1", .failed, batch: "B2", new: nil, at: 20, test: true),
                   job("p", .pending, batch: "B3", new: nil, at: 30, test: true)]
        let r = LastLocalTest.jobs(in: all, fileExists: { _ in true })
        XCTAssertEqual(r.map(\.originalId), ["s1", "s2"])
    }

    /// Un lotto definitivo senza copie riuscite compare comunque in Completati (vuoto, con i non compressi).
    func testCompletedGroupsIncludeBatchesWithoutCopies() {
        let all = [job("a", .verified, batch: "B1", at: 10), job("s", .skipped, batch: "B2", new: nil, at: 50),
                   job("t", .skipped, batch: "T", new: nil, at: 60, test: true)]
        let g = CompletedBatches.groups(all)
        XCTAssertEqual(g.map(\.batch), ["B2", "B1"])
        XCTAssertTrue(g[0].jobs.isEmpty)
        XCTAssertEqual(g[0].date, Date(timeIntervalSince1970: 50))
    }

    /// Eliminazione e raccolta solo su un lotto concluso: un lotto in pausa ha ancora video da elaborare.
    func testBatchIsCompleteOnlyWhenEveryVideoIsFinished() {
        XCTAssertTrue(BatchProgress(jobs: [job("a", .verified, batch: "B"), job("b", .skipped, batch: "B", new: nil)]).isComplete)
        XCTAssertFalse(BatchProgress(jobs: [job("a", .verified, batch: "B"), job("b", .pending, batch: "B", new: nil)]).isComplete)
        XCTAssertFalse(BatchProgress(jobs: []).isComplete)
    }

    /// Completati: solo i video compressi in Foto, il lotto più recente in cima.
    func testCompletedGroupsNewestBatchFirst() {
        let all = [job("a", .verified, batch: "B1", at: 10), job("b", .originalDeleted, batch: "B2", at: 50),
                   job("c", .verified, batch: "B2", at: 40), job("d", .checkedLocally, batch: "B3", at: 99),
                   job("e", .skipped, batch: "B1", new: nil, at: 11)]
        let g = CompletedBatches.groups(all)
        XCTAssertEqual(g.map(\.batch), ["B2", "B1"])
        XCTAssertEqual(g[0].jobs.map(\.originalId), ["b", "c"])
        XCTAssertEqual(g[1].jobs.map(\.originalId), ["a"])
    }

    /// Dopo l'eliminazione l'originale è in "Eliminati di recente" e Foto non lo restituisce: la miniatura è della copia.
    func testDisplayAssetUsesTheCopyOnceCompressedInPhotos() {
        var deleted = job("o1", .originalDeleted, batch: "B"); deleted.newId = "c1"
        var verified = job("o2", .verified, batch: "B"); verified.newId = "c2"
        let local = job("o3", .checkedLocally, batch: "B")
        let failed = job("o4", .failed, batch: "B", new: nil)
        XCTAssertEqual(deleted.displayAssetId, "c1")
        XCTAssertEqual(verified.displayAssetId, "c2")
        XCTAssertEqual(local.displayAssetId, "o3")
        XCTAssertEqual(failed.displayAssetId, "o4")
    }

    /// Completati mostra anche i video del lotto non compressi (saltati o falliti), con il motivo.
    func testLeftOutListsSkippedAndFailedOfTheBatch() {
        let all = [job("a", .verified, batch: "B"), job("c", .failed, batch: "B", new: nil),
                   job("b", .skipped, batch: "B", new: nil), job("d", .skipped, batch: "X", new: nil)]
        XCTAssertEqual(CompletedBatches.leftOut(all, batch: "B").map(\.originalId), ["b", "c"])
    }

    // MARK: - geometria del confronto

    func testRenderSize() {
        XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1920, height: 1080), mode: .sideBySide), .init(width: 3840, height: 1080))
        XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .sideBySide), .init(width: 4096, height: 1152))
        XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .wipe), .init(width: 3840, height: 2160))
        XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1080, height: 1920), mode: .sideBySide), .init(width: 2160, height: 1920))
    }

    func testViewport() {
        let s = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 1, center: .init(x: 0.5, y: 0.5)), CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 0.5, y: 0.5)), CGRect(x: 480, y: 270, width: 960, height: 540))
        XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 4, center: .zero), CGRect(x: 0, y: 0, width: 480, height: 270))
        XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 1, y: 1)), CGRect(x: 960, y: 540, width: 960, height: 540))
    }

    /// Tendina trascinata fuori dal video e zoom spostato oltre il bordo: valori bloccati, mai un riquadro vuoto.
    func testPanAndWipeAreClamped() {
        let pane = CGSize(width: 1000, height: 500)
        XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 300, height: 0), paneSize: pane, zoom: 1), .init(x: 0.5, y: 0.5))
        XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 100, height: 0), paneSize: pane, zoom: 2).x, 0.45, accuracy: 1e-9)
        XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.3, y: 0.5), drag: .init(width: 5000, height: 0), paneSize: pane, zoom: 2).x, 0.25, accuracy: 1e-9)
        let d = CGRect(x: 100, y: 0, width: 800, height: 450)
        XCTAssertEqual(CompareLayout.wipeFraction(x: 50, in: d), 0)
        XCTAssertEqual(CompareLayout.wipeFraction(x: 500, in: d), 0.5)
        XCTAssertEqual(CompareLayout.wipeFraction(x: 2000, in: d), 1)
    }
}
