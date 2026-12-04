# Self-hosted runners

`.github/workflows/self-hosted.yml` builds and tests p3 on a machine of ours,
next to the GitHub-hosted jobs of `ci.yml`. It runs on pushes to `main` and to
branches named `self-hosted*`, and by hand (Actions, Self-hosted, Run
workflow).

## What the job does

It runs in a `debian:trixie` container (the runner's host needs Docker):
installs LLVM 23, builds p3 and p3-self with the Windows cross runtime, and
runs `check`, `check-bootstrap` and the suite with the stage 2 compiler, with
unixODBC and SQLite's ODBC driver installed so the ODBC tests run. The
container is removed after the job, and a last step empties the workspace
(the files made by root in the container).

## Registering a runner

On the machine, as a user without sudo, from the runner's folder (Settings,
Actions, Runners, New runner gives the download and a token):

    ./config.sh --url https://github.com/MrLuis/p3 --token <token> \
      --ephemeral --labels p3-linux-x64 --unattended --replace
    ./run.sh

`--ephemeral` makes the runner take one job and unregister itself; start it
again with a new token for the next one. The workflow asks for the labels
`self-hosted`, `linux`, `x64` and `p3-linux-x64` (the first three are added by
the runner itself).

## Safety (the repository is public)

- The workflow has no `pull_request` trigger: a pull request from a fork
  never runs on the machine. Keep it so.
- Settings, Actions, General: require approval for workflows of outside
  collaborators.
- The runner belongs to this repository only; the workflow uses no secrets
  (`permissions: contents: read`).
- `ci.yml` stays on GitHub's runners.
