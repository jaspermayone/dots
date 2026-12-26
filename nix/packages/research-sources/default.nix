{
  lib,
  python3Packages,
  fetchPypi,
  makeWrapper,
  curl,
}:

# research-sources (https://github.com/SamuelZ12/research-sources): the `rsrc` CLI, which
# reads X, Reddit, Hacker News, YouTube, LinkedIn, Instagram and the App Store as JSON.
# The read-social-post skill uses `rsrc instagram read --download` to get the video of a
# reel for its transcript. That route also needs Ego Lite running, with `ego-browser` on
# PATH, which this package does not provide.
#
# The wheel has no Python dependencies. The update check is off: it tells you to run
# `uv tool upgrade`, which does not apply to a Nix install. Bump the version here.
python3Packages.buildPythonApplication rec {
  pname = "research-sources";
  version = "0.2.1";
  format = "wheel";

  src = fetchPypi {
    pname = "research_sources";
    inherit version format;
    dist = "py3";
    python = "py3";
    hash = "sha256-jj5Rs7YT2rdx/QKt17Vx0pwX/bO2oQsZR8mQ2EBtVAc=";
  };

  nativeBuildInputs = [ makeWrapper ];

  # rsrc downloads Instagram media with curl.
  makeWrapperArgs = [
    "--set-default"
    "RSRC_NO_UPDATE_CHECK"
    "1"
    "--suffix"
    "PATH"
    ":"
    (lib.makeBinPath [ curl ])
  ];

  pythonImportsCheck = [ "rsrc" ];

  meta = {
    description = "Lets AI agents read what web search misses on X, Reddit and more";
    homepage = "https://github.com/SamuelZ12/research-sources";
    license = lib.licenses.mit;
    mainProgram = "rsrc";
  };
}
