# Real-AWS VPN lifecycle lane (draft, CORENET-7500 PR #52)

Opt-in test lane for the part of PR #52 that the emulated e2e lane cannot
cover: the actual AWS API interactions in `evpn_aws_infra` — preflight
validation, customer gateway + two-tunnel VPN creation with pinned options,
AWS-generated keys, read-back, the read-only `vpn_handoff` contract, the
re-run guard, teardown cleanliness and secret hygiene.

## What this lane covers (needs credentials, cannot be emulated)

- `tasks/vpn_preflight.yml` rejecting bad inputs *before* any resource is
  created (bad CGW IP, reserved ASN, colliding inside CIDRs, project VPN
  already present).
- `tasks/vpn_connection.yml` creating one CGW + one two-tunnel VPN per
  appliance on the TGW with the pinned options (IKEv2, AES256-GCM-16,
  SHA2-256, DH14, lifetimes/DPD) and reading them back.
- AWS generating 32-char PSKs (letters, digits, periods, underscores; no
  leading zero), delivered only through `no_log` facts.
- `tasks/vpn_handoff.yml` read-only contract: exact match by `Name` tag,
  duplicate/extra VPN detection, ASN consistency.
- `tasks/teardown_vpn.yml` removing exactly the project's VPNs and CGWs,
  tag-filtered, and nothing else.
- Log hygiene: the PSKs never appear in the run log.

## What stays in the emulated lane (credentials are not enough)

- IKE/BGP session bring-up and `vgw_telemetry` UP assertions: the CGW IPs
  are unattached Elastic IPs, so AWS can never reach them. Real data-plane
  validation needs a routable public on-prem endpoint, which is what
  `test/e2e` scenario `ipsec` emulates.
- MTU/MSS behavior (CORENET-7709 anyway).

## Safety and cost rules

- **Never runs in PR CI.** Opt-in only: the runner refuses to start unless
  `AWS_*` credentials and `AWS_DEFAULT_REGION` are exported and
  `EGA_AWS_LANe=1` is set explicitly.
- **Unique project name per run** (`ega-awstest-<epoch>`): every AWS call is
  tag-filtered on `Project`, so a run can only ever touch its own resources.
- **Always teardown**: the runner traps failures and still runs
  `teardown-aws.yml`; the lane fails if any tagged VPN/CGW survives.
- **Billing guard**: VPN connections bill hourly whether or not tunnels come
  up, so the lane is short-lived and single-scenario.

## Run

```bash
source <(aws configure export-credentials --format env)
export AWS_DEFAULT_REGION=eu-west-1
EGA_AWS_LANE=1 test/aws/run.sh
```
