#!/usr/bin/env python3
"""Regression test for the Helm values the role passes to Cilium.

roles/k3s_server_post/templates/values.cilium.yml.j2 renders the values file
for `cilium install` / `cilium upgrade`. This test renders it and checks that:

  - it is a YAML mapping without dotted keys (dotted paths only work with
    --helm-set; in a values file `bpf.masquerade` would be a literal key that
    Cilium ignores),
  - the Envoy and Hubble switches follow cilium_envoy and cilium_hubble,
  - every key in cilium_helm_variable_keys (roles/k3s_server_post/vars/main.yml),
    the keys later role tasks rely on, is rendered, so the conflict check
    compares keys that actually exist,
  - every mapped variable changes the value of its key, so the map does not
    tie a key to a variable that does not drive it,
  - in tunnel mode with BGP, ipv4NativeRoutingCIDR follows cilium_exportPodCIDR
    whether it is a boolean or a string such as "false".
"""

from __future__ import print_function

import os
import subprocess

import yaml
from jinja2 import Environment

TEMPLATE = os.path.join("roles", "k3s_server_post", "templates", "values.cilium.yml.j2")
ROLE_VARS = os.path.join("roles", "k3s_server_post", "vars", "main.yml")

# A configuration in which the template renders every optional key.
BASE = {
    "cilium_iface": "eth1",
    "cilium_routing_mode": "native",
    "cilium_mode": "native",
    "cilium_bgp": False,
    "cilium_exportPodCIDR": True,
    "cilium_hubble": True,
    "cilium_envoy": True,
    "cluster_cidr": "10.52.0.0/16",
    "kube_proxy_replacement": True,
    "enable_bpf_masquerade": True,
    "bpf_lb_algorithm": "maglev",
    "bpf_lb_mode": "hybrid",
}

# A different value for each variable, used to prove that it drives its keys.
ALTERNATIVES = {
    "cilium_bgp": {"cilium_bgp": True},
    "cilium_hubble": {"cilium_hubble": False},
}

MISSING = object()


def repo_root():
    return subprocess.check_output(
        ["git", "rev-parse", "--show-toplevel"], text=True
    ).strip()


def fail(message):
    raise SystemExit("Cilium Helm values test failed: " + message)


def ansible_bool(value):
    """Stand-in for Ansible's `bool` filter."""
    if isinstance(value, bool):
        return value
    return str(value).strip().lower() in ("yes", "on", "1", "true", "t", "y")


def render(root, **overrides):
    variables = dict(BASE, **overrides)
    env = Environment()
    env.filters["bool"] = ansible_bool
    with open(os.path.join(root, TEMPLATE), encoding="utf-8") as handle:
        text = env.from_string(handle.read()).render(**variables)
    values = yaml.safe_load(text)
    if not isinstance(values, dict):
        fail("rendered values are not a mapping:\n" + text)
    return values


def get_path(values, key):
    node = values
    for part in key.split("."):
        if not isinstance(node, dict) or part not in node:
            return MISSING
        node = node[part]
    return node


def assert_no_dotted_keys(values, prefix=""):
    for key, value in values.items():
        if "." in str(key):
            fail("values file contains the dotted key {0!r}".format(prefix + str(key)))
        if isinstance(value, dict):
            assert_no_dotted_keys(value, prefix + str(key) + ".")


def main():
    root = repo_root()
    with open(os.path.join(root, ROLE_VARS), encoding="utf-8") as handle:
        variable_keys = yaml.safe_load(handle)["cilium_helm_variable_keys"]

    values = render(root)
    assert_no_dotted_keys(values)

    if get_path(values, "bpf.masquerade") is not True:
        fail("bpf.masquerade is not rendered as a nested boolean")

    for enabled in (True, False):
        toggled = render(root, cilium_envoy=enabled, cilium_hubble=enabled)
        for key in ("envoy.enabled", "hubble.enabled", "hubble.relay.enabled", "hubble.ui.enabled"):
            if get_path(toggled, key) is not enabled:
                fail("{0} does not follow its variable when set to {1}".format(key, enabled))

    tunnel_bgp = {"cilium_mode": "tunnel", "cilium_routing_mode": "tunnel", "cilium_bgp": True}
    for export, expected in ((True, True), (False, False), ("true", True), ("false", False)):
        exported = render(root, cilium_exportPodCIDR=export, **tunnel_bgp)
        rendered = get_path(exported, "ipv4NativeRoutingCIDR") is not MISSING
        if rendered != expected:
            fail(
                "ipv4NativeRoutingCIDR rendered={0} in tunnel mode with BGP and "
                "cilium_exportPodCIDR={1!r}".format(rendered, export)
            )

    for key, variable in sorted(variable_keys.items()):
        base_value = get_path(values, key)
        if base_value is MISSING:
            fail("{0} is mapped to {1} but the template does not render it".format(key, variable))
        if variable not in ALTERNATIVES:
            fail("no alternative value for {0}; add one to ALTERNATIVES".format(variable))
        changed = get_path(render(root, **ALTERNATIVES[variable]), key)
        if changed == base_value:
            fail("{0} is mapped to {1} but does not change with it".format(key, variable))

    print("Cilium Helm values regression test passed")


if __name__ == "__main__":
    main()
