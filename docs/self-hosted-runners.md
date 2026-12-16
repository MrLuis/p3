# Self-hosted runners

`.github/workflows/self-hosted.yml` builds and tests p3 on a machine of ours,
next to the GitHub-hosted jobs of `ci.yml`. It runs on pushes to `main` and to
branches named `self-hosted*`, and by hand (Actions, Self-hosted, Run
workflow).

## What the job does

It runs in a `debian:trixie` container (the runner's host needs Docker):
installs LLVM 23, builds p3 and p3-self, and runs `check`, `check-bootstrap` and the suite with the stage 2 compiler, with
unixODBC and SQLite's ODBC driver installed so the ODBC tests run. The
container is removed after the job, and a last step empties the workspace
(the files made by root in the container).

## Registering a runner

On the machine, as a user without sudo (it needs Docker access: the docker
group), from the runner's folder (Settings, Actions, Runners, New runner gives
the download and a token, good for about an hour):

    ./config.sh --url https://github.com/MrLuis/p3 --token <token> \
      --labels p3-linux-x64 --name dev2 --unattended --replace
    sudo ./svc.sh install <user> && sudo ./svc.sh start   # as a service

or `./run.sh` in a terminal. The runner is persistent: it stays listed and
takes every job. Do not register it with `--ephemeral` unless something
registers it again after each job (GitHub removes an ephemeral runner when its
job ends). The workflow asks for the labels `self-hosted`, `linux`, `x64` and
`p3-linux-x64` (the first three are added by the runner itself).

Each job runs in its own container, so what a job leaves behind is only the
workspace folder (emptied by the job's last step) and Docker's image cache.

## Safety (the repository is public)

- The workflow has no `pull_request` trigger: a pull request from a fork
  never runs on the machine. Keep it so.
- Settings, Actions, General: require approval for workflows of outside
  collaborators.
- The runner belongs to this repository only; the workflow uses no secrets
  (`permissions: contents: read`).
- `ci.yml` stays on GitHub's runners, except its macOS jobs when the
  repository variable `CI_MAC` is `self` (below).

## CI's macOS jobs on our Mac

GitHub's macOS runners are slow (about 45 minutes for `build-and-test`) and
often not available (the job is cancelled with "was not acquired by Runner of
type hosted"). The Mac registered as `p3-macos-arm64` does the same in 10 to
15 minutes. In `ci.yml` the `plan` job chooses the runner of the macOS
entries of `build-and-test` and `release`:

- `CI_MAC` unset, or not `self` (Settings, Secrets and variables, Actions,
  Variables): GitHub's `macos-15`, as before. This is the default; to go back
  to it, delete the variable or set it to `github`. Do that when the Mac is
  off: a job for an offline runner waits (up to 24 hours) instead of falling
  back.
- `CI_MAC` = `self`: the Mac, for pull requests from this repository, pushes
  to `main` and to tags, and a manual run. Never a pull request from a fork
  (it gets GitHub's runner). A push to another branch is left to its pull
  request (the same commit would be built twice, on one machine), so a
  branch without one gets no macOS run: open a pull request or run CI by
  hand (Actions, CI, Run workflow).
- One machine: runs queue, and a newer run of the same branch cancels the
  older one on the Mac. The jobs end by emptying the workspace.
- The jobs install LLVM, Ninja and lit with Homebrew each time
  (`.github/actions/setup-llvm`), as on a fresh runner; that is a no-op once
  they are there, but it needs the network.
- `self-hosted.yml` has no macOS job: with `CI_MAC` = `self` CI's runs on the
  Mac for every push to `main`, and without it GitHub's runner does it.
