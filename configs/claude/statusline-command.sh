#!/usr/bin/env bash
# Claude Code statusLine command
# Mirrors the Starship prompt configuration from ~/.config/starship.toml

input=$(cat)

cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd')
model=$(echo "$input" | jq -r '.model.display_name // ""')
used_pct=$(echo "$input" | jq -r '.context_window.used_percentage // empty')

# user@hostname
user=$(whoami)
host=$(hostname -s)

# Shorten directory: truncate to 3 parts with …/ prefix (matches starship truncation_length=3)
short_dir=$(echo "$cwd" | awk -F'/' '{
  n = NF;
  if (n <= 3) {
    print $0;
  } else {
    printf "…/%s/%s/%s", $(n-2), $(n-1), $n;
  }
}')
# Replace $HOME with ~
home_dir="$HOME"
short_dir="${short_dir/#$home_dir/\~}"

# Git info (skip locking to avoid contention)
git_branch=""
git_status_str=""
if git_dir=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" rev-parse --git-dir 2>/dev/null); then
  git_branch=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null \
    || GIT_OPTIONAL_LOCKS=0 git -C "$cwd" rev-parse --short HEAD 2>/dev/null)

  # Count ahead/behind
  ahead=0; behind=0
  read -r behind ahead < <(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" rev-list --count --left-right "@{upstream}...HEAD" 2>/dev/null || echo "0 0")

  modified=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" diff --name-only 2>/dev/null | wc -l | tr -d ' ')
  staged=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" diff --cached --name-only 2>/dev/null | wc -l | tr -d ' ')
  untracked=$(GIT_OPTIONAL_LOCKS=0 git -C "$cwd" ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')

  parts=""
  [ "$staged" -gt 0 ]    && parts="${parts}+${staged}"
  [ "$modified" -gt 0 ]  && parts="${parts}!${modified}"
  [ "$untracked" -gt 0 ] && parts="${parts}?${untracked}"
  [ "$ahead" -gt 0 ] && [ "$behind" -gt 0 ] && parts="${parts}⇕⇡${ahead}⇣${behind}"
  [ "$ahead" -gt 0 ] && [ "$behind" -eq 0 ] && parts="${parts}⇡${ahead}"
  [ "$behind" -gt 0 ] && [ "$ahead" -eq 0 ] && parts="${parts}⇣${behind}"

  [ -n "$parts" ] && git_status_str="($parts)"
fi

# Context usage
ctx_str=""
if [ -n "$used_pct" ]; then
  ctx_str=$(printf "ctx:%.0f%%" "$used_pct")
fi

# Build the line using printf with ANSI colors (dimmed to suit status bar)
# Colors: user@host=dimmed white, dir=cyan, branch=purple, status=dimmed red, model=dimmed white, ctx=dimmed yellow
RESET='\033[0m'
DIM_WHITE='\033[2;37m'
CYAN='\033[0;36m'
PURPLE='\033[0;35m'
DIM_RED='\033[2;31m'
DIM_YELLOW='\033[2;33m'

line=""

# user@host (show always, matches starship username.show_always=false but we include it for context)
line="${line}$(printf "${DIM_WHITE}%s@%s${RESET}" "$user" "$host")"

# space + dir
line="${line} $(printf "${CYAN}%s${RESET}" "$short_dir")"

# git branch + status
if [ -n "$git_branch" ]; then
  line="${line} $(printf "${PURPLE} %s${RESET}" "$git_branch")"
  if [ -n "$git_status_str" ]; then
    line="${line} $(printf "${DIM_RED}%s${RESET}" "$git_status_str")"
  fi
fi

# model
if [ -n "$model" ]; then
  line="${line} $(printf "${DIM_WHITE}%s${RESET}" "$model")"
fi

# context %
if [ -n "$ctx_str" ]; then
  line="${line} $(printf "${DIM_YELLOW}%s${RESET}" "$ctx_str")"
fi

printf "%s" "$line"
