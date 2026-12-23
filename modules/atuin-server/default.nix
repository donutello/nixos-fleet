{ config, ... }:

{
  imports = [
    ../nginx-edge
    ../postgresql
  ];

  config = {
    homelab = {
      database.databases = [ "atuin" ];
      proxy.atuin = {
        # Atuin's JSON extractor already rejects larger request bodies; refuse them before proxying.
        clientMaxBodySize = "2m";
        logRequestTarget = true;
        port = config.services.atuin.port;
      };
    };

    services.atuin = {
      enable = true;

      # The database module owns the local role and database; Atuin's dynamic user has the role's name for peer authentication.
      database = {
        createLocally = false;
        uri = "postgresql:///atuin?host=/run/postgresql&user=atuin";
      };

      host = "127.0.0.1";
      openRegistration = false;
      port = 8888;
    };

    # Upstream orders the service only when it makes the database itself.
    systemd.services.atuin = {
      after = [ "postgresql.target" ];
      requires = [ "postgresql.target" ];
      serviceConfig.Restart = "on-failure";
    };
  };
}
