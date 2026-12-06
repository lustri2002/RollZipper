import AppKit
import SwiftUI

/// Fase 0 — app di verifica tecnica (SPEC §11: R1 fuso orario, R2 titolo/didascalia/keyword,
/// R3 GPS, R4 download, encoder nativo). Si avvia con argomenti, scrive un report JSON ed esce.
///
/// Esempio:
///   open -W build/.../PhotoKitSpike.app --args --run --quit \
///     --out /path/spike-output --album "Spike PhotoKit" --variants A,B \
///     --import-uuids U1,U2 --transcode-only-uuids U3 --download-only-uuids U4
@main
struct SpikeApp: App {
    @StateObject private var runner = SpikeRunner()

    var body: some Scene {
        WindowGroup("PhotoKitSpike") {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(runner.log.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.system(.caption, design: .monospaced)).id(i)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onChange(of: runner.log.count) { _, n in proxy.scrollTo(n - 1) }
            }
            .frame(minWidth: 700, minHeight: 420)
            .task {
                let args = SpikeArguments(CommandLine.arguments)
                if args.run {
                    await runner.run(args)
                    if args.quit { NSApp.terminate(nil) }
                } else {
                    runner.append("Avvia con --run (vedi SpikeApp.swift).")
                }
            }
        }
    }
}

struct SpikeArguments {
    var run = false
    var quit = false
    var out = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("spike-output")
    var album = "Spike PhotoKit"
    var variants: [String] = ["A"]
    var importUUIDs: [String] = []
    var transcodeOnlyUUIDs: [String] = []
    var downloadOnlyUUIDs: [String] = []

    init(_ argv: [String]) {
        var it = argv.dropFirst().makeIterator()
        func list(_ s: String?) -> [String] { (s ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        while let a = it.next() {
            switch a {
            case "--run": run = true
            case "--quit": quit = true
            case "--out": if let v = it.next() { out = URL(fileURLWithPath: v) }
            case "--album": if let v = it.next() { album = v }
            case "--variants": variants = list(it.next())
            case "--import-uuids": importUUIDs = list(it.next())
            case "--transcode-only-uuids": transcodeOnlyUUIDs = list(it.next())
            case "--download-only-uuids": downloadOnlyUUIDs = list(it.next())
            default: break
            }
        }
    }
}
