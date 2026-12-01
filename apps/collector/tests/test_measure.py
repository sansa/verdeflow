import io
import json

from verdeflow_collector import measure


def run_measure(monkeypatch, capsys, spec):
    monkeypatch.setattr("sys.stdin", io.StringIO(json.dumps(spec)))
    code = measure.main()
    return code, capsys.readouterr()


def test_channel_ref_is_stamped_into_stream_provenance(monkeypatch, capsys):
    code, out = run_measure(monkeypatch, capsys, {
        "source": "simulated", "window_s": 1, "sample_rate_hz": 10,
        "run_id": "r", "attempt_id": "a", "channel_ref": "reg:channel/package-0",
        "config": {"power_w": 10},
    })
    assert code == 0
    doc = json.loads(out.out)
    assert doc["canonical_samples"]["stream"]["source"]["channel_ref"] == "reg:channel/package-0"
    assert doc["raw"], "native readings are returned for sealing as evidence"
    # the local result is bound to the stamped canonical document
    assert doc["result"]["provenance"]["canonical_artifact_digest"] == measure._digest(doc["canonical_samples"])


def test_without_channel_ref_the_source_provenance_is_unchanged(monkeypatch, capsys):
    code, out = run_measure(monkeypatch, capsys, {"source": "simulated", "window_s": 1, "sample_rate_hz": 10})
    assert code == 0
    # the simulated collector's own channel_ref is kept, not overwritten
    assert json.loads(out.out)["canonical_samples"]["stream"]["source"]["channel_ref"] == "reg:channel/sim"
