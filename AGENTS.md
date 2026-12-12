# Working in this repository

Read [CONTRIBUTING.md](CONTRIBUTING.md#change-workflow) before planning or editing. Apply the same workflow to
human and automated changes in every checkout. If the maintainer has provided `AGENTS.local.md` in this checkout,
read it for additional local constraints. Keep that file out of version control.

- Classify the whole change. Only a correction preserving behavior, meaning **and** obligations qualifies as minor.
- For substantive work require a focused proposal and independent external review before implementation.
  Check acceptance, obtain independent review of the result, verify findings, fix material issues and repeat
  acceptance and external review after fixes.
- Use the repository scripts. Preserve the five locales, architecture boundaries, offline behavior and test fakes.
  Never upload secrets, private inputs or an entire workspace to a reviewer.
- Work on a branch. Report evidence on the current revision, unverified items and blockers in the pull request.
  Do not merge with missing checks. Do not publish a release as a side effect of a change.
