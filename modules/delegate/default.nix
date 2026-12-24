{
  modules,
  pkgs,
  ...
}:

let
  # Python looks for a program's neighbours beside its real file, and in /etc each file is a link to another place.
  programs = pkgs.runCommand "agentq-programs" { } ''
    install -Dm 0644 -t "$out" ${../agentq}/*.py
    install -m 0644 ${./delegate.py} "$out/delegate.py"
  '';

  delegateCommand = pkgs.writeShellApplication {
    name = "delegate";
    text = ''
      exec ${
        pkgs.python3.withPackages (python: [ python.pyyaml ])
      }/bin/python3 ${programs}/delegate.py "$@"
    '';
  };

  containerModule = _: {
    environment.systemPackages = [ delegateCommand ];
  };
in
{
  imports = [ modules.agentq ];

  config.homelab.devbox.containerModules = [ containerModule ];
}
