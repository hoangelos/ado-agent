# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A self-hosted **Azure DevOps Pipelines agent**, packaged as a Docker Compose stack. There is no application code — the deliverable is the container image plus the orchestration that lets it build pipelines (including cross-arch ones) on a developer's machine.

## Stack topology (docker-compose.yml)

Three services on a shared bridge network `azp-net`:

1. **`dind`** — `docker:27-dind`, privileged, exposes the Docker daemon on `tcp://0.0.0.0:2375` (no TLS, network-isolated). Runs as `linux/arm64` (host-native on Apple Silicon). Has a healthcheck so dependents wait for `docker info` to succeed.
2. **`binfmt-init`** — one-shot. Runs `tonistiigi/binfmt --install amd64` against the dind daemon to register QEMU emulation, enabling amd64 builds from arm64. Must complete before `agent` starts (`condition: service_completed_successfully`).
3. **`agent`** — built from the local `Dockerfile`. Forced to `linux/amd64` (the ADO agent + Azure CLI work best on amd64; emulated via the binfmt registration above). Talks to the dind daemon via `DOCKER_HOST=tcp://dind:2375` instead of mounting `/var/run/docker.sock`. Default platform for `docker build/run` inside the agent is `linux/amd64`.

Volumes: `dind-data` (Docker state), `agent-work` (`/azp/agent/_work` — pipeline workspaces), `tool-cache` (`/opt/hostedtoolcache` — survives agent rebuilds).

## Agent image (Dockerfile)

`ubuntu:22.04` + Node.js 20 + Azure CLI + Docker CLI/buildx/compose plugins (CLI only — no daemon; it points at the dind sidecar). `AGENT_ALLOW_RUNASROOT=1` because the agent runs as root in-container. `TARGETARCH=linux-x64` is what `start.sh` hands to the ADO packages API to pick the right agent tarball.

## start.sh entrypoint (downloaded-at-runtime pattern)

The agent binary is **not baked into the image**. On every container start, `start.sh`:

1. Reads the PAT from `AZP_TOKEN` (env) or `AZP_TOKEN_FILE`, then unsets `AZP_TOKEN` so it isn't visible to pipeline tasks. `VSO_AGENT_IGNORE` also masks `AZP_TOKEN`/`AZP_TOKEN_FILE` from the agent process.
2. Calls `$AZP_URL/_apis/distributedtask/packages/agent?platform=$TARGETARCH` to discover the latest agent tarball, downloads + extracts it.
3. Configures the agent unattended (`--replace` so a re-registered agent overwrites a stale registration with the same name) into pool `${AZP_POOL:-local}`.
4. Runs `./run-docker.sh "$@"` — long-running by default. **Append `--once` for ephemeral mode** (one job per container, then exit).
5. Traps EXIT/INT/TERM to call `./config.sh remove` so a clean shutdown deregisters the agent from Azure DevOps.

This means upgrading the agent is automatic on container restart — there is no agent version pinned in the Dockerfile.

## Required configuration (`.env`, gitignored)

The compose `agent` service uses `env_file: .env`. Required:
- `AZP_URL` — e.g. `https://dev.azure.com/<org>`
- `AZP_TOKEN` — PAT with **Agent Pools (read, manage)** scope
- `AZP_POOL` — pool name (defaults to `local` if unset)
- `AZP_AGENT_NAME` — optional; defaults to container hostname

`.env` is gitignored — never commit it.

## Common commands

```sh
# Bring up the stack (build agent image first run)
docker compose up -d --build

# Tail agent logs (registration + job execution)
docker compose logs -f agent

# Rebuild only the agent image after Dockerfile/start.sh changes
docker compose build agent && docker compose up -d agent

# Clean teardown — triggers the EXIT trap so the agent deregisters
docker compose down

# Wipe pipeline work + tool cache (full reset)
docker compose down -v

# Shell into the running agent (for debugging the workspace)
docker compose exec agent bash

# Verify cross-arch is actually working from inside the agent
docker compose exec agent docker run --rm --platform linux/amd64 alpine uname -m
docker compose exec agent docker run --rm --platform linux/arm64 alpine uname -m
```

## Things to be careful about

- **dind exposes 2375 unencrypted** but only on the internal `azp-net` network — do not publish that port to the host.
- **Platform pinning matters.** `dind` and `binfmt-init` are `linux/arm64` (host-native on Apple Silicon, where this was developed); `agent` is `linux/amd64` (emulated). Changing either without changing the other will break cross-arch builds or registration.
- **`AGENT_ALLOW_RUNASROOT=1`** is intentional — the agent runs as root inside the container. Do not "fix" this by adding a non-root user without auditing what the pipelines need.
- The agent **re-downloads itself on every restart**. If Azure DevOps is unreachable at startup, the container will fail in step 1 of `start.sh` — that's expected, not a bug to paper over.
- `--replace` in `config.sh` means starting a second container with the same `AZP_AGENT_NAME` will silently steal the registration. Use distinct names if running multiple agents against the same pool.
