# Self-Hosted Azure DevOps Agent on macOS

A Docker Compose stack that runs a self-hosted **Azure DevOps Pipelines agent** on your Mac, with a Docker-in-Docker (DinD) sidecar so your pipelines can build and run containers — including **cross-architecture builds** (amd64 from Apple Silicon, or vice versa) via QEMU.

Use this when you want pipeline jobs to run on hardware you control (faster, cheaper, or with access to local resources) instead of Microsoft-hosted agents.

---

## What you get

Three containers, orchestrated by `docker-compose.yml`:

| Service       | Image                | Purpose                                                           |
|---------------|----------------------|-------------------------------------------------------------------|
| `dind`        | `docker:27-dind`     | Isolated Docker daemon (no host socket mount) for pipeline jobs.  |
| `binfmt-init` | `docker:27-cli`      | One-shot. Registers QEMU so the daemon can run amd64 + arm64.     |
| `agent`       | built from `Dockerfile` | The Azure DevOps agent itself: Node 20, Azure CLI, Docker CLI. |

The agent talks to the dind daemon over `tcp://dind:2375` on a private bridge network — your host's Docker socket is never exposed to pipelines.

---

## Prerequisites

1. **macOS** (developed and tested on Apple Silicon — Intel Macs work but you may want to flip the platform pins in `docker-compose.yml`).
2. **Docker Desktop for Mac** (or OrbStack / Colima with the Docker CLI). Make sure it's running:
   ```sh
   docker info
   ```
3. An **Azure DevOps organization** you're an administrator of (or have permission to manage agent pools in), e.g. `https://dev.azure.com/your-org`.
4. ~5 GB of free disk for the images + a Docker volume for pipeline workspaces.

---

## Step 1 — Create an agent pool in Azure DevOps

1. Sign in to `https://dev.azure.com/<your-org>`.
2. Click the gear ⚙️ in the bottom-left → **Organization settings**.
3. Under **Pipelines**, choose **Agent pools** → **Add pool**.
4. Pool type: **Self-hosted**. Name it (e.g. `mac-local`). Tick **Grant access permission to all pipelines** if you want it usable from any project without per-project approval.
5. Click **Create**. Note the pool name — you'll put it in `.env` as `AZP_POOL`.

---

## Step 2 — Generate a Personal Access Token (PAT)

The agent uses a PAT to register itself.

1. Top-right of Azure DevOps → user menu → **Personal access tokens**.
2. **New Token**:
   - **Name:** `mac-self-hosted-agent` (or anything memorable).
   - **Organization:** the org you just created the pool in.
   - **Expiration:** your call — shorter is safer; you'll need to rotate it when it expires.
   - **Scopes:** click **Show all scopes**, then under **Agent Pools** select **Read & manage**. That single scope is sufficient for registration.
3. **Create** and **copy the token immediately** — Azure DevOps will not show it again.

---

## Step 3 — Clone this repo and configure `.env`

```sh
git clone <this-repo-url> ado-agent
cd ado-agent
```

Create a `.env` file (it's gitignored) with these four keys:

```dotenv
AZP_URL=https://dev.azure.com/your-org
AZP_TOKEN=<paste the PAT from step 2>
AZP_POOL=mac-local
AZP_AGENT_NAME=my-mac
```

| Key              | Required | Notes                                                                  |
|------------------|----------|------------------------------------------------------------------------|
| `AZP_URL`        | yes      | Your org URL. No trailing slash.                                       |
| `AZP_TOKEN`      | yes      | The PAT. The container reads it once at startup and then unsets it.    |
| `AZP_POOL`       | no       | Defaults to `local`. Must match the pool name from step 1.             |
| `AZP_AGENT_NAME` | no       | Defaults to the container hostname. Must be unique within the pool.    |

> **Security:** `.env` is in `.gitignore`. Never commit it. The PAT grants the ability to register/manage agents in your org — treat it like a password.

---

## Step 4 — Bring up the stack

First run will build the agent image (~3–5 min), pull the dind image, and install QEMU emulation:

```sh
docker compose up -d --build
```

Watch the agent register:

```sh
docker compose logs -f agent
```

You're looking for:

```
1. Determining matching Azure Pipelines agent...
2. Downloading and extracting agent...
3. Configuring agent...
4. Running agent...
Listening for Jobs
```

`Listening for Jobs` means it's registered and idle, waiting for the next pipeline run.

---

## Step 5 — Verify in Azure DevOps

1. **Organization settings → Agent pools →** your pool → **Agents** tab.
2. You should see an agent named whatever you set as `AZP_AGENT_NAME`, with a green **Online** dot.

---

## Step 6 — Use it from a pipeline

In the YAML for any pipeline you want to run on this agent:

```yaml
pool:
  name: mac-local        # whatever you named the pool

steps:
  - script: |
      uname -a
      docker version
      az --version
      node --version
    displayName: Smoke test
```

Run the pipeline. Inside the agent's logs (`docker compose logs -f agent`) you'll see the job get picked up and executed.

### Cross-architecture builds

Because `binfmt-init` registered QEMU emulation for both architectures, you can do this from inside a pipeline step:

```yaml
- script: |
    docker buildx build --platform linux/amd64,linux/arm64 -t myimage:multi .
  displayName: Multi-arch build
```

To sanity-check emulation is working without a pipeline:

```sh
docker compose exec agent docker run --rm --platform linux/amd64 alpine uname -m   # x86_64
docker compose exec agent docker run --rm --platform linux/arm64 alpine uname -m   # aarch64
```

---

## Day-to-day operations

```sh
# Stop everything (deregisters the agent cleanly via the EXIT trap)
docker compose down

# Restart just the agent (e.g. after rotating the PAT in .env)
docker compose up -d agent

# Rebuild the agent image after editing Dockerfile or start.sh
docker compose build agent && docker compose up -d agent

# Wipe pipeline workspaces and tool cache (full reset)
docker compose down -v

# Open a shell inside the agent for debugging
docker compose exec agent bash
```

The agent **re-downloads itself from Azure DevOps on every container start**, so you always get the latest agent version compatible with your org — there's no agent version pinned in the Dockerfile.

---

## Long-running vs. ephemeral mode

By default the agent stays up and processes one job after another. To run **one job per container** (useful if you want a guaranteed-clean workspace per job and have something restarting the container automatically), edit `start.sh` and change the last line to:

```sh
./run-docker.sh "$@" --once & wait $!
```

Then orchestrate restarts however you like (compose's `restart: unless-stopped` will already bring it back up).

---

## Rotating the PAT

PATs expire. When yours does:

1. Generate a new one (step 2).
2. Update `AZP_TOKEN` in `.env`.
3. `docker compose up -d agent` — the container restarts and re-registers with the new token.

---

## Troubleshooting

**`error: missing AZP_URL environment variable`** — your `.env` isn't being picked up. Make sure the file is in the same directory as `docker-compose.yml` and that the keys aren't quoted weirdly.

**`could not determine a matching Azure Pipelines agent`** — wrong `AZP_URL`, expired/invalid PAT, or PAT missing the **Agent Pools (read & manage)** scope. The error from `start.sh` includes both possibilities.

**Agent shows `Offline` in Azure DevOps** — the container exited or can't reach `dev.azure.com`. Check `docker compose logs agent`.

**dind unhealthy / agent stuck waiting** — `docker compose logs dind`. Most often Docker Desktop is low on resources; bump CPU/RAM in Docker Desktop → Settings → Resources.

**"permission denied" inside pipeline jobs touching Docker** — make sure your job is on the right pool. The agent reaches Docker via `DOCKER_HOST=tcp://dind:2375`, which is set automatically; if your pipeline overrides `DOCKER_HOST`, it'll break.

**Cross-arch builds run but are extremely slow** — that's QEMU emulation. Native arch is always faster; reserve emulation for release builds, not inner-loop development.

---

## Security notes

- The dind daemon listens on **TCP 2375 without TLS**, but only on the internal `azp-net` Docker network. Do not publish that port to the host.
- The agent runs as **root inside the container** (`AGENT_ALLOW_RUNASROOT=1`) — standard for the Microsoft agent image. Pipeline jobs you run inherit that, so only run pipelines from sources you trust.
- The PAT is read once at startup; `start.sh` then `unset`s `AZP_TOKEN` and adds it to `VSO_AGENT_IGNORE` so it isn't visible to pipeline tasks via the environment.
- Pipeline workspaces persist in the `agent-work` Docker volume across runs. If you need per-job isolation, use ephemeral mode (above).

---

## File map

```
.
├── Dockerfile           # Agent image: Ubuntu 22.04 + Node 20 + Azure CLI + Docker CLI
├── docker-compose.yml   # The three-service stack (dind, binfmt-init, agent)
├── start.sh             # Container entrypoint: downloads + registers + runs the agent
├── .env                 # Your secrets (gitignored — you create this)
├── .gitignore
├── CLAUDE.md            # Notes for AI assistants working in this repo
└── README.md            # This file
```
