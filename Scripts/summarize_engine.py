#!/usr/bin/env python3
"""Summarize one complete compare-engine invocation, without printing OCR content."""
import argparse
import json
import math
import re
import statistics
import sys
from collections import Counter
from pathlib import Path


CONTROLLED_ORDERS = (
    ["http", "direct", "candidate"], ["candidate", "http", "direct"], ["direct", "candidate", "http"],
    ["http", "candidate", "direct"], ["direct", "http", "candidate"], ["candidate", "direct", "http"],
)
CONTROLLED_FIELDS = {"executionOrder", "candidate", "candidateLoadMS",
                     "candidateMatchesDirect", "candidateMatchesHTTP"}
DISPATCH_FIELDS = {"iq3Rows2Calls", "iq3XXSRows2Calls"}


def require(condition):
    if not condition:
        raise ValueError("inconsistent comparison")


def positive(value):
    require(type(value) in (int, float) and math.isfinite(value) and value > 0)
    return value


def distribution(values):
    ordered = sorted(values)
    return dict(minMS=ordered[0], medianMS=statistics.median(ordered),
                p95MS=ordered[math.ceil(0.95 * len(ordered)) - 1], maxMS=ordered[-1])


def paired_stats(control, experiment):
    # Pair within a round. Taking the ratio of two independent medians can
    # discard order effects or report a difference from unrelated rounds.
    savings = [a - b for a, b in zip(control, experiment)]
    percent = [100 * saved / elapsed for saved, elapsed in zip(savings, control)]
    return dict(savedMS=savings, savedPercent=percent, medianSavedPercent=statistics.median(percent),
                fasterRounds=sum(saved > 0 for saved in savings))


def add_controlled_stats(summary, rows, runs):
    def workload(timing):
        values = tuple(timing[key] for key in ("prompt_n", "predicted_n", "cache_n"))
        require(all(type(n) is int and n >= 0 for n in values))
        return values

    for name in ("direct", "candidate"):
        times = [sum(positive(r[name]["timings"]["predicted_ms"]) for r in run) for run in runs]
        summary[name]["generationMS"] = times
        summary[name]["peakRSSBytes"] = max(positive(row[name]["peakRSSBytes"]) for row in rows)
    summary["matchedWorkloads"] = sum(
        workload(row["direct"]["timings"]) == workload(row["candidate"]["timings"]) for row in rows)
    if summary["equivalent"] and summary["matchedWorkloads"] == len(rows):
        summary["paired"] = {
            key: paired_stats(summary["direct"][key], summary["candidate"][key])
            for key in ("generationMS", "roundMS", "includingLoadMS")
        }


def page_quality(measurements):
    # Reference checks are independent of both HTTP parity and the corpus's
    # error tolerance. For example, a missing number can still pass.
    counts = Counter()
    numbers, illustrations = Counter(), Counter()
    errors, missed_ruby = [], []
    for item in measurements:
        if "metric" not in item:
            require(not item["accepted"] and "pageChecks" not in item)
            counts["unparseable"] += 1
            errors.append(None)
            missed_ruby.append(None)
            continue
        metric, checks = item["metric"], item["pageChecks"]
        number = checks["pageNumber"]
        require(number in ("matched", "missing", "unexpected", "wrong"))
        require(metric["pageNumberMatches"] is (number == "matched"))
        numbers[number] += 1
        for key in ("characterErrors", "rubyExpected", "rubyMatched"):
            require(type(metric[key]) is int and metric[key] >= 0)
        require(metric["rubyExpected"] >= metric["rubyMatched"])
        errors.append(metric["characterErrors"])
        missed_ruby.append(metric["rubyExpected"] - metric["rubyMatched"])
        for key, value, expected in (("blockTypes", metric["blockTypesMatch"], True),
                                     ("pageType", checks["pageTypeMatches"], True),
                                     ("runningHeaders", checks["runningHeadersMatch"], True),
                                     ("uncertainTexts", checks["hasUncertainTexts"], False),
                                     ("continuity", item["continuityMatches"], True)):
            require(type(value) is bool)
            if value != expected:
                counts[key] += 1
        if "fromPreviousMatches" in checks or "toNextMatches" in checks:
            start, end = checks["fromPreviousMatches"], checks["toNextMatches"]
            require(type(start) is bool and type(end) is bool)
            require(item["continuityMatches"] is (start and end))
            if not start:
                counts["fromPrevious"] += 1
            if not end:
                counts["toNext"] += 1
        fields = item["illustrationDifferences"]
        require(isinstance(fields, list) and item["illustrationsMatch"] is (not fields))
        require(set(fields) <= {"missingArray", "count", "bounds", "beforeBlock", "description"})
        illustrations.update(sorted(set(fields)))
    return dict(characterErrors=errors, missedRuby=missed_ruby, pageNumber=dict(numbers),
                failedChecks=dict(counts), illustrationDifferences=dict(illustrations))


def summarize_repack(rows, rounds, pages):
    require(1 <= rounds <= 100 and len(rows) == 2*rounds and pages in (2, 6))
    hashes = rows[0]["bodySHA256"]
    require(len(set(hashes)) == len(hashes) == pages)
    require(all(re.fullmatch("[a-f0-9]{64}", h) for h in hashes))
    work = []
    equivalent = accurate = True
    for i, row in enumerate(rows):
        require(row["round"] == i//2 + 1 and row["packed"] is (i % 4 in (1, 2)))
        require(row["bodySHA256"] == hashes and row["audit"] is False)
        require("mmaCalls" not in row and "singleCalls" not in row)
        require(len(row["deliveredMS"]) == len(row["pages"]) == len(row["sameOutput"]) == pages)
        require(all(type(x) is bool for x in row["sameOutput"]))
        require(i or all(row["sameOutput"]))
        equivalent &= all(row["sameOutput"])
        require(len(row["pairedDecodes"]) == len(row["pairImageMS"]) == pages//2)
        require(all(type(n) is int and n > 0 for n in row["pairedDecodes"]))
        require(type(row["pressureWarning"]) is bool)
        require(row["deliveredMS"] == sorted(row["deliveredMS"]))
        require(positive(row["loadMS"]) > row["packMS"])
        require(row["packMS"] > 0 if row["packed"] else row["packMS"] == 0)
        for ms in row["pairImageMS"] + row["deliveredMS"] + [row["peakRSSBytes"]]:
            positive(ms)
        for page in row["pages"]:
            require(type(page["accepted"]) is bool and "metal" not in page)
            accurate &= page["accepted"]
            positive(page["timings"]["prompt_ms"])
            positive(page["timings"]["predicted_ms"])
        tokens = tuple(p["timings"][k] for p in row["pages"] for k in ("prompt_n", "cache_n", "predicted_n"))
        require(all(type(n) is int and n >= 0 for n in tokens))
        work.append((tokens, tuple(row["pairedDecodes"])))
    summary = dict(mode="compare-repack", equivalent=equivalent, accurate=accurate,
                   sameWork=len(set(work)) == 1, rounds=rounds, pages=pages)
    for packed, name in enumerate(("stock", "packed")):
        runs = [r for r in rows if r["packed"] == packed]
        metrics = {k: [r[k] for r in runs] for k in ("loadMS", "packMS", "peakRSSBytes", "pressureWarning")}
        metrics["imageMS"] = [sum(r["pairImageMS"]) for r in runs]
        metrics["totalMS"] = [r["deliveredMS"][-1] for r in runs]
        metrics["includingLoadMS"] = [r["loadMS"] + r["deliveredMS"][-1] for r in runs]
        for i in range(pages):
            metrics[f"delivery{i+1}MS"] = [r["deliveredMS"][i] for r in runs]
            for key in ("prompt_ms", "predicted_ms"):
                metrics[f"{key}_{i+1}MS"] = [r["pages"][i]["timings"][key] for r in runs]
        summary[name] = metrics
    if equivalent and summary["sameWork"]:
        summary["paired"] = {k: paired_stats(values, summary["packed"][k])
                             for k, values in summary["stock"].items() if k.endswith("MS") and k != "packMS"}
    return summary


def summarize_pairs(rows, rounds):
    require(len(rows) == rounds)
    fixed = "fixedFirst" in rows[0]
    default = "compare-fixed-s" if fixed else "compare-pair"
    mode = rows[0].get("experiment", default)
    require(mode == default or (fixed and mode == "compare-aa"))
    aa = mode == "compare-aa"
    control, candidate = ("stock", "fixed") if fixed else ("serial", "pair")
    first = rows[0]["bodySHA256"]
    require(isinstance(first, list) and len(first) == 2 and first[0] != first[1])
    require(all(re.fullmatch("[0-9a-f]{64}", digest) for digest in first))
    equivalent, accurate = True, True
    for i, row in enumerate(rows):
        require(row.get("experiment", default) == mode)
        require(row["round"] == i + 1 and row["fixedFirst" if fixed else "pairFirst"] is bool(i % 2))
        require(row["bodySHA256"] == first)
        counts = ("stockDecodes", "fixedDecodes") if fixed else ("pairedDecodes",)
        for key in counts:
            require(type(row[key]) is int and row[key] > 0)
        if fixed:
            require(type(row["fixedCalls"]) is int)
            require(row["fixedCalls"] == (0 if aa else 56 * row["fixedDecodes"]))
        for key in ("baselineStable", "sameOutput"):
            flags = row[key]
            require(isinstance(flags, list) and len(flags) == 2 and all(type(v) is bool for v in flags))
            equivalent &= all(flags)
        require(i or all(row["baselineStable"]))
        for name in (control, candidate):
            run = row[name]
            require(positive(run["firstMS"]) <= positive(run["totalMS"]))
            positive(run["loadMS"])
            positive(run["peakRSSBytes"])
            require(len(run["pages"]) == 2)
            for page in run["pages"]:
                require(type(page["accepted"]) is bool)
                accurate &= page["accepted"]
                require(not DISPATCH_FIELDS.intersection(page) and "metal" not in page)
            a, b = [positive(p["elapsedMS"]) for p in run["pages"]]
            require(a == run["firstMS"] and run["totalMS"] == (a + b if name == "serial" else b))
    summary = dict(mode=mode,
                   rounds=rounds, pages=2, equivalent=equivalent, accurate=accurate)
    for key in counts + (("fixedCalls",) if fixed else ()):
        summary[key] = [r[key] for r in rows]
    for name in (control, candidate):
        runs = [row[name] for row in rows]
        summary[name] = dict(firstMS=[r["firstMS"] for r in runs], totalMS=[r["totalMS"] for r in runs],
                             includingLoadMS=[r["totalMS"] + r["loadMS"] for r in runs],
                             peakRSSBytes=max(r["peakRSSBytes"] for r in runs),
                             qualityByPage=[page_quality([r["pages"][p] for r in runs]) for p in range(2)])
    metrics = ["firstMS", "totalMS", "includingLoadMS"]
    if aa:
        metrics.extend(["loadMS", "generation1MS", "generation2MS"])
        work = []
        for name in (control, candidate):
            runs = [row[name] for row in rows]
            summary[name]["loadMS"] = [r["loadMS"] for r in runs]
            for i in range(2):
                timings = [r["pages"][i]["timings"] for r in runs]
                summary[name][f"generation{i+1}MS"] = [positive(t["predicted_ms"]) for t in timings]
            for row, run in zip(rows, runs):
                tokens = tuple(p["timings"][k] for p in run["pages"]
                               for k in ("prompt_n", "cache_n", "predicted_n"))
                require(all(type(n) is int and n >= 0 for n in tokens))
                work.append((tokens, row[name + "Decodes"]))
        summary["sameWork"] = len(set(work)) == 1
        if not summary["sameWork"]:
            return summary
    # The serial comparison has different cache reuse. Keep its metrics end-to-end.
    if equivalent:
        summary["paired"] = {key: paired_stats(summary[control][key], summary[candidate][key])
                             for key in metrics}
        if aa:
            for stats in summary["paired"].values():
                stats["medianSavedMS"] = statistics.median(stats["savedMS"])
                stats["medianAbsolutePercent"] = statistics.median(map(abs, stats["savedPercent"]))
                if rounds > 1:
                    stats["medianAfterFirstRoundPercent"] = statistics.median(stats["savedPercent"][1:])
    return summary


BOOK_GROUPS = {"serial": [1]*6, "pairs": [2, 2, 2], "firstThenPairs": [1, 2, 2, 1]}


def summarize_book(rows, rounds):
    require(len(rows) == 3 * rounds)
    runs = {name: [] for name in BOOK_GROUPS}
    first = rows[0]["pages"]
    require(len(first) == 6 and len({p["sortedBodySHA256"] for p in first}) == 6)
    for index, row in enumerate(rows):
        cycle, position = divmod(index, 3)
        order = list(runs)
        offset = cycle % 3
        order = order[offset:] + order[:offset]
        if cycle // 3 % 2:
            order.reverse()
        name = order[position]
        require(row["round"] == cycle + 1 and row["schedule"] == name)
        groups = BOOK_GROUPS[name]
        require(row["groupSizes"] == groups and len(row["pairedDecodes"]) == groups.count(2))
        require(all(type(n) is int and n > 0 for n in row["pairedDecodes"]))
        flags = row["matchesInitialSerial"]
        require(len(flags) == 6 and all(type(flag) is bool for flag in flags))
        require(index > 0 or all(flags))
        times = row["deliveredMS"]
        require(len(times) == 6 and all(positive(t) for t in times) and times == sorted(times))
        require(times[0] == row["firstMS"] and times[-1] == row["totalMS"])
        positive(row["loadMS"])
        positive(row["peakRSSBytes"])
        require(len(row["pages"]) == 6)
        for i, page in enumerate(row["pages"]):
            require(page["page"] == i + 1)
            for key in ("bodySHA256", "sortedBodySHA256"):
                require(page[key] == first[i][key] and re.fullmatch("[0-9a-f]{64}", page[key]))
            m = page["measurement"]
            require(type(m["accepted"]) is bool and not DISPATCH_FIELDS.intersection(m) and "metal" not in m)
            require(m["peakRSSBytes"] <= row["peakRSSBytes"])
            for key in ("prompt_n", "cache_n", "predicted_n"):
                value = m["timings"][key]
                require(type(value) is int and value >= 0)
        runs[name].append(row)

    summary = dict(mode="compare-book", rounds=rounds, pages=6, equivalent=True, accurate=True)
    for name, trials in runs.items():
        matches = [sum(t["matchesInitialSerial"][p] for t in trials) for p in range(6)]
        scores = [[t["pages"][p]["measurement"] for t in trials] for p in range(6)]
        accepted = [sum(m["accepted"] for m in page) for page in scores]
        summary["equivalent"] &= min(matches) == rounds
        summary["accurate"] &= min(accepted) == rounds
        # The same final message can take different numbers of generated tokens.
        # Keep those differences visible alongside the wall-clock comparison.
        by_page = [list(times) for times in zip(*(t["deliveredMS"] for t in trials))]
        summary[name] = dict(firstMS=[r["firstMS"] for r in trials], totalMS=[r["totalMS"] for r in trials],
                             deliveredByPageMS=by_page,
                             tokensByPage=[{key: [m["timings"][key] for m in page]
                                            for key in ("prompt_n", "cache_n", "predicted_n")} for page in scores],
                             includingLoadMS=[r["totalMS"] + r["loadMS"] for r in trials],
                             peakRSSBytes=max(r["peakRSSBytes"] for r in trials),
                             pairedDecodes=[r["pairedDecodes"] for r in trials],
                             matchesByPage=matches, acceptedByPage=accepted,
                             qualityByPage=[page_quality(page) for page in scores])
    if summary["equivalent"]:
        summary["paired"] = {name: {key: paired_stats(summary["serial"][key], summary[name][key])
                                    for key in ("firstMS", "totalMS", "includingLoadMS")}
                             for name in ("pairs", "firstThenPairs")}
        for name, result in summary["paired"].items():
            result["medianSavedByPageMS"] = [
                statistics.median(a - b for a, b in zip(control, trial))
                for control, trial in zip(summary["serial"]["deliveredByPageMS"], summary[name]["deliveredByPageMS"])]
    return summary


def summarize_pair_profile(row):
    for key in ("sameOutput", "accepted"):
        require(len(row[key]) == 2 and all(type(flag) is bool for flag in row[key]))
    require(len(row["bodySHA256"]) == 2 and len(set(row["bodySHA256"])) == 2)
    require(all(re.fullmatch("[0-9a-f]{64}", h) for h in row["bodySHA256"]))
    require(len(row["generatedTokens"]) == 2 and all(type(n) is int and n > 0 for n in row["generatedTokens"]))
    profile = row["profile"]
    summary = dict(mode="profile-pair", equivalent=all(row["sameOutput"]), accurate=all(row["accepted"]),
                   generatedTokens=row["generatedTokens"])
    for phase, count, width in (("both", row["pairedDecodes"], 2), ("tail", profile["tailDecodes"], 1)):
        require(type(count) is int and count >= 9)
        sample = profile[phase]
        steps = [n for n in (9, 25, 41) if n <= count]
        require(type(sample["samples"]) is int and sample["samples"] == len(steps))
        result = rank_sample(sample)
        matrices = [g for g in result["groups"] if g["op"] == "MUL_MAT"]
        require(matrices and all(g["rhs"][1] == width and g["matrixBytes"] > 0 and
                                 g["functions"] and "unknown" not in g["functions"] for g in matrices))
        result.update(decodeSteps=count, sampledSteps=steps, tokensPerStep=width,
                      meanStepMS=result["sampledMS"]/len(steps),
                      matrixMS=sum(g["gpuMS"] for g in matrices),
                      matrixBytesPerStep=sum(g["calls"]*g["matrixBytes"] for g in matrices)/len(steps),
                      dispatches=sum(g["calls"]*len(g["functions"]) for g in result["groups"]))
        summary[phase] = result
    return summary


def summarize_cpu(rows, rounds, pages):
    require(1 <= rounds <= 100 and pages > 0)
    names = ["stock", "firstLayer"]
    include_projector = rows[0].get("includeProjector", False)
    require(type(include_projector) is bool)
    require(all(r.get("includeProjector", False) is include_projector for r in rows))
    if include_projector:
        names.append("projector")
    require(len(rows) == rounds * len(names))
    digests = rows[0]["bodySHA256"]
    require(len(digests) == pages and all(re.fullmatch("[0-9a-f]{64}", d) for d in digests))
    summary = dict(mode="compare-cpu-all" if include_projector else "compare-cpu", rounds=rounds, pages=pages, equivalent=True, accurate=True)
    by_mode = {name: [] for name in names}
    threads = None
    for index, run in enumerate(rows):
        cycle, position = divmod(index, len(names))
        name = run["variant"]
        require(run["round"] == cycle + 1 and run["bodySHA256"] == digests)
        require(name == names[(cycle + position) % len(names)])
        placement = run["placement"]
        require(placement["layers"] == 52 and placement["gpuOutput"] is True)
        require(placement["cpuLayers"] == ([0] if name == "firstLayer" else []))
        require(placement["gpuProjector"] is (name != "projector"))
        counts = (placement["threads"], placement["batchThreads"])
        require(all(type(n) is int and n > 0 for n in counts))
        require(threads is None or counts == threads)
        threads = counts
        same = run["sameOutput"]
        require(isinstance(same, list) and len(same) == pages and all(type(v) is bool for v in same))
        require(index or all(same))
        summary["equivalent"] &= all(same)
        require(len(run["pages"]) == len(run["cpuMS"]) == pages)
        for p in run["pages"]:
            require(type(p["accepted"]) is bool and p["imageEncodeCalls"] > 0)
            summary["accurate"] &= p["accepted"]
            for key in ("predicted_n", "prompt_n", "cache_n"):
                require(type(p["timings"][key]) is int and p["timings"][key] >= 0)
            require(p["timings"]["predicted_n"] > 0)
        by_mode[name].append(run)

    for name, runs in by_mode.items():
        wall = [sum(positive(p["elapsedMS"]) for p in r["pages"]) for r in runs]
        cpu = [sum(positive(v) for v in r["cpuMS"]) for r in runs]
        summary[name] = dict(
            placement=runs[0]["placement"], roundMS=wall, cpuMS=cpu,
            meanCores=[c/w for c, w in zip(cpu, wall)],
            includingLoadMS=[w + positive(r["loadMS"]) for w, r in zip(wall, runs)],
            peakRSSBytes=max(positive(p["peakRSSBytes"]) for r in runs for p in r["pages"]),
            imageMS=[sum(positive(p["imageEncodeMS"]) for p in r["pages"]) for r in runs],
            generationMS=[sum(positive(p["timings"]["predicted_ms"]) for p in r["pages"]) for r in runs],
            tokens=[[p["timings"]["predicted_n"] for p in r["pages"]] for r in runs],
            generationMSPerToken=[sum(p["timings"]["predicted_ms"] for p in r["pages"]) /
                                  sum(p["timings"]["predicted_n"] for p in r["pages"]) for r in runs],
            pageMS=[[p["elapsedMS"] for p in r["pages"]] for r in runs],
            qualityByPage=[page_quality([r["pages"][j] for r in runs]) for j in range(pages)])
    # Identical final text can mask a different amount of internal generation.
    # Preserve comparable pages without inferring a whole-run speedup.
    def workload(p):
        return tuple(p["timings"][k] for k in ("prompt_n", "cache_n", "predicted_n"))

    summary["paired"] = {}
    summary["matchedPages"] = {}
    for name in names[1:]:
        matched = {}
        for j in range(pages):
            if all(a["sameOutput"][j] and b["sameOutput"][j] and workload(a["pages"][j]) == workload(b["pages"][j])
                   for a, b in zip(by_mode["stock"], by_mode[name])):
                matched[str(j+1)] = paired_stats([r["pages"][j]["elapsedMS"] for r in by_mode["stock"]],
                                                 [r["pages"][j]["elapsedMS"] for r in by_mode[name]])
        summary["matchedPages"][name] = matched
        if len(matched) == pages:
            summary["paired"][name] = {
                key: paired_stats(summary["stock"][key], summary[name][key])
                for key in ("roundMS", "includingLoadMS", "cpuMS", "imageMS", "generationMS")}
    return summary


def summarize_prefetch(rows, rounds, pages):
    require(1 <= rounds <= 100 and pages >= 2 and len(rows) == 2 * rounds)
    stages = ("metadata", "loadAndResize", "cropAndRotate", "jpeg", "base64", "assemble")
    summary = dict(mode="compare-prefetch", rounds=rounds, pages=pages, equivalent=True, accurate=True)
    trials = {"serial": [], "prefetch": []}
    identity = workload = None
    comparable = True

    def nonnegative(x):
        require(type(x) in (float, int) and math.isfinite(x) and x >= 0)
        return x

    for index, row in enumerate(rows):
        cycle, position = divmod(index, 2)
        require(row["round"] == cycle+1 and row["prefetch"] is bool((cycle+position) % 2))
        require(len(row["pages"]) == len(row["samples"]) == len(row["deliveredMS"]) == len(row["sameOutput"]) == pages)
        require(all(type(x) is bool for x in row["sameOutput"]))
        require(index or all(row["sameOutput"]))
        summary["equivalent"] &= all(row["sameOutput"])
        current = [(s["bodySHA256"], positive(s["bytes"])) for s in row["samples"]]
        require(all(re.fullmatch("[0-9a-f]{64}", digest) for digest, _ in current))
        require(identity is None or current == identity)
        identity = current
        tokens = []
        last = 0
        for j, (p, sample, delivered) in enumerate(zip(row["pages"], row["samples"], row["deliveredMS"])):
            require(type(p["accepted"]) is bool)
            summary["accurate"] &= p["accepted"]
            counts = tuple(p["timings"][key] for key in ("prompt_n", "cache_n", "predicted_n"))
            require(all(type(x) is int and x >= 0 for x in counts))
            tokens.append(counts)
            prepare = positive(sample["prepareMS"])
            wait = nonnegative(sample["waitMS"])
            overlap = nonnegative(sample["overlapMS"])
            gpu = nonnegative(sample["gpuOverlapMS"])
            require(gpu <= overlap + 0.001 and overlap <= prepare + 0.001)
            if not j or not row["prefetch"]:
                require(gpu == overlap == 0)
            require(sum(nonnegative(sample["stageMS"][key]) for key in stages) <= prepare + 0.001)
            require(positive(delivered) + 0.1 >= last + wait + positive(p["elapsedMS"]))
            last = delivered
        if workload is None:
            workload = tokens
        comparable &= workload == tokens
        trials["prefetch" if row["prefetch"] else "serial"].append(row)

    for name, runs in trials.items():
        samples = [s for r in runs for s in r["samples"][1:]]
        summary[name] = dict(
            firstMS=[r["deliveredMS"][0] for r in runs],
            totalMS=[r["deliveredMS"][-1] for r in runs],
            includingLoadMS=[positive(r["loadMS"]) + r["deliveredMS"][-1] for r in runs],
            nextWaitMS=[sum(s["waitMS"] for s in r["samples"][1:]) for r in runs],
            nextPrepareMS=[sum(s["prepareMS"] for s in r["samples"][1:]) for r in runs],
            nextStageMedianMS={k: statistics.median(s["stageMS"][k] for s in samples) for k in stages},
            overlapMS=[sum(s["overlapMS"] for s in r["samples"][1:]) for r in runs],
            gpuOverlapMS=[sum(s["gpuOverlapMS"] for s in r["samples"][1:]) for r in runs],
            gpuOverlapPages=sum(s["gpuOverlapMS"] > 0 for s in samples),
            maxNextBodyBytes=max(s["bytes"] for s in samples),
            peakRSSBytes=max(positive(p["peakRSSBytes"]) for r in runs for p in r["pages"]),
            qualityByPage=[page_quality([r["pages"][j] for r in runs]) for j in range(pages)])
    summary["cliPeakRSSBytes"] = max(positive(r["cliPeakRSSBytes"]) for r in rows)
    summary["sameWorkload"] = comparable
    if comparable and summary["equivalent"]:
        summary["paired"] = {k: paired_stats(summary["serial"][k], summary["prefetch"][k])
                             for k in ("firstMS", "totalMS", "includingLoadMS", "nextWaitMS")}
    return summary


def summarize(rows, rounds, pages):
    if rows and "prefetch" in rows[0]:
        return summarize_prefetch(rows, rounds, pages)
    if rows and "placement" in rows[0]:
        return summarize_cpu(rows, rounds, pages)
    if rows and "profile" in rows[0]:
        require(len(rows) == rounds == 1 and pages == 2)
        return summarize_pair_profile(rows[0])
    if rows and "packed" in rows[0]:
        return summarize_repack(rows, rounds, pages)
    if rows and "schedule" in rows[0]:
        require(1 <= rounds <= 100 and pages == 6)
        return summarize_book(rows, rounds)
    if rows and ("pairedDecodes" in rows[0] or "fixedFirst" in rows[0]):
        require(1 <= rounds <= 100 and pages == 2)
        return summarize_pairs(rows, rounds)
    require(1 <= rounds <= 100 and pages > 0 and len(rows) == rounds * pages)
    controlled = "candidate" in rows[0]
    backends = ("http", "direct", "candidate") if controlled else ("http", "direct")
    profiled = "metal" in rows[0]["direct"]
    candidate = "iq3Rows2Calls" in rows[0]["direct"]
    require(sum((profiled, candidate, controlled)) <= 1)
    dispatch = "iq3XXSRows2Calls" if controlled and "iq3XXSRows2Calls" in rows[0]["candidate"] else "iq3Rows2Calls"
    route = "candidate" if controlled else "direct"
    runs = []
    equivalent, accurate = True, True
    matches = 0
    for index, row in enumerate(rows):
        cycle, page = divmod(index, pages)
        first = rows[page]
        require(row["round"] == cycle + 1 and row["page"] == page + 1)
        if controlled:
            require(CONTROLLED_FIELDS <= row.keys() and "directFirst" not in row)
            require(row["executionOrder"] == CONTROLLED_ORDERS[cycle % len(CONTROLLED_ORDERS)])
            require("metal" not in row["candidate"])
        else:
            require(CONTROLLED_FIELDS.isdisjoint(row))
            require(row["directFirst"] is (cycle % 2 == 1))
        require(row["fixture"] == first["fixture"] and row["bodySHA256"] == first["bodySHA256"])
        require(re.fullmatch("[0-9a-f]{64}", row["bodySHA256"]))
        if "sortedBodySHA256" in rows[0] or "sortedBodySHA256" in row:
            require("sortedBodySHA256" in rows[0] and "sortedBodySHA256" in row)
            require(row["sortedBodySHA256"] == first["sortedBodySHA256"])
            require(re.fullmatch("[0-9a-f]{64}", row["sortedBodySHA256"]))
        require(("metal" in row["direct"]) == profiled and "metal" not in row["http"])
        for name in backends:
            expected = {dispatch} if (candidate or controlled) and name == route else set()
            require(DISPATCH_FIELDS.intersection(row[name]) == expected)
        if candidate or controlled:
            calls = row[route][dispatch]
            require(type(calls) is int and calls > 0)
        require(type(row["sameOutput"]) is bool)
        require(type(row.get("baselineStable")) is bool if cycle else "baselineStable" not in row)
        same = row["sameOutput"]
        if controlled:
            flags = [same, row["candidateMatchesDirect"], row["candidateMatchesHTTP"]]
            # Exact equality is transitive. Exactly two matches are impossible.
            require(all(type(flag) is bool for flag in flags) and sum(flags) != 2)
            same = all(flags)
        matches += same
        equivalent &= same and row.get("baselineStable", True)
        for backend in backends:
            require(type(row[backend]["accepted"]) is bool)
            accurate &= row[backend]["accepted"]
            positive(row[backend]["elapsedMS"])
            load = backend + "LoadMS"
            require(positive(row[load]) == rows[cycle * pages][load])
        if not page:
            runs.append(rows[index:index + pages])

    summary = dict(rounds=rounds, pages=pages, equivalent=equivalent, accurate=accurate,
                   matchingOutputs=matches,
                   changedBaselines=sum(r.get("baselineStable") is False for r in rows),
                   mode="metal" if profiled else "iq3-rows2" if candidate else "comparison")
    if controlled:
        mode = "compare-iq3-xxs" if dispatch == "iq3XXSRows2Calls" else "compare-iq3"
        summary.update(mode=mode, candidateMatchesDirect=sum(r["candidateMatchesDirect"] for r in rows),
                       candidateMatchesHTTP=sum(r["candidateMatchesHTTP"] for r in rows),
                       httpMatchesDirect=sum(r["sameOutput"] for r in rows))
    if candidate or controlled:
        summary[dispatch] = [row[route][dispatch] for row in rows]
    for backend in backends:
        result = dict(acceptedByPage=[sum(run[p][backend]["accepted"] for run in runs) for p in range(pages)])
        if not profiled:
            durations = [sum(row[backend]["elapsedMS"] for row in run) for run in runs]
            totals = [duration + run[0][backend + "LoadMS"] for duration, run in zip(durations, runs)]
            result.update(roundMS=durations, includingLoadMS=totals, roundStats=distribution(durations),
                          includingLoadStats=distribution(totals),
                          pageStats=[distribution(run[p][backend]["elapsedMS"] for run in runs) for p in range(pages)])
        summary[backend] = result
    if profiled:
        summary["samples"] = [rank_sample(row["direct"]["metal"]) for row in rows]
    # Older two-route logs may predate pageChecks. If present, validate both
    # routes, even when only one of them produced parseable OCR.
    if controlled or any("pageChecks" in row[name] for row in rows for name in backends):
        for name in backends:
            summary[name]["qualityByPage"] = [
                page_quality([run[page][name] for run in runs]) for page in range(pages)]
    if controlled:
        add_controlled_stats(summary, rows, runs)
    return summary


def rank_sample(sample):
    require(sample["afterTokens"] == 8 and sample["invalidTimestamps"] == 0 and sample["groups"])
    groups = []
    totals = {}
    for group in sample["groups"]:
        op, source = group["op"], group["sourceType"]
        require(re.fullmatch("[A-Za-z0-9_]+", op) and re.fullmatch("[A-Za-z0-9_]+", source))
        duration = positive(group["gpuMS"])
        for name in ("lhs", "rhs"):
            shape = group[name]
            require(len(shape) == 4 and all(type(n) is int and n >= 0 for n in shape))
        for name in ("calls", "nodes"):
            require(type(group[name]) is int and group[name] > 0)
        groups.append({key: group[key] for key in ("op", "sourceType", "lhs", "rhs", "nodes", "calls", "gpuMS")})
        if "functions" in group or "matrixBytes" in group:
            names, size = group["functions"], group["matrixBytes"]
            require(isinstance(names, list) and all(re.fullmatch("[A-Za-z0-9_]+", n) for n in names))
            require(type(size) is int and size >= 0)
            groups[-1].update(functions=names, matrixBytes=size)
        key = op + "/" + source
        totals[key] = totals.get(key, 0) + duration
    return dict(sampledMS=sum(totals.values()),
                byOpAndTypeMS=dict(sorted(totals.items(), key=lambda item: -item[1])),
                groups=sorted(groups, key=lambda item: -item["gpuMS"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--rounds", type=int, required=True)
    parser.add_argument("--pages", type=int, required=True)
    args = parser.parse_args()
    try:
        with args.report.open(encoding="utf-8") as stream:
            summary = summarize([json.loads(line) for line in stream], args.rounds, args.pages)
        print(json.dumps(summary, indent=2, allow_nan=False))
    except (OSError, ValueError, KeyError, TypeError, OverflowError, IndexError):
        print("Incomplete or inconsistent comparison. Check report, rounds and pages.", file=sys.stderr)
        return 2
    return 1 if not summary["equivalent"] else (0 if summary["accurate"] else 3)


if __name__ == "__main__":
    sys.exit(main())
