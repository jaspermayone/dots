# Shell configuration
{
  config,
  lib,
  pkgs,
  hostname,
  inputs,
  ...
}:

let
  # Strings CLI for uploading to pastebin
  strings-cli = pkgs.writeShellScriptBin "strings" ''
    #!/usr/bin/env bash
    # strings - CLI for strings pastebin
    # Usage: strings <file> or cat file | strings

    set -e

    STRINGS_HOST="''${STRINGS_HOST:-https://str.hogwarts.dev}"
    STRINGS_USER="''${STRINGS_USER:-}"
    STRINGS_PASS="''${STRINGS_PASS:-}"

    # Try to load credentials from file if not set
    if [[ -f "$HOME/.config/strings/credentials" ]]; then
      source "$HOME/.config/strings/credentials"
    fi

    if [ -z "$STRINGS_USER" ] || [ -z "$STRINGS_PASS" ]; then
      echo "Error: STRINGS_USER and STRINGS_PASS environment variables must be set" >&2
      echo "Or create ~/.config/strings/credentials with:" >&2
      echo "  STRINGS_USER=youruser" >&2
      echo "  STRINGS_PASS=yourpass" >&2
      exit 1
    fi

    # Determine filename and content
    FILENAME=""
    SLUG=""

    while [[ $# -gt 0 ]]; do
      case $1 in
        -s|--slug)
          SLUG="$2"
          shift 2
          ;;
        -h|--host)
          STRINGS_HOST="$2"
          shift 2
          ;;
        *)
          if [ -z "$FILENAME" ]; then
            FILENAME="$1"
          fi
          shift
          ;;
      esac
    done

    if [ -n "$FILENAME" ]; then
      if [ ! -f "$FILENAME" ]; then
        echo "Error: File not found: $FILENAME" >&2
        exit 1
      fi
      BASENAME=$(basename "$FILENAME")
      CONTENT=$(cat "$FILENAME")
    else
      CONTENT=$(cat)
      BASENAME=""
    fi

    # Build headers
    HEADERS=(-H "Content-Type: text/plain")
    [ -n "$BASENAME" ] && HEADERS+=(-H "X-Filename: $BASENAME")
    [ -n "$SLUG" ] && HEADERS+=(-H "X-Slug: $SLUG")

    # Make request
    RESPONSE=$(${pkgs.curl}/bin/curl -s -X POST "$STRINGS_HOST/api/paste" \
      -u "$STRINGS_USER:$STRINGS_PASS" \
      "''${HEADERS[@]}" \
      --data-binary "$CONTENT")

    # Parse response
    URL=$(echo "$RESPONSE" | ${pkgs.gnugrep}/bin/grep -o '"url":"[^"]*"' | cut -d'"' -f4)

    if [ -n "$URL" ]; then
      echo "$URL"

      # Copy to clipboard if available
      if command -v pbcopy &> /dev/null; then
        echo -n "$URL" | pbcopy
      elif command -v xclip &> /dev/null; then
        echo -n "$URL" | xclip -selection clipboard
      elif command -v wl-copy &> /dev/null; then
        echo -n "$URL" | wl-copy
      fi
    else
      echo "Error: $RESPONSE" >&2
      exit 1
    fi
  '';

  # claude-wespta: isolated read-only Claude Code for the WES PTA production
  # database. The launcher stays in the project directory so it can change
  # without a rebuild.
  claude-wespta = pkgs.writeShellScriptBin "claude-wespta" ''
    launcher="$HOME/dev/projects/wes-pta/db-console/bin/claude-wespta"
    if [ ! -x "$launcher" ]; then
      echo "claude-wespta: $launcher is not on this machine" >&2
      exit 1
    fi
    exec "$launcher" "$@"
  '';

  # sk: manages the agent skills in ~/dev/skills (jaspermayone/skills) and links
  # them into ~/.agents/skills. A command, not an alias, so scripts and other
  # agents can run it. The CLI stays in the repo so it can change without a rebuild.
  sk = pkgs.writeShellScriptBin "sk" ''
    cli="$HOME/dev/skills/bin/sk.mjs"
    if [ ! -f "$cli" ]; then
      echo "sk: $cli is not on this machine (clone jaspermayone/skills to ~/dev/skills)" >&2
      exit 1
    fi
    if ! command -v node >/dev/null 2>&1; then
      echo "sk: node is not on PATH (run: mise install)" >&2
      exit 1
    fi
    exec node "$cli" "$@"
  '';

  # mcp-check: checks that the MCP servers every agent needs are connected and
  # signed in. Executor is the hosted one (mcp.executor.sh). It comes from the
  # claude.ai account's connectors, not from a config file, so Claude Code and
  # Claude Desktop both get it once the account is signed in, and nrs cannot
  # set it. rea comes from nix/modules/home/rea.nix.
  mcp-check = pkgs.writeShellScriptBin "mcp-check" ''
    if ! command -v claude >/dev/null 2>&1; then
      echo "mcp-check: claude is not on PATH" >&2
      exit 1
    fi
    list="$(claude mcp list 2>&1)"
    status=0
    check() {
      line="$(printf '%s\n' "$list" | ${pkgs.gawk}/bin/awk -v n="$1: " 'index($0, n) == 1 { print; exit }')"
      case "$line" in
        *"Connected"*) echo "ok       $1" ;;
        "") echo "missing  $1: $2"; status=1 ;;
        *) echo "failed   $1: ''${line##* - }. $2"; status=1 ;;
      esac
    }
    check "claude.ai Executor" "Connect Executor (https://mcp.executor.sh/mcp) in claude.ai, Settings > Connectors, then sign in"
    check "rea" "Run nrs (nix/modules/home/rea.nix sets it)"
    exit "$status"
  '';

  # Tangled setup script for configuring git remotes
  tangled-setup = pkgs.writeShellScriptBin "tangled-setup" ''
    # Configuration
    default_plc_id="did:plc:krxbvxvis5skq7jj6eot23ul"
    default_github_username="jaspermayone"
    default_knot_host="knot.jaspermayone.com"

    # Verify git repository
    if ! ${pkgs.git}/bin/git rev-parse --is-inside-work-tree &>/dev/null; then
      ${pkgs.gum}/bin/gum style --foreground 196 "Not a git repository"
      exit 1
    fi

    repo_name=$(basename "$(${pkgs.git}/bin/git rev-parse --show-toplevel)")
    ${pkgs.gum}/bin/gum style --bold --foreground 212 "Configuring tangled remotes for: $repo_name"
    echo

    # Check current remotes
    origin_url=$(${pkgs.git}/bin/git remote get-url origin 2>/dev/null)
    github_url=$(${pkgs.git}/bin/git remote get-url github 2>/dev/null)
    origin_is_knot=false
    github_username="$default_github_username"

    # Extract GitHub username from existing origin if it's GitHub
    if [[ "$origin_url" == *"github.com"* ]]; then
      github_username=$(echo "$origin_url" | ${pkgs.gnused}/bin/sed -E 's/.*github\.com[:/]([^/]+)\/.*$/\1/')
    fi

    # Check if origin points to knot
    if [[ "$origin_url" == *"$default_knot_host"* ]] || [[ "$origin_url" == *"tangled"* ]]; then
      origin_is_knot=true
      ${pkgs.gum}/bin/gum style --foreground 35 "✓ Origin → knot ($origin_url)"
    elif [[ -n "$origin_url" ]]; then
      ${pkgs.gum}/bin/gum style --foreground 214 "! Origin → $origin_url (not knot)"
    else
      ${pkgs.gum}/bin/gum style --foreground 214 "! Origin not configured"
    fi

    # Check github remote
    if [[ -n "$github_url" ]]; then
      ${pkgs.gum}/bin/gum style --foreground 35 "✓ GitHub → $github_url"
    else
      ${pkgs.gum}/bin/gum style --foreground 214 "! GitHub remote not configured"
    fi

    echo

    # Configure origin remote if needed
    if [[ "$origin_is_knot" = false ]]; then
      should_migrate=true
      if [[ -n "$origin_url" ]]; then
        ${pkgs.gum}/bin/gum confirm "Migrate origin from $origin_url to knot?" || should_migrate=false
      fi

      if [[ "$should_migrate" = true ]]; then
        plc_id=$(${pkgs.gum}/bin/gum input --placeholder "$default_plc_id" --prompt "PLC ID: " --value "$default_plc_id")
        plc_id=''${plc_id:-$default_plc_id}

        if ${pkgs.git}/bin/git remote get-url origin &>/dev/null; then
          ${pkgs.git}/bin/git remote remove origin
        fi
        ${pkgs.git}/bin/git remote add origin "git@$default_knot_host:''${plc_id}/''${repo_name}"
        ${pkgs.gum}/bin/gum style --foreground 35 "✓ Configured origin → git@$default_knot_host:''${plc_id}/''${repo_name}"
      fi
    fi

    # Configure github remote if needed
    if [[ -z "$github_url" ]]; then
      username=$(${pkgs.gum}/bin/gum input --placeholder "$github_username" --prompt "GitHub username: " --value "$github_username")
      username=''${username:-$github_username}

      ${pkgs.git}/bin/git remote add github "git@github.com:''${username}/''${repo_name}.git"
      ${pkgs.gum}/bin/gum style --foreground 35 "✓ Configured github → git@github.com:''${username}/''${repo_name}.git"
    fi

    echo

    # Configure default push remote
    current_remote=$(${pkgs.git}/bin/git config --get branch.main.remote 2>/dev/null)
    if [[ -z "$current_remote" ]]; then
      if ${pkgs.gum}/bin/gum confirm "Set origin (knot) as default push remote?"; then
        ${pkgs.git}/bin/git config branch.main.remote origin
        ${pkgs.gum}/bin/gum style --foreground 35 "✓ Default push remote → origin"
      fi
    elif [[ "$current_remote" != "origin" ]]; then
      ${pkgs.gum}/bin/gum style --foreground 117 "Current default: $current_remote"
      if ${pkgs.gum}/bin/gum confirm "Change default push remote to origin (knot)?"; then
        ${pkgs.git}/bin/git config branch.main.remote origin
        ${pkgs.gum}/bin/gum style --foreground 35 "✓ Default push remote → origin"
      fi
    else
      ${pkgs.gum}/bin/gum style --foreground 35 "✓ Default push remote is origin"
    fi
  '';

in
{
  # Starship prompt
  programs.starship = {
    enable = true;
    enableZshIntegration = true;
    settings = {
      # Default is 500ms. The git_status and git_metrics modules each run a
      # git subprocess. At shell startup the machine is busy, so those calls
      # can pass 500ms and starship prints a timeout warning. Git needs about
      # 15ms in a warm repo, so this limit is only reached during a cold start.
      command_timeout = 2000;

      format = "$username$hostname$localip$directory$git_branch$git_commit$git_state$git_metrics$git_status$nix_shell$mise$bun$nodejs$python$conda$ruby$rust$java$swift$direnv$shell$cmd_duration$line_break$character";

      # Hostname - always visible
      hostname = {
        ssh_only = false;
        format = "[$hostname]($style) ";
        style = "dimmed white";
        ssh_symbol = " ";
      };

      # Local IP - show on SSH
      localip = {
        ssh_only = true;
        format = "[@$localipv4]($style) ";
        style = "dimmed white";
        disabled = false;
      };

      # Directory
      directory = {
        style = "cyan";
        truncation_length = 3;
        truncation_symbol = "…/";
        truncate_to_repo = true;
        read_only = " 󰌾";
      };

      # Git branch
      git_branch = {
        format = "[$symbol$branch(:$remote_branch)]($style) ";
        symbol = " ";
        style = "purple";
      };

      # Git commit - show hash when detached
      git_commit = {
        format = "[$hash$tag]($style) ";
        style = "dimmed white";
        only_detached = true;
        tag_disabled = false;
        tag_symbol = "  ";
      };

      # Git state - show rebase/merge/etc
      git_state = {
        format = "[$state( $progress_current/$progress_total)]($style) ";
        style = "yellow";
      };

      # Git metrics - show +/- lines
      # Disabled on request. Measured cost at the prompt is about 0ms,
      # because starship runs the git modules in parallel and this one
      # finishes behind git_status. Set disabled = false to get it back.
      git_metrics = {
        format = "([+$added]($added_style))([-$deleted]($deleted_style) )";
        added_style = "green";
        deleted_style = "red";
        disabled = true;
      };

      # Git status - detailed symbols
      git_status = {
        format = "([$all_status$ahead_behind]($style) )";
        style = "dimmed red";
        conflicted = "=";
        ahead = "⇡$count";
        behind = "⇣$count";
        diverged = "⇕⇡$ahead_count⇣$behind_count";
        up_to_date = "";
        untracked = "?$count";
        stashed = "󰏗";
        modified = "!$count";
        staged = "+$count";
        renamed = "»$count";
        deleted = "✘$count";
      };

      # Bun
      bun = {
        format = "[$symbol($version)]($style) ";
        symbol = " ";
        style = "dimmed white";
      };

      # Direnv
      direnv = {
        format = "[$symbol$loaded/$allowed]($style) ";
        symbol = "direnv ";
        style = "dimmed white";
        disabled = false;
      };

      # Command duration
      cmd_duration = {
        min_time = 2000;
        format = "[$duration]($style) ";
        style = "dimmed yellow";
        show_notifications = false;
      };

      # Character
      character = {
        success_symbol = "[❯](cyan)";
        error_symbol = "[❯](red)";
      };

      # Username - show when root or SSH
      username = {
        style_root = "bold red";
        style_user = "dimmed white";
        format = "[$user]($style)@";
        show_always = false;
        disabled = false;
      };

      # Nix shell
      nix_shell = {
        format = "[$symbol$state( \\($name\\))]($style) ";
        symbol = " ";
        style = "dimmed blue";
        impure_msg = "impure";
        pure_msg = "pure";
        disabled = false;
        heuristic = true;
      };

      # Mise (version manager)
      mise = {
        format = "[$symbol$health]($style) ";
        symbol = "mise ";
        style = "dimmed white";
        disabled = false;
      };

      # Node.js
      nodejs = {
        format = "[$symbol($version)]($style) ";
        symbol = " ";
        style = "dimmed green";
        not_capable_style = "red";
      };

      # Python
      python = {
        format = "[$symbol$pyenv_prefix($version )(\\($virtualenv\\))]($style) ";
        symbol = " ";
        style = "dimmed yellow";
        pyenv_version_name = false;
      };

      # Ruby
      ruby = {
        format = "[$symbol($version)]($style) ";
        symbol = " ";
        style = "dimmed red";
      };

      # Rust
      rust = {
        format = "[$symbol($version)]($style) ";
        symbol = "󱘗 ";
        style = "dimmed red";
      };

      # Java
      java = {
        format = "[$symbol($version)]($style) ";
        symbol = " ";
        style = "dimmed red";
      };

      # Swift
      swift = {
        format = "[$symbol($version)]($style) ";
        symbol = " ";
        style = "dimmed white";
      };

      # Shell indicator
      shell = {
        format = "[$indicator]($style) ";
        style = "white bold";
        zsh_indicator = "";
        bash_indicator = "bsh";
        fish_indicator = "fish";
        disabled = true; # enable if you switch shells often
      };
    };
  };

  programs.zsh = {
    enable = true;
    enableCompletion = false; # handled manually in initContent with 24h cache
    # Loaded deferred by zinit turbo in initContent, so home-manager must
    # not also source it eagerly at the top of .zshrc.
    autosuggestion.enable = false;
    syntaxHighlighting.enable = false; # loaded deferred by zinit

    shellAliases = {
      # Navigation
      ll = "eza -l";
      la = "eza -la";
      l = "eza";
      ls = "eza";
      ".." = "cd ..";
      "..." = "cd ../..";

      # Safety: rm, cp and mv ask first. They are functions in initContent.
      rr = "rm -Rf";

      # Enhanced commands
      cd = "z";
      cat = "bat --paging=never";

      # Quick commands
      e = "exit";
      c = "clear";

      # Directory shortcuts
      dev = "z ~/dev";
      proj = "z ~/dev/projects";
      scripts = "z ~/dev/scripts";

      # Git shortcuts
      g = "git";
      gs = "git status";
      gd = "git diff";
      ga = "git add";
      gc = "git commit";
      gp = "git push";
      gl = "git pull";
      s = "git status";
      push = "git push";
      pull = "git pull";
      goops = "git commit --amend --no-edit && git push --force-with-lease";

      # Python
      pip = "pip3";
      python = "python3";

      # Nix (nh reads the flake path from NH_FLAKE, set in nix/home/default.nix)
      nrs = if pkgs.stdenv.isDarwin then "nh darwin switch" else "nh os switch";
      nhc = "nh clean all --keep 3 --keep-since 4d";

      # Project shortcuts
      dns = "z dev/dns && source .env && source .venv/bin/activate";

      # Zsh config
      zshedit = "code ~/.zshrc";
      zshreload = "source ~/.zshrc";

      # GPG key sync
      keysync = "gpg --keyserver pgp.mit.edu --send-keys 00E643C21FAC965FFB28D3B714D0D45A1DADAAFA && gpg --keyserver keyserver.ubuntu.com --send-keys 00E643C21FAC965FFB28D3B714D0D45A1DADAAFA && gpg --keyserver keys.openpgp.org --send-keys 00E643C21FAC965FFB28D3B714D0D45A1DADAAFA && gpg --export me@jaspermayone.com | curl -T - https://keys.openpgp.org";
      gpgend = "gpg --keyserver hkps://keys.openpgp.org --send-keys 14D0D45A1DADAAFA";

      path = "echo -e \${PATH//:/\\n}";

      # Vim
      vi = "vim";

      afk = "/System/Library/CoreServices/Menu\ Extras/User.menu/Contents/Resources/CGSession -suspend";
      reload = "exec \${SHELL} -l";
    }
    // lib.optionalAttrs pkgs.stdenv.isDarwin {
      # Overnight crane dispatch run (`/dispatch overnight`): keep the Mac awake (caffeinate -is) and start a
      # remote-controllable Claude session in the crane checkout. The env var tells the
      # crane `dispatch` skill to run `pmset displaysleepnow` once its run is set up.
      overnight = "builtin cd ~/dev/projects/crane/crane && CRANE_DISPATCH_SLEEP_DISPLAY=1 caffeinate -is claude --remote-control";

      # GAM7 (Google Workspace admin CLI) is installed by its own script into ~/bin/gam7, not by
      # Nix. The installer writes this alias to ~/.bash_profile and cannot write the read-only
      # ~/.zshrc, so it is declared here.
      gam = "$HOME/bin/gam7/gam";
    };

    # ~/.zprofile was a hand-edited file that Nix did not manage. It ran an
    # uncached `brew shellenv` (18ms) on every login shell, and macOS
    # terminals start login shells. Its CPPFLAGS was then overwritten by
    # .zshrc; the openjdk include now lives there.
    profileExtra = lib.optionalString pkgs.stdenv.isDarwin ''
      if [[ -s ''${XDG_CACHE_HOME:-$HOME/.cache}/brew-shellenv.zsh ]]; then
        source ''${XDG_CACHE_HOME:-$HOME/.cache}/brew-shellenv.zsh
      elif [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
      fi
      export PATH="/opt/homebrew/opt/openjdk@21/bin:$PATH"
      export JAVA_HOME="/opt/homebrew/opt/openjdk@21"
      # JetBrains Toolbox wrote this line here itself.
      export PATH="$PATH:$HOME/Library/Application Support/JetBrains/Toolbox/scripts"
    '';

    initContent = lib.mkMerge [
      ''
        # ============================================================================
        # HOMEBREW
        # ============================================================================
        if [[ -f /opt/homebrew/bin/brew ]]; then
          _brew_env_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/brew-shellenv.zsh"
          if [[ ! -f "$_brew_env_cache" ]] || [[ /opt/homebrew/bin/brew -nt "$_brew_env_cache" ]]; then
            mkdir -p "''${XDG_CACHE_HOME:-$HOME/.cache}"
            /opt/homebrew/bin/brew shellenv > "$_brew_env_cache"
          fi
          source "$_brew_env_cache"
          unset _brew_env_cache
        fi

        # ============================================================================
        # ZINIT PLUGIN MANAGER
        # ============================================================================
        if [[ ! -f $HOME/.local/share/zinit/zinit.git/zinit.zsh ]]; then
            print -P "%F{33} %F{220}Installing %F{33}ZDHARMA-CONTINUUM%F{220} Initiative Plugin Manager (%F{33}zdharma-continuum/zinit%F{220})…%f"
            command mkdir -p "$HOME/.local/share/zinit" && command chmod g-rwX "$HOME/.local/share/zinit"
            command git clone https://github.com/zdharma-continuum/zinit "$HOME/.local/share/zinit/zinit.git" && \
                print -P "%F{33} %F{34}Installation successful.%f%b" || \
                print -P "%F{160} The clone has failed.%f%b"
        fi

        source "$HOME/.local/share/zinit/zinit.git/zinit.zsh"
        autoload -Uz _zinit
        (( ''${+_comps} )) && _comps[zinit]=_zinit

        # ============================================================================
        # ZINIT PLUGINS
        # ============================================================================
        # zsh-autosuggestions, deferred. The file comes from the nix store, so
        # the version stays managed by home-manager.
        #
        # MANUAL_REBIND stops the plugin from binding its widgets again on
        # every prompt, which removes a per-prompt cost. atload calls
        # _zsh_autosuggest_start by hand, because the plugin normally hooks
        # itself into precmd, and that precmd already ran before turbo loads it.
        zinit ice wait lucid \
          atinit'ZSH_AUTOSUGGEST_MANUAL_REBIND=1; ZSH_AUTOSUGGEST_STRATEGY=(history)' \
          atload'_zsh_autosuggest_start'
        zinit snippet ${pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh

        # Defer fzf-tab
        zinit ice wait"0a" lucid
        zinit light Aloxaf/fzf-tab

        # Syntax highlighting loads after other turbo plugins
        zinit ice wait"0c" lucid
        zinit light zsh-users/zsh-syntax-highlighting

        # ============================================================================
        # OH-MY-ZSH SNIPPETS (deferred)
        # ============================================================================
        zinit ice wait"0b" lucid
        zinit snippet OMZP::git-commit

        zinit ice wait"0b" lucid
        zinit snippet OMZP::sudo

        zinit ice wait"0b" lucid
        zinit snippet OMZP::command-not-found

        zinit ice wait"0b" lucid
        zinit snippet OMZP::iterm2

        # ============================================================================
        # COMPLETIONS
        # ============================================================================
        # compinit is deferred into a zinit turbo job, so it runs after the
        # first prompt paints. Before this change compinit and compdef were
        # about 96% of all the lines the shell ran before the prompt.
        #
        # The dump is rebuilt only if it is missing or more than 24 hours old,
        # and it is byte-compiled so later shells read the .zwc.
        #
        # Zsh does not do filename generation inside [[ ]], so a test like
        # [[ -n $zdump(#qN.mh+24) ]] compares a literal string and is always
        # true. That ran the full compinit on every shell start and cost about
        # 730ms. An array assignment does expand the glob qualifier, so the
        # test below works. extendedglob is off here, so use (N...), not
        # (#qN...).
        #
        # This is the only compinit. nix-darwin's /etc/zshrc ran its own
        # eager one on ~/.zcompdump, which did a full rebuild on every start
        # (about 890ms), so nix/darwin sets enableGlobalCompInit = false. Keep
        # the separate dump name: an older shell or another tool that runs a
        # plain compinit then cannot invalidate this dump.
        #
        # A dangling completion symlink (an app deleted by hand while its brew
        # cask stays installed, such as _alacritty on 2026-12-20) makes
        # compinit print "no such file or directory". Uninstall the cask.
        #
        # zicdreplay replays the completions that the blockf plugin queued.

        # Entire CLI completions. Entire installs itself to ~/.local/bin with
        # curl | bash and updates itself, so it is not a Nix package. Its
        # installer tries to append to ~/.zshrc, which is a read-only store
        # symlink, and fails. Generate _entire into a cache dir instead, and
        # regenerate it only when the binary is newer. compinit -C does not
        # count files, so a new _entire also drops the turbo dump to force one
        # full rebuild.
        if [[ -x $HOME/.local/bin/entire ]]; then
          _entire_comp=''${XDG_CACHE_HOME:-$HOME/.cache}/zsh/completions
          if [[ ! -s $_entire_comp/_entire || $HOME/.local/bin/entire -nt $_entire_comp/_entire ]]; then
            mkdir -p "$_entire_comp"
            "$HOME/.local/bin/entire" completion zsh >| "$_entire_comp/_entire" 2>/dev/null
            rm -f ''${ZDOTDIR:-$HOME}/.zcompdump-turbo{,.zwc}
          fi
          fpath=("$_entire_comp" $fpath)
          unset _entire_comp
        fi

        # Ask before a delete or an overwrite, but only when a person can
        # answer: stdin or stderr is a terminal. An agent's shell has none: the
        # question waited for the whole timeout of the call, and the file
        # stayed.
        for _ask_cmd in rm cp mv; do
          unalias $_ask_cmd 2>/dev/null
          functions[$_ask_cmd]="if [[ -t 0 || -t 2 ]]; then command $_ask_cmd -i \"\$@\"; else command $_ask_cmd \"\$@\"; fi"
        done
        unset _ask_cmd

        # wut (workspace manager) comes from Homebrew, not Nix, so its init
        # cannot be made at build time. It is cached and made again only when
        # the binary is newer, which saves a 20ms subprocess per shell. Its
        # init registers bash-style completions with `complete`, which needs
        # compinit and bashcompinit, so it runs in the compinit job below.
        _wut_activate() {
          (( $+commands[wut] )) || return 0
          local f=''${XDG_CACHE_HOME:-$HOME/.cache}/wut-init.zsh
          if [[ ! -s $f || $commands[wut] -nt $f ]]; then
            mkdir -p "''${f:h}"
            wut init >| "$f"
          fi
          source "$f"
          unfunction _wut_activate
        }

        zinit wait lucid light-mode for \
          atload'
            autoload -Uz compinit
            zdump=''${ZDOTDIR:-$HOME}/.zcompdump-turbo
            _zc_have=( ''${zdump}(N) )
            _zc_stale=( ''${zdump}(N.mh+24) )
            if (( ''${#_zc_have} == 0 || ''${#_zc_stale} > 0 )); then
              compinit -d "$zdump"
            else
              compinit -C -d "$zdump"
            fi
            [[ -s ''${zdump}.zwc && ''${zdump}.zwc -nt $zdump ]] || \
              zcompile -R -- ''${zdump}.zwc $zdump
            unset zdump _zc_have _zc_stale
            zicdreplay
            autoload -Uz bashcompinit && bashcompinit
            _wut_activate
          ' blockf \
          zsh-users/zsh-completions

        # ============================================================================
        # KEY BINDINGS
        # ============================================================================
        bindkey '^f' autosuggest-accept
        bindkey '^p' history-search-backward
        bindkey '^n' history-search-forward

        # ============================================================================
        # HISTORY CONFIGURATION
        # ============================================================================
        HISTFILE=~/.zsh_history
        HISTSIZE=999999999999
        SAVEHIST=999999999999
        setopt appendhistory
        setopt extendedhistory
        setopt hist_ignore_space
        setopt hist_ignore_all_dups
        setopt hist_save_no_dups
        setopt hist_find_no_dups

        # ============================================================================
        # COMPLETION STYLING
        # ============================================================================
        zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}'
        zstyle ':completion:*' list-colors "''${(s.:.)LS_COLORS}"
        zstyle ':completion:*' menu no
        zstyle ':fzf-tab:complete:cd:*' fzf-preview 'ls --color $realpath'
        zstyle ':fzf-tab:complete:__zoxide_z:*' fzf-preview 'ls --color $realpath'

        # ============================================================================
        # PATH EXPORTS
        # ============================================================================
        # Do not call /usr/libexec/path_helper here. It rebuilds PATH from
        # /etc/paths and puts the macOS system paths first, which demotes the
        # Nix paths. The Homebrew shellenv below already calls path_helper, so
        # the Nix paths are restored at the end of this section.

        # Note: flyctl, bun, pnpm are now managed by nix
        export PATH="$HOME/bin:$PATH"
        export PATH="$HOME/.local/bin:$PATH"
        export PATH="/Users/jsp/.lmstudio/bin:$PATH"
        export PATH="/Users/jsp/.codeium/windsurf/bin:$PATH"
        export PATH="/opt/homebrew/opt/mysql@8.0/bin:$PATH"
        export PATH="/Users/jsp/.antigravity/antigravity/bin:$PATH"
        export PATH="$HOME/go/bin:$PATH"
        export PATH="$HOME/.cargo/bin:$PATH"
        export PATH="$HOME/.dotnet/tools:$PATH"
        export PATH="$HOME/toolchains/gcc-arm-none-eabi-10.3-2021.10/bin:$PATH"

        # Put the Nix paths ahead of /usr/bin and Homebrew. Homebrew shellenv
        # runs path_helper, which moves the macOS system paths to the front.
        # Without this, `git` resolves to the Apple git in /usr/bin instead of
        # the Nix git. The mise shims are put in front of these below, so
        # mise keeps priority for the runtimes it manages.
        export PATH="$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:$PATH"
        # NixOS: the setuid wrappers (sudo, ping, ...) must come before
        # /run/current-system/sw/bin, or `sudo` resolves to the plain binary
        # and fails with "must be owned by uid 0 and have the setuid bit set".
        # Seen on luna's console, 2026-11-03. macOS has no /run/wrappers.
        [[ -d /run/wrappers/bin ]] && export PATH="/run/wrappers/bin:$PATH"

        # Drop the duplicate entries that the prepends above make: the Nix
        # paths are already on PATH from /etc/zshenv, and Homebrew's shellenv
        # adds its paths again in every nested shell. typeset -U keeps the
        # first copy, so the order above wins. It acts only on an assignment
        # to the `path` array, not to the PATH string, so assign the array
        # once here.
        #
        # mise runs in shims mode (see programs.mise below): its shims go
        # first, so a tool that a project pins wins over the Nix copy (the
        # nodejs in home.packages, for one). Each shim reads the project's
        # mise.toml or .tool-versions when it runs.
        typeset -U path fpath
        path=("''${XDG_DATA_HOME:-$HOME/.local/share}/mise/shims" $path)

        # ============================================================================
        # ENVIRONMENT VARIABLES
        # ============================================================================
        export PICO_SDK_PATH="$HOME/dev/pico-sdk"
        export DOTNET_ROOT="/opt/homebrew/opt/dotnet/libexec"
        export COMPOSE_BAKE=true
        # Android SDK from the android-commandlinetools cask (macOS only).
        if [[ -d /opt/homebrew/share/android-commandlinetools ]]; then
          export ANDROID_HOME="/opt/homebrew/share/android-commandlinetools"
          path+=("$ANDROID_HOME/platform-tools") # last, so its sqlite3 does not shadow the system one
        fi
        export VISUAL="code --wait"
        export EDITOR="code --wait"
        export LDFLAGS="-L/opt/homebrew/opt/postgresql@17/lib"
        export CPPFLAGS="-I/opt/homebrew/opt/postgresql@17/include -I/opt/homebrew/opt/openjdk@21/include"
        export ENABLE_BACKGROUND_TASKS=1
        export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES
        export no_proxy="*"

        # Fix GPG issues with Homebrew install
        export GPG_TTY=$TTY

        # ============================================================================
        # SHELL INTEGRATIONS
        # ============================================================================
        # Note: fzf and atuin are initialized by home-manager programs.*
        # zoxide is initialized at the end of this file instead — see the
        # programs.zoxide comment for why.

        # Note: mise uses shims, put on PATH above; see programs.mise below.

        # Byte-compile .zshrc so later shells read the .zwc instead of parsing
        # the text.
        #
        # This test looks wrong and is not. ~/.zshrc is a symlink into the nix
        # store, and every store file has mtime 1970-01-01. So the .zwc is
        # always "newer" once it exists, and this never recompiles. zsh applies
        # the same mtime rule when it decides whether to use a .zwc, so a stale
        # .zwc silently shadows a rebuilt .zshrc — the shell keeps running the
        # previous config and no rebuild can dislodge it. Verified: a .zwc built
        # from an old file still won over a new store path.
        #
        # The activation script below deletes the .zwc on every rebuild, which
        # is the event the mtime cannot signal. Do not "fix" this test.
        [[ ~/.zshrc.zwc -nt ~/.zshrc ]] || zcompile ~/.zshrc
      ''

      # mDNSResponder is the macOS DNS resolver, so this only exists on Darwin.
      (lib.mkIf pkgs.stdenv.isDarwin ''
        # Restart the macOS DNS resolver, then confirm that names resolve.
        dnsfix() {
          sudo killall -9 mDNSResponder && sleep 2 && ping -c1 example.com
        }
      '')

      # Run a Rails task on the live WIT Calendar slot on alastor:
      # `prod_rails degree_requirements:import_all`. Production runs one of two
      # slots (wit-calendar-web-a or -b) and swaps them on each deploy, so
      # this finds the one that runs. It stops when it finds no slot or two
      # (a deploy in progress). printf %q keeps arguments such as
      # `import[2025]` intact on the remote shell. A rake variable goes after
      # the task (`prod_rails courses:refresh_titles ALL=1`). It has no TTY,
      # so `console` does not work; piped `runner -` does (-i).
      ''
        prod_rails() {
          ssh alastor "c=\$(sudo docker ps --filter 'name=^wit-calendar-web-[ab]\$' --format '{{.Names}}');
            n=\$(printf '%s\n' \"\$c\" | grep -c .);
            [ \"\$n\" -eq 1 ] || { echo \"expected 1 live slot, found \$n: \$c\" >&2; exit 1; };
            echo \"slot: \$c\" >&2;
            sudo docker exec -i \"\$c\" bin/rails $(printf '%q ' "$@")"
        }
      ''

      # The agenix CLI looks for a key only in ~/.ssh. This gives it each age
      # identity that exists on this machine (see nix/hosts/remus), so
      # `agenix -e x.age` and `agenix -r` open PQ and classic secrets with no
      # -i. An -i that you give is used as well.
      ''
        agenix() {
          local -a ids
          local f
          for f in ~/.config/age/identity.pq ~/.config/age/identity.classic; do
            [[ -r $f ]] && ids+=(-i "$f")
          done
          command agenix "''${ids[@]}" "$@"
        }
      ''

      # Run Claude Code on the Anthropic API key in place of the subscription,
      # for when the subscription hits its usage limit. The key is read from
      # 1Password ("Anthropic API Key (Claude Code fallback)" in Private) for
      # this one command, so other shells keep the subscription. Arguments go
      # through to claude: `claude-api -c`, `claude-api -r`, `claude-api -p ...`.
      # It stops if 1Password gives no key, so it never falls back to the
      # subscription without telling you.
      #
      # With an API key, Claude Code turns off the claude.ai connectors, and
      # Executor (with phial) is one of them. --mcp-config loads Executor
      # directly for these sessions only. It uses the `=` form because the flag
      # takes many values and would otherwise swallow a prompt argument.
      ''
        claude-api() {
          local key
          key=$(op read 'op://Private/icc2bn3qjsktm7dcr32gzb4b6u/credential') || return 1
          if [[ -z $key || $key == PASTE_KEY_HERE ]]; then
            echo "claude-api: no API key in 1Password yet" >&2
            return 1
          fi
          ANTHROPIC_API_KEY=$key claude \
            --mcp-config='{"mcpServers":{"executor":{"type":"http","url":"https://mcp.executor.sh/mcp"}}}' \
            "$@"
        }
      ''

      # Anaconda lives at /opt/anaconda3 for coursework and is installed by
      # hand, not by Nix. Its `conda init` block activated `base` in every
      # shell and put "(base)" above the prompt. Load the hook on the first
      # `conda` call instead, so a plain shell stays untouched. The
      # auto_activate and changeps1 settings in ~/.condarc are both false,
      # and starship's conda module shows an activated env.
      ''
        if [[ -x /opt/anaconda3/bin/conda ]]; then
          conda() {
            unfunction conda
            eval "$(/opt/anaconda3/bin/conda shell.zsh hook)"
            conda "$@"
          }
        fi
      ''

      # Zoxide must be the last fragment in the file. The home-manager
      # program modules (starship, mise, direnv, atuin, try) append their
      # own init with mkAfter, which is order 1500, so a plain string here
      # would still land before them. Order 2000 puts zoxide after
      # everything, which is what upstream asks for.
      #
      # The init script depends only on the zoxide package, so it is made at
      # build time and sourced, with no subprocess at shell start.
      (lib.mkOrder 2000 ''
        source ${pkgs.runCommand "zoxide-init.zsh" { } "${pkgs.zoxide}/bin/zoxide init zsh > $out"}
      '')
    ];
  };

  # Common CLI tools
  home.packages =
    with pkgs;
    [
      # Custom scripts
      tangled-setup
      strings-cli
      claude-wespta
      mcp-check
      sk

      # File management
      tree
      fd
      ripgrep
      bat
      eza
      unzip

      # System monitoring
      htop
      btop

      # Networking
      curl
      wget
      httpie

      # JSON/YAML
      jq
      yq

      # Misc
      fzf
      tmux
      watch
      gum # Required for tangled-setup script

      # Encryption
      age # Modern encryption tool
      gitleaks # Secret scan in this repo's .githooks/pre-commit

      # Dev tools
      flyctl # Fly.io CLI
      unstable.bun # JavaScript runtime
      nodejs # node, npm and npx; npx runs the herb linter and `skills add`
      pnpm # Package manager
      zmx-binary # Session persistence for terminal processes

      # Deployment (local deploy tool; only needed on the dev machine)
    ]
    ++ lib.optionals pkgs.stdenv.isDarwin [
      inputs.deploy-rs.packages.${pkgs.stdenv.hostPlatform.system}.default
    ]
    # opencode runs the two free-model seats of the adversarial-review skill
    # council (scripts/opencode-reviewer.sh). unstable, because its model
    # catalogue changes faster than a release branch. "opencode auth login"
    # once per machine.
    #
    # Only luna gets it from nix. On the Macs a brew formula
    # installs it (nix/darwin/default.nix), and the brew copy must be
    # the only one there: the nix profile comes before /opt/homebrew/bin on
    # PATH, so a nix copy would shadow it. The nix build of 1.18.4 compiles
    # from source with bun, and its smoke test (`opencode --version`) was
    # killed with exit 137 on remus on 2026-12-02, which failed the whole
    # `nrs`. The other Linux hosts (alastor, nymphadora) run no reviews, and a
    # cache miss would put that same bun build in their deploys.
    ++ lib.optionals (hostname == "luna") [
      unstable.opencode
    ]
    # srt (anthropics/sandbox-runtime) puts each council seat in an OS sandbox:
    # no reads in $HOME outside the copy and opencode's own folders, and the
    # model providers as the only network hosts. opencode-reviewer.sh fails
    # without it, unless COUNCIL_SANDBOX=0. On every host with opencode.
    ++ lib.optionals (pkgs.stdenv.isDarwin || hostname == "luna") [
      sandbox-runtime
    ]
    # Tools for the docx, xlsx, pptx and pdf skills (anthropics/skills,
    # vendored in ~/dev/skills). On claude.ai these come preinstalled; here
    # they did not exist, so agents installed packages ad hoc.
    #
    # The Python libraries live in a separate `office-python` interpreter,
    # NOT in a `python3` on PATH, because a bare python3 would shadow the
    # mise-managed ones (see ansible-python below). ~/dev/skills patches each
    # of the four SKILL.md files to run its Python with office-python.
    # markitdown is exposed on its own for the xlsx and pptx quick looks.
    #
    # Not here: soffice, pdftotext and tesseract come from Homebrew on the
    # Macs (libreoffice cask, poppler, tesseract). The npm packages docx and
    # pptxgenjs are not in nixpkgs; the skills `npm install` them per task.
    ++
      lib.optionals
        (builtins.elem hostname [
          "remus"
          "luna"
        ])
        (
          let
            officePython = python3.withPackages (ps: [
              ps.defusedxml
              ps.imageio
              ps.lxml
              ps.markitdown
              ps.numpy
              ps.openpyxl
              ps.pandas
              ps.pdf2image
              ps.pdfplumber
              ps.pillow
              ps.pypdf
              ps.pypdfium2
              ps.pytesseract
              ps.python-pptx
              ps.pyyaml
              ps.reportlab
            ]);
          in
          [
            pandoc
            qpdf
            (writeShellScriptBin "office-python" ''
              exec ${officePython}/bin/python3 "$@"
            '')
            (writeShellScriptBin "markitdown" ''
              exec ${officePython}/bin/markitdown "$@"
            '')
          ]
        )
    # The ansible/ control node, on the two machines that are one. Gated by
    # hostname rather than added to the common list because the `ansible`
    # package pulls a large Python closure and no other Home Manager host has
    # a reason to build it.
    #
    # WHY LUNA AND NOT ONLY REMUS. The Ansible tree was run from the Mac, so
    # nothing in this repo had ever declared the control node and a fresh
    # checkout could not run a playbook at all. Added 2026-11-29 while
    # adopting LinkAce (ansible/linkace.yml), which targets a Linux guest over
    # SSH and therefore does not need the Mac.
    #
    # THE WINDOWS HALF. It is reached over WinRM/NTLM, and nixpkgs' `ansible`
    # carries no WinRM transport, so `site.yml` died at Gathering Facts on all
    # 15 esports lab hosts with "winrm or requests is not installed"
    # (2026-11-29, from luna). pywinrm is added below. Still read the
    # connection model in ansible/README.md before running windows.yml or
    # ad.yml from here.
    #
    # The `ansible` package bundles collections, and the bundle already meets
    # every floor in ansible/requirements.yml except ansible.mysql,
    # community.general and community.proxmox. Those three are installed into
    # ~/.ansible by `ansible-galaxy collection install -r requirements.yml`,
    # which is not declarative and is the reason requirements.yml exists.
    #
    # ansible-lint and yamllint are here because ansible/CLAUDE.md requires
    # both before a commit, and neither was installed anywhere.
    ++
      lib.optionals
        (builtins.elem hostname [
          "remus"
          "luna"
        ])
        [
          # pywinrm goes in through overridePythonAttrs rather than beside
          # `ansible` in this list, and that is not a style choice. The bin
          # entry points are bash wrappers around a .ansible-wrapped script
          # whose sys.path is a fixed list of store paths, baked at build
          # time with site.addsitedir. A sibling package in the profile, or in
          # a python3.withPackages env, is not on that list and stays
          # invisible to ansible. The same wrapper is why ansible-python
          # exists below. Overriding the dependency puts pywinrm in the baked
          # list, which is the only place ansible reads.
          (ansible.overridePythonAttrs (old: {
            dependencies = (old.dependencies or [ ]) ++ [ python3Packages.pywinrm ];
          }))
          ansible-lint
          yamllint

          # THE INTERPRETER ansible/bin/_vault_set.py NEEDS, and the reason
          # the `ansible` package above is not enough on its own.
          #
          # vault-set runs a Python script that imports ansible.parsing.vault.
          # The Nix ansible package cannot supply that interpreter: its bin
          # entry points are bash wrappers around a .ansible-wrapped script,
          # and that script injects its whole dependency closure with
          # site.addsitedir from INSIDE itself. So its shebang interpreter has
          # no ansible on its path, and there is no `python` in that bin
          # directory either. The Homebrew layout does keep one, which is why
          # the old one-line vault-set worked on remus and failed here.
          #
          # Named ansible-python and NOT exposed as `python3`, because a bare
          # python3 on PATH would shadow the mise-managed ones. vault-set
          # tries this first and still falls back to the Homebrew layout, so
          # remus behaves as it did.
          (writeShellScriptBin "ansible-python" ''
            exec ${python3.withPackages (ps: [ ps.ansible-core ])}/bin/python3 "$@"
          '')
        ];

  # Fuzzy finder integration
  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
    colors = {
      bg = lib.mkForce "";
    };
  };

  # Better cat
  programs.bat = {
    enable = true;
    config = {
      theme = "TwoDark";
    };
  };

  # Zoxide (better cd)
  #
  # The zsh integration is off here on purpose. Home-manager injects its
  # init near the top of .zshrc (line 8 of 305). Zoxide registers
  # __zoxide_hook in chpwd_functions, and anything later that rewrites
  # chpwd_functions drops it. Zoxide then prints "detected a possible
  # configuration issue" the next time you run z, and `cd` is aliased to z.
  # Upstream asks for the init to be the last thing in the file, so
  # initContent runs it there instead.
  programs.zoxide = {
    enable = true;
    enableZshIntegration = false;
  };

  # Mise (version manager, formerly rtx)
  #
  # Shims mode, not `mise activate`, since 2026-12-20. activate cost about
  # 50ms at shell start and 15ms at each prompt (its precmd hook). The shims
  # dir goes on PATH in initContent. Tool versions still follow each
  # project's config. What shims do not do: load mise.toml [env], _.path,
  # _.source or [hooks] into the shell (no project here used them), or
  # support `mise shell`. `which node` shows the shim.
  programs.mise = {
    enable = true;
    enableZshIntegration = false;
  };

  # Atuin (shell history) with self-hosted sync server
  programs.atuin = {
    enable = hostname != "nymphadora";
    enableZshIntegration = true;
    flags = [
      "--disable-up-arrow"
    ];
    settings = {
      auto_sync = true;
      sync_frequency = "5m";
      sync_address = "https://atuin.hogwarts.dev";
      key_path = "~/.local/share/atuin/key";
      # search_mode = "daemon-fuzzy";
      # search_mode_shell_up_key_binding = "daemon-fuzzy";
      filter_mode = "host";
      filter_mode_shell_up_key_binding = "host";
      update_check = false;
      style = "auto";
      inline_height = 30;
      daemon = {
        enabled = true;
        # Must be true. With `enabled = true` every `atuin history start/end`
        # writes to the daemon socket instead of the database. If nothing
        # starts the daemon, those writes fail silently and no history is
        # recorded at all. The daemon died on a client upgrade in April 2026
        # and, with autostart off, never came back.
        autostart = true;
      };
    };
  };

  # Drop the byte-compiled .zshrc on every rebuild.
  #
  # ~/.zshrc is a symlink into the nix store, so it carries mtime
  # 1970-01-01. zsh uses a .zwc whenever the .zwc is newer than the source,
  # which after a rebuild is still true of the OLD .zwc. Without this, a new
  # .zshrc is written but never runs: shells keep sourcing the previous
  # config from the stale .zwc, forever.
  #
  # Deleting it here is enough. The zcompile at the end of .zshrc rebuilds it
  # on the next shell, and it then stays cached until the next rebuild.
  home.activation.dropStaleZshrcZwc = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run rm -f "$HOME/.zshrc.zwc"
  '';
}
