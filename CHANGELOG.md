# Changelog

## November 13, 2026

- **This change requires Fabricate >= 5.0.0**
- Added new `DANGEROUS_FABRICATE_ALLOW_INTERNAL_IPS` env var, which allows Fabricate to connect to specific private subnets, IPs or domains. Connections to private IP addresses are blocked by default. Also added `FABRICATE_GCP_IMPERSONATOR_*` and `FABRICATE_AWS_ASSUMER_ROLE_ARN` env vars. No infrastructure changes are required.
- See full v5.0.0 changelog: https://www.tonic.ai/tonic-fabricate-release-notes/5-0-0

## November 11, 2026

- **This change requires Fabricate >= 4.41.0**
- Updated Docker images to the latest v4.41.0. This is the first stable version that works with the Helm charts.

## October 14, 2026

- **This change requires Fabricate >= 4.36.1-af95be0f55e0**
- Initial release.
