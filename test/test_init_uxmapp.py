import importlib.util
import json
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "docker-compose/opensearch-dashboards/init/init-uxmapp.py"
DEFINITIONS = ROOT / "docker-compose/opensearch-dashboards/init/uxmapp"


def load():
    requests = types.ModuleType("requests")
    requests.exceptions = types.SimpleNamespace(RequestException=Exception)
    urllib3 = types.ModuleType("urllib3")
    urllib3.disable_warnings = Mock()
    urllib3.exceptions = types.SimpleNamespace(InsecureRequestWarning=Warning)
    spec = importlib.util.spec_from_file_location("init_uxmapp", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    with patch.dict(sys.modules, {"requests": requests, "urllib3": urllib3}):
        spec.loader.exec_module(module)
    return module


def resp(status, body=None):
    return Mock(status_code=status, json=Mock(return_value=body or {}), text="", raise_for_status=Mock())


class InitUxmappTests(unittest.TestCase):
    def setUp(self):
        self.m = load()

    def test_definitions_load_in_dependency_order(self):
        kinds = [k for k, _, _ in self.m.load_definitions(DEFINITIONS)]
        self.assertEqual(kinds, sorted(kinds, key=[k for k, _ in self.m.KINDS].index))
        names = {n for _, n, _ in self.m.load_definitions(DEFINITIONS)}
        self.assertTrue({"uxmapp_metrics", "otel-derived-source@mappings",
                         "semconv-resource-to-ecs-derived-source@mappings",
                         "uxmapp_metrics_lifecycle"} <= names)

    def test_index_template_components_are_defined(self):
        defs = self.m.load_definitions(DEFINITIONS)
        components = {n for k, n, _ in defs if k == "component_templates"}
        for kind, name, body in defs:
            if kind == "index_templates":
                self.assertTrue(set(body.get("composed_of", [])) <= components, name)

    def test_subset_compare_handles_string_settings_and_extra_server_fields(self):
        wanted = {"template": {"settings": {"index": {"derived_source": {"enabled": True}}}}, "priority": 0}
        current = {"template": {"settings": {"index.derived_source.enabled": "true"}}, "priority": 0,
                   "version": 3}
        self.assertTrue(self.m.is_subset(wanted, current))
        self.assertFalse(self.m.is_subset({"priority": 1}, current))

    def test_missing_object_is_created_and_existing_equal_is_left_alone(self):
        body = {"policy": {"description": "x", "states": []}}
        calls = []

        def fake(method, path, **kwargs):
            calls.append((method, path))
            if method == "GET":
                return resp(404)
            return resp(201)

        with patch.object(self.m, "_os", fake):
            self.assertEqual(self.m.apply_definition("ism_policies", "p", body, False), "created")
        self.assertEqual(calls, [("GET", "_plugins/_ism/policies/p"), ("PUT", "_plugins/_ism/policies/p")])

        existing = {"_seq_no": 4, "_primary_term": 2,
                    "policy": {"policy_id": "p", "description": "x", "states": [], "last_updated_time": 1}}
        with patch.object(self.m, "_os", lambda method, path, **kw: resp(200, existing)):
            self.assertEqual(self.m.apply_definition("ism_policies", "p", body, False), "unchanged")

    def test_changed_policy_is_updated_conditionally_and_dry_run_writes_nothing(self):
        existing = {"_seq_no": 4, "_primary_term": 2, "policy": {"description": "old", "states": []}}
        body = {"policy": {"description": "new", "states": []}}
        calls = []

        def fake(method, path, **kwargs):
            calls.append((method, path))
            return resp(200, existing)

        with patch.object(self.m, "_os", fake):
            self.assertEqual(self.m.apply_definition("ism_policies", "p", body, True), "would be updated")
            self.assertEqual([c for c in calls if c[0] != "GET"], [])
            self.assertEqual(self.m.apply_definition("ism_policies", "p", body, False), "updated")
        self.assertIn(("PUT", "_plugins/_ism/policies/p?if_seq_no=4&if_primary_term=2"), calls)

    def test_never_deletes(self):
        self.assertNotIn("DELETE", SCRIPT.read_text())
