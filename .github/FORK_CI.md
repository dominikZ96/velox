# Personal fork CI

`Fork Parquet validation` lives on `dominikZ96/velox`'s `main` branch. It
compiles the Type and Parquet reader test targets in the pinned official
Velox dependency image, then runs the Type suite and the selected Parquet
Reader/Metadata suites.

## Validate a feature branch

1. Push the feature branch to `dominikZ96/velox`.
2. Open a pull request in **dominikZ96/velox**, targeting **main**. A draft PR
   also runs validation. A PR targeting the upstream repository does not
   trigger this fork's workflow.
3. Every subsequent push to that open PR triggers validation automatically.
   A newer run cancels the previous run for the same PR.

Keep the CI files on the fork's `main`; they do not need to be committed to
the feature branch. The `pull_request` workflow checks out GitHub's merge
commit, which combines the base branch's CI files with the feature changes.
The feature branch remains suitable for a separate upstream PR.

The workflow can also be run manually from Actions on `main`. Manual runs
validate the selected ref, which must contain the workflow and script.

## Reports and cache

Each run uploads `parquet-validation-<run ID>` with build logs, environment
information, test logs, XML results, and ccache statistics. Artifacts are
retained for 14 days. Compilation caching is best effort; a first run in a
new cache scope can take substantially longer.

The workflow uses a read-only repository token, does not persist checkout
credentials, and runs only in `dominikZ96/velox`. Keep these CI files on the
personal fork when preparing contributions to upstream.
