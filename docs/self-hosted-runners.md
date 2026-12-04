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
- `ci.yml` stays on GitHub's runners.
