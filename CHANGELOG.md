# Changelog

## v2.4.0 - 2026-12-02

### What's Changed

* ci: add a ci job that sums up the pull request checks by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/29
* chore(deps): bump stefanzweifel/changelog-updater-action from 1.12.0 to 1.13.1 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/27
* chore(deps): bump actions/create-github-app-token from 3.3.0 to 3.4.0 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/28
* feat: update team API tokens by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/30
* feat: upgrade and rotate the DKIM key of a domain by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/31
* feat: manage the custom tracking domain of a project by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/32
* chore(deps): bump stefanzweifel/changelog-updater-action from 1.13.1 to 1.13.3 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/34
* chore(deps-dev): bump ex_doc from 0.40.4 to 0.40.5 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/35
* feat: support inbound malware quarantine, unmatched action and complaint rate by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/36
* feat: manage the inbound rules of a route by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/37

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v2.3.0...v2.4.0

## v2.3.0 - 2026-10-30

### What's Changed

* feat: add the inbound.rejected webhook event by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/23
* feat: manage project API tokens by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/24
* feat: manage team API tokens by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/25
* chore(deps): bump mint from 1.10.2 to 1.11.0 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/11

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v2.2.0...v2.3.0

## v2.2.0 - 2026-10-23

### What's Changed

* chore(deps): bump req from 0.7.4 to 0.7.5 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/13
* feat: add messages resend by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/14
* feat: add per-email idempotency keys to batch send by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/15
* feat: add webhook delivery retry by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/17
* chore(deps): bump actions/create-github-app-token from 3.2.0 to 3.3.0 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/18
* feat: add team invites by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/19
* feat: add team role management by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/20
* feat: add team member removal and a project filter for the member list by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/21

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v2.1.0...v2.2.0

## v2.1.0 - 2026-10-11

### What's Changed

* feat: add analytics_pages, retry_after on server errors and the latest API types by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/12

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v2.0.0...v2.1.0

## v2.0.0 - 2026-10-04

### What's Changed

* feat(webhooks): support Basic Auth credentials and read flags by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/9
* feat!: Lettermint Elixir SDK 2.0 by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/10

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v1.2.0...v2.0.0

## v1.1.0 - 2026-09-14

### What's Changed

* Bump actions/cache from 5 to 6 by @dependabot[bot] in https://github.com/lettermint/lettermint-elixir/pull/1
* feat: add typed message tags by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/2
* chore: add all team as code owners by @bjarn in https://github.com/lettermint/lettermint-elixir/pull/3

### New Contributors

* @dependabot[bot] made their first contribution in https://github.com/lettermint/lettermint-elixir/pull/1
* @bjarn made their first contribution in https://github.com/lettermint/lettermint-elixir/pull/2

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/compare/v1.0.0...v1.1.0

## v1.0.0 - 2026-09-07

- Add separate sending and team clients.
- Add all public API-key operations, generated models, and enum values.
- Add an immutable email builder, batch sending, and scheduled messages.
- Add webhook signature verification and API source contract tests.

**Full Changelog**: https://github.com/lettermint/lettermint-elixir/commits/v1.0.0

## Unreleased
