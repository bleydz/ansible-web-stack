"""Check the cloud inventory files against the options each plugin really has.

Needs the collections from requirements-cloud.yml, but no cloud account: ansible-doc describes a
plugin without running it. This catches a misspelt or removed option, not a wrong region or login.
"""

import json
import subprocess
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).parent.parent
FILES = sorted((ROOT / "inventories/cloud").glob("*.yml"))
CONTRACT = {"ansible_host", "ansible_port", "ansible_user", "private_address", "service_url"}


def plugin_options(plugin):
    result = subprocess.run(
        ["ansible-doc", "-t", "inventory", "-j", plugin],
        cwd=ROOT, capture_output=True, text=True, check=True,
    )
    return json.loads(result.stdout)[plugin]["doc"]["options"]


def test_there_is_one_file_per_cloud():
    assert len(FILES) == 3


@pytest.mark.parametrize("path", FILES, ids=lambda p: p.name)
def test_inventory_file(path):
    config = yaml.safe_load(path.read_text())
    options = plugin_options(config["plugin"])

    names = set(options)
    for option in options.values():
        names.update(option.get("aliases", []))
    assert set(config) - {"plugin"} <= names

    for name, option in options.items():
        if option.get("required"):
            assert name in config

    # Azure calls the setting hostvar_expressions, the others compose.
    host_vars = config.get("compose") or config["hostvar_expressions"]
    assert set(host_vars) == CONTRACT

    # An empty prefix and separator make the groups exactly "web" and "lb".
    [group] = config["keyed_groups"]
    assert (group["prefix"], group["separator"]) == ("", "")

    # The plugin ignores files that do not end in its own name.
    assert path.stem.endswith("." + config["plugin"].rsplit(".", 1)[1])
