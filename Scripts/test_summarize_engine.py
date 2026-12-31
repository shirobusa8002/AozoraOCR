import json
import unittest

from summarize_engine import summarize


class SummaryTests(unittest.TestCase):
    def setUp(self):
        self.rows = []
        for cycle in range(1, 4):
            for page in (1, 2):
                row = dict(round=cycle, page=page, directFirst=cycle == 2, fixture=str(page),
                           bodySHA256=str(page) * 64, httpLoadMS=10, directLoadMS=20,
                           http=dict(elapsedMS=cycle * page, accepted=True),
                           direct=dict(elapsedMS=page, accepted=True), sameOutput=True)
                if cycle > 1:
                    row["baselineStable"] = True
                self.rows.append(row)

    def test_repack_requires_normal_balanced_identical_work(self):
        def sample(i, packed):
            return dict(round=i, packed=packed, audit=False, sameOutput=[True]*2,
                        bodySHA256=["a"*64, "b"*64], pressureWarning=False, pairedDecodes=[3],
                        peakRSSBytes=100, pairImageMS=[5], loadMS=5, packMS=int(packed),
                        deliveredMS=[7, 10-int(packed)], pages=[dict(accepted=True,
                        timings=dict(prompt_n=7, cache_n=0, predicted_n=4, prompt_ms=2, predicted_ms=4))]*2)
        rows = [sample(1, False), sample(1, True), sample(2, True), sample(2, False)]
        result = summarize(rows, 2, 2)
        self.assertEqual(result["paired"]["totalMS"]["medianSavedPercent"], 10)
        for change in (dict(packed=True), dict(audit=True), dict(singleCalls=[1]),
                       dict(bodySHA256=["b"*64, "a"*64]), dict(deliveredMS=[7, 6])):
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize(rows[:3] + [dict(rows[3], **change)], 2, 2)
        for change in (dict(pairedDecodes=[2]), dict(sameOutput=[True, False])):
            self.assertNotIn("paired", summarize(rows[:3] + [dict(rows[3], **change)], 2, 2))

    def test_preparation_requires_real_timing_and_identical_payloads(self):
        def run(ahead):
            samples = [dict(bodySHA256=str(i)*64, bytes=100, waitMS=8, prepareMS=7,
                            overlapMS=0, gpuOverlapMS=0, stageMS=dict(metadata=1, loadAndResize=1,
                                cropAndRotate=1, jpeg=1, base64=1, assemble=1)) for i in range(2)]
            if ahead:
                samples[1].update(overlapMS=7, gpuOverlapMS=5, waitMS=0.2)
            return dict(prefetch=ahead, round=1, loadMS=10, cliPeakRSSBytes=42, sameOutput=[True]*2,
                        samples=samples, deliveredMS=[109, 210 if ahead else 218],
                        pages=[dict(accepted=False, peakRSSBytes=123, elapsedMS=100,
                                    timings=dict(prompt_n=4, cache_n=0, predicted_n=3)) for _ in range(2)])
        rows = [run(False), run(True)]
        result = summarize(rows, 1, 2)
        self.assertEqual(result["paired"]["totalMS"]["savedMS"], [8])
        self.assertEqual(result["prefetch"]["gpuOverlapMS"], [5])
        self.assertEqual(result["prefetch"]["gpuOverlapPages"], 1)
        for bad in (rows[::-1], rows[:1], [rows[0], dict(rows[1], deliveredMS=[109, 201])]):
            with self.assertRaises(ValueError):
                summarize(bad, 1, 2)
        for change in [dict(bodySHA256="f"*64), dict(bytes=101), dict(gpuOverlapMS=8),
                       dict(overlapMS=10), dict(waitMS=-1), dict(prepareMS=0)]:
            candidate = run(True)
            candidate["samples"][1].update(change)
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize([rows[0], candidate], 1, 2)
        rows[1]["pages"][0]["timings"]["predicted_n"] += 1
        self.assertNotIn("paired", summarize(rows, 1, 2))

    def test_cpu_placement_work_and_thread_time(self):
        def trial(name):
            placement = dict(layers=52, cpuLayers=[0] if name == "firstLayer" else [], gpuOutput=True,
                             gpuProjector=name != "projector", threads=4, batchThreads=4)
            return dict(round=1, bodySHA256=["a"*64], includeProjector=True, variant=name, placement=placement, loadMS=500, cpuMS=[150],
                        pages=[dict(elapsedMS=100 if name == "stock" else 120, accepted=False,
                                    imageEncodeCalls=1, imageEncodeMS=10, peakRSSBytes=300,
                                    timings=dict(predicted_n=12, prompt_n=8, cache_n=0, predicted_ms=80))],
                        sameOutput=[True])
        runs = [trial(n) for n in ("stock", "firstLayer", "projector")]
        result = summarize(runs, 1, 1)
        self.assertTrue(result["equivalent"] and not result["accurate"])
        self.assertEqual(result["stock"]["meanCores"], [1.5])
        self.assertEqual(result["stock"]["generationMSPerToken"], [80/12])
        self.assertIn("1", result["matchedPages"]["firstLayer"])
        self.assertEqual(result["paired"]["firstLayer"]["roundMS"]["medianSavedPercent"], -20)
        for change in [dict(cpuMS=[]), dict(cpuMS=[0]), dict(placement=runs[0]["placement"]),
                       dict(placement=dict(runs[1]["placement"], threads=1))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize([runs[0], dict(runs[1], **change), runs[2]], 1, 1)
        with self.assertRaises(ValueError):
            summarize(runs[::-1], 1, 1)
        with self.assertRaises(ValueError):
            summarize(runs[:2], 1, 1)
        two = [dict(r, includeProjector=False) for r in runs[:2]]
        two += [dict(r, round=2) for r in two[::-1]]
        self.assertEqual(summarize(two, 2, 1)["stock"]["cpuMS"], [150, 150])
        for bad in (two[:-1], two[:2]+two[3:]+two[2:3], two[:3]+[dict(two[3], bodySHA256=["b"*64])]):
            with self.assertRaises(ValueError):
                summarize(bad, 2, 1)
        runs[1]["pages"][0]["timings"]["predicted_n"] += 1
        self.assertEqual(list(summarize(runs, 1, 1)["paired"]), ["projector"])
        self.assertFalse(summarize(runs, 1, 1)["matchedPages"]["firstLayer"])
        runs[2]["sameOutput"] = [False]
        result = summarize(runs, 1, 1)
        self.assertFalse(result["equivalent"] or result["paired"])

    def test_load_once_and_separate_pages(self):
        result = summarize(self.rows, 3, 2)
        self.assertEqual(result["http"]["includingLoadMS"], [13, 16, 19])
        self.assertEqual(result["direct"]["roundMS"], [3, 3, 3])
        self.assertEqual(result["http"]["pageStats"][1]["medianMS"], 4)
        self.assertEqual(result["http"]["pageStats"][1]["p95MS"], 6)
        self.assertTrue(result["equivalent"] and result["accurate"])

    def test_reject_incomplete_mixed_or_reordered_runs(self):
        with self.assertRaises(ValueError):
            summarize(self.rows[:-1], 3, 2)
        for key, replacement in [("page", 2), ("directFirst", False), ("bodySHA256", "b" * 64),
                                 ("fixture", "other"), ("httpLoadMS", 42), ("baselineStable", None),
                                 ("direct", dict(metal={}, elapsedMS=1, accepted=True))]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                rows = list(self.rows)
                rows[2] = dict(rows[2], **{key: replacement})
                summarize(rows, 3, 2)

    def test_sorted_digest_never_replaces_byte_identity(self):
        for row in self.rows:
            row["sortedBodySHA256"] = "a" * 64
        self.assertTrue(summarize(self.rows, 3, 2)["equivalent"])
        for key in ("bodySHA256", "sortedBodySHA256"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                summarize(self.rows[:-1] + [dict(self.rows[-1], **{key: "c" * 64})], 3, 2)
        del self.rows[0]["sortedBodySHA256"]
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)

    def test_wrong_and_changed_are_independent(self):
        self.rows[1]["direct"]["accepted"] = False
        result = summarize(self.rows, 3, 2)
        self.assertFalse(result["accurate"])
        self.assertTrue(result["equivalent"])
        self.assertEqual(result["direct"]["acceptedByPage"], [3, 2])
        self.rows[4]["baselineStable"] = False
        self.assertFalse(summarize(self.rows, 3, 2)["equivalent"])

    def test_reject_mixed_or_inactive_candidates(self):
        for row in self.rows:
            row["direct"]["iq3Rows2Calls"] = 100
        summary = summarize(self.rows, 3, 2)
        self.assertEqual(summary["mode"], "iq3-rows2")
        self.assertEqual(summary["iq3Rows2Calls"], [100] * 6)
        self.rows[1]["direct"]["iq3Rows2Calls"] = 0
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)
        del self.rows[1]["direct"]["iq3Rows2Calls"]
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)

    def controlled(self):
        orders = [["http", "direct", "candidate"], ["candidate", "http", "direct"], ["direct", "candidate", "http"]]
        for row in self.rows:
            del row["directFirst"]
            timings = dict(prompt_n=60, predicted_n=2, cache_n=0, predicted_ms=0.8)
            row["direct"].update(timings=timings, peakRSSBytes=10)
            row.update(executionOrder=orders[row["round"] - 1], candidateLoadMS=30,
                       candidate=dict(elapsedMS=0.9 * row["page"], iq3Rows2Calls=100, accepted=True,
                                      timings=dict(timings, predicted_ms=0.6), peakRSSBytes=11),
                       candidateMatchesDirect=True, candidateMatchesHTTP=True)
            for name in ("http", "direct", "candidate"):
                row[name].update(metric=dict(pageNumberMatches=True, characterErrors=0, rubyExpected=1,
                                             rubyMatched=1, blockTypesMatch=True),
                                 pageChecks=dict(pageNumber="matched", pageTypeMatches=True,
                                                 runningHeadersMatch=True, hasUncertainTexts=False),
                                 continuityMatches=True, illustrationsMatch=True, illustrationDifferences=[])

    def test_two_route_quality_with_an_unparseable_page(self):
        self.controlled()
        for row in self.rows:
            for key in ("candidate", "candidateLoadMS", "candidateMatchesDirect", "candidateMatchesHTTP", "executionOrder"):
                del row[key]
            row["directFirst"] = row["round"] == 2
        self.rows[0]["sameOutput"] = False
        self.rows[0]["direct"] = dict(elapsedMS=1, accepted=False)
        result = summarize(self.rows, 3, 2)
        self.assertEqual(result["direct"]["qualityByPage"][0]["failedChecks"], {"unparseable": 1})
        self.assertEqual(result["http"]["qualityByPage"][0]["failedChecks"], {})
        self.assertNotIn("paired", result)
        self.assertFalse(result["equivalent"] or result["accurate"])

    def test_quality_by_page_keeps_tolerated_and_shared_errors(self):
        self.controlled()
        for name in ("http", "direct", "candidate"):
            item = self.rows[0][name]
            item["pageChecks"]["pageNumber"] = "missing"
            item["metric"].update(pageNumberMatches=False, characterErrors=2)
            self.rows[1][name].update(illustrationsMatch=False, illustrationDifferences=["bounds"], accepted=False)
            item = self.rows[2][name]
            item["pageChecks"]["runningHeadersMatch"] = False
            item.update(continuityMatches=False, accepted=False)
            item = self.rows[4][name]
            item["accepted"] = False
            del item["pageChecks"], item["metric"]
        summary = summarize(self.rows, 3, 2)
        self.assertTrue(summary["equivalent"])
        self.assertFalse(summary["accurate"])
        first, second = summary["candidate"]["qualityByPage"]
        self.assertEqual(first["characterErrors"], [2, 0, None])
        self.assertEqual(first["pageNumber"], {"missing": 1, "matched": 1})
        self.assertEqual(first["failedChecks"], {"continuity": 1, "runningHeaders": 1, "unparseable": 1})
        self.assertEqual(second["illustrationDifferences"], {"bounds": 1})

    def test_continuity_directions_must_agree_with_page_result(self):
        self.controlled()
        for row in self.rows:
            for name in ("http", "direct", "candidate"):
                item = row[name]
                item.update(continuityMatches=False, accepted=False)
                item["pageChecks"].update(fromPreviousMatches=row["page"] == 1, toNextMatches=row["page"] == 2)
        first, second = summarize(self.rows, 3, 2)["http"]["qualityByPage"]
        self.assertEqual(first["failedChecks"], {"continuity": 3, "toNext": 3})
        self.assertEqual(second["failedChecks"], {"continuity": 3, "fromPrevious": 3})
        self.rows[0]["direct"]["continuityMatches"] = True
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)

    def test_pair_within_round_and_exclude_incomparable_work(self):
        self.controlled()
        for row, control, trial in zip(self.rows, [2, 2, 5, 5, 9, 9], [1, 1, 8, 8, 8, 8]):
            row["direct"]["elapsedMS"] = control
            row["candidate"]["elapsedMS"] = trial
        summary = summarize(self.rows, 3, 2)
        self.assertEqual(summary["direct"]["peakRSSBytes"], 10)
        self.assertEqual(summary["paired"]["roundMS"]["savedMS"], [2, -6, 2])
        self.assertAlmostEqual(summary["paired"]["roundMS"]["medianSavedPercent"], 100 / 9)
        self.assertAlmostEqual(summary["paired"]["generationMS"]["medianSavedPercent"], 25)
        self.assertEqual(summary["paired"]["includingLoadMS"]["fasterRounds"], 0)
        self.rows[5]["candidate"]["timings"]["predicted_n"] = 3
        summary = summarize(self.rows, 3, 2)
        self.assertEqual(summary["matchedWorkloads"], 5)
        self.assertNotIn("paired", summary)

    def test_controlled_checks_all_three_runs(self):
        self.controlled()
        result = summarize(self.rows, 3, 2)
        self.assertEqual(result["mode"], "compare-iq3")
        self.assertEqual(result["candidate"]["includingLoadMS"], [32.7] * 3)
        self.assertEqual(result["candidateMatchesDirect"], 6)
        self.rows[0]["candidate"]["accepted"] = False
        result = summarize(self.rows, 3, 2)
        self.assertTrue(result["equivalent"])
        self.assertFalse(result["accurate"])
        self.rows[0].update(candidateMatchesDirect=False, candidateMatchesHTTP=False)
        result = summarize(self.rows, 3, 2)
        self.assertFalse(result["equivalent"])
        self.assertNotIn("paired", result)
        self.assertEqual(result["matchingOutputs"], 5)
        self.assertEqual(result["httpMatchesDirect"], 6)

    def test_reject_invalid_controlled_reports(self):
        self.controlled()
        for change in [dict(executionOrder=["direct", "http", "candidate"]), dict(candidateMatchesHTTP=False),
                       dict(candidateLoadMS=5), dict(directFirst=True), dict(candidateMatchesDirect=1),
                       dict(direct=dict(self.rows[0]["direct"], iq3Rows2Calls=3)),
                       dict(candidate=dict(self.rows[0]["candidate"], iq3Rows2Calls=0))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize([dict(self.rows[0], **change)] + self.rows[1:], 3, 2)
        del self.rows[1]["candidate"]
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)

    def test_reject_mixed_weight_types(self):
        self.controlled()
        for row in self.rows:
            del row["candidate"]["iq3Rows2Calls"]
            row["candidate"]["iq3XXSRows2Calls"] = 40
        summary = summarize(self.rows, 3, 2)
        self.assertEqual(summary["mode"], "compare-iq3-xxs")
        self.assertEqual(summary["iq3XXSRows2Calls"], [40] * 6)
        self.assertNotIn("iq3Rows2Calls", summary)
        self.rows[-1]["candidate"]["iq3Rows2Calls"] = 100
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)
        del self.rows[-1]["candidate"]["iq3XXSRows2Calls"]
        with self.assertRaises(ValueError):
            summarize(self.rows, 3, 2)

    def book_rows(self):
        self.controlled()
        orders = ["spf", "pfs", "fsp", "fps", "sfp", "psf"]
        modes = {"s": ("serial", [1]*6, 60), "p": ("pairs", [2]*3, 51),
                 "f": ("firstThenPairs", [1, 2, 2, 1], 54)}
        rows = []
        for number, order in enumerate(orders, 1):
            for code in order:
                name, groups, total = modes[code]
                pages = [dict(page=i, bodySHA256=str(i)*64, sortedBodySHA256=str(i)*64,
                              measurement=dict(self.rows[0]["direct"])) for i in range(1, 7)]
                rows.append(dict(round=number, schedule=name, groupSizes=groups, pages=pages,
                                 pairedDecodes=[2]*groups.count(2), firstMS=10, totalMS=total,
                                 deliveredMS=[10, 20, 30, 40, 50, total], peakRSSBytes=20, loadMS=5,
                                 matchesInitialSerial=[True]*6))
        return rows

    def test_book_order_and_quality(self):
        rows = self.book_rows()
        result = summarize(rows, 6, 6)
        self.assertEqual(result["paired"]["firstThenPairs"]["totalMS"]["medianSavedPercent"], 10)
        self.assertEqual(result["paired"]["pairs"]["totalMS"]["medianSavedPercent"], 15)
        self.assertEqual(result["paired"]["firstThenPairs"]["medianSavedByPageMS"], [0, 0, 0, 0, 0, 6])
        page = rows[2]["pages"][2]["measurement"]
        page["timings"] = dict(page["timings"], predicted_n=4)
        result = summarize(rows, 6, 6)
        self.assertTrue(result["equivalent"])
        self.assertEqual(result["firstThenPairs"]["tokensByPage"][2]["predicted_n"], [4,2,2,2,2,2])
        rows[2]["pages"][3]["measurement"]["accepted"] = False
        result = summarize(rows, 6, 6)
        self.assertFalse(result["accurate"])
        self.assertEqual(result["firstThenPairs"]["acceptedByPage"][3], 5)
        rows[3]["matchesInitialSerial"][3] = False
        self.assertNotIn("paired", summarize(rows, 6, 6))

    def test_book_rejects_partial_and_mixed_results(self):
        rows = self.book_rows()
        with self.assertRaises(ValueError):
            summarize(rows[:-1], 6, 6)
        for change in [dict(groupSizes=[2]*3), dict(pairedDecodes=[2, 0]), dict(schedule="pairs"),
                       dict(deliveredMS=[10, 20, 30, 29, 40, 54]), dict(totalMS=12), dict(firstMS=11),
                       dict(pages=rows[2]["pages"][::-1]), dict(matchesInitialSerial=[True]*5)]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize(rows[:2] + [dict(rows[2], **change)] + rows[3:], 6, 6)
        rows[-1]["pages"][2]["bodySHA256"] = "b"*64
        with self.assertRaises(ValueError):
            summarize(rows, 6, 6)

    def test_page_pair_uses_delivery_time_and_rejects_missing_work(self):
        self.controlled()
        def result(first, last, total):
            return dict(firstMS=first, totalMS=total, peakRSSBytes=12, loadMS=1,
                        pages=[dict(row["direct"], elapsedMS=ms) for row, ms in zip(self.rows, (first, last))])
        row = dict(round=1, pairFirst=False, pairedDecodes=5, bodySHA256=["a"*64, "b"*64],
                   serial=result(4, 6, 10), pair=result(7, 8, 8), sameOutput=[True, True], baselineStable=[True, True])
        summary = summarize([row], 1, 2)
        self.assertEqual(summary["paired"]["firstMS"]["medianSavedPercent"], -75)
        self.assertEqual(summary["paired"]["totalMS"]["medianSavedPercent"], 20)
        self.assertNotIn("paired", summarize([dict(row, sameOutput=[True, False])], 1, 2))
        for change in [dict(pairFirst=True), dict(pairedDecodes=0), dict(pair=result(7, 8, 15)),
                       dict(bodySHA256=["a"*64]*2), dict(sameOutput=[True])]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize([dict(row, **change)], 1, 2)

        fixed = dict(round=1, fixedFirst=False, stockDecodes=5, fixedDecodes=5, fixedCalls=280,
                     bodySHA256=row["bodySHA256"], baselineStable=[True]*2, sameOutput=[True]*2,
                     stock=result(7, 10, 10), fixed=result(6, 8, 8))
        summary = summarize([fixed], 1, 2)
        self.assertEqual(summary["mode"], "compare-fixed-s")
        self.assertEqual(summary["paired"]["totalMS"]["medianSavedPercent"], 20)
        self.assertNotIn("paired", summarize([dict(fixed, baselineStable=[True]*2, sameOutput=[False]*2)], 1, 2))
        aa = dict(fixed, experiment="compare-aa", fixedCalls=0)
        second = dict(aa, round=2, fixedFirst=True)
        aa_summary = summarize([aa, second], 2, 2)
        self.assertEqual(aa_summary["mode"], "compare-aa")
        self.assertTrue(aa_summary["sameWork"])
        swapped = dict(second, stock=aa["fixed"], fixed=aa["stock"])
        differences = summarize([aa, swapped], 2, 2)["paired"]["totalMS"]
        self.assertEqual(differences["medianSavedMS"], 0)
        self.assertEqual(differences["medianAbsolutePercent"], 22.5)
        self.assertEqual(differences["medianAfterFirstRoundPercent"], -25)
        for key in ("generation1MS", "generation2MS", "loadMS"):
            self.assertEqual(aa_summary["paired"][key]["savedMS"], [0, 0])
        self.assertNotIn("paired", summarize([dict(aa, fixedDecodes=6)], 1, 2))
        for change in [dict(experiment="compare-fixed-s", fixedCalls=280), dict(fixedCalls=1)]:
            with self.assertRaises(ValueError):
                summarize([aa, dict(second, **change)], 2, 2)
        for change in [dict(fixedCalls=0), dict(fixedCalls=279), dict(stockDecodes=0), dict(fixedFirst=True),
                       dict(stock=result(7, 10, 17)), dict(fixed=result(6, 8, 14))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                summarize([dict(fixed, **change)], 1, 2)

    def test_pair_profile_keeps_function_sequences_and_separate_phases(self):
        def sample(width):
            group = dict(op="MUL_MAT", sourceType="iq3_xxs", lhs=[256, 16, 1, 1], rhs=[256, width, 1, 1],
                         functions=["kernel_a", "kernel_b"], matrixBytes=1568, calls=6, nodes=1, gpuMS=12)
            return dict(afterTokens=8, samples=3, invalidTimestamps=0, groups=[group])
        row = dict(profile=dict(both=sample(2), tail=sample(1), tailDecodes=41), pairedDecodes=45,
                   sameOutput=[True]*2, accepted=[True, False], generatedTokens=[88, 46], bodySHA256=["a"*64,"b"*64])
        result = summarize([row], 1, 2)
        self.assertTrue(result["equivalent"] and not result["accurate"])
        self.assertEqual(result["both"]["dispatches"], 12)
        self.assertEqual(result["both"]["matrixBytesPerStep"], 3136)
        self.assertEqual(result["both"]["meanStepMS"], 4)
        self.assertEqual(result["tail"]["sampledSteps"], [9,25,41])
        self.assertNotIn("paired", result)
        for profile in [dict(both=sample(1)), dict(tail=sample(2)), dict(tailDecodes=40)]:
            with self.assertRaises(ValueError):
                summarize([dict(row, profile=dict(row["profile"], **profile))], 1, 2)
        row["profile"]["both"]["groups"][0]["functions"] = ["untrusted text"]
        with self.assertRaises(ValueError):
            summarize([row], 1, 2)

    def test_gpu_diagnostic_never_scores_latency_or_echoes_content(self):
        group = dict(op="MUL_MAT", sourceType="iq3_s", lhs=[4, 8, 1, 1], rhs=[4, 1, 1, 1],
                     nodes=1, calls=3, gpuMS=2, content="private")
        sample = dict(afterTokens=8, invalidTimestamps=0, groups=[
            group, dict(group, gpuMS=4, lhs=[4, 6, 1, 1]), dict(group, op="ADD", gpuMS=1)])
        self.rows[0]["direct"]["metal"] = sample
        result = summarize(self.rows[:1], 1, 1)
        self.assertNotIn("roundMS", result["http"])
        self.assertNotIn("pageStats", result["direct"])
        self.assertNotIn("private", json.dumps(result))
        ranked = result["samples"][0]
        self.assertEqual(ranked["byOpAndTypeMS"]["MUL_MAT/iq3_s"], 6)
        self.assertEqual(ranked["groups"][0]["gpuMS"], 4)
        self.assertEqual(ranked["sampledMS"], 7)
        sample["invalidTimestamps"] = 1
        with self.assertRaises(ValueError):
            summarize(self.rows[:1], 1, 1)


if __name__ == "__main__":
    unittest.main()
