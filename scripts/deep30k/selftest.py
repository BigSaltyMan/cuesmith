from __future__ import annotations

import json
import os
import re
import tempfile
from pathlib import Path
from typing import Any

from . import audit as audit_mod
from . import classification
from . import clustering
from . import fingerprints as fp_mod
from . import manifest as manifest_mod
from . import model
from . import mutations
from . import runner as runner_mod
from . import severity as severity_mod
from . import generators


def _case(src: str, cid: str = "c1", group: str = "A", family: str = "A01") -> dict[str, Any]:
    return {
        "id": cid,
        "group": group,
        "family": family,
        "mode": "single",
        "files": {"main.cue": src},
        "inputs": ["main.cue"],
        "features": ["f"],
        "intent": "positive",
        "coverage_facts": {"features": ["f"]},
        "execution_fingerprint": "",
        "normalized_fingerprint": "",
        "structural_fingerprint": "",
    }


def _record(
    cid: str,
    *,
    off_rc: int | None = 0,
    off_out: str = "{}",
    off_err: str = "",
    off_timeout: bool = False,
    cand_rc: int | None = 0,
    cand_out: str = "{}",
    cand_err: str = "",
    cand_timeout: bool = False,
    category: str | None = None,
) -> dict[str, Any]:
    rec = {
        "id": cid,
        "execution_fingerprint": "",
        "official": {
            "returncode": off_rc,
            "timed_out": off_timeout,
            "stdout": off_out,
            "stderr": off_err,
            "status": "success" if off_rc == 0 else "semantic_reject",
        },
        "candidate": {
            "returncode": cand_rc,
            "timed_out": cand_timeout,
            "stdout": cand_out,
            "stderr": cand_err,
            "status": "success" if cand_rc == 0 else "semantic_reject",
        },
        "primary_category": category or "MATCH_JSON",
    }
    return rec


def run_selftest() -> dict[str, Any]:
    results: list[dict[str, Any]] = []

    def check(name: str, cond: bool, detail: str = "") -> None:
        results.append({"name": name, "passed": bool(cond), "detail": detail})
        if not cond:
            raise AssertionError(f"selftest failed: {name} {detail}")

    # --- dedupe/fingerprint negative tests ---
    c1 = _case("u: { a: 1 }\n", "c1")
    c2 = _case("u: { a: 1 }\n", "c2")
    fp1 = fp_mod.execution_fingerprint(c1)
    c1["execution_fingerprint"] = fp1
    c1["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(c1)
    c1["structural_fingerprint"] = fp_mod.structural_fingerprint(c1)
    check("same input different ID shares execution fingerprint", fp_mod.execution_fingerprint(c2) == fp1)
    n1 = fp_mod.normalized_source_fingerprint(_case("u: { a: 1 }\n"))
    n2 = fp_mod.normalized_source_fingerprint(_case("u: {   a: 1 } // comment\n"))
    check("whitespace/comment duplicate normalized", n1 == n2)
    check(
        "string content not collapsed",
        fp_mod.normalized_source_fingerprint(_case('u: { a: "x y" }\n'))
        != fp_mod.normalized_source_fingerprint(_case('u: { a: "xy" }\n')),
    )
    check(
        "file content replacement changes fingerprint",
        fp_mod.execution_fingerprint(_case("u: { a: 1 }\n"))
        != fp_mod.execution_fingerprint(_case("u: { a: 2 }\n")),
    )
    file_order_a = {"a.cue": "package p\n", "b.cue": "package p\nx: 1\n"}
    file_order_b = {"b.cue": "package p\nx: 1\n", "a.cue": "package p\n"}
    ca = {
        "id": "m1",
        "mode": "multi_file",
        "inputs": ["a.cue", "b.cue"],
        "files": file_order_a,
    }
    cb = {
        "id": "m2",
        "mode": "multi_file",
        "inputs": ["a.cue", "b.cue"],
        "files": file_order_b,
    }
    check(
        "files mapping order does not change execution fingerprint",
        fp_mod.execution_fingerprint(ca) == fp_mod.execution_fingerprint(cb),
    )

    # Preserve the exact historic execution identity independently of the dirty helper.
    # Golden digests were produced by the previous published campaign implementation.
    golden_single = {'files': {'main.cue': 'x: 1\n'}, 'mode': 'single', 'inputs': ['main.cue']}
    golden_directory = {'files': {'p/a.cue': 'package p\n', 'p/b.cue': 'package p\nx: 1\n'}, 'mode': 'package_dir', 'inputs': ['p']}
    golden_unicode = {'files': {'主.cue': 'x: "月"\r\n'}, 'mode': 'single', 'inputs': ['主.cue']}
    golden_invalid = {'files': {'main.cue': 'x: 1\n'}, 'mode': 'single', 'inputs': ['../main.cue']}
    check("legacy single execution digest", fp_mod.execution_fingerprint(golden_single) == "e1f1e84e0e1bdf01bf83308c62b97cb805e4f3911b5cc8366198e14a827ce2a5")
    check("legacy directory execution digest", fp_mod.execution_fingerprint(golden_directory) == "8bbf56cd6444a2bdb848f24ac0ee5c75810ff6ac6f26384b325e88f3e59c7e03")
    check("legacy unicode execution digest", fp_mod.execution_fingerprint(golden_unicode) == "1c830fd96fe619a157f9c3dff3f2607901a9da93a18a24c80430620ea69eee1f")
    check("legacy invalid execution digest", fp_mod.execution_fingerprint(golden_invalid) == "3489c5e45bdb40da82f1b1593cb3aa57402ad046449d1d861949dc19ca26a209")
    check("metadata ignored", fp_mod.execution_fingerprint({**golden_single, "id": "other", "features": ["new"]}) == fp_mod.execution_fingerprint(golden_single))
    check("input order matters", fp_mod.execution_fingerprint({**ca, "inputs": ["b.cue", "a.cue"]}) != fp_mod.execution_fingerprint(ca))
    check("file name matters", fp_mod.execution_fingerprint({"files": {"other.cue": "x: 1\n"}, "mode": "single", "inputs": ["other.cue"]}) != fp_mod.execution_fingerprint(golden_single))
    check("mode matters", fp_mod.execution_fingerprint({**golden_single, "mode": "package_dir", "inputs": ["."]}) != fp_mod.execution_fingerprint(golden_single))
    check("Unicode newline bytes matter", fp_mod.execution_fingerprint({**golden_unicode, "files": {"主.cue": 'x: "月"\n'}}) != fp_mod.execution_fingerprint(golden_unicode))
    check("single implicit defaults canonicalize", fp_mod.execution_fingerprint({"files": golden_single["files"]}) == fp_mod.execution_fingerprint(golden_single))
    check("private identity implementation is local", fp_mod.execution_fingerprint.__module__ == "deep30k.fingerprints")

    # --- JSON comparison negative tests ---
    def jc(a: str, b: str) -> dict[str, Any]:
        return classification.compare_json(
            classification.parse_json_exact(a), classification.parse_json_exact(b)
        )

    check("true vs 1 mismatch", not jc("true", "1")["equal"])
    check("false vs 0 mismatch", not jc("false", "0")["equal"])
    check("null vs missing mismatch", not jc('{"a":null}', "{}")["equal"])
    check("precision mismatch", not jc("1.0000000000000000001", "1")["equal"])
    check("missing field", jc("{}", '{"a":1}')["subtype"] == "MISSING_FIELD")
    check("extra field", jc('{"a":1}', "{}")["subtype"] == "EXTRA_FIELD")
    check("list order", jc("[1,2]", "[2,1]")["equal"] is False)
    check("list length", jc("[1]", "[1,2]")["subtype"] == "WRONG_LIST_LENGTH")
    ko = jc('{"a":1,"b":2}', '{"b":2,"a":1}')
    check("object key order only", ko["equal"] and ko["subtype"] == "OBJECT_KEY_ORDER_ONLY")
    bad_json = False
    try:
        classification.parse_json_exact("{not json")
    except classification.StrictJsonParseError:
        bad_json = True
    check("invalid JSON raises", bad_json)
    dup_json = False
    try:
        classification.parse_json_exact('{"a":1,"a":2}')
    except classification.StrictJsonParseError:
        dup_json = True
    check("duplicate JSON key raises", dup_json)

    # --- tool/runner/audit exception classifications ---
    off_reject = {"returncode": 1, "timed_out": False, "stdout": "", "stderr": "u: conflicting values 1 and 2:\n    .\\main.cue:1:1\n", "status": "semantic_reject"}
    cand_reject_diff = {"returncode": 1, "timed_out": False, "stdout": "", "stderr": "u.x: undefined reference `y` (line 1, col 3)\n", "status": "semantic_reject"}
    o = classification.classify_tool_raw(off_reject, side="official")
    cc = classification.classify_tool_raw(cand_reject_diff, side="candidate")
    cat, _, _ = classification.classify_pair(o, cc)
    check("both reject different reason not MATCH_REJECT", cat in ("REJECT_KIND_DIFF", "REJECT_PATH_DIFF", "REJECT_DETAIL_DIFF"))

    off_timeout = runner_mod._harness_record(_case("u: 1\n", "t1"), "x")
    sim_off_timeout = {
        "official": {"returncode": -999, "timed_out": True, "stdout": "", "stderr": "", "status": "timeout"},
        "candidate": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
    }
    check("official timeout -> OFFICIAL_FAULT", audit_mod.independent_classify_record(sim_off_timeout)["category"] == "OFFICIAL_FAULT")
    sim_cand_timeout = {
        "official": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
        "candidate": {"returncode": -999, "timed_out": True, "stdout": "", "stderr": "", "status": "timeout"},
    }
    check("candidate timeout -> CANDIDATE_TIMEOUT", audit_mod.independent_classify_record(sim_cand_timeout)["category"] == "CANDIDATE_TIMEOUT")
    sim_off_crash = {
        "official": {"returncode": -11, "timed_out": False, "stdout": "", "stderr": "", "status": "crash"},
        "candidate": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
    }
    check("official crash -> OFFICIAL_FAULT", audit_mod.independent_classify_record(sim_off_crash)["category"] == "OFFICIAL_FAULT")
    sim_cand_crash = {
        "official": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
        "candidate": {"returncode": -11, "timed_out": False, "stdout": "", "stderr": "", "status": "crash"},
    }
    check("candidate crash -> CANDIDATE_CRASH", audit_mod.independent_classify_record(sim_cand_crash)["category"] == "CANDIDATE_CRASH")
    sim_res = {
        "official": {"returncode": 1, "timed_out": False, "stdout": "", "stderr": "u: conflicting values", "status": "semantic_reject"},
        "candidate": {"returncode": 1, "timed_out": False, "stdout": "", "stderr": "main.cue: u: resource limit exceeded (max_eval_steps)", "status": "semantic_reject"},
    }
    check("resource limit not mixed into reject", audit_mod.independent_classify_record(sim_res)["category"] == "CANDIDATE_RESOURCE_LIMIT")
    check("worker exception -> HARNESS_ERROR", audit_mod.independent_classify_record({"harness_error": "boom"})["category"] == "HARNESS_ERROR")

    # --- audit catches runner mislabeling match ---
    tiny_case = _case("u: 1\n", "aud1")
    tiny_case["execution_fingerprint"] = fp_mod.execution_fingerprint(tiny_case)
    tiny_case["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(tiny_case)
    tiny_case["structural_fingerprint"] = fp_mod.structural_fingerprint(tiny_case)
    tiny_manifest = {"count": 1, "cases": [tiny_case]}
    mislabeled = _record("aud1", off_out="true", cand_out="1", category="MATCH_JSON")
    mislabeled["execution_fingerprint"] = tiny_case["execution_fingerprint"]
    rep_bad = audit_mod.audit_records(tiny_manifest, [mislabeled])
    check("audit detects mislabeled MATCH_JSON", not rep_bad["valid"] and len(rep_bad["runner_audit_disagreements"]) == 1)
    check("audit recomputes JSON_MISMATCH", rep_bad["category_counts"].get("JSON_MISMATCH") == 1)
    # duplicate final records and missing/unexpected
    rep_dup = audit_mod.audit_records(tiny_manifest, [mislabeled, mislabeled])
    check("audit detects duplicate records", bool(rep_dup["duplicate_final_records"]))
    # G missing pair member
    g_case = _case("u: 1\n", "g1", group="G", family="G01")
    g_case["pair_id"] = "p1"
    g_case["relation"] = {"pair_id": "p1", "relation_kind": "EQUIVALENT_JSON", "member_index": 0, "expected_relation": "EQUIVALENT_JSON", "preconditions": []}
    g_case["execution_fingerprint"] = fp_mod.execution_fingerprint(g_case)
    g_case["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(g_case)
    g_case["structural_fingerprint"] = fp_mod.structural_fingerprint(g_case)
    g_manifest = {"count": 1, "cases": [g_case]}
    g_rec = _record("g1")
    g_rec["execution_fingerprint"] = g_case["execution_fingerprint"]
    rep_g = audit_mod.audit_records(g_manifest, [g_rec])
    check("audit recognizes incomplete G relation pair", bool(rep_g["oracle_relation_unconfirmed"]))

    # --- runner helpers: corrupted JSONL, duplicate write, resume mismatch ---
    with tempfile.TemporaryDirectory(prefix="deep30k-selftest-") as td:
        p = Path(td) / "cases.jsonl"
        p.write_text('{"id":"1"}\n', encoding="utf-8")
        ok_records = runner_mod._read_jsonl_strict(p)
        check("strict jsonl reads valid", len(ok_records) == 1)
        p.write_text('{"id":"1"}\n{"id":"2"', encoding="utf-8")
        corrupt_failed = False
        try:
            runner_mod._read_jsonl_strict(p)
        except Exception:
            corrupt_failed = True
        check("corrupted JSONL tail rejected", corrupt_failed)
        # execute_campaign tiny preflight manifest with monkeypatched worker
        p2 = Path(td) / "manifest.json"
        c_a = _case("u: 1\n", "cA")
        c_b = _case("u: 2\n", "cB")
        for c in (c_a, c_b):
            c["execution_fingerprint"] = fp_mod.execution_fingerprint(c)
            c["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(c)
            c["structural_fingerprint"] = fp_mod.structural_fingerprint(c)
        manifest = {
            "schema": "cuesmith-deep30k-preflight-manifest-v1",
            "campaign": "deep30k-preflight",
            "campaign_version": "deep30k-preflight-v1",
            "master_seed": model.PREFLIGHT_SEED,
            "count": 2,
            "cases": [c_a, c_b],
        }
        p2.write_text(json.dumps(manifest), encoding="utf-8")
        fake_tool = Path(td) / "fake_tool.exe"
        fake_tool.write_text("dummy", encoding="utf-8")
        fake_tool2 = Path(td) / "fake_tool2.exe"
        fake_tool2.write_text("dummy2", encoding="utf-8")
        orig = runner_mod._simulated_worker
        try:
            def fake_exec(case, cfg):
                rec = runner_mod._base_record(case)
                rec.update(
                    {
                        "official": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
                        "candidate": {"returncode": 0, "timed_out": False, "stdout": "{}", "stderr": "", "status": "success"},
                        "primary_category": "MATCH_JSON",
                        "detail": "strict JSON equal",
                        "json_subtype": None,
                        "json_diffs": [],
                        "elapsed_seconds": 0.001,
                        "harness_error": None,
                    }
                )
                sev = severity_mod.assess_severity(rec)
                rec["severity"] = {"suggested_score": sev.suggested_score, "confidence": sev.confidence, "reasons": sev.reasons, "needs_manual_review": sev.needs_manual_review}
                return rec

            runner_mod._simulated_worker = fake_exec
            outdir = Path(td) / "out"
            cfg = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2))
            rep1 = runner_mod.execute_campaign(
                p2, output_dir=outdir, config=cfg, formal=False, expected_count=2
            )
            check("runner completes tiny preflight", rep1["record_count"] == 2)
            # resume with changed binary SHA must refuse
            cfg2 = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool2), cuesmith_bin=str(fake_tool), resume=True)
            changed_ran = False
            try:
                runner_mod.execute_campaign(p2, output_dir=outdir, config=cfg2, formal=False, expected_count=2)
            except ValueError:
                changed_ran = True
            check("resume refuses changed binary SHA", changed_ran)
            # resume with replaced manifest must refuse
            manifest2 = dict(manifest)
            manifest2["master_seed"] = model.PREFLIGHT_SEED - 1
            p2b = Path(td) / "manifest2.json"
            p2b.write_text(json.dumps(manifest2), encoding="utf-8")
            cfg3 = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2), resume=True)
            man_ran = False
            try:
                runner_mod.execute_campaign(p2b, output_dir=outdir, config=cfg3, formal=False, expected_count=2)
            except ValueError:
                man_ran = True
            check("resume refuses replaced manifest", man_ran)
            # resume after interruption (one record existing)
            outdir2 = Path(td) / "out2"
            cfg4 = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2))
            runner_mod.execute_campaign(p2, output_dir=outdir2, config=cfg4, formal=False, expected_count=2, )
            # remove second record: checkpoint still says completed=2 -> must be rejected
            lines = (outdir2 / "cases.jsonl").read_text(encoding="utf-8").splitlines()
            (outdir2 / "cases.jsonl").write_text(lines[0] + "\n", encoding="utf-8")
            cfg5 = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2), resume=True)
            ahead_rejected = False
            try:
                runner_mod.execute_campaign(p2, output_dir=outdir2, config=cfg5, formal=False, expected_count=2)
            except runner_mod.StateCorruption:
                ahead_rejected = True
            check("resume rejects checkpoint ahead of JSONL", ahead_rejected)
            chk_path = outdir2 / "checkpoint.json"
            chk = json.loads(chk_path.read_text(encoding="utf-8"))
            chk["completed"] = 1
            chk.pop("committed_prefix_sha256", None)
            chk.pop("completed_ids_sha256", None)
            chk_path.write_text(json.dumps(chk), encoding="utf-8")
            def refused_checkpoint(data):
                chk_path.write_text(json.dumps(data), encoding="utf-8")
                try:
                    runner_mod.execute_campaign(p2, output_dir=outdir2, config=cfg5, formal=False, expected_count=2)
                except runner_mod.StateCorruption:
                    return True
                return False

            check("W16 missing digests", refused_checkpoint(chk))
            chk = runner_mod._checkpoint(chk, [json.loads(lines[0])])
            for key in ("completed", "committed_prefix_sha256", "completed_ids_sha256"):
                check("W16 missing " + key, refused_checkpoint({k:v for k,v in chk.items() if k != key}))
            for bad in (-1, True, 2, "1"):
                check(f"W16 invalid count {bad!r}", refused_checkpoint({**chk, "completed": bad}))
            check("W16 empty checkpoint", refused_checkpoint({}))
            bad_record = json.loads(lines[0])
            del bad_record["record_sha256"]
            (outdir2 / "cases.jsonl").write_text(json.dumps(bad_record) + "\n", encoding="utf-8")
            check("W16 missing record digest", refused_checkpoint(runner_mod._checkpoint(chk, [])))
            (outdir2 / "cases.jsonl").write_text(lines[0] + "\n", encoding="utf-8")
            chk_path.write_text(json.dumps(runner_mod._checkpoint(chk, [])), encoding="utf-8")
            rep_res = runner_mod.execute_campaign(p2, output_dir=outdir2, config=cfg5, formal=False, expected_count=2)
            check("resume completes interrupted campaign", rep_res["record_count"] == 2)
            # JSONL-only resume and checkpoint-only resume must fail closed
            outdir3 = Path(td) / "out3"
            cfg6 = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2))
            runner_mod.execute_campaign(p2, output_dir=outdir3, config=cfg6, formal=False, expected_count=2)
            (outdir3 / "checkpoint.json").unlink()
            no_chk_rejected = False
            try:
                runner_mod.execute_campaign(p2, output_dir=outdir3, config=runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2), resume=True), formal=False, expected_count=2)
            except runner_mod.StateCorruption:
                no_chk_rejected = True
            check("resume refuses JSONL without checkpoint", no_chk_rejected)
            outdir4 = Path(td) / "out4"
            runner_mod.execute_campaign(p2, output_dir=outdir4, config=cfg6, formal=False, expected_count=2)
            (outdir4 / "cases.jsonl").unlink()
            no_jsonl_rejected = False
            try:
                runner_mod.execute_campaign(p2, output_dir=outdir4, config=runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(fake_tool), cuesmith_bin=str(fake_tool2), resume=True), formal=False, expected_count=2)
            except runner_mod.StateCorruption:
                no_jsonl_rejected = True
            check("resume refuses checkpoint without JSONL", no_jsonl_rejected)
        finally:
            runner_mod._simulated_worker = orig

    # --- generator/feature graph sanity: D04 connected path ---
    import random

    d04 = generators.generate_base_case(
        group="D",
        family="D04",
        slot=1,
        attempt=0,
        tier="deep",
        rng=random.Random(123),
    )
    check("D04 connected feature path present", bool(d04["structural_ir"].get("connected")))
    check("D04 carries all three feature tags", len(set(d04["features"])) >= 3)

    # --- G mutation pair invariants (guards against malformed pair templates) ---
    g01_ok = True
    g02_ok = True
    g04_ok = True
    g07_ok = True
    for slot in range(1, 41):
        g01_bases, _ = mutations.generate_pair("G01", slot, 0, random.Random(f"g01-{slot}"), "basic")
        s0 = g01_bases[0]["files"]["main.cue"]
        s1 = g01_bases[1]["files"]["main.cue"]
        f0 = sorted(re.findall(r"  (f\d+): (\d+)", s0))
        f1 = sorted(re.findall(r"  (f\d+): (\d+)", s1))
        if not (s0.rstrip().endswith("}") and s1.rstrip().endswith("}") and f0 == f1 and f0):
            g01_ok = False
        g02_bases, _ = mutations.generate_pair("G02", slot, 0, random.Random(f"g02-{slot}"), "basic")
        for bases in (g02_bases,):
            p0 = bases[0]["files"]["main.cue"]
            p1 = bases[1]["files"]["main.cue"]
            keys0 = re.findall(r"\n  ([a-z][A-Za-z0-9_]*):", p0)
            keys1 = re.findall(r"\n  ([a-z][A-Za-z0-9_]*):", p1)
            if not (keys0 == keys1 and " let " in p0 and " let " in p1):
                g02_ok = False
        g04_bases, _ = mutations.generate_pair("G04", slot, 0, random.Random(f"g04-{slot}"), "basic")
        if int(g04_bases[0]["structural_ir"].get("activation", -1)) == 1:
            q0 = g04_bases[0]["files"]["main.cue"]
            q1 = g04_bases[1]["files"]["main.cue"]
            if not ("b: a + 1" not in q0 and '"conflict"' in q1):
                g04_ok = False
        g07_bases, _ = mutations.generate_pair("G07", slot, 0, random.Random(f"g07-{slot}"), "basic")
        if int(g07_bases[0]["structural_ir"].get("deleted_use", -1)) == 2:
            if g07_bases[0]["relation"].get("expected_relation") != "STATIC_REFERENCE_PRESERVED":
                g07_ok = False
    check("G01 pairs close braces and preserve field values", g01_ok)
    check("G02 alpha-equivalent lets keep visible fields identical", g02_ok)
    check("G04 type-conflict template offers accept/reject outcomes", g04_ok)
    check("G07 diagnostic template declares comparable relation", g07_ok)

    # --- severity/clustering sanity ---
    sev_wa = severity_mod.assess_severity({"primary_category": "WRONG_ACCEPT"})
    check("WRONG_ACCEPT blocking severity", sev_wa.suggested_score >= 7.0)
    clusters = clustering.cluster_failures(
        [
            {"id": "x1", "primary_category": "JSON_MISMATCH", "json_subtype": "MISSING_FIELD", "features": ["f"], "first_difference_path": "$.a"},
            {"id": "x2", "primary_category": "JSON_MISMATCH", "json_subtype": "MISSING_FIELD", "features": ["f"], "first_difference_path": "$.b"},
        ]
    )
    check("clustering retains members", clusters["cluster_count"] >= 1 and clusters["clusters"][0]["member_count"] == 2)

    # --- additional manifest/dedupe/guard negative checks ---
    check(
        "declaration order preserved in normalized fingerprint",
        fp_mod.normalized_source_fingerprint(_case("u: { a: 1, b: 2 }\n"))
        != fp_mod.normalized_source_fingerprint(_case("u: { b: 2, a: 1 }\n")),
    )
    dup_id_cases = [dict(tiny_case), {**tiny_case, "slot": 2}]
    rep_dup_id = audit_mod.audit_records(
        {"count": 2, "cases": dup_id_cases}, [mislabeled]
    )
    check("duplicate manifest ID detected", bool(rep_dup_id["duplicate_manifest_ids"]))
    same_fp_cases = [dict(tiny_case), {**tiny_case, "id": "aud2"}]
    rep_same_fp = audit_mod.audit_records(
        {"count": 2, "cases": same_fp_cases}, [mislabeled]
    )
    check(
        "same input under different ID detected",
        bool(rep_same_fp["duplicate_manifest_fingerprints"]),
    )
    old_path = Path(
        r"C:/Users/85953/OneDrive/文档/OpenSeek/.openseek/sessions/desktop-20261221-160538-117-045935374/scratch/core10k_543833787_frozen.json"
    )
    if old_path.exists():
        old_first = json.loads(old_path.read_text(encoding="utf-8"))["cases"][0]
        old_data = manifest_mod.load_old_manifest_data(old_path)
        check(
            "historical reappearance detectable via old fingerprint set",
            fp_mod.execution_fingerprint(old_first) in old_data["execution_fps"],
        )
    with tempfile.TemporaryDirectory(prefix="deep30k-selftest2-") as td2:
        p_fake = Path(td2) / "formal_like.json"
        fake_manifest = {
            "schema": "cuesmith-deep30k-manifest-v1",
            "campaign": "deep30k",
            "campaign_version": model.CAMPAIGN_VERSION,
            "master_seed": model.MASTER_SEED,
            "count": 1,
            "old_manifest_sha256": manifest_mod.OLD_MANIFEST_SHA256,
            "cases": [tiny_case],
        }
        p_fake.write_text(json.dumps(fake_manifest), encoding="utf-8")
        vfake = manifest_mod.verify_manifest(p_fake, check_old_exclusion=False)
        check(
            "quota/count shortage rejected by verify_manifest",
            not vfake["valid"] and any("formal count" in e for e in vfake["errors"]),
        )
        tiny_manifest_path = Path(td2) / "tiny_preflight.json"
        tiny_manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        f1 = Path(td2) / "t1.exe"
        f2 = Path(td2) / "t2.exe"
        f1.write_text("a", encoding="utf-8")
        f2.write_text("b", encoding="utf-8")
        cfg_sha = runner_mod.RunnerConfig(workers=1, batch_size=1, timeout=1.0, cue_bin=str(f1), cuesmith_bin=str(f2))
        sha_failed = False
        try:
            runner_mod.execute_campaign(
                tiny_manifest_path,
                output_dir=Path(td2) / "o_sha",
                config=cfg_sha,
                formal=False,
                expected_manifest_sha256="0" * 64,
                expected_count=2,
            )
        except ValueError:
            sha_failed = True
        check("expected manifest SHA mismatch rejected", sha_failed)
    import deep30k_campaign as cli_mod

    parser = cli_mod.build_parser()
    missing_guard_args = parser.parse_args(["run", "--manifest", "x"])
    guard_rejected = False
    try:
        cli_mod.cmd_run(missing_guard_args)
    except SystemExit:
        guard_rejected = True
    check("formal run refuses missing guard arguments", guard_rejected)
    pf_formal_seed_args = parser.parse_args(
        ["preflight", "--seed", str(model.MASTER_SEED), "--count", "280"]
    )
    pf_rejected = False
    try:
        cli_mod.cmd_preflight(pf_formal_seed_args)
    except SystemExit:
        pf_rejected = True
    check("preflight refuses formal campaign seed", pf_rejected)

    # ---------------- Round 2 W01-W10 synthetic checks ----------------
    from . import authorization as auth_mod
    from . import bindings as bind_mod
    from . import builder as builder_mod
    from . import families as families_mod
    from . import generation_validation as gv_mod
    from . import semantic_graph as sg_mod
    from . import semantic_ir as ir_mod

    def simple_case(field_specs, *, observe_field="u", name="main.cue"):
        b = builder_mod.CaseBuilder("A", "A01", recipe={"v": 11}, target_tier="basic")
        fname, fscope, root = b.add_file(name)
        us = b.new_scope(fscope, fname)
        decls = []
        for spec in field_specs:
            kind = spec[0]
            fname_f = spec[1]
            if kind == "field":
                decls.append(b.add_field(us, fname, fname_f, spec[2]))
            elif kind == "struct":
                decls.append(b.add_field(us, fname, fname_f, spec[2]))
        u = b.add_field(fscope, fname, "u", b.struct(us, decls))
        b.observe(u, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
        return b, fname, fscope, us, u

    # W01 syntax rendering
    b = builder_mod.CaseBuilder("A", "A01", recipe={"v": 5}, target_tier="basic")
    fname, fscope, root = b.add_file("main.cue")
    w1s = b.new_scope(fscope, fname)
    lx = b.add_let(w1s, fname, "x", b.lit(w1s, 7))
    f_string = b.add_field(w1s, fname, "s", b.lit(w1s, "semi;string"))
    f_interp = b.add_field(w1s, fname, "i", b.string_interp(w1s, ["pre;", ""], [b.ident(w1s, "x")]))
    f_bytes = b.add_field(w1s, fname, "bt", b.string_interp(w1s, ["b;", ""], [b.ident(w1s, "x")], bytes_mode=True))
    cs = b.new_scope(w1s, fname)
    fn = b.add_for_clause(cs, w1s, b.list_expr(w1s, [b.lit(w1s, 1)]), ["i"], file_id=fname)
    comp = b.add_comprehension(w1s, [fn], b.ident(cs, "i"))
    f_list = b.add_field(w1s, fname, "xs", b.list_expr(w1s, [comp]))
    cs_cond = b.new_scope(w1s, fname)
    cf = b.add_field(cs_cond, fname, "c", b.lit(cs_cond, 1))
    cond = b.conditional(w1s, b.lit(w1s, True, "bool"), [cf])
    # direct conditional declaration inside the observed struct
    w1_struct = b.struct(w1s, [lx, f_string, f_interp, f_bytes, f_list, cond])
    u = b.add_field(fscope, fname, "u", w1_struct)
    b.observe(u, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
    w1_case = b.build()
    w1_errors, w1_rendered = gv_mod.validate_rendered_case(w1_case)
    w1_src = w1_rendered.get("main.cue", "")
    check("W01 renderer emits balanced declaration-position CUE without separator semicolons", not w1_errors, str(w1_errors))
    check("W01 string semicolon content preserved while interpolation and condition render", '"semi;string"' in w1_src and "\\(" in w1_src and "if true {" in w1_src)
    check("W01 bytes interpolation uses bytes node", "b\\(" not in w1_src and "'b;" in w1_src)

    # W02 lexical binding identity
    c03_recipe = families_mod.GROUP_MODULES["C"].propose_recipe("C03", random.Random(7), "three_plus", 3, 0)
    c03_case = families_mod.build_case(c03_recipe)
    check("W02 shadowing scopes resolve independently", not bind_mod.validate_binding_identity(c03_case))
    usage = bind_mod.binding_usage(c03_case)
    check("W02 shadowed binding identity recorded", any(v["shadowed_binding"] is not None for v in usage.values()))
    b2 = builder_mod.CaseBuilder("A", "A01", recipe={}, target_tier="basic")
    fn2, fs2, _r2 = b2.add_file("main.cue")
    u2s = b2.new_scope(fs2, fn2)
    undef = b2.ident(u2s, "missing_symbol", allow_undefined=True)
    f2 = b2.add_field(u2s, fn2, "a", undef)
    top2 = b2.add_field(fs2, fn2, "u", b2.struct(u2s, [f2]))
    b2.observe(top2, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
    bad_binding_case = b2.build()
    check("W02 undefined reference rejected unless explicit static witness", bool(bind_mod.validate_binding_identity(bad_binding_case)))
    bad_binding_case.intent = ir_mod.GenerationIntent.STATIC_NEGATIVE
    bad_binding_case.negative_witness = ir_mod.NegativeWitness("UNDEFINED_REFERENCE", undef, (undef,), "static")
    check("W02 explicit undefined-reference witness accepted", not bind_mod.validate_binding_identity(bad_binding_case))
    c07_recipe = families_mod.GROUP_MODULES["C"].propose_recipe("C07", random.Random(8), "three_plus", 4, 0)
    c07_recipe["template"] = 0
    c07_case = families_mod.build_case(c07_recipe)
    check("W02 unexecuted branch reference remains a real lexical reference", not bind_mod.validate_binding_identity(c07_case) and any(v["static_references"] for v in bind_mod.binding_usage(c07_case).values() if v["kind"] == "DECL_LET"))

    # W03 unrelated declarations do not change core/shape/complexity
    b3a = builder_mod.CaseBuilder("A", "A01", recipe={}, target_tier="basic")
    f3, fs3, _ = b3a.add_file("main.cue")
    us3 = b3a.new_scope(fs3, f3)
    af3 = b3a.add_field(us3, f3, "a", b3a.lit(us3, 1))
    u3 = b3a.add_field(fs3, f3, "u", b3a.struct(us3, [af3]))
    b3a.observe(u3, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
    case_base = b3a.build()
    b3b = builder_mod.CaseBuilder("A", "A01", recipe={}, target_tier="basic")
    f3b, fs3b, _ = b3b.add_file("main.cue")
    us3b = b3b.new_scope(fs3b, f3b)
    af3b = b3b.add_field(us3b, f3b, "a", b3b.lit(us3b, 1))
    u3b = b3b.add_field(fs3b, f3b, "u", b3b.struct(us3b, [af3b]))
    b3b.add_field(fs3b, f3b, "unrelated", b3b.lit(fs3b, 123))
    b3b.observe(u3b, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
    case_extra = b3b.build()
    check("W03 unrelated declaration excluded from semantic core", fp_mod.semantic_core_fingerprint(case_base) == fp_mod.semantic_core_fingerprint(case_extra))
    check("W03 unrelated declaration excluded from dependency shape", fp_mod.dependency_shape_fingerprint(case_base) == fp_mod.dependency_shape_fingerprint(case_extra))
    check("W03 unrelated declaration excluded from actual complexity", sg_mod.compute_complexity(case_base) == sg_mod.compute_complexity(case_extra))

    # W04 real semantic changes change core/shape
    def tiny_two_fields(kind):
        bb = builder_mod.CaseBuilder("A", "A01", recipe={}, target_tier="basic")
        ff, ffs, _ = bb.add_file("main.cue")
        uu = bb.new_scope(ffs, ff)
        if kind == "optional":
            decl = bb.add_field(uu, ff, "a", bb.lit(uu, 1), optional=True)
        elif kind == "normal":
            decl = bb.add_field(uu, ff, "a", bb.lit(uu, 1))
        elif kind == "list1":
            decl = bb.add_field(uu, ff, "a", bb.list_expr(uu, [bb.lit(uu, 1)], open_tail_type=bb.builtin_type(uu, "int")))
        elif kind == "list2":
            decl = bb.add_field(uu, ff, "a", bb.list_expr(uu, [bb.lit(uu, 1)]))
        elif kind == "eqsame":
            x = bb.lit(uu, 1); decl = bb.add_field(uu, ff, "a", bb.conjunction(uu, [x, bb.lit(uu, 1)]))
        else:
            x = bb.lit(uu, 1); decl = bb.add_field(uu, ff, "a", bb.conjunction(uu, [x, bb.lit(uu, 2)]))
        top = bb.add_field(ffs, ff, "u", bb.struct(uu, [decl]))
        bb.observe(top, ir_mod.ObservationKind.OUTPUT_FIELD, ("u",))
        return bb.build()
    check("W04 optional->normal changes semantic core", fp_mod.semantic_core_fingerprint(tiny_two_fields("optional")) != fp_mod.semantic_core_fingerprint(tiny_two_fields("normal")))
    check("W04 list tail change changes dependency shape", fp_mod.dependency_shape_fingerprint(tiny_two_fields("list1")) != fp_mod.dependency_shape_fingerprint(tiny_two_fields("list2")))
    check("W04 literal equality relation preserved in shape (1&1 vs 1&2)", fp_mod.dependency_shape_fingerprint(tiny_two_fields("eqsame")) != fp_mod.dependency_shape_fingerprint(tiny_two_fields("eqdiff")))

    # W05 deep combination connectivity
    d04_recipe = families_mod.GROUP_MODULES["D"].propose_recipe("D04", random.Random(123), "deep", 1, 0)
    d04_case = families_mod.build_case(d04_recipe)
    d04_val = sg_mod.validate_d04(d04_case)
    check("W05 valid D04 pair has real 4A/4B/4C dependency component", d04_val["connected"])
    b5 = builder_mod.CaseBuilder("D", "D04", recipe={}, target_tier="deep")
    f5, fs5, _ = b5.add_file("main.cue")
    f5a = b5.add_field(fs5, f5, "a", b5.lit(fs5, 1), groups=("4A",))
    f5b = b5.add_field(fs5, f5, "b", b5.lit(fs5, 2), groups=("4B",))
    f5c = b5.add_field(fs5, f5, "c", b5.lit(fs5, 3), groups=("4C",))
    for f in (f5a, f5b, f5c):
        b5.observe(f, ir_mod.ObservationKind.OUTPUT_FIELD, (b5.nodes[f].attributes["name"],))
    fake_d04 = b5.build()
    check("W05 disconnected 4A/4B/4C declarations do not pass D04 validation", not sg_mod.validate_d04(fake_d04)["connected"])

    # W06 core dedupe and source core
    g02_bases, _ = mutations.generate_pair("G02", 1, 0, random.Random("g02-w06"), "three_plus")
    check("W06 G02 pair shares normalized local-binding core", g02_bases[0]["semantic_core_fingerprint"] == g02_bases[1]["semantic_core_fingerprint"])
    g02_bases2, _ = mutations.generate_pair("G02", 2, 0, random.Random("g02-w06-2"), "three_plus")
    check("W06 different G02 pair values do not share core", g02_bases[0]["semantic_core_fingerprint"] != g02_bases2[0]["semantic_core_fingerprint"])
    sc1 = fp_mod.source_core_fingerprint({"main.cue": "u: { a: 1 } // c\n"}, "single", ["main.cue"])
    sc2 = fp_mod.source_core_fingerprint({"main.cue": "u: {   a: 1 }\n"}, "single", ["main.cue"])
    sc3 = fp_mod.source_core_fingerprint({"main.cue": "u: { a: 2 }\n"}, "single", ["main.cue"])
    check("W06 source core ignores comments/formatting but preserves literals", sc1 == sc2 and sc1 != sc3)

    # W07 resume identity and record integrity helpers
    fw_sha = runner_mod.execution_framework_sha256()
    check("W07 execution framework digest deterministic and covers comparison modules", len(fw_sha) == 64 and fw_sha == runner_mod.execution_framework_sha256() and "classification.py" in runner_mod.FRAMEWORK_IDENTITY_FILES and "audit.py" in runner_mod.FRAMEWORK_IDENTITY_FILES)
    rec_for_digest = {"id": "r1", "detail": "x"}
    d_old = runner_mod._record_digest(rec_for_digest)
    rec_for_digest["detail"] = "y"
    check("W07 record integrity digest detects mutation", d_old != runner_mod._record_digest(rec_for_digest))
    dec_raw = runner_mod._serialize_tool_raw({"returncode": 0, "stdout": "", "stderr": "", "timed_out": False, "decode_error": "bad"}, {"status": "invalid_output"})
    check("W07 decode error state persisted in record", dec_raw["decode_error"] is True and dec_raw["decode_error_detail"] == "bad")

    # W08 strict relation evaluation
    a2r_spec = {"relation_kind": "ACCEPT_TO_REJECT", "expected_relation": "ACCEPT_TO_REJECT", "expected_error_kind": None, "expected_declaration": None, "transformation": {}}
    crash_after = {"status": "crash", "value": None, "stderr": ""}
    timeout_after = {"status": "timeout", "value": None, "stderr": ""}
    rej_after = {"status": "semantic_reject", "value": None, "stderr": "u: conflicting values 1 and 2"}
    succ_before = {"status": "success", "value": {"u": 1}, "stderr": ""}
    check("W08 success+crash/timeout cannot satisfy ACCEPT_TO_REJECT", audit_mod.evaluate_relation(a2r_spec, succ_before, crash_after)[0] is audit_mod.RelationOutcome.UNAVAILABLE and audit_mod.evaluate_relation(a2r_spec, succ_before, timeout_after)[0] is audit_mod.RelationOutcome.UNAVAILABLE)
    check("W08 ACCEPT_TO_REJECT requires direction and semantic reject", audit_mod.evaluate_relation(a2r_spec, succ_before, rej_after)[0] is audit_mod.RelationOutcome.SATISFIED and audit_mod.evaluate_relation(a2r_spec, rej_after, succ_before)[0] is audit_mod.RelationOutcome.VIOLATED)
    fchange_spec = {"relation_kind": "EXPECTED_FIELD_CHANGE", "expected_relation": "EXPECTED_FIELD_CHANGE", "observation_paths": [["a", "qty"], ["a", "cost"]], "invariant_paths": [], "transformation": {"kind": "multiply", "factor": 3, "before_qty": 2, "after_qty": 7, "expected_before_cost": 6, "expected_after_cost": 21}, "expected_error_kind": None, "expected_declaration": None}
    b_good = {"status": "success", "value": {"a": {"qty": 2, "cost": 6}}, "stderr": ""}
    a_good = {"status": "success", "value": {"a": {"qty": 7, "cost": 21}}, "stderr": ""}
    a_stale = {"status": "success", "value": {"a": {"qty": 7, "cost": 6}}, "stderr": ""}
    check("W08 derived field change requires recomputed cost", audit_mod.evaluate_relation(fchange_spec, b_good, a_good)[0] is audit_mod.RelationOutcome.SATISFIED and audit_mod.evaluate_relation(fchange_spec, b_good, a_stale)[0] is audit_mod.RelationOutcome.VIOLATED)
    static_spec = {"relation_kind": "STATIC_REFERENCE_PRESERVED", "expected_relation": "STATIC_REFERENCE_PRESERVED", "observation_paths": [["u", "b"]], "invariant_paths": [], "transformation": {"kind": "move_reference_to_unexecuted_branch", "static_declaration": "x", "before_output_path": ["u", "a"], "after_output_path": ["u", "b"], "expected_before_a": 5, "expected_after_b": 2}, "expected_error_kind": None, "expected_declaration": None}
    s_before = {"status": "success", "value": {"u": {"a": 5}}, "stderr": ""}
    s_after = {"status": "success", "value": {"u": {"b": 2}}, "stderr": ""}
    case_src_ok = {"c0": {"files": {"main.cue": "u: {\n  let x = 5\n  a: x\n}\n"}}, "c1": {"files": {"main.cue": "u: {\n  let x = 5\n  if false {\n    a: x\n  }\n  b: 2\n}\n"}}}
    check("W08 unexecuted-branch static reference preservation verified", audit_mod.evaluate_relation(static_spec, s_before, s_after, case_by_id=case_src_ok, member_ids=["c0", "c1"])[0] is audit_mod.RelationOutcome.SATISFIED)
    case_src_bad = {"c0": case_src_ok["c0"], "c1": {"files": {"main.cue": "u: { let x = 5\n b: 2 }\n"}}}
    check("W08 static preservation rejects deleted/unexecuted reference", audit_mod.evaluate_relation(static_spec, s_before, s_after, case_by_id=case_src_bad, member_ids=["c0", "c1"])[0] is audit_mod.RelationOutcome.VIOLATED)

    # W09 authorization and cumulative preflight ledger
    with tempfile.TemporaryDirectory(prefix="deep30k-auth-") as tda:
        root = Path(tda)
        pm1 = root / "p1.json"
        pm2 = root / "p2.json"
        cases_p1 = [{"id": f"p1-{i}", "execution_fingerprint": f"fp1-{i}"} for i in range(200)]
        cases_p2 = [{"id": f"p2-{i}", "execution_fingerprint": f"fp2-{i}"} for i in range(95)]
        pm1.write_text(json.dumps({"schema": "cuesmith-deep30k-preflight-manifest-v1", "campaign": "deep30k-preflight", "master_seed": 1, "count": 200, "cases": cases_p1}), encoding="utf-8")
        pm2.write_text(json.dumps({"schema": "cuesmith-deep30k-preflight-manifest-v1", "campaign": "deep30k-preflight", "master_seed": 2, "count": 95, "cases": cases_p2}), encoding="utf-8")
        ledger = root / "ledger.json"
        led = auth_mod.initialize_ledger_from_evidence(ledger, [pm1, pm2])
        check("W09 ledger rebuilt from evidence has 295 unique inputs", len(led["executed_fingerprints"]) == 295 and len(led["reserved_fingerprints"]) == 0)
        res5 = auth_mod.reserve_preflight_inputs(ledger, {f"new-{i}" for i in range(5)}, run_label="w-test")
        check("W09 remaining five preflight inputs reserved", res5["new"] == 5 and res5["used"] == 300)
        cap_rejected = False
        try:
            auth_mod.reserve_preflight_inputs(ledger, {"one-more"}, run_label="w-test-2")
        except auth_mod.AuthorizationError:
            cap_rejected = True
        check("W09 cumulative cap rejects sixth input across labels", cap_rejected)
        res0 = auth_mod.reserve_preflight_inputs(ledger, {f"new-{i}" for i in range(5)}, run_label="repeat")
        check("W09 reused inputs consume zero additional budget", res0["new"] == 0 and res0["used"] == 300)
        intact = ledger.read_text(encoding="utf-8")
        for key in ("executed_fingerprints", "reserved_fingerprints"):
            reduced = json.loads(intact)
            reduced[key].pop()
            reduced["integrity_sha256"] = auth_mod._digest(reduced)
            ledger.write_text(json.dumps(reduced), encoding="utf-8")
            try:
                auth_mod._read_ledger(ledger)
            except auth_mod.AuthorizationError:
                check("W18 rollback " + key, True)
            else:
                check("W18 rollback " + key, False)
        ledger.unlink()
        try:
            auth_mod.initialize_ledger_from_evidence(ledger, [pm1, pm2])
        except auth_mod.AuthorizationError:
            check("W18 missing ledger with history cannot reset", True)
        else:
            check("W18 missing ledger with history cannot reset", False)
        ledger.write_text("not json", encoding="utf-8")
        corrupt_rejected = False
        try:
            auth_mod.reserve_preflight_inputs(ledger, {"x"})
        except auth_mod.AuthorizationError:
            corrupt_rejected = True
        check("W09 corrupted ledger fails closed", corrupt_rejected)
        missing_formal_rejected = False
        try:
            auth_mod.authorize_preflight(
                {"schema": "cuesmith-deep30k-preflight-manifest-v2", "campaign": "deep30k-preflight", "master_seed": model.PREFLIGHT_SEED, "count": 1, "cases": [{"id": "x", "execution_fingerprint": "x", "files": {"main.cue": "u: 1\n"}, "mode": "single", "inputs": ["main.cue"]}]},
                "sha",
                formal_manifest_path=root / "missing_formal.json",
                historical_manifest_path=auth_mod.DEFAULT_HISTORICAL_MANIFEST,
                ledger_path=ledger,
            )
        except auth_mod.AuthorizationError:
            missing_formal_rejected = True
        check("W09 missing formal manifest fails closed", missing_formal_rejected)
        missing_hist_rejected = False
        try:
            auth_mod.authorize_preflight(
                {"schema": "cuesmith-deep30k-preflight-manifest-v2", "campaign": "deep30k-preflight", "master_seed": model.PREFLIGHT_SEED, "count": 1, "cases": [{"id": "x", "execution_fingerprint": "x", "files": {"main.cue": "u: 2\n"}, "mode": "single", "inputs": ["main.cue"]}]},
                "sha",
                formal_manifest_path=pm1,
                historical_manifest_path=root / "missing_old.json",
                ledger_path=ledger,
            )
        except auth_mod.AuthorizationError:
            missing_hist_rejected = True
        check("W09 missing historical manifest fails closed", missing_hist_rejected)

    # W10 determinism and tier plan
    tp1 = manifest_mod.tier_plan()
    tp2 = manifest_mod.tier_plan()
    totals = {t: 0 for t in model.COMPLEXITY_TIERS}
    for fam, mapping in tp1.items():
        for t in mapping.values():
            totals[t] += 1
    check("W10 tier plan deterministic and matches global complexity quotas", tp1 == tp2 and totals == model.COMPLEXITY_QUOTAS)
    r_a = families_mod.propose_recipe("A", "A01", random.Random(999), "three_plus", 1, 0)
    r_b = families_mod.propose_recipe("A", "A01", random.Random(999), "three_plus", 1, 0)
    c_a = generators.semantic_case_to_dict(families_mod.build_case(r_a))
    c_b = generators.semantic_case_to_dict(families_mod.build_case(r_b))
    check("W10 identical recipe rebuilds identical files/core/shape", c_a["files"] == c_b["files"] and c_a["semantic_core_fingerprint"] == c_b["semantic_core_fingerprint"] and c_a["dependency_shape_fingerprint"] == c_b["dependency_shape_fingerprint"])
    check("W10 canonical JSON ordered deterministically", runner_mod.canonical_json({"b": 1, "a": 2}) == '{"a":2,"b":1}')

    from .round3_checks import exercise
    exercise(check)
    from . import round4_checks
    round4_checks.exercise(check)
    passed = sum(1 for r in results if r["passed"])
    return {
        "schema": "cuesmith-deep30k-selftest-v1",
        "total": len(results),
        "passed": passed,
        "failed": len(results) - passed,
        "results": results,
    }
