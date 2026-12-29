# Releasing p3

A release is a pushed tag `v<version>`. `.github/workflows/release.yml` builds,
tests and packages every platform from it, and publishes only when all have
passed. Run by hand it does the same without publishing: a rehearsal.

1. **Version.** Set it in `CMakeLists.txt` (`project(p3 VERSION ...)` and
   `P3_VERSION_SUFFIX`, `-rc.1` or empty), and run `utils/gen-selfhost-tables.py`.
2. **Summary.** `utils/release-notes.sh --new` starts `docs/releases/<version>.md`,
   with what was merged since the last release in a comment. Write it from that
   list, for someone who uses p3 and has not followed the pull requests:
   - reasons to upgrade first: crashes, security problems, wrong results;
   - what is new, with links to the posts and docs that show it;
   - what behaves differently or stops compiling.

   The summary of a final release covers its release candidates too. Delete the
   comment and the `TODO`s; `utils/release-notes.sh` then prints the file and
   finds nothing to complain about.
3. **Merge** both to `main`, and wait until its CI is green.
4. **Rehearse:** `gh workflow run release.yml --ref main`. It stops at once if
   the summary is missing or not finished, and shows it on the run's page.
5. **Try the packages of the rehearsal** (its artifacts): every feature that the
   summary names must work with them, not only with p3 built from source.
   (Programs for 32-bit Windows, for one, need the latter.)
6. **Tag** the commit that was rehearsed, and push the tag:

   ```
   git tag -a v0.2.0-rc.1 -m "p3 0.2.0-rc.1" COMMIT
   git push origin v0.2.0-rc.1
   ```

   The release has the summary, then GitHub's list of pull requests.
7. **Look at the release:** the archives, their checksums, and the summary. Then
   correct what said "not released yet", on the web site for one.

If a job ends with "not acquired by Runner", GitHub had no machine for it:
`gh run rerun <run> --failed` runs that job and what depends on it again.

A summary can still be changed after the release: change the file on `main`,
and the release with `gh release edit v<version> --notes-file FILE`. That
replaces the whole text, so put the list of pull requests back below it.
