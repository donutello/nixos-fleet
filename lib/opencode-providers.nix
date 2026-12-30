# The models opencode offers, the same wherever it runs: the fleet's main model, and each model of another machine that
# listens on a loopback port here.
{
  lib,
  mainModel,
  remoteModels,
  # The file holding this person's gateway token.
  tokenFile,
}:

let
  provider =
    {
      baseURL,
      context,
      keyFile,
      model,
      name,
      output,
      reasoning ? null,
    }:
    {
      models.${model} = {
        capabilities = {
          # opencode takes a model it doesn't know for text-only.
          input = [
            "text"
            "image"
          ];
          output = [ "text" ];
          tools = true;
        }
        // lib.optionalAttrs (reasoning != null) { inherit reasoning; };
        limit = {
          inherit context output;
        };
      };
      inherit name;
      package = "@opencode/ai/providers/openai-compatible";
      settings = {
        apiKey = "{file:${keyFile}}";
        inherit baseURL;
      };
    };
in
{
  fleet = provider {
    baseURL = mainModel.baseUrl;
    context = mainModel.contextTokens;
    keyFile = tokenFile;
    inherit (mainModel) model;
    name = "The fleet's own model";
    # Thinking counts as output, and opencode shortens a conversation once only this much is left.
    output = 65536;
    # The server refuses any other level; see vllm-main-model's README. A session that names none is served too.
    reasoning = {
      effort = [
        "low"
        "high"
        "max"
      ];
      supported = true;
    };
  };
}
// lib.mapAttrs (
  _: remote:
  provider {
    baseURL = "http://127.0.0.1:${toString remote.port}/v1";
    context = remote.contextTokens;
    inherit (remote) keyFile model;
    name = remote.description;
    output = remote.outputTokens;
    # Declared none, opencode offers levels of its own, which the server may refuse.
    reasoning =
      if remote.reasoningEfforts or [ ] == [ ] then
        null
      else
        {
          effort = remote.reasoningEfforts;
          supported = true;
        };
  }
) remoteModels
