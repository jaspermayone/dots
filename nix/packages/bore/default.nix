# bore — expose a local port through the frps server on alastor.
#
# Vendored from taciturnaxolotl/dots. Upstream ships a hand-written Go client;
# this repo previously carried the older 490-line gum/jq shell script, which
# had no TUI, no config round-trip and no tests.
#
# The server address, port and domain are baked in at build time rather than
# read from a config file, so `bore 3000` works with no arguments and no state
# in the home directory.
{
  lib,
  buildGoModule,
  installShellFiles,
  pandoc,
  frp,
  # Defaults baked into the binary; overridden from atelier.bore.
  serverAddr ? "tun.hogwarts.channel",
  serverPort ? 7000,
  domain ? "tun.hogwarts.channel",
  authTokenFile ? "",
}:

buildGoModule (finalAttrs: {
  pname = "bore";
  version = "2.0.0";

  # builtins.path keeps the store name "bore" from before the source moved into src/.
  src = builtins.path {
    path = ./src;
    name = "bore";
  };

  vendorHash = "sha256-j5W+7iMzx0nDNVCTKbY8+4IJHzOOUqMlYWn1JjUlbrc=";

  nativeBuildInputs = [
    installShellFiles
    pandoc
  ];

  ldflags = [
    "-s"
    "-w"
    "-X main.version=${finalAttrs.version}"
    "-X main.serverAddr=${serverAddr}"
    "-X main.serverPort=${toString serverPort}"
    "-X main.domain=${domain}"
    "-X main.authTokenFile=${authTokenFile}"
    "-X main.frpcBin=${frp}/bin/frpc"
  ];

  # The man page is written by hand: a generated one cannot explain bore.toml,
  # and mango renders short flags as "--l --list". Completions still come from
  # the command tree. -smart stops pandoc turning "--flag" into an en dash.
  postInstall = ''
    pandoc -s -f markdown-smart -t man ${./src/bore.1.md} -o bore.1
    installManPage bore.1
    installShellCompletion --cmd bore \
      --bash <($out/bin/bore completion bash) \
      --zsh <($out/bin/bore completion zsh) \
      --fish <($out/bin/bore completion fish)
  '';

  meta = {
    description = "Expose a local port to the internet through bore";
    homepage = "https://tun.hogwarts.channel";
    mainProgram = "bore";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
})
