#!/usr/bin/env bash
# Real-AWS VPN lifecycle lane runner (draft). See test/aws/README.md.
#
# Opt-in only: requires explicit EGA_AWS_LANE=1 plus a working credential
# chain and region. Uses a collision-resistant run ID (mktemp entropy) so
# tag-filtered calls cannot touch anything but this run's resources, keeps
# every run artifact in a private per-run directory, and always tears down
# even when the playbook fails.
#
# Per-run resources (CGW Elastic IPs, throwaway key pair, admin CIDR) are
# allocated by the shared ega_test_aws_run role and recorded in a vars
# file — one cleanup identity shared by provisioning, assertions and the
# teardown trap. The teardown is armed only AFTER the collections are
# installed (a build failure never triggers a teardown against an ambient
# collection path) and only runs when the ledger exists: no ledger means
# this run provably never acquired ownership (e.g. an identity-collision
# refusal — tearing that name down would hit ANOTHER run's resources).
set -euo pipefail

cd "$(dirname "$0")/../.."

if [[ "${EGA_AWS_LANE:-}" != "1" ]]; then
  echo "refusing to run: set EGA_AWS_LANE=1 to opt into the real-AWS lane" >&2
  exit 1
fi
command -v aws >/dev/null || { echo "aws CLI not found" >&2; exit 1; }
command -v ansible-playbook >/dev/null || {
  echo "ansible-playbook not found; run inside the CI image, e.g.:" >&2
  echo "  podman run --rm -v \$PWD:/src:Z -v ~/.aws:/root/.aws:ro localhost/evpn-gateway-appliance-ci:local bash /src/test/aws/run.sh" >&2
  exit 1
}
aws sts get-caller-identity >/dev/null || { echo "no working AWS credentials" >&2; exit 1; }
: "${AWS_DEFAULT_REGION:?export AWS_DEFAULT_REGION}"

# Private per-run directory: log, ledger and collections never collide
# with (or leak into) another run. The mktemp suffix is the collision-
# resistant run ID.
rundir="$(mktemp -d /tmp/ega-awstest.XXXXXXXXXX)"
run_id="${rundir##*.}"
project="ega-awstest-CORENET-7500_manual-${run_id}"
log="$rundir/run.log"
vars_file="$rundir/vars.json"

cleanup() {
  orig_rc=$?
  teardown_rc=0
  echo "=== teardown (always) ==="
  if [[ ! -f "$vars_file" ]]; then
    # No ledger: this run never acquired ownership (refusal or pre-
    # allocation failure). Tearing the name down could destroy another
    # run's resources; the Project tag is the recovery path instead.
    echo "no ledger: this run never acquired ownership; skipping teardown for $project" >&2
  else
    # The shared teardown path: role teardown (FQCN), survival probes
    # (deleted/deleting don't count; query failure = could-not-verify),
    # then this run's EIPs and key pair. Enforced: a survivor or an
    # unverifiable state fails the run. The ORIGINAL exit status is
    # preserved unless teardown itself fails (reported separately).
    ansible-playbook test/aws/playbooks/teardown.yml \
      -i test/aws/inventory/hosts.yml \
      -e evpn_aws_infra_project_name="$project" \
      -e evpn_aws_infra_aws_region="$AWS_DEFAULT_REGION" \
      -e @"$vars_file" \
      >>"$log" 2>&1 || teardown_rc=$?
  fi
  echo "log: $log (original rc=$orig_rc, teardown rc=$teardown_rc)"
  if [[ "$orig_rc" -ne 0 ]]; then
    exit "$orig_rc"
  fi
  exit "$teardown_rc"
}

# Build and install BOTH collections from THIS checkout, so the lane tests
# the exact artifact customers consume plus this tree's test helpers — not
# whatever collections are already installed on the host or in an image.
colpath="$rundir/collections"
mkdir -p "$colpath"
ansible-galaxy collection build ansible/ --output-path "$colpath" --force >/dev/null
ansible-galaxy collection build test/ansible/ --output-path "$colpath" --force >/dev/null
ansible-galaxy collection install "$colpath"/network-evpn_gateway-*.tar.gz \
  --collections-path "$colpath" --force >/dev/null
ansible-galaxy collection install "$colpath"/network-evpn_gateway_test-*.tar.gz \
  --collections-path "$colpath" --force >/dev/null
# Prepend (not replace) so collection dependencies (amazon.aws etc.) remain
# resolvable from the image's default collections paths.
export ANSIBLE_COLLECTIONS_PATH="$colpath${ANSIBLE_COLLECTIONS_PATH:+:$ANSIBLE_COLLECTIONS_PATH}:/opt/app-root/src/.ansible/collections:/usr/share/ansible/collections"

# Collections installed and resolvable: NOW the teardown can be armed
# safely (before the first possible AWS write, which is the setup play).
trap cleanup EXIT

echo "project: $project"
echo "log:     $log"
# Provenance preflight (Chai round-3): the cleanup tasks are identified by
# digest at the RESOLVED per-run install path, and the run REFUSES to
# start unless they match the reviewed baseline — a wrong-path or stale
# cleanup (the 2026-12-03 CORENT-7500 incident class) stops BEFORE the
# first AWS write. Collection resolution is pinned by logging the exact
# installed copy and the effective search path (colpath first).
_cleanup_yml="$colpath/ansible_collections/network/evpn_gateway_test/roles/ega_test_aws_run/tasks/cleanup.yml"
_cleanup_sum="$(sha256sum "$_cleanup_yml" 2>/dev/null)" || _cleanup_sum=""
_cleanup_digest="${_cleanup_sum%% *}"
EGA_CLEANUP_SHA256="${EGA_CLEANUP_SHA256:-d3a7dae5fe3c506d181788e76abdb81ed9cadfa7306ad385ecd4c3db6bc8743e}"
echo "provenance:"
echo "  git-head:         $(git rev-parse HEAD 2>/dev/null || echo unknown)"
echo "  git-dirty:        $(git status --porcelain --untracked-files=no -- ansible/ test/ 2>/dev/null | wc -l) tracked-tree changes"
echo "  runner-image:     ${EGA_RUNNER_IMAGE:-unknown}"
echo "  collections-path: $ANSIBLE_COLLECTIONS_PATH"
echo "  installed roles:  $(ansible-galaxy collection list network.evpn_gateway_test --collections-path "$colpath" 2>/dev/null | tail -n +3 | tr -s ' ')"
echo "  cleanup-yml:      ${_cleanup_yml}$([[ -n "$_cleanup_sum" ]] || echo ' (MISSING)')"
echo "  cleanup-sha256:   ${_cleanup_digest:-MISSING}"
if [[ -z "$_cleanup_sum" ]]; then
  echo "REFUSING: cleanup.yml not readable at the per-run install path" >&2
  exit 2
fi
if [[ "$_cleanup_digest" != "$EGA_CLEANUP_SHA256" ]]; then
  echo "REFUSING: cleanup.yml digest $_cleanup_digest != reviewed baseline $EGA_CLEANUP_SHA256" >&2
  echo "(if the draft legitimately changed, update EGA_CLEANUP_SHA256 after review)" >&2
  exit 2
fi

# Per-run resources (CGW EIPs, key pair, admin CIDR) via the shared role.
ansible-playbook test/aws/playbooks/setup.yml \
  -i test/aws/inventory/hosts.yml \
  -e evpn_aws_infra_project_name="$project" \
  -e evpn_aws_infra_aws_region="$AWS_DEFAULT_REGION" \
  -e ega_test_run_vars_file="$vars_file" 2>&1 | tee -a "$log"

# Validate the ledger before any lifecycle phase consumes it: readable
# JSON, exactly the whitelisted keys, two distinct bare IPv4 addresses.
# The sanitized file is what later invocations receive, so a corrupt or
# overreaching ledger cannot override the run identity.
python3 - "$vars_file" <<'PYEOF'
import json, sys, ipaddress
path = sys.argv[1]
with open(path) as f:
    raw = json.load(f)
allowed = {"ega_test_cgw_ips", "ega_test_eip_allocations",
           "ega_test_key_name", "ega_test_admin_cidr",
           "evpn_aws_infra_admin_cidr", "evpn_aws_infra_ssh_key_name"}
extra = set(raw) - allowed
assert not extra, f"ledger carries unexpected keys: {sorted(extra)}"
ips = raw["ega_test_cgw_ips"]
assert isinstance(ips, list) and len(ips) == 2, "ledger must carry exactly two CGW IPs"
for ip in ips:
    assert "/" not in ip, f"CGW IP {ip} must be a bare address"
    assert ipaddress.ip_address(ip).version == 4, f"CGW IP {ip} is not IPv4"
assert len(set(ips)) == 2, "CGW IPs must be distinct"
allocs = raw["ega_test_eip_allocations"]
assert isinstance(allocs, list) and len(allocs) == len(ips), "allocation IDs must match the CGW IPs"
assert all(isinstance(a, str) and a for a in allocs), "allocation IDs must be nonempty strings"
with open(path, "w") as f:
    json.dump({k: raw[k] for k in allowed}, f, indent=4)
PYEOF

# Phase 1 (negative preflight) runs in its own ansible-playbook process:
# include_role vars persist per host for the whole run, so the reserved ASN
# must not share a process with the real provisioning phases.
ansible-playbook test/aws/playbooks/aws_vpn_lifecycle.yml \
  -i test/aws/inventory/hosts.yml \
  --tags negative_preflight \
  -e evpn_aws_infra_project_name="$project" \
  -e evpn_aws_infra_aws_region="$AWS_DEFAULT_REGION" \
  -e @"$vars_file" \
  -e ega_aws_lane_log="$log" 2>&1 | tee -a "$log"

# The positive run skips BOTH tagged plays (negative_preflight and
# psk_selftest): --skip-tags negative_preflight alone would still select
# the self-test play (play-level tags inherit to its tasks).
ansible-playbook test/aws/playbooks/aws_vpn_lifecycle.yml \
  -i test/aws/inventory/hosts.yml \
  --skip-tags negative_preflight,psk_selftest \
  -e evpn_aws_infra_project_name="$project" \
  -e evpn_aws_infra_aws_region="$AWS_DEFAULT_REGION" \
  -e @"$vars_file" \
  -e ega_aws_lane_log="$log" 2>&1 | tee -a "$log"

# The self-test is fixture-only; run it in the same CI context so the
# per-tunnel comparison logic is exercised exactly as the lane uses it.
ansible-playbook test/aws/playbooks/aws_vpn_lifecycle.yml \
  -i test/aws/inventory/hosts.yml \
  --tags psk_selftest \
  -e evpn_aws_infra_project_name="$project" \
  -e evpn_aws_infra_aws_region="$AWS_DEFAULT_REGION" \
  -e @"$vars_file" \
  -e ega_aws_lane_log="$log" 2>&1 | tee -a "$log"
