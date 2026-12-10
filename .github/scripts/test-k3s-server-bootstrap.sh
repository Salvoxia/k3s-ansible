#!/usr/bin/env bash

set -Eeuo pipefail

repo_root="$(git rev-parse --show-toplevel)"
main_tasks="$repo_root/roles/k3s_server/tasks/main.yml"
join_tasks="$repo_root/roles/k3s_server/tasks/join_master.yml"

for task_file in "$main_tasks" "$join_tasks"; do
  for property in \
    'Delegate=yes' \
    'TasksMax=infinity' \
    'KillMode=process' \
    'LimitNOFILE=1048576' \
    'LimitNPROC=infinity' \
    'LimitCORE=infinity'; do
    grep -Fq -- "$property" "$task_file" || {
      printf '%s is missing transient K3s property %s\n' "$task_file" "$property" >&2
      exit 1
    }
  done
done

if grep -Fq -- "node-role.kubernetes.io/master=true' -o=jsonpath" "$main_tasks"; then
  printf 'control-plane registration still depends on the optional legacy master role key\n' >&2
  exit 1
fi

grep -Fq -- "map('extract', hostvars, ['ansible_facts', 'hostname'])" "$main_tasks"
grep -Fq -- 'difference(nodes.stdout.split())' "$main_tasks"
grep -Fq -- 'crd/addons.k3s.cattle.io' "$main_tasks"
grep -Fq -- 'crd/helmcharts.helm.cattle.io' "$main_tasks"
grep -Fq -- 'crd/helmchartconfigs.helm.cattle.io' "$main_tasks"

# The bootstrap manifests must be applied before they are removed (race with
# the K3s deploy controller dropped kube-vip and MetalLB on slow hosts).
wait_line="$(grep -n -- '- name: Wait for K3s to apply the manifests deployed by this role' "$main_tasks" | cut -d: -f1)"
remove_line="$(grep -n -- '- name: Remove manifests and folders' "$main_tasks" | cut -d: -f1)"
if [[ -z "$wait_line" || -z "$remove_line" || "$wait_line" -ge "$remove_line" ]]; then
  printf 'bootstrap manifests are removed without waiting for K3s to apply them\n' >&2
  exit 1
fi
grep -Fq -- '.spec.checksum' "$main_tasks"

printf 'K3s transient bootstrap regression test passed\n'
