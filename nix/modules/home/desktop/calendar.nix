# Google Calendar behind the bar clock. gcalcli reads the Calendar API, and
# pkgs.waybar-gcal draws the clock, the month grid and the agenda together as
# the `custom/clock` module in ./bar.nix. It replaces waybar's own clock,
# whose tooltip takes no outside data.
#
# One part of this cannot be declarative: the OAuth token. Google issues it
# only to a browser session, so `gcalcli-init` runs that flow once and gcalcli
# writes the token to ~/.local/share/gcalcli/oauth. A rebuild never recreates
# it, and a fresh luna needs the flow run again.
#
# The client ID and secret are not in agenix on purpose. They are needed only
# by `gcalcli-init`, the Google Cloud console hands them out again on demand,
# and the token that normal runs use carries its own copy. Storing them would
# add a secret to re-key without making any of this reproducible.
#
# Set the OAuth app's publishing status to "In production", not "Testing".
# Google expires the refresh token of an external app that is still in Testing
# after 7 days, which would empty the bar every week. Production without
# verification keeps the token and only adds a warning page to the one-time
# sign-in, since this app has a single user.
#
# gcalcli asks for the full calendar scope, not a read-only one (its
# auth.authenticate hardcodes .../auth/calendar), so the token on this laptop
# can also write to the calendar. The bar only ever reads.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.jsp.desktop;

  # Google asks for a client ID and secret once, at the start of the OAuth
  # flow. gcalcli then pickles the credentials and never asks again.
  gcalcliInit = pkgs.writeShellApplication {
    name = "gcalcli-init";
    runtimeInputs = [ pkgs.gcalcli ];
    text = ''
      if [ -n "''${1:-}" ]; then
        echo "usage: gcalcli-init" >&2
        echo >&2
        echo "Make an OAuth client first: console.cloud.google.com, a project" >&2
        echo "with the Google Calendar API enabled, then Credentials ->" >&2
        echo "Create credentials -> OAuth client ID -> Desktop app." >&2
        exit 2
      fi

      printf 'Client ID: '
      read -r client_id
      printf 'Client secret: '
      read -rs client_secret
      echo

      if [ -z "$client_id" ] || [ -z "$client_secret" ]; then
        echo "gcalcli-init: both values are required" >&2
        exit 1
      fi

      # Google shows an unverified-app warning for a personal client. Click
      # "Advanced", then "Go to gcalcli (unsafe)" to get past it.
      gcalcli --client-id "$client_id" --client-secret "$client_secret" init
    '';
  };
in
{
  config = lib.mkIf (cfg.enable && cfg.calendar == "gcalcli") {
    home.packages = [
      pkgs.gcalcli
      pkgs.waybar-gcal
      gcalcliInit
    ];

    # Holiday and birthday calendars are read-only noise on a bar that shows
    # one event at a time. Add to the list to hide more.
    xdg.configFile."gcalcli/config.toml".text = ''
      [calendars]
      ignore-calendars = [
        "Holidays in United States",
        "Birthdays",
      ]
    '';
  };
}
