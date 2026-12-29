# desktop-models

opencode on a person's own machine offers the models their box has: the fleet's main model as `fleet`, and each model of
another machine that the box passes on. A fleet switches it on by name in `fleet.nix`:

```nix
desktopModels = {
  hosts = [ "laptop" ];
  remote.office = {
    boxPort = 8081;          # where the box has it on its loopback
    port = 13774;            # where this machine listens
    keySecret = "shared/office-model-key";
    model = "the-model-id";
    description = "The office's model";
    contextTokens = 131072;
    outputTokens = 32768;
  };
};
```

Each named machine takes the gateway token of its one person in `hostAdmins`, so `shared/llm-<person>.age` must list the
machine among its readers, and so must each `keySecret`. The person's own place on the main model then serves the machine
too. A model in `remote` is reached through the session tunnel, so it answers only while that tunnel is up.
