{
  lib,
  config,
  pkgs,
  isDarwin,
  hostname,
  ...
}:
with lib;
let
  # `git feat -s api -a "drop v1"` commits as "feat(api)!: drop v1". Same
  # options as the git-commit plugin of oh-my-zsh, which wrote these aliases
  # into the old ~/.gitconfig.
  commitAlias =
    type:
    "!a() { "
    + "scope=; bang=; msg=; "
    + "while [ $# -ne 0 ]; do case \"$1\" in "
    + "-s|--scope) [ -n \"$2\" ] || { echo 'Missing scope!' >&2; return 1; }; scope=\"$2\"; shift 2;; "
    + "-a|--attention) bang=!; shift;; "
    + "*) msg=\"$msg $1\"; shift;; "
    + "esac; done; "
    + "git commit -m \"${type}\${scope:+($scope)}$bang:$msg\"; "
    + "}; a";
in
{
  options.jsp.git = {
    enable = mkEnableOption "Git configuration";

    githubTransport = mkOption {
      type = types.enum [
        "ssh"
        "https"
      ];
      default = "ssh";
      description = ''
        How git reaches GitHub on macOS. "ssh" goes through the 1Password
        agent and gets post-quantum key exchange, but fails while the agent
        is locked. "https" uses the gh token and works unattended, with
        classical TLS. Linux hosts always use SSH. See the GitHub URL rules.
      '';
    };

    githubSshOwners = mkOption {
      type = types.listOf types.str;
      default = [
        "jaspermayone"
        "jaspermayone-archive"
        "jaspermayone-forks"
        "jasper-sandbox"
        "Cyaneus-Co"
        "cranebrowser"
        "Hack-Boston"
        "patchworklabsorg"
        "phishdirectory"
        "singlefeather"
        "techspot-wit"
        "thepurplebubble"
        "usetill"
        "WITCal"
        "WITCodingClub"
        "witdxc"
        "WITRC"
      ];
      description = ''
        GitHub owners (the account and its organizations, as `gh api
        user/orgs` lists them, 2026-12-06) whose https:// URLs go over SSH
        when githubTransport is "ssh". Every other GitHub URL stays HTTPS.
        Owner names are matched case-sensitively, as git compares prefixes.
      '';
    };
  };

  config = mkIf config.jsp.git.enable {
    # This module sets commit.gpgSign = true below, so it has to ship the signer
    # too. On Darwin that is Homebrew's gpg (see gpg.program) plus the gnupg in
    # ../../darwin/default.nix. On Linux nothing installed it, so every NixOS
    # host had signing switched on and no `gpg` on PATH: git failed every commit
    # with "gpg failed to sign the data", and only the store path in
    # gpg.openpgp.program made it work at all. pinentry-curses is here so a
    # passphrase-protected key can still prompt over SSH.
    home.packages =
      lib.optionals (!isDarwin) [
        pkgs.gnupg
        pkgs.pinentry-curses
      ]
      # patatt signs patch emails that `git send-email` sends (see the patatt
      # settings below). A repo turns it on with `patatt install-hook`.
      ++ [ pkgs.patatt ];

    programs.git = {
      enable = true;
      package = pkgs.git-latest;
      lfs.enable = true;

      # Conditional includes for different work contexts
      includes = [
        {
          path = pkgs.writeText "gitconfig-phishdir" ''
            [user]
              email = jasper.mayone@phish.directory
          '';
          condition = "gitdir/i:~/dev/projects/phishdirectory/**";
        }
        {
          path = pkgs.writeText "gitconfig-singlefeather" ''
            [user]
              email = jasper.mayone@singlefeather.com
          '';
          condition = "gitdir/i:~/dev/work/singlefeather/**";
        }
        {
          path = pkgs.writeText "gitconfig-mlh" ''
            [user]
              email = jasper.mayone@majorleaguehacking.com
          '';
          condition = "gitdir/i:~/dev/work/mlh/eng/**";
        }
        {
          path = pkgs.writeText "gitconfig-fundingfindr" ''
            [user]
              email = jasper@fundingfindr.co
          '';
          condition = "gitdir/i:~/dev/work/fundingfindr/**";
        }
        {
          path = pkgs.writeText "gitconfig-patchwork" ''
            [user]
              email = jasper@patchworklabs.org
          '';
          condition = "gitdir/i:~/dev/patchwork/**";
        }
        {
          path = pkgs.writeText "gitconfig-school" ''
            [user]
              email = mayonej@wit.edu
          '';
          condition = "gitdir/i:~/dev/school/**";
        }
        {
          path = pkgs.writeText "gitconfig-personal" ''
            [user]
              email = me@jaspermayone.com
          '';
          condition = "gitdir/i:~/dev/personal/**";
        }
      ];

      # Global git ignore
      ignores = [
        # Compiled source
        "*.com"
        "*.class"
        "*.dll"
        "*.exe"
        "*.o"
        "*.so"

        # Packages
        "*.7z"
        "*.dmg"
        "*.gz"
        "*.iso"
        "*.jar"
        "*.rar"
        "*.tar"
        "*.zip"

        # Logs
        "*.log"

        # OS generated files
        ".DS_Store"
        ".DS_Store?"
        "*/.DS_Store"
        "**/.DS_Store"
        "._*"
        ".Spotlight-V100"
        ".Trashes"
        "ehthumbs.db"
        "Thumbs.db"

        # Claude Code
        ".llm-orc/*"
        "CLAUDE.local.md"
        "**/.claude/settings.local.json"
        "**/.claude/.cc-writes/"

        # wut worktrees
        ".worktrees"
      ];

      settings = {
        alias = {
          # Quick shortcuts
          co = "checkout";
          br = "branch";
          st = "status";
          unstage = "reset HEAD --";
          last = "log -1 HEAD";
          pushfwl = "push --force-with-lease --force-if-includes";

          # View abbreviated SHA, description, and history graph of the latest 20 commits
          l = "log --pretty=oneline -n 20 --graph --abbrev-commit";
          lg = "log --oneline --graph --decorate";

          # View the current working tree status using the short format
          s = "status -s";

          # Show the diff between the latest commit and the current state
          d = "!git diff-index --quiet HEAD -- || clear; git --no-pager diff --patch-with-stat";

          # `git di $number` shows the diff between the state `$number` revisions ago and the current state
          di = "!d() { git diff --patch-with-stat HEAD~$1; }; git diff-index --quiet HEAD -- || clear; d";

          # Pull in remote changes for the current repository and all its submodules
          p = "pull --recurse-submodules";

          # Clone a repository including all submodules
          c = "clone --recursive";

          # Commit all changes
          ca = "!git add ':(exclude,attr:builtin_objectmode=160000)' && git commit -av";

          # Switch to a branch, creating it if necessary
          go = "!f() { git checkout -b \"$1\" 2> /dev/null || git checkout \"$1\"; }; f";

          # Show verbose output about tags, branches or remotes
          tags = "tag -l";
          branches = "branch --all";
          remotes = "remote --verbose";

          # List aliases
          aliases = "config --get-regexp alias";

          # Amend the currently staged files to the latest commit
          amend = "commit --amend --reuse-message=HEAD";

          # Credit an author on the latest commit
          credit = "!f() { git commit --amend --author \"$1 <$2>\" -C HEAD; }; f";

          # Interactive rebase with the given number of latest commits
          reb = "!r() { git rebase -i HEAD~$1; }; r";

          # Remove the old tag with this name and tag the latest commit with it
          retag = "!r() { git tag -d $1 && git push origin :refs/tags/$1 && git tag $1; }; r";

          # Find branches containing commit
          fb = "!f() { git branch -a --contains $1; }; f";

          # Find tags containing commit
          ft = "!f() { git describe --always --contains $1; }; f";

          # Find commits by source code
          fc = "!f() { git log --pretty=format:'%C(yellow)%h  %Cblue%ad  %Creset%s%Cgreen  [%cn] %Cred%d' --decorate --date=short -S$1; }; f";

          # Find commits by commit message
          fm = "!f() { git log --pretty=format:'%C(yellow)%h  %Cblue%ad  %Creset%s%Cgreen  [%cn] %Cred%d' --decorate --date=short --grep=$1; }; f";

          # Remove branches that have already been merged with main (a.k.a. 'delete merged')
          dm = "!git branch --merged | grep -v '\\\\*' | xargs -n 1 git branch -d";

          # List contributors with number of commits
          contributors = "shortlog --summary --numbered";

          # Show the user email for the current repository
          whoami = "config user.email";
        }
        # One alias for each Conventional Commits type. `ci` is one of them, so
        # it is not a short form of `commit`.
        // genAttrs [
          "build"
          "chore"
          "ci"
          "docs"
          "feat"
          "fix"
          "perf"
          "refactor"
          "style"
          "test"
          "wip"
        ] commitAlias
        // {
          rev = commitAlias "revert";
        };

        user = {
          name = "Jasper Mayone";
          email = "me@jaspermayone.com";
          signingKey = "14D0D45A1DADAAFA";
        };

        init.defaultBranch = "main";

        apply.whitespace = "fix";

        core = {
          editor = "code --wait";
          pager = "less";
          # Treat spaces before tabs and trailing whitespace as errors
          whitespace = "space-before-tab,-indent-with-non-tab,trailing-space";
          # Make `git rebase` safer on macOS
          trustctime = false;
          # Prevent showing files with non-ASCII names as unversioned
          precomposeunicode = false;
          # Speed up commands involving untracked files
          untrackedCache = true;
        };

        color = {
          ui = "auto";
          branch = {
            current = "yellow reverse";
            local = "yellow";
            remote = "green";
          };
        };

        diff = {
          algorithm = "histogram";
          tool = "vscode";
          renames = "copies"; # Detect copies as well as renames
        };

        "difftool \"vscode\"".cmd = "code --wait --diff $LOCAL $REMOTE";

        # Binary file diff using hexdump
        "diff \"bin\"".textconv = "hexdump -v -C";

        # Bun lockfile diff
        "diff \"lockb\"" = {
          textconv = "bun";
          binary = true;
        };

        # KiCad files change on each save (dates, #PWR numbers). A repo turns
        # these on in its .gitattributes.
        "filter \"kicad_project\"" = {
          clean = "sed -E 's/^update=.*$/update=Date/'";
          smudge = "cat";
        };
        "filter \"kicad_sch\"" = {
          clean = "sed -E 's/#(PWR|FLG)[0-9]+/#\\1?/'";
          smudge = "cat";
        };

        # Include summaries of merged commits in merge commit messages
        merge.log = true;

        pull.rebase = true;

        push = {
          # remus only: `upstream` sends a branch made from origin/main straight
          # to main. The other hosts run agents, so there git must refuse that.
          default = if hostname == "remus" then "upstream" else "simple";
          followTags = true;
          autoSetupRemote = true;
        };

        rebase.autoStash = true;

        # `git send-email` through Google Workspace. The password is a Google
        # app password, stored in the macOS keychain by the credential helper.
        # The login must be the account's primary address; me@ is an alias of
        # the same account, and the From: line still uses user.email.
        sendemail = {
          smtpServer = "smtp.gmail.com";
          smtpServerPort = 587;
          smtpEncryption = "tls";
          smtpUser = "jasper.mayone@singlefeather.com";
          confirm = "always";
        };

        # patatt signs each patch email with the same GPG key as the commits.
        # A maintainer's `git am` makes new, unsigned commits, so the email
        # signature is the only proof that a patch came from me. Anyone can
        # check it from lore.kernel.org with `b4`. Only a repo that ran
        # `patatt install-hook` (its sendemail-validate hook) signs mail.
        patatt = {
          signingKey = "openpgp:14D0D45A1DADAAFA";
          selector = "default";
        };

        status = {
          submoduleSummary = true;
          showUntrackedFiles = "all";
        };

        tag = {
          sort = "version:refname";
          forceSignAnnotated = true;
          gpgsign = true;
        };

        versionsort = {
          prereleaseSuffix = [
            "-pre"
            ".pre"
            "-beta"
            ".beta"
            "-rc"
            ".rc"
          ];
        };

        commit.gpgSign = true;

        gpg = {
          program = if isDarwin then "/opt/homebrew/bin/gpg" else "gpg";
          format = "openpgp";
        };

        help.autocorrect = 1;

        # URL shorthands (the GitHub rules differ per platform, below)
        "url \"git://github.com/\"".insteadOf = "github:";
        "url \"git@gist.github.com:\"".insteadOf = "gst:";
        "url \"git://gist.github.com/\"".insteadOf = "gist:";

        sequence.editor = "code --wait";

        branch.sort = "-committerdate";
        column.ui = "auto";
      }
      // (
        if isDarwin then
          {
            # GitHub URL rules (jsp.git.githubTransport).
            #
            # "ssh" (default): the account's and its organizations' repos
            # (jsp.git.githubSshOwners) go over SSH through the 1Password
            # agent, for fetch and push. Why: GitHub's SSH endpoint does
            # post-quantum key exchange (mlkem768x25519-sha256, preferred by
            # the KexAlgorithms rule in nix/home/default.nix), and its HTTPS
            # endpoint does not (tested 2026-12-06). The cost, accepted on
            # 2026-12-06: the agent locks when the screen locks, so unattended
            # pushes and fetches fail while it is locked.
            #
            # Only those owners, not all of https://github.com/: every other
            # repo is public to us, so its traffic has nothing to protect, and
            # a global rule broke callers that cannot use the agent. Homebrew
            # taps and submodules would need 1Password at night, and libgit2
            # tools (cargo, Xcode packages) do not read IdentityAgent, so they
            # failed even when it was unlocked. https:// URLs of other owners
            # keep HTTPS with the gh token. A URL already written as
            # git@github.com:... still goes over SSH, whoever the owner is.
            #
            # "https": the old rules, SSH URLs to HTTPS with the gh token, which
            # works unattended. dippet keeps it for its launchd git jobs.
            #
            # Either way the rules move the other form of URL, so no repo needs
            # its remote changed. Move remus back to HTTPS once
            # `openssl s_client -connect github.com:443 -groups X25519MLKEM768`
            # succeeds, if the overnight failures matter more than the wait.
          }
          // (
            if config.jsp.git.githubTransport == "ssh" then
              {
                "url \"git@github.com:\"".insteadOf = "gh:";
                # Keeps the gst: shorthand from the shared rules above: this
                # attribute replaces that one in the // merge.
                "url \"git@gist.github.com:\"".insteadOf = [
                  "gst:"
                  "https://gist.github.com/"
                ];
              }
              # One rule per owner, with the owner in the SSH URL too: git
              # swaps only the matched prefix, so a shared "git@github.com:"
              # rule turned https://github.com/<owner>/<repo> into
              # git@github.com:<repo>, without the owner.
              // builtins.listToAttrs (
                map (o: {
                  name = "url \"git@github.com:${o}/\"";
                  value.insteadOf = "https://github.com/${o}/";
                }) config.jsp.git.githubSshOwners
              )
            else
              {
                "url \"https://github.com/\"".insteadOf = [
                  "gh:"
                  "git@github.com:"
                  "ssh://git@github.com/"
                  "ssh://git@github.com:22/"
                ];
                "url \"https://gist.github.com/\"".insteadOf = "git@gist.github.com:";
              }
          )
          // {
            # macOS specific
            credential = {
              helper = "osxkeychain";
            };
            "credential \"https://dev.azure.com\"".useHttpPath = true;
            "credential \"https://git.heroku.com\"".helper = "!heroku git:credentials";
          }
        else
          {
            "url \"git@github.com:\"" = {
              insteadOf = "gh:";
              pushInsteadOf = "https://github.com/";
            };
          }
      );
    };

    # Delta for better diffs
    programs.delta = {
      enable = true;
      options = {
        navigate = true;
        light = false;
        line-numbers = true;
      };
    };

    # GitHub CLI
    #
    # The token is in the keyring on every host. On luna that keyring is
    # gnome-keyring, which hosts/luna/configuration.nix sets up and explains.
    #
    # It was plain text in ~/.config/gh/hosts.yml from 2026-11-27 to
    # 2026-11-28, written with --insecure-storage, because the Secret Service
    # was then kwallet and nothing could unlock it: gh asked for a new sign-in
    # every few hours. Moved back with `gh auth token | gh auth login
    # --with-token`, which stores in the keyring by default; `gh auth status`
    # then reports "(keyring)" in place of the hosts.yml path. Nothing here
    # sets the token: hosts.yml is gh's own state and home-manager owns only
    # config.yml. Re-do the login after a reinstall.
    programs.gh = {
      enable = true;
      settings = {
        # Follows jsp.git.githubTransport on macOS; see the GitHub URL rules.
        git_protocol = if isDarwin then config.jsp.git.githubTransport else "ssh";
      };
      # gh installs extensions into ~/.local/share/gh/extensions, which
      # home-manager owns and points at the read-only store, so
      # `gh extension install` fails with EACCES. Declare them here instead.
      extensions = [
        pkgs.gh-stack
        pkgs.gh-signoff
      ]
      # classroom50's extensions are built from source and nothing caches them
      # yet, so keep the Go builds off alastor. Drop the guard once they are in
      # nixpkgs and come from cache.nixos.org.
      ++ optionals isDarwin [
        pkgs.gh-teacher
        pkgs.gh-student
      ];
    };

    # Lazygit
    programs.lazygit = {
      enable = true;
      settings = {
        gui.theme = {
          lightTheme = false;
          activeBorderColor = [
            "blue"
            "bold"
          ];
          inactiveBorderColor = [ "black" ];
          selectedLineBgColor = [ "default" ];
        };
      };
    };

    # GitHub Dashboard
    programs.gh-dash = {
      enable = true;
      settings = {
        prSections = [
          {
            title = "Mine";
            filters = "is:open author:@me updated:>={{ nowModify \"-3w\" }} sort:updated-desc archived:false";
            layout.author.hidden = true;
          }
          {
            title = "Review";
            filters = "sort:updated-desc is:pr is:open review-requested:jaspermayone archived:false";
          }
          {
            title = "All";
            filters = "sort:updated-desc is:pr is:open user:@me archived:false";
          }
        ];
        issuesSections = [
          {
            title = "Assigned";
            filters = "is:issue state:open archived:false assignee:@me sort:updated-desc";
          }
          {
            title = "Created";
            filters = "author:@me is:open archived:false";
          }
          {
            title = "All";
            filters = "is:issue involves:@me archived:false sort:updated-desc is:open";
          }
        ];
        defaults = {
          view = "prs";
          refetchIntervalMinutes = 5;
          layout.prs = {
            repoName = {
              grow = true;
              width = 10;
              hidden = false;
            };
            base.hidden = true;
          };
          preview = {
            open = true;
            width = 84;
          };
          prsLimit = 20;
          issuesLimit = 20;
        };
        repoPaths = {
          "jaspermayone/*" = "~/dev/personal/*";
          "phishdirectory/*" = "~/dev/projects/phishdirectory/*";
        };
        keybindings = {
          universal = [
            {
              key = "g";
              name = "lazygit";
              command = "cd {{.RepoPath}} && lazygit";
            }
          ];
          prs = [
            {
              key = "O";
              builtin = "checkout";
            }
            {
              key = "m";
              command = "gh pr merge --admin --repo {{.RepoName}} {{.PrNumber}}";
            }
            {
              key = "a";
              name = "lazygit add";
              command = "cd {{.RepoPath}} && git add -A && lazygit";
            }
            {
              key = "v";
              name = "approve";
              command = "gh pr review --repo {{.RepoName}} --approve --body \"$(gum input --prompt='Approval Comment: ')\" {{.PrNumber}}";
            }
          ];
        };
        theme = {
          ui = {
            sectionsShowCount = true;
            table.compact = false;
          };
        };
      };
    };
  };
}
