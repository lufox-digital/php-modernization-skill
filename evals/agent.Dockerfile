# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
#
# Runtime for evals/run_agent_cases.py --sandbox docker: PHP, Composer, git
# and uv with Python for the skill's scripts and the checker. The claude
# binary is not part of the image; the runner mounts the host's binary
# read-only, so every arm runs the same Claude Code version as the host.
#
# The same image runs the egress proxy (tinyproxy): agents sit on an internal
# network whose only way out is that proxy, and it lets through the hosts in
# /etc/tinyproxy/allow only.
#
#   docker build -t php-modernization-evals -f evals/agent.Dockerfile evals
FROM php:8.6-cli@sha256:e07e7ea88a64660705bd6e63c6d2386d56fa8bc969e3d3be1eb2702e287c7903

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates git python3 ripgrep tinyproxy unzip \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2@sha256:d301f89c4b4af25be5c735b80cac42e3caaa06c638006b10fa81ab39c4d92646 /usr/bin/composer /usr/local/bin/composer
COPY --from=ghcr.io/astral-sh/uv:latest@sha256:63f073253f2826c7776cfd6072c08003422c4ada0ed87c7edc734ad2358f2c7f /uv /uvx /usr/local/bin/

RUN printf '%s\n' '^api\.anthropic\.com$' > /etc/tinyproxy/allow \
    && printf '%s\n' \
        'Port 8888' \
        'Listen 0.0.0.0' \
        'Timeout 1800' \
        'MaxClients 50' \
        'LogLevel Connect' \
        'Filter "/etc/tinyproxy/allow"' \
        'FilterType ere' \
        'FilterURLs Off' \
        'FilterDefaultDeny Yes' \
        'ConnectPort 443' \
        > /etc/tinyproxy/eval.conf

ENV COMPOSER_NO_INTERACTION=1

# The runner passes --user with the host's uid for agents and the checker;
# this default covers the proxy and any container started without it.
RUN useradd --uid 10001 --create-home eval
USER eval
