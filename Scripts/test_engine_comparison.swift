// Run with Scripts/build_engine_comparison.sh --test. No model or network needed.
import Darwin
import Foundation

@main struct ComparisonTests {
    static let timings = Timings(prompt_n: 10, predicted_n: 2, cache_n: 0, prompt_ms: 20, predicted_ms: 15)

    static func reply(_ text: String, finish: String = "stop") throws -> Reply {
        let choice: [String: Any] = ["finish_reason": finish, "message": ["content": text, "reasoning_content": "private"]]
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [choice], "timings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(timings))
        ])
        return try Reply.http(data, elapsed: 36)
    }

    static func checkSyntheticInk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        generator.arguments = ["-module-cache-path", ".build/ocr-engine/modules",
                               "Scripts/generate_illustration_fixture.swift", directory.path, "--extended-comparison"]
        generator.standardOutput = FileHandle.nullDevice
        try generator.run()
        generator.waitUntilExit()
        precondition(generator.terminationStatus == 0)
        let corpus = try RuntimeRegressionCorpus.load(directory: directory)
        precondition(corpus.fixtures.map(\.id) == SyntheticAudit.fixtureIDs)
        let pages = try corpus.fixtures.map { try FrozenPage(fixture: $0, directory: directory, settings: OCRSettings()) }
        let replies = try corpus.fixtures.map { fixture in
            var result = fixture.expected
            if result.illustrations == nil { result.illustrations = [] }
            return try reply(String(decoding: JSONEncoder().encode(result), as: UTF8.self))
        }
        let reports = try SyntheticAudit.run(pages: pages, directory: directory, replies: replies)
        precondition(reports.count == 6 && reports.allSatisfy { $0.measurement.accepted })
        precondition(reports[2].text.matchedMarks == 1 && reports[2].text.bodyLength == 16)
        precondition(reports[3].boundaryBefore?.observed.txtJoined == true)
        precondition(reports[3].boundaryBefore?.observed.markdownJoined == true)
        precondition(reports[5].ink?.lostInterior == 0)
        let report = String(decoding: try JSONEncoder().encode(reports), as: UTF8.self)
        precondition(!report.contains("時計") && !report.contains("data:image") && !report.contains("private"))

        let pair = corpus.fixtures[2...3].enumerated().map { i, fixture in
            var page = OCRPage(sourceURL: directory.appendingPathComponent(fixture.image), order: i)
            page.result = fixture.expected
            return page
        }
        let files = try TextExporter.files(project: BookProject(pages: pair), name: "joined")
        for key in ["joined.txt", "joined.md"] {
            let output = String(decoding: files[key]!, as: UTF8.self)
            precondition(output.contains("の針が") && output.split(separator: "\n").count == 1)
        }
        let fixture = corpus.fixtures[5]
        let frame = fixture.expected.illustrations![0].rect
        func check(_ rect: CGRect) throws -> InkAudit {
            try InkAudit(source: directory.appendingPathComponent(fixture.image), expected: frame, observed: rect)!
        }
        let full = try check(CGRect(x: 0, y: 0, width: 1, height: 1))
        precondition(full.darkInterior > 0 && full.darkBorder > 0 && full.lostInterior == 0 && full.lostBorder == 0)
        let inset = try check(frame.insetBy(dx: frame.width * 0.02, dy: frame.height * 0.02))
        precondition(inset.lostInterior == 0 && inset.lostBorder == full.darkBorder)
        // Water lines at the bottom and the sun at the top make this asymmetric.
        let topHalf = try check(CGRect(x: 0, y: 0, width: 1, height: 0.5))
        precondition(topHalf.lostInterior > full.darkInterior / 2 && topHalf.lostInterior < full.darkInterior)
    }

    static func checkPreparation(_ page: OCRPage, settings: OCRSettings) throws {
        let duration = try PreparationTrial.overlap(2, 8, [[6, 10], [1, 4], [3, 5], [3, 4]])
        precondition(duration == 5000)
        for invalid in [[[0.0, 2]], [[1.0]], [[3.0, 2]]] {
            do {
                _ = try PreparationTrial.overlap(1, 4, invalid)
                preconditionFailure("Invalid GPU timestamps")
            } catch OCRClientError.invalidResponse {}
        }
        let control = try OCRClient.preparePayload(page: page, settings: settings)
        let trial = PreparationTrial(pages: [page, page], settings: settings, prefetch: true)
        let first = try trial.body(0)
        let canonical = try FrozenPage.sortedJSONDigest(control)
        let observed = try FrozenPage.sortedJSONDigest(first)
        precondition(canonical == observed)
        trial.sent(0)
        let second = try trial.body(1)
        precondition(first == second && trial.samples.count == 2)
        precondition(trial.samples.allSatisfy { $0.stageMS.count == 6 && $0.bytes == first.count })
        let missing = OCRPage(sourceURL: page.sourceURL.appendingPathExtension("missing"), order: 1)
        do {
            _ = try PendingInput(page: missing, settings: settings).take()
            preconditionFailure("Missing input must propagate to the reader")
        } catch ImageProcessingError.invalidImage {}
    }

    static func checkCPUTrial() throws {
        let base = ["--model", "model", "--n-gpu-layers", "99"]
        let standard = try CPUVariant.stock.arguments(base)
        let first = try CPUVariant.firstLayer.arguments(base)
        let projector = try CPUVariant.projector.arguments(base)
        precondition(standard == base && first == ["--model", "model", "--n-gpu-layers", "52"])
        precondition(projector == base + ["--no-mmproj-offload"])
        for index in 0..<3 {
            precondition(Set((1...3).map { CPUVariant.order($0, includeProjector: true)[index] }) == Set(CPUVariant.allCases))
        }
        precondition(CPUVariant.order(2, includeProjector: false) == [.firstLayer, .stock])
        for mode in CPUVariant.allCases {
            let placement = CPUPlacement(layers: 52, cpuLayers: mode == .firstLayer ? [0] : [],
                                         gpuOutput: true, gpuProjector: mode != .projector, threads: 4, batchThreads: 4)
            precondition(CPUVariant.allCases.filter { placement.matches($0) } == [mode])
        }
        do {
            _ = try CPUVariant.firstLayer.arguments(projector)
            preconditionFailure("Do not combine CPU variants")
        } catch OCRClientError.invalidResponse {}
    }

    static func checkPairProfile() {
        func sample(_ width: Int, count: Int = 3, functions: [String] = ["kernel_mul_mv_iq3_xxs_f32"]) -> MetalSample {
            let group = MetalSample.Group(op: "MUL_MAT", sourceType: "iq3_xxs",
                lhs: [6656,19968,1,1], rhs: [6656,width,1,1], nodes: 1, calls: 120, gpuMS: 42,
                functions: functions, matrixBytes: 50878464)
            return MetalSample(afterTokens: 8, invalidTimestamps: 0, groups: [group], samples: count)
        }
        let both = sample(2), tail = sample(1)
        precondition(PairProfile(both: both, tail: tail, tailDecodes: 41).valid(pairedDecodes: 100))
        precondition(PairProfile(both: both, tail: sample(1, count: 1), tailDecodes: 9).valid(pairedDecodes: 41))
        for bad in [tail, sample(2, count: 1), sample(2, functions: []), sample(2, functions: ["unknown"])] {
            precondition(!PairProfile(both: bad, tail: tail, tailDecodes: 60).valid(pairedDecodes: 100))
        }
        precondition(!PairProfile(both: both, tail: both, tailDecodes: 50).valid(pairedDecodes: 100))
        precondition(!PairProfile(both: both, tail: tail, tailDecodes: 0).valid(pairedDecodes: 100))
    }

    static func checkQualityAudit() throws {
        let marked = "時計［＃「時計」に傍点］"
        let start = OCRResult(pageType: .body, blocks: [.init(type: .paragraph, text: "時計と" + marked + "の")],
                              continuesToNextPage: true, illustrations: [])
        let end = OCRResult(pageType: .body, blocks: [.init(type: .paragraph, text: "針。")],
                            continuesFromPreviousPage: true, illustrations: [])
        let reference = RuntimeRegressionCorpus.Fixture(id: "test", image: "test.png",
                                                       maximumCharacterErrors: 0, expected: start)
        var actual = start
        actual.blocks[0].text = marked + "と時計の"
        let moved = try TextAudit(reference: reference, result: actual)
        precondition(moved.bodyErrors == 0 && moved.expectedMarks == 1 && moved.matchedMarks == 0 && moved.extraMarks == 1)
        actual.blocks[0].text = "時計と" + marked + "を"
        let typo = try TextAudit(reference: reference, result: actual)
        precondition(typo.bodyErrors == 1 && typo.matchedMarks == 1 && typo.extraMarks == 0)
        actual.blocks[0].text = "時計と時計の"
        actual.illustrations = [.init(x: 0, y: 0, width: 1, height: 1, beforeBlock: 0, description: "private")]
        let missing = try TextAudit(reference: reference, result: actual)
        precondition(missing.bodyErrors == 0 && missing.bodyLength == 6 && missing.matchedMarks == 0)
        precondition(missing.expectedImages == 0 && missing.detectedImages == 1)
        let strict = try Measurement(reply(String(decoding: JSONEncoder().encode(actual), as: UTF8.self)), fixture: reference)
        precondition(!strict.accepted && strict.metric?.characterErrors == 10)

        let urls = [URL(fileURLWithPath: "a.png"), URL(fileURLWithPath: "b.png")]
        actual.continuesToNextPage = false
        let audit = BoundaryAudit(expected: [start, end], actual: [actual, end], sources: urls)!
        precondition(!audit.outgoing && audit.incoming)
        precondition(audit.reference.txtJoined == true && audit.reference.markdownJoined == true)
        precondition(audit.observed.txtJoined == false && audit.observed.markdownJoined == false)
        precondition(audit.correctedFlags.txtJoined == false && audit.correctedFlags.markdownJoined == false)
        precondition(audit.correctedFlagsAndImages.txtJoined == true && audit.correctedFlagsAndImages.markdownJoined == true)
        actual.illustrations = []
        let flags = BoundaryAudit(expected: [start, end], actual: [actual, end], sources: urls)!
        precondition(flags.observed.txtJoined == false && flags.correctedFlags.txtJoined == true)
        let data = try JSONEncoder().encode(audit)
        precondition(!String(decoding: data, as: UTF8.self).contains("private"))
    }

    static func checkScoring(_ fixture: RuntimeRegressionCorpus.Fixture) throws {
        func encode(_ value: OCRResult) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        var result = fixture.expected
        result.illustrations = []
        let text = try encode(result)
        let correct = try reply(text)
        let score = Measurement(correct, fixture: fixture)
        precondition(score.accepted && score.continuityMatches && score.illustrationsMatch)
        let report = String(decoding: try JSONEncoder().encode(score), as: UTF8.self)
        precondition(!report.contains("private") && !report.contains(result.blocks[0].text))
        precondition(score.pageChecks?.pageNumber == .matched)
        var missing = result
        missing.pageNumber = nil
        let allowed = Measurement(try reply(encode(missing)), fixture: fixture)
        precondition(allowed.accepted && allowed.pageChecks?.pageNumber == .missing)
        var incorrect = result
        incorrect.pageNumber = "private number"
        let rejected = Measurement(try reply(encode(incorrect)), fixture: fixture)
        precondition(!rejected.accepted && rejected.pageChecks?.pageNumber == .wrong)
        incorrect.runningHeaders = ["private header"]
        incorrect.uncertainTexts = ["private text"]
        let checks = PageChecks(incorrect, expected: missing)
        precondition(checks.pageNumber == .unexpected && !checks.runningHeadersMatch && checks.hasUncertainTexts)
        let metadata = try JSONEncoder().encode(checks)
        precondition(!String(decoding: metadata, as: UTF8.self).contains("private"))

        let truncated = try reply(text, finish: "length")
        precondition(!correct.matches(truncated) && !Measurement(truncated, fixture: fixture).accepted)
        let invalid = try reply("{")
        precondition(!Measurement(invalid, fixture: fixture).accepted)
        let composed = try reply("が"), decomposed = try reply("か\u{3099}")
        precondition(composed.content == decomposed.content && !composed.matches(decomposed))

        result.continuesToNextPage.toggle()
        let wrong = try reply(encode(result))
        let badScore = Measurement(wrong, fixture: fixture)
        precondition(wrong.matches(wrong) && !badScore.accepted && !badScore.continuityMatches)
        precondition(badScore.pageChecks?.fromPreviousMatches == true && badScore.pageChecks?.toNextMatches == false)
        result.continuesToNextPage.toggle()
        result.continuesFromPreviousPage.toggle()
        let wrongStart = Measurement(try reply(encode(result)), fixture: fixture)
        precondition(!wrongStart.accepted && !wrongStart.continuityMatches)
        precondition(wrongStart.pageChecks?.fromPreviousMatches == false && wrongStart.pageChecks?.toNextMatches == true)
        result.continuesFromPreviousPage.toggle()
        result.illustrations = [.init(x: 0, y: 0, width: 1, height: 1, beforeBlock: 0, description: "")]
        let extra = try reply(encode(result))
        let extraScore = Measurement(extra, fixture: fixture)
        precondition(!extraScore.accepted && !extraScore.illustrationsMatch)
        precondition(extraScore.illustrationDifferences == [.count])
        precondition(IllustrationDifference.compare(nil, to: []) == [.missingArray])
        let original = result.illustrations!
        var changed = original
        changed[0].x = 0.01
        changed[0].beforeBlock = 1
        changed[0].description = "private description"
        let differences = IllustrationDifference.compare(changed, to: original)
        precondition(differences == [.bounds, .beforeBlock, .description])
        let encoded = try JSONEncoder().encode(differences)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("private"))

        let full = original[0]
        var frame = full
        frame.x = 0.25
        frame.width = 0.5
        let padded = IllustrationOverlap(full, frame)!
        precondition(padded.wholePage && padded.containsReference && padded.coverage == 1)
        precondition(padded.intersectionOverUnion == 0.5)
        var clipped = frame
        clipped.x = 0.5
        let partial = IllustrationOverlap(clipped, frame)!
        precondition(!partial.containsReference && partial.coverage == 0.5)
        precondition(abs(partial.intersectionOverUnion - 1.0 / 3) < 1e-9)
        clipped.width = 0.125
        clipped.x = 0.875
        precondition(IllustrationOverlap(clipped, frame)?.coverage == 0)
        clipped.width = -0.125
        precondition(IllustrationOverlap(clipped, frame) == nil)
        precondition(IllustrationOverlap.compare([], to: [frame]) == nil)
        var reference = fixture.expected
        reference.illustrations = [frame]
        let withFrame = RuntimeRegressionCorpus.Fixture(id: fixture.id, image: fixture.image,
                                                       maximumCharacterErrors: 0, expected: reference)
        let mismatch = Measurement(extra, fixture: withFrame)
        precondition(mismatch.illustrationOverlap?[0]?.containsReference == true)
        precondition(!mismatch.accepted && mismatch.illustrationDifferences == [.bounds])
    }

    static func checkCorpus(_ corpus: RuntimeRegressionCorpus) throws {
        let fixture = corpus.fixtures[0]
        var first = fixture.expected
        first.continuesToNextPage = true
        first.illustrations = [.init(x: 0, y: 0, width: 1, height: 1, beforeBlock: 0, description: "private")]
        var second = fixture.expected
        second.continuesFromPreviousPage = true
        second.illustrations = [.init(x: 0, y: 0, width: 1, height: 1, beforeBlock: 100, description: "")]
        let fixtures = [first, second, fixture.expected, second].enumerated().map { index, expected in
            RuntimeRegressionCorpus.Fixture(id: "private-\(index)", image: fixture.image,
                                            maximumCharacterErrors: 0, expected: expected)
        }
        let repeated = RuntimeRegressionCorpus(directory: corpus.directory, fixtures: fixtures, fingerprint: "")
        let inspection = try CorpusInspection(repeated)
        precondition(inspection.pages == 4 && inspection.distinctPreparedImages == 1)
        precondition(!inspection.meetsThirtyImageMinimum && inspection.duplicateOf == [[2, 1], [3, 1], [4, 1]])
        precondition(inspection.adjacentContinuations == 1 && inspection.adjacentBreaks == 1)
        precondition(inspection.inconsistentAfterPages == [3] && inspection.invalidIllustrationsOnPages == [2, 4])
        precondition(inspection.pagesWithReference["mixedIllustration"] == 3)
        precondition(inspection.pagesWithReference["ruby"] == 4 && inspection.pagesWithReference["blank"] == 0)
        let report = String(decoding: try JSONEncoder().encode(inspection), as: UTF8.self)
        precondition(!report.contains("private") && !report.contains(fixture.image))
    }

    static func checkTrials(_ page: FrozenPage) throws {
        let variants = try [
            #"{"schema":{"a":1,"b":2},"messages":["x","y"]}"#,
            #"{"messages":["x","y"], "schema":{"b":2,"a":1}}"#,
            #"{"messages":["y","x"], "schema":{"b":2,"a":1}}"#,
            #"{"messages":["x","y"], "schema":{"b":3,"a":1}}"#
        ].map { try FrozenPage.sortedJSONDigest(Data($0.utf8)) }
        precondition(variants[0] == variants[1] && Set(variants).count == 3)
        let order = (1...6).map { Experiment.controlled.order(round: $0) }
        precondition(Set(order).count == 6)
        for start in [0, 3] {
            for position in 0..<3 {
                precondition(Set(order[start..<(start + 3)].map { $0[position] }) == [.http, .direct, .candidate])
            }
        }
        for (index, routes) in order.enumerated() {
            precondition((routes.firstIndex(of: .direct)! < routes.firstIndex(of: .candidate)!) == index.isMultiple(of: 2))
        }
        var expected = page.fixture.expected
        expected.illustrations = []
        let encoded = try JSONEncoder().encode(expected)
        let reference = try reply(String(decoding: encoded, as: UTF8.self))
        let control = ComparisonRun(loadMS: 12, replies: [reference])
        let base: [Route: ComparisonRun] = [.http: control, .direct: control]
        let legacy = try Comparison(round: 1, experiment: .standard, index: 0, frozen: page,
                                    runs: base, firstBaseline: nil)
        precondition(legacy.directFirst == false && legacy.candidate == nil && legacy.executionOrder == nil)
        let legacyData = try JSONEncoder().encode(legacy)
        precondition(!String(decoding: legacyData, as: UTF8.self).contains("candidate"))
        do {
            _ = try Comparison(round: 1, experiment: .controlled, index: 0, frozen: page,
                               runs: base, firstBaseline: nil)
            preconditionFailure("A controlled trial requires a third measurement")
        } catch OCRClientError.invalidResponse {}

        func trial(_ candidate: Reply, first: Reply) throws -> Comparison {
            var runs = base
            var measured = candidate
            measured.iq3Rows2Calls = 100
            runs[.candidate] = ComparisonRun(loadMS: 16, replies: [measured])
            return try Comparison(round: 2, experiment: .controlled, index: 0, frozen: page,
                                  runs: runs, firstBaseline: [first])
        }
        let correct = try trial(reference, first: reference)
        precondition(correct.bodySHA256 == page.digest && correct.sortedBodySHA256 == page.sortedDigest)
        precondition(correct.equivalent && correct.accurate && correct.directFirst == nil)
        precondition(correct.executionOrder == [.candidate, .http, .direct])
        precondition(correct.candidateLoadMS == 16 && correct.candidate?.iq3Rows2Calls == 100)
        let report = String(decoding: try JSONEncoder().encode(correct), as: UTF8.self)
        precondition(!report.contains("private") && !report.contains(expected.blocks[0].text))
        let changed = try reply(reference.content + " ")
        let formatOnly = try trial(changed, first: reference)
        precondition(formatOnly.sameOutput && !formatOnly.equivalent && formatOnly.accurate)
        let unstable = try trial(reference, first: changed)
        precondition(!unstable.equivalent && unstable.baselineStable == false)
        let truncated = try trial(reply(reference.content, finish: "length"), first: reference)
        precondition(!truncated.equivalent && !truncated.accurate)
    }

    // The test executable is also a mock worker. Exercise framing and failure cleanup.
    static func checkGroupedWorker(_ page: FrozenPage, base: Backends) throws {
        let inputs = Array(repeating: page, count: 6)
        for count in 1...9 {
            for schedule in BookSchedule.allCases {
                let groups = schedule.mode.groups(count)
                precondition(groups.flatMap { Array($0) } == Array(0..<count))
                precondition(groups.allSatisfy { (1...2).contains($0.count) })
            }
        }
        precondition(WorkerMode.firstThenPairs.groups(6).map(\.count) == [1,2,2,1])
        precondition(WorkerMode.firstThenPairs.groups(5).map(\.count) == [1,2,2])
        precondition(WorkerMode.pairs.groups(5).map(\.count) == [2,2,1])
        precondition(Set((1...6).map { BookSchedule.order(round: $0) }).count == 6)
        for mode in [WorkerMode.packControl, .packed, .packAudit] {
            precondition(mode.groups(6).map(\.count) == [2,2,2])
            let run = try base.direct(inputs, mode: mode)
            precondition(run.replies.compactMap(\.pairedDecodes) == [1,1,1])
            precondition(run.replies.compactMap(\.packMMA) == (mode == .packAudit ? [56,56,56] : []))
        }
        let fallback = Backends(runtime: base.runtime, worker: base.worker, manifest: base.manifest,
                                configuration: .init(modelPath: "/fallback", projectorPath: "/unused"), settings: base.settings)
        do {
            _ = try fallback.direct(inputs, mode: .packed)
            preconditionFailure("Unconverted worker accepted")
        } catch MetalSampleError.unexpectedOrIncomplete {}
        for mode in [WorkerMode.firstThenPairs, .pairs] {
            for count in [1,5,6] {
                let run = try base.direct(Array(inputs.prefix(count)), mode: mode)
                precondition(run.deliveredMS.count == count && run.deliveredMS == run.deliveredMS.sorted())
                precondition(run.replies.map(\.content) == (0..<count).map(String.init))
                precondition(run.replies.compactMap(\.pairedDecodes).count == mode.groups(count).filter { $0.count == 2 }.count)
            }
        }
        for failure in ["/truncated-group", "/wrong-index", "/cancel-group", "/zero-group"] {
            let worker = Backends(runtime: base.runtime, worker: base.worker, manifest: base.manifest,
                                  configuration: .init(modelPath: failure, projectorPath: "/unused"), settings: base.settings)
            var completed = [Int]()
            do {
                _ = try worker.direct(inputs, mode: .firstThenPairs) { index, _ in
                    completed.append(index)
                    if failure == "/cancel-group" && index == 1 { throw CancellationError() }
                }
                preconditionFailure("A failed group must stop the run")
            } catch is CancellationError {
                precondition(failure == "/cancel-group")
            } catch is MetalSampleError {
                precondition(failure == "/zero-group")
            } catch OCRClientError.invalidResponse {
                precondition(failure == "/truncated-group" || failure == "/wrong-index")
            }
            precondition(completed == [0,1])
        }
    }

    static func mockWorker(mode: String) throws {
        if mode == "/malformed" {
            signal(SIGTERM, SIG_IGN)
            print("{}")
            fflush(stdout)
            sleep(30)
            return
        }
        let revision = mode == "/wrong" ? "wrong" : RuntimeManifest.bundledCommit
        if ProcessInfo.processInfo.environment["AOZORA_PAGE_PAIR"] == "groups" {
            var ready: [String: Any] = ["revision": revision, "groupProtocol": 1]
            if getenv("AOZORA_PACK_TRIAL") != nil {
                ready["packReady"] = mode != "/fallback" && getenv("AOZORA_PACK") != nil
            }
            try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: ready) + Data([10]))
            fflush(stdout)
            var index = 0
            while let header = readLine(), let count = Int(header) {
                precondition(count == 1 || count == 2)
                for _ in 0..<count { precondition(readLine() != nil) }
                for i in 0..<count {
                    if index == 2 && mode == "/truncated-group" { return }
                    if index == 2 && mode == "/cancel-group" { sleep(30); return }
                    var row: [String: Any] = ["pageIndex": index == 2 && mode == "/wrong-index" ? 1 : index,
                        "content": String(index), "finish_reason": "stop", "elapsed_ms": 1,
                        "timings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(timings))]
                    if i == 1 && getenv("AOZORA_PACK_AUDIT") != nil { row["packMMA"] = 56 }
                    if i == 1 { row["pairedDecodes"] = mode == "/zero-group" ? 0 : 1 }
                    try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: row) + Data([10]))
                    index += 1
                }
            }
            return
        }
        print("{\"revision\":\"\(revision)\"}")
        fflush(stdout)
        var first: String?
        while let body = readLine() {
            if mode == "/eof" { return }
            if mode == "/timeout" { sleep(30); return }
            if first == nil { first = body }
            precondition(body.utf8.elementsEqual(first!.utf8))
            var row: [String: Any] = ["content": "{}", "finish_reason": "stop", "elapsed_ms": 36,
                                      "timings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(timings))]
            if getenv("AOZORA_PAGE_PAIR") != nil {
                guard readLine() == body else { return }
                row["content"] = "first"
                row["peak_rss_bytes"] = 100
                var data = try JSONSerialization.data(withJSONObject: row) + Data([10])
                row["content"] = "second"
                row["pairedDecodes"] = mode == "/pair-zero" ? 0 : 1
                if ProcessInfo.processInfo.environment["AOZORA_PAGE_PAIR"] == "fixed" && mode != "/pair-missing" {
                    row["fixedCalls"] = mode == "/pair-unused" ? 0 : 56
                }
                if mode == "/pair-unexpected" { row["fixedCalls"] = 56 }
                row["peak_rss_bytes"] = 110
                data += try JSONSerialization.data(withJSONObject: row) + Data([10])
                try FileHandle.standardOutput.write(contentsOf: data)
                return
            }
            if mode == "/unexpected" || (getenv("AOZORA_PROFILE_METAL") != nil && mode != "/missing") {
                let group: [String: Any] = ["op": "MUL_MAT", "sourceType": "iq3_s", "nodes": 1,
                    "lhs": [6656, 1024, 1, 1], "rhs": [6656, 1, 1, 1], "calls": 3, "gpuMS": 1.5,
                    "extra": "private data"]
                row["metal"] = ["afterTokens": 8, "invalidTimestamps": mode == "/invalid" ? 1 : 0,
                                "groups": mode == "/empty" ? [] : [group]]
            }
            if ProcessInfo.processInfo.environment["AOZORA_IQ3_ROWS2"] == "xxs" {
                row["iq3XXSRows2Calls"] = mode == "/inactive-xxs" ? 0 : 40
                if mode == "/both" { row["iq3Rows2Calls"] = 100 }
            } else if getenv("AOZORA_IQ3_ROWS2") != nil && mode != "/legacy" {
                row["iq3Rows2Calls"] = mode == "/inactive" ? 0 : 100
            } else if mode == "/stray" {
                row["iq3Rows2Calls"] = 100
            }
            try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: row) + Data([10]))
        }
    }

    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.dropFirst().first == "--model" {
            try mockWorker(mode: CommandLine.arguments[2])
            return
        }
        let directory = URL(fileURLWithPath: "AozoraOCR/Resources/RuntimeFixtures")
        let corpus = try RuntimeRegressionCorpus.load(directory: directory)
        try checkCorpus(corpus)
        try checkQualityAudit()
        try checkCPUTrial()
        checkPairProfile()
        try checkSyntheticInk()
        let fixture = corpus.fixtures[0]
        try checkScoring(fixture)
        let runtime = URL(fileURLWithPath: ".build/inference/runtime")
        let manifest = try RuntimeManifest.load(from: runtime)
        var settings = OCRSettings()
        settings.timeout = 2
        let page = try FrozenPage(fixture: fixture, directory: directory, settings: settings)
        try checkPreparation(OCRPage(sourceURL: directory.appendingPathComponent(fixture.image), order: 0), settings: settings)
        try checkTrials(page)
        let profiled = ["/profile", "/missing", "/invalid", "/empty"]
        let candidate = ["/rows2", "/legacy", "/inactive"]
        let xxs = ["/xxs", "/both", "/inactive-xxs"]
        let ordinary = ["/normal", "/wrong", "/eof", "/timeout", "/malformed", "/unexpected", "/stray",
                        "/pair", "/pair-zero", "/pair-fixed", "/pair-missing", "/pair-unused", "/pair-unexpected"]
        for mode in ordinary + profiled + candidate + xxs {
            let worker = Backends(runtime: runtime, worker: URL(fileURLWithPath: CommandLine.arguments[0]),
                                  manifest: manifest, configuration: .init(modelPath: mode, projectorPath: "/unused"),
                                  settings: settings)
            if mode == "/normal" { try checkGroupedWorker(page, base: worker) }
            let start = ContinuousClock.now
            if mode.hasPrefix("/pair") {
                let pairMode: WorkerMode = ["/pair-fixed", "/pair-missing", "/pair-unused"].contains(mode) ? .fixedPair : .pair
                do {
                    _ = try worker.direct([page], mode: pairMode)
                    preconditionFailure("One page must not start paired inference")
                } catch OCRClientError.invalidResponse {}
                do {
                    let run = try worker.direct([page, page], mode: pairMode)
                    precondition(run.replies.last?.fixedCalls == (pairMode == .fixedPair ? 56 : nil))
                    precondition((mode == "/pair" || mode == "/pair-fixed") && run.replies.map(\.content) == ["first", "second"])
                    let inputs = [page, page]
                    let pair = try PagePairTrial.Result(run, inputs: inputs, paired: true)
                    let serial = try PagePairTrial.Result(run, inputs: inputs, paired: false)
                    precondition(pair.firstMS == serial.firstMS && pair.firstMS <= pair.totalMS)
                    precondition(serial.totalMS == pair.firstMS + pair.totalMS && pair.peakRSSBytes == 110)
                    precondition(run.replies.last?.pairedDecodes == 1)
                } catch is MetalSampleError {
                    precondition(["/pair-zero", "/pair-missing", "/pair-unused", "/pair-unexpected"].contains(mode))
                }
                continue
            }
            do {
                let workerMode: WorkerMode = if profiled.contains(mode) { .profile }
                    else if candidate.contains(mode) { .rows2 }
                    else if xxs.contains(mode) { .rows2XXS }
                    else { .standard }
                let run = try worker.direct([page, page], mode: workerMode)
                precondition(["/normal", "/profile", "/rows2", "/xxs"].contains(mode) && run.replies.count == 2)
                let report = Measurement(run.replies[0], fixture: fixture)
                precondition(report.iq3Rows2Calls == (mode == "/rows2" ? 100 : nil))
                precondition(report.iq3XXSRows2Calls == (mode == "/xxs" ? 40 : nil))
                precondition((report.metal != nil) == (mode == "/profile"))
                if let sample = report.metal {
                    precondition(sample.groups[0].calls == 3 && sample.groups[0].gpuMS == 1.5)
                    let encoded = try JSONEncoder().encode(report)
                    precondition(!String(decoding: encoded, as: UTF8.self).contains("private"))
                }
            } catch is MetalSampleError {
                precondition(["/missing", "/invalid", "/empty", "/unexpected",
                              "/legacy", "/inactive", "/stray", "/both", "/inactive-xxs"].contains(mode))
            } catch OCRClientError.invalidResponse {
                precondition(["/wrong", "/eof", "/timeout"].contains(mode))
            } catch is DecodingError {
                precondition(mode == "/malformed")
            }
            precondition(elapsedMS(since: start) < 10_000)
        }
        print("Comparison scoring and worker protocol tests passed")
    }
}
