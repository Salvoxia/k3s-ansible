#!/usr/bin/env bash
# Runs roles/k3s_server_post/tasks/cilium_values.yml with ansible-playbook on
# localhost and checks how it treats a user Cilium Helm values file:
#   - keys the role sets may be overridden, including variable-driven keys
#     that later role tasks do not rely on,
#   - a key set to null is removed from the role values, with everything
#     below it,
#   - checked keys (cilium_helm_variable_keys) may be repeated with the same
#     value, while a different value, type or case, or null, fails and names
#     the variable,
#   - a missing file, a relative path, or a non-mapping file fails clearly.

set -Eeuo pipefail

repo_root="$(git rev-parse --show-toplevel)"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

cat >"$work_dir/playbook.yml" <<'EOF'
---
- name: Check Cilium Helm values
  hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - name: Validate the Cilium Helm values file
      ansible.builtin.include_role:
        name: k3s_server_post
        tasks_from: cilium_values

    - name: Show the Cilium Helm values set by the role
      ansible.builtin.debug:
        var: _cilium_role_helm_values
EOF

failures=0

# run_case NAME EXPECT(pass|fail) EXPECTED_OUTPUT VALUES_FILE [EXTRA_VARS_JSON]
#   [UNEXPECTED_OUTPUT...]
run_case() {
  local name="$1" expect="$2" expected_output="$3" values_file="$4"
  local extra_vars="${5:-{\}}"
  local unexpected=("${@:6}")
  local unexpected_found="" pattern
  local output status=0

  output="$(
    ANSIBLE_ROLES_PATH="$repo_root/roles" \
      ANSIBLE_LOCALHOST_WARNING=false \
      ANSIBLE_INVENTORY_UNPARSED_WARNING=false \
      ANSIBLE_NOCOLOR=true \
      ansible-playbook "$work_dir/playbook.yml" \
      -e "cilium_iface=eth1" \
      -e "cilium_helm_values_file=$values_file" \
      -e "$extra_vars" 2>&1
  )" || status=$?

  for pattern in "${unexpected[@]}"; do
    if grep -Fq -- "$pattern" <<<"$output"; then
      unexpected_found="$pattern"
    fi
  done

  if [[ "$expect" == pass && "$status" -ne 0 ]]; then
    printf 'FAIL %s: expected the check to pass\n%s\n' "$name" "$output" >&2
    failures=$((failures + 1))
  elif [[ "$expect" == fail && "$status" -eq 0 ]]; then
    printf 'FAIL %s: expected the check to fail\n%s\n' "$name" "$output" >&2
    failures=$((failures + 1))
  elif [[ -n "$expected_output" ]] && ! grep -Fq -- "$expected_output" <<<"$output"; then
    printf 'FAIL %s: output does not contain %s\n%s\n' "$name" "$expected_output" "$output" >&2
    failures=$((failures + 1))
  elif [[ -n "$unexpected_found" ]]; then
    printf 'FAIL %s: output contains %s\n%s\n' "$name" "$unexpected_found" "$output" >&2
    failures=$((failures + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

values() {
  local file="$work_dir/$1.yml"
  cat >"$file"
  printf '%s' "$file"
}

run_case "no values file" pass "" ""

run_case "role keys overridden, checked keys repeated" pass \
  '"routingMode": "native"' \
  "$(values compatible <<'EOF'
operator:
  replicas: 2
k8sServiceHost: 192.0.2.10
routingMode: tunnel
kubeProxyReplacement: false
bpf:
  masquerade: false
hubble:
  enabled: true
  relay:
    enabled: true
  metrics:
    enabled: [dns, drop]
bgpControlPlane:
  enabled: false
EOF
)"

run_case "null removes role keys" pass \
  '"operator": {}' \
  "$(values nulls <<'EOF'
devices:
loadBalancer: ~
operator:
  replicas: ~
EOF
)" '{}' '"devices"' '"loadBalancer"' '"replicas"'

run_case "null for a key the role does not render" pass \
  '"routingMode": "tunnel"' \
  "$(values unrendered <<'EOF'
ipv4NativeRoutingCIDR:
EOF
)" '{"cilium_mode": "tunnel"}' '"ipv4NativeRoutingCIDR"'

run_case "different Hubble switch" fail \
  "hubble.relay.enabled is set by cilium_hubble; change the variable instead" \
  "$(values hubble_relay <<'EOF'
hubble:
  relay:
    enabled: false
EOF
)"

run_case "checked key as a string" fail \
  'hubble.enabled is set by cilium_hubble; change the variable instead' \
  "$(values hubble_string <<'EOF'
hubble:
  enabled: "true"
EOF
)"

run_case "checked key with different case" fail \
  'bgpControlPlane.enabled is set by cilium_bgp; change the variable instead' \
  "$(values bgp_case <<'EOF'
bgpControlPlane:
  enabled: "False"
EOF
)"

run_case "non-mapping parent of a checked key" fail \
  "hubble.enabled is set by cilium_hubble; change the variable instead" \
  "$(values hubble_scalar <<'EOF'
hubble: false
EOF
)"

run_case "null for a checked key" fail \
  "hubble.ui.enabled is set by cilium_hubble; change the variable instead" \
  "$(values hubble_null <<'EOF'
hubble:
  ui:
    enabled: ~
EOF
)"

run_case "every conflict is reported" fail \
  "bgpControlPlane.enabled is set by cilium_bgp; change the variable instead" \
  "$(values several <<'EOF'
hubble: ~
bgpControlPlane:
  enabled: true
EOF
)"

run_case "empty values file" pass "" "$(values empty </dev/null)"

run_case "values file is not a mapping" fail \
  "must contain a YAML mapping of Helm values" \
  "$(values list <<'EOF'
- routingMode
EOF
)"

run_case "relative path" fail \
  "cilium_helm_values_file must be an absolute path" \
  "cilium-values.yml"

run_case "missing file" fail \
  "cilium_helm_values_file must be an absolute path" \
  "$work_dir/does-not-exist.yml"

if [[ "$failures" -ne 0 ]]; then
  printf '%d Cilium Helm values check case(s) failed\n' "$failures" >&2
  exit 1
fi

printf 'Cilium Helm values check regression test passed\n'
