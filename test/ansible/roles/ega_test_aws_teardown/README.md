# ega_test_aws_teardown — one idempotent cleanup path

Shared teardown for real-AWS lanes (draft). Invoked on normal exit, on
failure (from the runner's trap, with `ega_test_teardown_enforce=false` so
the original failure is preserved — the caller reads the verdict fact), and
for explicit destroy. Safe from partial provisioning.

Order: the shipped role's own teardown via FQCN `tasks_from: teardown`
(the shipped `teardown-aws.yml` bare-name bug is not worked around here —
PR feedback), then survival probes (AWS lingers `deleted` rows in
describe-* responses, so only live states count; 6 probes, 20s between;
query failure = "could not verify", never a clean verdict), then the
per-run resources from `ega_test_aws_run` (CGW Elastic IPs, throwaway key
pair, best-effort).

Verdict fact `ega_test_teardown_verdict`: `clean`, `survivors`, or
`could-not-verify`. Requires `evpn_aws_infra_project_name` and
`evpn_aws_infra_aws_region`; consumes `ega_test_eip_allocations` /
`ega_test_key_name` from the run-vars file when present.
