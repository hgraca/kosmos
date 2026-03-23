#!/usr/bin/env bash

set -euo pipefail

PLAYWRIGHT_PORT=9991
GIT_MCP_PORT=9992
GREP_APP_PORT=9993
DEVDOCS_PORT=9994
WEB_SEARCH_PORT=9995
CODEBASE_PORT=9996

start_if_not_running() {
    local container_name="$1"
    local started_message="$2"
    shift 2

    if docker ps --filter "name=^/${container_name}$" --filter "status=running" --quiet | grep -q .; then
        printf "%s already running, skipping\n" "$container_name"
        return 0
    fi

    printf "%s\n" "$started_message"
    docker run -d --rm --name "$container_name" "$@"
}

start_if_not_running "playwright-mcp" "Starting Playwright MCP on port ${PLAYWRIGHT_PORT}..." -p "${PLAYWRIGHT_PORT}:8080" playwrightmcp/playwright-mcp
start_if_not_running "git-mcp" "Starting Git MCP on port ${GIT_MCP_PORT}..." -v "$(pwd):/repo" -p "${GIT_MCP_PORT}:8080" gitmcp/git-mcp
start_if_not_running "grep-app-mcp" "Starting Grep App MCP on port ${GREP_APP_PORT}..." -e "GITHUB_TOKEN=${GITHUB_TOKEN:-}" -p "${GREP_APP_PORT}:8080" grepapp/mcp
start_if_not_running "devdocs-mcp" "Starting DevDocs MCP on port ${DEVDOCS_PORT}..." -p "${DEVDOCS_PORT}:8080" devdocsmcp/devdocs-mcp
start_if_not_running "web-search-mcp" "Starting Web Search MCP on port ${WEB_SEARCH_PORT}..." -p "${WEB_SEARCH_PORT}:8080" websmcp/web-search-mcp
start_if_not_running "codebase-mcp" "Starting Codebase MCP on port ${CODEBASE_PORT}..." -v "$(pwd):/code" -p "${CODEBASE_PORT}:8080" codebasemcp/codebase-mcp

printf "All MCP servers are now running:\n"
printf "- Playwright MCP: http://localhost:%s\n" "$PLAYWRIGHT_PORT"
printf "- Git MCP: http://localhost:%s\n" "$GIT_MCP_PORT"
printf "- Grep App MCP: http://localhost:%s\n" "$GREP_APP_PORT"
printf "- DevDocs MCP: http://localhost:%s\n" "$DEVDOCS_PORT"
printf "- Web Search MCP: http://localhost:%s\n" "$WEB_SEARCH_PORT"
printf "- Codebase MCP: http://localhost:%s\n" "$CODEBASE_PORT"

printf "Stop the MCP servers with 'docker stop playwright-mcp git-mcp grep-app-mcp devdocs-mcp web-search-mcp codebase-mcp'\n"
