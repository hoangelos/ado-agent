FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    TARGETARCH=linux-x64 \
    AGENT_ALLOW_RUNASROOT=1 \
    AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache

RUN mkdir -p /opt/hostedtoolcache

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl wget git jq unzip \
      libicu70 libssl3 libkrb5-3 zlib1g \
      python3 python3-pip python3-venv \
      build-essential gnupg lsb-release \
 && rm -rf /var/lib/apt/lists/*

# Node.js 20 (for Vite/React frontend builds)
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
 && apt-get install -y --no-install-recommends nodejs \
 && rm -rf /var/lib/apt/lists/*

# Azure CLI
RUN curl -sL https://aka.ms/InstallAzureCLIDeb | bash

# Docker CLI only — daemon lives in the dind sidecar
RUN install -m 0755 -d /etc/apt/keyrings \
 && curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg \
 && chmod a+r /etc/apt/keyrings/docker.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
      > /etc/apt/sources.list.d/docker.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends docker-ce-cli docker-buildx-plugin docker-compose-plugin \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /azp/agent

COPY start.sh /azp/start.sh
RUN chmod +x /azp/start.sh

ENTRYPOINT ["/azp/start.sh"]

