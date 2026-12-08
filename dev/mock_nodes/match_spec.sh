#!/usr/bin/env bash
set -euo pipefail

iex --name match_spec@127.0.0.1 --cookie demo "$(dirname "$0")/match_spec_demo_node.exs"
