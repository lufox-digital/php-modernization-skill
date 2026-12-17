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
FROM php:8.6-cli@sha256:f147b01a2bd734fd4e08e17dc2d94af736910522e9e6f7a7e36b404bbfc8859a

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates git python3 ripgrep tinyproxy unzip \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2@sha256:7300b1d7254fa3d1db0d6b30f006f7898fc768f28db6720607cb66e59566032f /usr/bin/composer /usr/local/bin/composer
COPY --from=ghcr.io/astral-sh/uv:latest@sha256:9e1afff0fa28872489c48436636abdb8b81f1a7cb4ad2052e73cb28b834f0027 /uv /uvx /usr/local/bin/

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
