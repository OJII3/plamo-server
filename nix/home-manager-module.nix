{ withSystem }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.plamo-translate;

  defaultPackage = withSystem pkgs.stdenv.hostPlatform.system (
    { config, ... }: config.packages.plamo-translate-server
  );

  execArgs = [
    "${cfg.package}/bin/plamo-translate-server"
    "--model"
    cfg.model
    "--host"
    cfg.host
    "--port"
    (toString cfg.port)
    "--threads"
    (toString cfg.threads)
    "--parallel"
    (toString cfg.parallel)
  ]
  ++ lib.optionals (cfg.ctxSize != null) [
    "--ctx-size"
    (toString cfg.ctxSize)
  ]
  ++ lib.optionals (cfg.alias != null) [
    "--alias"
    cfg.alias
  ]
  ++ lib.optionals (cfg.modelDir != null) [
    "--model-dir"
    cfg.modelDir
  ];
in
{
  options.services.plamo-translate = {
    enable = lib.mkEnableOption "PLaMo 3 Translate local OpenAI-compatible server";

    package = lib.mkOption {
      type = lib.types.package;
      default = defaultPackage;
      description = "The plamo-translate-server package to run.";
    };

    model = lib.mkOption {
      type = lib.types.str;
      default = (builtins.fromJSON (builtins.readFile ../models.json)).defaultModel;
      description = "Model id from models.json.";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Listen address for llama-server.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Listen port for llama-server.";
    };

    threads = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Number of CPU threads used during generation.";
    };

    ctxSize = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = "Context window override (null uses the model default in models.json).";
    };

    parallel = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "Number of concurrent request slots.";
    };

    alias = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Reported OpenAI model id (null uses the selected model id).";
    };

    modelDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Directory where GGUF models are cached.";
    };

    memoryHigh = lib.mkOption {
      type = lib.types.str;
      default = "1500M";
      description = "systemd MemoryHigh limit.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "2G";
      description = "systemd MemoryMax limit.";
    };

    nice = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Process scheduling priority (Nice).";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    systemd.user.services.plamo-translate = {
      Unit = {
        Description = "PLaMo 3 Translate local OpenAI-compatible server";
        Wants = [ "network-online.target" ];
        After = [ "network-online.target" ];
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      Service = {
        Type = "simple";
        ExecStart = lib.escapeShellArgs execArgs;
        Nice = cfg.nice;
        MemoryHigh = cfg.memoryHigh;
        MemoryMax = cfg.memoryMax;
        Restart = "on-failure";
        RestartSec = "5s";
        KillSignal = "SIGTERM";
        TimeoutStopSec = "30s";
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
