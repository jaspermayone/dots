# Darwin (macOS) specific configuration
{
  config,
  pkgs,
  lib,
  inputs,
  hostname,
  ...
}:

let
  # A Homebrew database that starts at login on remus, the dev laptop. dippet
  # only gets the formula.
  atLoginOnRemus =
    name: { inherit name; } // lib.optionalAttrs (hostname == "remus") { start_service = true; };
in
{
  imports = [ ./linux-builder.nix ];

  # Nix configuration
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # A non-root user cannot use a remote builder unless it is trusted, so the
  # linux-builder below is unusable without this.
  nix.settings.trusted-users = [
    "root"
    "@admin"
  ];

  # aarch64-linux builder for alastor. alastor is a 2-core / 11G box that is
  # already several gigabytes into swap and must never build (max-jobs = 0
  # there). `deploy.nodes.alastor` sets `remoteBuild = false`, so deploy-rs
  # builds alastor's whole closure in this VM and copies it over. If the VM
  # cannot start, the deploy fails here, which is the intended result.
  #
  # remus is aarch64-darwin, so this VM runs aarch64-linux natively — no
  # emulation. It is not ephemeral, so its store persists and later alastor
  # builds are incremental. It runs only while a build needs it:
  # ./linux-builder.nix starts and stops it.
  nix.linux-builder = {
    enable = true;
    maxJobs = 4;
    config = {
      virtualisation = {
        cores = 6;
        darwin-builder = {
          # 24 GB of remus's 64: authentik's Rust component (aws-lc-fips-sys
          # delocate step) was OOM-killed at 8 GB on 2026-11-01, even alone.
          memorySize = 24 * 1024;
          diskSize = 40 * 1024;
        };
      };
      # Every alastor closure is built here now, and the Mac's nix.gc does not
      # reach into the VM. Without this the 40 GB disk fills and deploys fail.
      nix.gc = {
        automatic = true;
        dates = "weekly";
        options = "--delete-older-than 14d";
      };
    };
  };

  # Automatic garbage collection. The NixOS hosts use `nh clean all` through
  # ../modules/system/nh.nix, but nix-darwin 26.05 has no programs.nh module, so the
  # Macs use the built-in launchd job. It runs as root at 03:15 on Sunday
  # (the nix-darwin default), or at the next wake if the Mac is asleep.
  # 30 days, not the 4 the NixOS hosts keep: nix-collect-garbage has no
  # "keep the last N generations" guard, so it only has age to work with.
  nix.gc = {
    automatic = true;
    options = "--delete-older-than 30d";
  };

  # Fix GID mismatch for nixbld group (new installs use 350, old used 30000)
  ids.gids.nixbld = 350;

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # Primary user (required for homebrew and other user-specific options)
  system.primaryUser = "jsp";

  # System-level packages available to all users
  environment.systemPackages = with pkgs; [
    vim
    git
    inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.default

    # CLI tools (migrated from homebrew)
    coreutils
    moreutils
    findutils
    git-lfs
    gnupg
    gnugrep
    openssh
    screen
    zsh
    ffmpeg
    imagemagick
    wget
    woff2
    sfnt2woff-zopfli # packages/; the Homebrew formula no longer loads

    # Additional CLI tools
    lazygit
    mkcert
    inetutils # telnet, ftp, etc.
    watchman
    pipx
    pwgen
    ninja
    gnumake
    ghostscript
    bitwarden-cli
    git-filter-repo
    libyaml
    fswatch
    wireguard-tools
  ];

  # Homebrew integration
  homebrew = {
    enable = true;
    onActivation = {
      autoUpdate = true;
      # cleanup is set per host (remus: "uninstall"). Each Mac must list its
      # hand-installed formulae, casks and taps first, or the next switch
      # removes them.
      upgrade = true;
    };

    # Homebrew 6 sets HOMEBREW_REQUIRE_TAP_TRUST by default and aborts
    # `brew bundle` (and so activation) on the first formula from a tap that
    # is not trusted. Trust every tap listed here.
    taps =
      map
        (name: {
          inherit name;
          trusted = true;
        })
        [
          "anomalyco/tap"
          "charmbracelet/tap"
          "heroku/brew"
          "jaspermayone/tap"
          "minio/stable"
          "oven-sh/bun"
          "stripe/stripe-cli"
          "withgraphite/tap"
          "dotenvx/brew"
        ];

    # CLI tools (only macOS-specific, special taps, or unavailable in nixpkgs)
    brews = [
      # macOS specific
      "mas" # Mac App Store CLI
      "libyaml" # Required for mise-installed Ruby (psych gem)

      # Cloud/Dev CLIs (from taps)
      "heroku/brew/heroku"
      "stripe/stripe-cli/stripe"
      "withgraphite/tap/graphite"
      # Version 2, because the config from nix/modules/home/agents is in its
      # format: version 1 drops the deny policies without an error. It conflicts
      # with the version 1 formula ("opencode"), so uninstall that one first.
      "anomalyco/tap/opencode-v2"
      "dotenvx/brew/dotenvx"

      # Charmbracelet tools
      "charmbracelet/tap/freeze"
      "charmbracelet/tap/crush"

      # Custom/personal
      "jaspermayone/tap/boxcar"
      "minio/stable/mc"

      # Build tools
      "ccache"
      "cmake"
      "gradle" # Android builds (wespta reader app)
      "sccache"

      # Languages/runtimes (specific versions)
      "composer"
      "openjdk"
      "openjdk@21"

      # Databases (specific versions)
      (atLoginOnRemus "mysql@8.0")
      (atLoginOnRemus "postgresql@17")
      (atLoginOnRemus "redis")
      "percona-toolkit"
      "pgvector"

      # Image processing
      "vips"
      "graphicsmagick"

      # Misc tools
      "thefuck"
      "trufflehog"
      "eget"
      "gitmoji"
      "create-dmg"
    ];

    # GUI apps (casks) - shared across all Darwin machines
    casks = [
      "1password-cli" # op; brew keeps it current, nixpkgs lags (see nix/home/default.nix)
      # Android SDK command-line tools. sdkmanager installs the SDK packages into
      # ANDROID_HOME (set in nix/modules/home/shell.nix), which stays writable for Gradle.
      "android-commandlinetools"
      "bitwarden"
      "discord"
      "element"
      "espanso"
      "gcc-arm-embedded" # ARM embedded toolchain for Pico SDK
      "google-chrome"
      # "ngrok"  # temporarily removed: download URL returning 500 (2026-03-30)
      "obsidian"
      "raycast"
      "signal"
      "slack"
      "slack-cli"
      "spotify"
      "vercel" # Vercel CLI; moved from formula to cask (2026-10)
    ];

    # Mac App Store apps (requires `mas` CLI)
    # masApps = {
    # "Xcode" = 497799835;
    # };
  };

  # macOS system preferences
  system.defaults = {
    # Global preferences
    NSGlobalDomain = {
      # Mouse/scrolling
      AppleEnableMouseSwipeNavigateWithScrolls = false;
      AppleEnableSwipeNavigateWithScrolls = false;

      # Auto-corrections
      NSAutomaticCapitalizationEnabled = false;
      NSAutomaticDashSubstitutionEnabled = false;
      NSAutomaticInlinePredictionEnabled = false;
      NSAutomaticPeriodSubstitutionEnabled = false;
      NSAutomaticQuoteSubstitutionEnabled = false;
      NSAutomaticSpellingCorrectionEnabled = false;

      # Interface
      AppleInterfaceStyle = "Dark";
      AppleICUForce24HourTime = false;
      _HIHideMenuBar = false;

      # Keyboard
      InitialKeyRepeat = 15;
      KeyRepeat = 2;
      ApplePressAndHoldEnabled = false;
      AppleKeyboardUIMode = 3; # Full keyboard access

      # Scrolling
      "com.apple.swipescrolldirection" = true; # Natural scrolling

      # Appearance
      AppleShowAllExtensions = true;
      NSTableViewDefaultSizeMode = 2;

      # Units
      AppleMeasurementUnits = "Inches";
      AppleMetricUnits = 0;
      AppleTemperatureUnit = "Fahrenheit";

      # Window behavior
      NSWindowResizeTime = 0.001; # Faster window resize
      NSNavPanelExpandedStateForSaveMode = true; # Expand save panel
      NSNavPanelExpandedStateForSaveMode2 = true;
      PMPrintingExpandedStateForPrint = true; # Expand print panel
      PMPrintingExpandedStateForPrint2 = true;
      NSDocumentSaveNewDocumentsToCloud = false; # Save to disk, not iCloud
      NSDisableAutomaticTermination = true; # Prevent auto-termination of apps
    };

    # Finder
    finder = {
      AppleShowAllExtensions = true;
      AppleShowAllFiles = false;
      CreateDesktop = true;
      FXEnableExtensionChangeWarning = false;
      FXPreferredViewStyle = "clmv"; # Column view
      QuitMenuItem = true;
      ShowPathbar = true;
      ShowStatusBar = true;
      _FXShowPosixPathInTitle = true;
      # Desktop icons
      ShowExternalHardDrivesOnDesktop = false;
      ShowHardDrivesOnDesktop = false;
      ShowMountedServersOnDesktop = false;
      ShowRemovableMediaOnDesktop = false;
      # Sorting and search
      _FXSortFoldersFirst = true;
      FXDefaultSearchScope = "SCcf"; # Search current folder
    };

    # Screenshots
    screencapture = {
      disable-shadow = true;
      type = "png";
    };

    # Screen saver / lock
    screensaver = {
      askForPassword = true;
      askForPasswordDelay = 0;
    };

    # Menu bar clock
    menuExtraClock = {
      Show24Hour = true;
      ShowDayOfMonth = true;
      ShowDayOfWeek = true;
      ShowSeconds = false;
    };

    # Dock
    dock = {
      autohide = true; # Auto-hide the dock when not in use
      autohide-delay = 0.0; # Delay before dock appears on hover (0 = instant)
      mineffect = "scale"; # Minimize animation: "scale" or "genie"
      minimize-to-application = false; # Minimize windows into app icon vs separate dock item
      mru-spaces = false; # Rearrange spaces based on most recent use
      orientation = "left"; # Dock position: "left", "bottom", or "right"
      show-recents = false; # Show recently used apps in separate dock section
      tilesize = 48; # Icon size in pixels
      launchanim = false; # Animate app launch (bouncing icon)
      expose-animation-duration = 0.1; # Mission Control animation speed (lower = faster)
      showhidden = false; # Dim hidden app icons (Cmd+H) to show they're hidden
    };

    # Trackpad
    trackpad = {
      Clicking = true; # Tap to click
      TrackpadRightClick = true;
      TrackpadThreeFingerDrag = false; # Keep false to allow three-finger gestures (Mission Control, etc.)
      Dragging = true;
    };

    # Spaces
    spaces = {
      spans-displays = false;
    };

    # Window Manager (Stage Manager)
    WindowManager = {
      EnableStandardClickToShowDesktop = false;
      EnableTiledWindowMargins = false;
      GloballyEnabled = false;
    };

    # Login window
    loginwindow = {
      GuestEnabled = false;
    };

    # Custom settings
    CustomUserPreferences = {
      # System sound
      "com.apple.systemsound" = {
        "com.apple.sound.uiaudio.enabled" = 0; # Disable boot sound
      };

      # Disable "Are you sure you want to open this application?" dialog
      "com.apple.LaunchServices" = {
        LSQuarantine = false;
      };

      # Disable Resume system-wide. Help Viewer and System Preferences are
      # gone, and macOS blocks writes to their sandbox containers, which
      # stops activation, so do not set com.apple.helpviewer or
      # com.apple.systempreferences here.
      NSGlobalDomain = {
        NSQuitAlwaysKeepsWindows = false;
      };

      # Printer: quit when finished
      "com.apple.print.PrintingPrefs" = {
        "Quit When Finished" = true;
      };

      # Finder extras
      "com.apple.finder" = {
        ShowRecentTags = false;
        OpenWindowForNewRemovableDisk = true; # Auto-open for mounted volumes
      };

      # Disk images: skip verification
      "com.apple.frameworks.diskimages" = {
        skip-verify = true;
        skip-verify-locked = true;
        skip-verify-remote = true;
      };

      # Dock spring loading
      "com.apple.dock" = {
        "springboard-show-duration" = 0;
      };

      # Terminal
      "com.apple.terminal" = {
        StringEncodings = [ 4 ]; # UTF-8 only
      };

      # iTerm2
      "com.googlecode.iterm2" = {
        PromptOnQuit = false;
      };

      # Time Machine
      "com.apple.TimeMachine" = {
        DoNotOfferNewDisksForBackup = true;
      };

      # Activity Monitor
      "com.apple.ActivityMonitor" = {
        OpenMainWindow = true;
        ShowCategory = 0; # All processes
        SortColumn = "CPUUsage";
        SortDirection = 0;
      };

      # TextEdit
      "com.apple.TextEdit" = {
        RichText = 0; # Plain text mode
        PlainTextEncoding = 4; # UTF-8
        PlainTextEncodingForWrite = 4;
      };

      # Disk Utility
      "com.apple.DiskUtility" = {
        DUDebugMenuEnabled = true;
        "advanced-image-options" = true;
      };

      # Software Update
      "com.apple.SoftwareUpdate" = {
        AutomaticCheckEnabled = true;
        ScheduleFrequency = 1; # Daily
        AutomaticDownload = 1;
        CriticalUpdateInstall = 1; # Auto-install security updates
        AutoUpdate = true;
      };

      # Don't write .DS_Store files on network or USB volumes
      "com.apple.desktopservices" = {
        DSDontWriteNetworkStores = true;
        DSDontWriteUSBStores = true;
      };

      # Photos: don't open automatically
      "com.apple.ImageCapture" = {
        disableHotPlug = true;
      };

    };
  };

  # Activation scripts for settings that can't be done declaratively
  # Note: these run as root during activation
  system.activationScripts.extraActivation.text = ''
    # Symlink nix tools to homebrew bin for GUI app compatibility
    ln -sf /run/current-system/sw/bin/bw /opt/homebrew/bin/bw
    ln -sf /run/current-system/sw/bin/git /opt/homebrew/bin/git

    # Symlink LibreOffice CLI tool
    ln -sf /Applications/LibreOffice.app/Contents/MacOS/soffice /opt/homebrew/bin/libreoffice

    # Show ~/Library folder (for primary user)
    chflags nohidden /Users/jsp/Library

    # Show /Volumes folder
    chflags nohidden /Volumes

    # Power management settings
    # Wake on lid open
    pmset -a lidwake 1
    # Display sleep: 15 min on power, 5 min on battery
    pmset -c displaysleep 15
    pmset -b displaysleep 5
    # Disable sleep while charging (system sleep never on AC)
    pmset -c sleep 0
    # 24-hour delay before standby (in seconds: 86400)
    pmset -a standbydelay 86400

    # Enable HiDPI display modes
    defaults write /Library/Preferences/com.apple.windowserver DisplayResolutionEnabled -bool true

    # PATH for apps started from the Dock, Finder or Spotlight. By default
    # they get /usr/bin:/bin:/usr/sbin:/sbin, so tools from Nix and Homebrew
    # are missing: Obsidian Git failed on `git-lfs filter-process`
    # (2026-12-12). launchd saves this and applies it after the next reboot.
    # `launchctl setenv PATH` (launchd.user.envVariables) does not reach
    # Dock-started apps, so it is not used here.
    #
    # Under launchd (dippet's 04:00 nix-darwin-upgrade daemon) this fails with
    # "Could not write configuration: 1: Operation not permitted" and, with
    # set -e, aborted the whole switch (seen 2026-12-13 and -14). The setting
    # only needs to land once, from a switch run in a terminal. So a failure
    # with no terminal (the daemon) warns and goes on, and a failure in a
    # terminal still stops the switch.
    launchctl config user path '${
      lib.concatStringsSep ":" [
        "/etc/profiles/per-user/${config.system.primaryUser}/bin"
        "/run/current-system/sw/bin"
        "/nix/var/nix/profiles/default/bin"
        "/opt/homebrew/bin"
        "/opt/homebrew/sbin"
        "/usr/local/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ]
    }' || {
      if [ -t 0 ]; then
        exit 1
      fi
      echo "warning: launchctl config user path failed; run the switch from a terminal to set it" >&2
    }
  '';

  # Hyper+semicolon opens the espanso search bar. espanso cannot listen for
  # this itself: its hotkey key set is letters, digits, F-keys, the arrows
  # and SPACE, with no punctuation, so the bind has to come from outside.
  # luna does the same through Hyprland (nix/modules/home/desktop/hyprland.nix).
  # `hyper` is skhd's alias for cmd+alt+ctrl+shift, which is what Hyperkey.app
  # sends from Caps Lock, and 0x29 is the semicolon key.
  # The absolute path is deliberate: skhd runs with a minimal PATH, and the
  # Homebrew cask puts no `espanso` on it (espanso/espanso#233).
  services.skhd = {
    enable = true;
    skhdConfig = ''
      hyper - 0x29 : /Applications/Espanso.app/Contents/MacOS/espanso cmd search
    '';
  };

  # Enable Touch ID for sudo
  security.pam.services.sudo_local.touchIdAuth = true;

  # Create /etc/zshrc that loads nix-darwin environment
  programs.zsh = {
    enable = true;
    # The /etc/zshrc defaults ran a second, eager compinit before ~/.zshrc.
    # It did a full rebuild of ~/.zcompdump on every shell start: about 890ms
    # of a 920ms startup (zprof, 2026-12-20). ~/.zshrc already runs compinit
    # in a zinit turbo job with a 24h dump cache (nix/modules/home/shell.nix),
    # so this one only cost time. The completion files stay on fpath, because
    # /etc/zshenv adds them, not compinit.
    enableGlobalCompInit = false;
    # bashcompinit needs compinit first. The one user, gcloud's completion
    # file, runs bashcompinit itself.
    enableBashCompletion = false;
    # `prompt suse` was set and then replaced by starship at once.
    promptInit = "";
  };

  # Fonts
  fonts.packages = with pkgs; [
    nerd-fonts.jetbrains-mono
    nerd-fonts.fira-code
  ];

  # Used for backwards compatibility
  system.stateVersion = 4;
}
