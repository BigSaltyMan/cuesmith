"""Synthetic end-to-end checks for the two Round 4 audit regressions."""
from . import audit


def exercise(check):
    official = "u: unreferenced alias or let clause x:\n    .\\main.cue:2:5"
    final = "main.cue: u: unreferenced alias or let clause x (line 2, col 5)"
    spec = {
        "expected_error_kind": "StaticError", "expected_declaration": "x",
        "expected_path": ["u"], "expected_reason": "unreferenced",
        "observation_paths": [["u"]], "expected_line": 2, "expected_column": 5,
        "transformation": {"kind": "delete_last_static_reference", "declaration": "x"},
    }
    for label, message, matches in (
        ("official", official, True), ("candidate", final, True),
        ("other clause", official.replace("clause x", "clause xyz"), False),
        ("path impersonation", "x: unreferenced alias or let clause xyz (line 2, col 5)", False),
        ("sibling", final.replace(" u:", " v:"), False),
        ("alias conflict", "u: cannot have both alias and field x (line 2, col 5)", False),
        ("source position", final.replace("col 5", "col 6"), False),
        ("split evidence", official.replace("clause x", "clause y") + "\n" + final.replace(" u:", " v:"), False),
    ):
        message_result = {"status": "semantic_reject", "stderr": message}
        success = {"status": "success", "value": {}}
        for kind, before, after in (
            ("ACCEPT_TO_REJECT", success, message_result),
            ("REJECT_TO_ACCEPT", message_result, success),
        ):
            outcome, _ = audit.evaluate_relation(dict(spec, relation_kind=kind), before, after)
            check(f"E01 {kind} {label}", (outcome is audit.RelationOutcome.SATISFIED) == matches)

    for path, operation, message in (
        ("v.a.x", "optional_activation", "conflicting types int and string"),
        ("a.cost", "stale_derived_conflict", "conflicting values 43 and 42"),
        ("u.xs", "unsupported_list_position", "element at index 1 not allowed by earlier comprehension or reference cycle"),
    ):
        target = {"expected_error_kind": "ValueConflict", "expected_path": path.split("."),
                  "transformation": {"kind": operation}}
        check("E01 field " + path, audit._diagnostic_matches(f"{path}: {message}", target))
        check("E01 exact path " + path, not audit._diagnostic_matches(f"{path}z: {message}", target))
        check("E01 exact cause " + path, not audit._diagnostic_matches(f"{path}: invalid operation", target))

    ok = {"returncode": 0, "stdout": "{}", "stderr": ""}
    rejected = {"returncode": 1, "stdout": "", "stderr": official}
    timeout = dict(ok, timed_out=True)
    invalid = dict(ok, stdout="{}{}")
    scenarios = (
        ("MATCH_JSON", ok, ok, True),
        ("MATCH_REJECT", rejected, rejected, True),
        ("REJECT_DETAIL_DIFF", rejected, dict(rejected, stderr=final), True),
        ("REJECT_DETAIL_DIFF", rejected, dict(rejected, stderr=final.replace("clause x", "clause y")), False),
        ("REJECT_PATH_DIFF", rejected, dict(rejected, stderr=final.replace(" u:", " v:")), False),
        ("REJECT_KIND_DIFF", rejected, dict(rejected, stderr="u: conflicting values 1 and 2"), False),
        ("UNKNOWN_REJECT", rejected, dict(rejected, stderr="other error"), False),
        ("WRONG_ACCEPT", rejected, ok, False),
        ("WRONG_REJECT", ok, rejected, False),
        ("JSON_MISMATCH", ok, dict(ok, stdout="[]"), False),
        ("CANDIDATE_TIMEOUT", ok, timeout, False),
        ("CANDIDATE_CRASH", ok, dict(ok, returncode=-1), False),
        ("INVALID_TOOL_OUTPUT", ok, invalid, False),
        ("CANDIDATE_RESOURCE_LIMIT", ok, dict(rejected, stderr="resource limit exceeded"), False),
        ("OFFICIAL_FAULT", timeout, ok, False),
        ("HARNESS_ERROR", ok, ok, False),
    )
    for group in ("A", "G"):
        cases = []
        for i in range(2 if group == "G" else 1):
            case = {"id": str(i), "group": group, "family": group + "01", "mode": "single",
                    "files": {"main.cue": f"u: {i}\n"}, "inputs": ["main.cue"]}
            if group == "G":
                case.update(pair_id="p", relation={"pair_id": "p", "member_index": i,
                                                   "relation_kind": "EQUIVALENT_JSON"})
            cases.append(case)
        for idx, (category, off, cand, allowed) in enumerate(scenarios):
            records = [dict(id=c["id"], execution_fingerprint=audit.own_case_fingerprint(c),
                            official=ok, candidate=ok, primary_category="MATCH_JSON") for c in cases]
            records[-1].update(official=off, candidate=cand, primary_category=category)
            if category == "HARNESS_ERROR":
                records[-1]["harness_error"] = "synthetic"
            report = audit.audit_records({"cases": cases}, records)
            expected = allowed and (group != "G" or category == "MATCH_JSON")
            check(f"E02 {group} {idx} {category}", report["audit_integrity_valid"]
                  and report["campaign_semantic_pass"] is expected and report["valid"] is expected)
            if group == "G" and category in ("CANDIDATE_TIMEOUT", "CANDIDATE_CRASH"):
                check("E02 unavailable " + category, report["oracle_relations_valid"]
                      and not report["relations_decidable"] and report["relation_matches"] == 0
                      and bool(report["candidate_relation_unavailable"]))
        check("E02 missing " + group, not audit.audit_records({"cases": cases}, [])["campaign_semantic_pass"])
    check("E02 empty", not audit.audit_records({"cases": []}, [])["campaign_semantic_pass"])
