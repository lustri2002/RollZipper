import CoreGraphics
import XCTest

/// Logica dell'interfaccia che non dipende da Foto né dalle finestre: conteggi del lotto,
/// ricostruzione della prova locale, lotti completati, geometria del confronto.
final class InterfaceLogicTests: XCTestCase {
    private func job(_ id: String, _ s: JobState, batch: String, bytes: Int64 = 100, new: Int64? = 40,
                     copy: String? = nil, orig: String? = nil, at t: TimeInterval = 0) -> Job {
        var j = Job(originalId: id, filename: "\(id).MOV", originalBytes: bytes, batch: batch)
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
        let all = [job("old", .checkedLocally, batch: "B1", copy: "/x/old-c", orig: "/x/old-o", at: 10),
                   job("n1", .checkedLocally, batch: "B2", copy: "/x/n1-c", orig: "/x/n1-o", at: 20),
                   job("n3", .failed, batch: "B2", new: nil, at: 22),
                   job("n2", .skipped, batch: "B2", new: nil, at: 21),
                   job("def", .verified, batch: "B3", at: 30)]
        let present: Set = ["/x/n1-c", "/x/n1-o"]
        let r = LastLocalTest.jobs(in: all, fileExists: present.contains)
        XCTAssertEqual(r.map(\.originalId), ["n1", "n2", "n3"])   // ordine per nome file
    }

    /// Un video della prova con un file sparito (cancellato a mano, cartella svuotata) esce dalla Prova.
    func testLastLocalTestSkipsJobsWithMissingFiles() {
        let all = [job("a", .checkedLocally, batch: "B", copy: "/x/a-c", orig: "/x/a-o"),
                   job("b", .checkedLocally, batch: "B", copy: "/x/b-c", orig: "/x/b-o")]
        let present: Set = ["/x/a-c", "/x/a-o", "/x/b-c"]
        XCTAssertEqual(LastLocalTest.jobs(in: all, fileExists: present.contains).map(\.originalId), ["a"])
        XCTAssertTrue(LastLocalTest.jobs(in: all, fileExists: { _ in false }).isEmpty)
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
}
