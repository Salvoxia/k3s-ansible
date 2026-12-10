"""Filters for the Cilium Helm values of the k3s_server_post role."""

from __future__ import absolute_import, division, print_function

__metaclass__ = type

from collections.abc import Mapping


def cilium_prune_helm_values(role_values, user_values):
    """Return role_values without the keys that user_values sets to null.

    A null in the user values file (`key:` or `key: ~`) removes the key, and
    everything below it, from the values rendered by the role. Mappings are
    walked recursively; every other key is kept unchanged.
    """
    if not isinstance(role_values, Mapping) or not isinstance(user_values, Mapping):
        return role_values
    pruned = {}
    for key, value in role_values.items():
        if key in user_values:
            user_value = user_values[key]
            if user_value is None:
                continue
            value = cilium_prune_helm_values(value, user_value)
        pruned[key] = value
    return pruned


class FilterModule:
    """Cilium Helm values filters."""

    def filters(self):
        return {"cilium_prune_helm_values": cilium_prune_helm_values}
