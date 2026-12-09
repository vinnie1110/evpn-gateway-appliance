# ega_test_aws_run — per-run AWS lane resources

Shared setup for every real-AWS test lane (draft, CORENET-7500 PR #52 lane
work). Allocates exactly what a run needs and nothing more:

- the CGW Elastic IPs (unattached: public, so preflight accepts them, but
  unreachable by AWS — control-plane lanes stay control-plane-only),
- the throwaway EC2 key pair (private material discarded; never used),
- the runner's egress IP as the admin CIDR (never an open admin plane),

and records all of it in a run-vars JSON file so provisioning, assertions
and teardown share one cleanup identity across separate ansible-playbook
invocations. `tasks/cleanup.yml` releases the same resources idempotently
(best-effort; leaks surface via `ega_test_aws_teardown`'s survival checks).

Run it on localhost with `connection: local`. Requires
`evpn_aws_infra_project_name` (unique per run — every AWS call the lanes
make is tag-filtered on it) and `evpn_aws_infra_aws_region`.
