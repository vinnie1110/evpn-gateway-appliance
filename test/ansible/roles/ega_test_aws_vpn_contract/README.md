# ega_test_aws_vpn_contract — VPN contract assertions for real-AWS lanes

Shared assertions for the AWS Site-to-Site VPN part of PR #52 (draft).
Runs on the Ansible controller. The caller provisions via
`network.evpn_gateway.evpn_aws_infra`, reads the VPNs back, runs the
role's `vpn_handoff` entry point, then includes this role with:

- `ega_test_vpns` — `ec2_vpc_vpn_info` result for the project (available)
- `ega_test_appliances` — the inventory appliances' CGW IPs (list)
- `ega_test_tunnels` — flattened `options.tunnel_options` of those VPNs
- `evpn_aws_infra_vpn` — the role's read-only handoff fact
- `ega_aws_lane_log` — the run log path (secret hygiene)

Asserts the provisioned contract (count, Name tags, two tunnels per VPN,
pinned options, inside CIDRs), the PSK contract (count, charset,
case-sensitive uniqueness, and **per-tunnel preservation** against the
AWS-returned value, joined by outside IP within the same VPN — aggregate
checks pass with swapped keys), the handoff schema deploy.yml consumes,
and log hygiene (no PSK in the run log).

Everything touching PSKs runs under `no_log` with sanitized diagnostics.

## Self-test

`tasks/psk_selftest.yml` exercises `tasks/psk_compare.yml` against inline
documentation-address fixtures, no AWS access needed:

- matching keys pass (also proving the join is by address, not order);
- **swapped keys fail** — the case aggregate checks cannot catch;
- a redacted AWS value fails as a prerequisite, never an equality pass.

Run it with any localhost playbook that does
`include_role: name: network.evpn_gateway_test.ega_test_aws_vpn_contract,
tasks_from: psk_selftest` with `--tags psk_selftest` on the include.
