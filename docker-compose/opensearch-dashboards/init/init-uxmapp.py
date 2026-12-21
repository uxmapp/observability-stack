#!/usr/bin/env python3
"""Install uxmapp's own OpenSearch objects: component templates, index templates (data streams),
ingest pipelines and ISM policies.

The definitions are JSON files under DEFINITIONS_DIR (docker-compose/opensearch-dashboards/init/uxmapp/),
one object per file, named after the object:

    component_templates/<name>.json   PUT _component_template/<name>
    index_templates/<name>.json       PUT _index_template/<name>
    ingest_pipelines/<name>.json      PUT _ingest/pipeline/<name>
    ism_policies/<name>.json          PUT _plugins/_ism/policies/<name>

Runs on every `docker compose up` (the uxmapp-init service), so a new server and an upgraded one get
the same objects. An object is only written when it is missing or differs from the file. Nothing is
deleted, and no policy is attached to an existing index: an ISM policy's ism_template only applies to
indices created after the policy exists.

    python init-uxmapp.py             apply
    python init-uxmapp.py --dry-run   print what would change, change nothing
"""

import json
import os
import sys
import time
from pathlib import Path

import requests
import urllib3

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

_protocol = os.getenv("OPENSEARCH_PROTOCOL", "https")
OPENSEARCH_ENDPOINT = f"{_protocol}://{os.getenv('OPENSEARCH_HOST', 'opensearch')}:{os.getenv('OPENSEARCH_PORT', '9200')}"
USERNAME = os.getenv("OPENSEARCH_USER", "admin")
PASSWORD = os.getenv("OPENSEARCH_PASSWORD", "")
DEFINITIONS_DIR = Path(os.getenv("UXMAPP_DEFINITIONS_DIR", "/config/uxmapp"))

# Order matters: index templates reference component templates.
KINDS = (
    ("component_templates", "_component_template/{name}"),
    ("index_templates", "_index_template/{name}"),
    ("ingest_pipelines", "_ingest/pipeline/{name}"),
    ("ism_policies", "_plugins/_ism/policies/{name}"),
)


def _os(method, path, **kwargs):
    return requests.request(method, f"{OPENSEARCH_ENDPOINT}/{path}", auth=(USERNAME, PASSWORD),
                            verify=False, timeout=60, **kwargs)


def _normalize(value):
    """OpenSearch returns settings as strings ("true", "1"); compare scalars as strings."""
    if isinstance(value, dict):
        return {k: _normalize(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_normalize(v) for v in value]
    if isinstance(value, bool):
        return str(value).lower()
    return str(value) if value is not None else None


def _flatten(value, prefix=""):
    flat = {}
    for key, item in value.items():
        if isinstance(item, dict):
            flat.update(_flatten(item, f"{prefix}{key}."))
        else:
            flat[f"{prefix}{key}"] = item
    return flat


def _flatten_settings(value):
    """{"index": {"a": {"b": 1}}}, {"index.a.b": 1} and {"a.b": 1} compare equal."""
    if not isinstance(value, dict):
        return value
    return {(k if k.startswith("index.") else f"index.{k}"): v for k, v in _flatten(value).items()}


def is_subset(wanted, current):
    """True when every value in wanted is present and equal in current (current may have more)."""
    if isinstance(wanted, dict):
        if not isinstance(current, dict):
            return False
        for key, item in wanted.items():
            if key == "settings":
                if not is_subset(_flatten_settings(item), _flatten_settings(current.get(key) or {})):
                    return False
            elif not is_subset(item, current.get(key)):
                return False
        return True
    if isinstance(wanted, list):
        return isinstance(current, list) and len(wanted) == len(current) and \
            all(is_subset(w, c) for w, c in zip(wanted, current))
    return _normalize(wanted) == _normalize(current)


def current_definition(kind, name, body):
    """The object as OpenSearch has it, in the same shape as the file, or None when missing.
    For ISM policies also returns (seq_no, primary_term) for a conditional update."""
    path = dict(KINDS)[kind].format(name=name)
    resp = _os("GET", path)
    if resp.status_code == 404:
        return None, None
    resp.raise_for_status()
    data = resp.json()
    if kind == "component_templates":
        return data["component_templates"][0]["component_template"], None
    if kind == "index_templates":
        return data["index_templates"][0]["index_template"], None
    if kind == "ingest_pipelines":
        return data.get(name), None
    return {"policy": data["policy"]}, (data["_seq_no"], data["_primary_term"])


def apply_definition(kind, name, body, dry_run):
    """Create or update one object. Returns 'created', 'updated', 'unchanged' or 'failed'."""
    current, version = current_definition(kind, name, body)
    if current is not None and is_subset(body, current):
        return "unchanged"
    action = "created" if current is None else "updated"
    if dry_run:
        return f"would be {action}"
    path = dict(KINDS)[kind].format(name=name)
    if kind == "ism_policies" and version:
        path += f"?if_seq_no={version[0]}&if_primary_term={version[1]}"
    resp = _os("PUT", path, json=body)
    if resp.status_code not in (200, 201):
        print(f"  ⚠️  {kind}/{name}: {resp.status_code} {resp.text[:300]}")
        return "failed"
    return action


def load_definitions(directory=DEFINITIONS_DIR):
    """[(kind, name, body)] in install order."""
    found = []
    for kind, _ in KINDS:
        for path in sorted((directory / kind).glob("*.json")):
            found.append((kind, path.stem, json.loads(path.read_text())))
    return found


def wait_for_opensearch(attempts=60, delay_seconds=5):
    for attempt in range(1, attempts + 1):
        try:
            resp = _os("GET", "_cluster/health")
            if resp.status_code == 200 and resp.json().get("status") in ("green", "yellow"):
                return True
            print(f"  ⏳ OpenSearch not ready ({resp.status_code}), attempt {attempt}/{attempts}")
        except requests.exceptions.RequestException as e:
            print(f"  ⏳ OpenSearch not reachable ({e.__class__.__name__}), attempt {attempt}/{attempts}")
        time.sleep(delay_seconds)
    return False


def main(dry_run=False):
    print(f"🧩 uxmapp OpenSearch objects{' (dry run)' if dry_run else ''} from {DEFINITIONS_DIR}")
    if not wait_for_opensearch():
        print("  ❌ OpenSearch did not become ready")
        return 1
    failed = 0
    for kind, name, body in load_definitions():
        try:
            result = apply_definition(kind, name, body, dry_run)
        except (requests.exceptions.RequestException, KeyError, ValueError) as e:
            result = "failed"
            print(f"  ⚠️  {kind}/{name}: {e}")
        failed += result == "failed"
        print(f"  {'❌' if result == 'failed' else '✅'} {kind}/{name}: {result}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(dry_run="--dry-run" in sys.argv[1:]))
