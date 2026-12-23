{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  printerModels = {
    "Brother DCP-L2560DW" = {
      driver = pkgs.brlaser;
      ppd = "drv:///brlaser.drv/brl2560d.ppd";
      printPath = "/ipp/print";
      wsdPath = "/WebServices/ScannerService";
      wsdPort = 80;
    };
  };

  modelFor =
    printer:
    printerModels.${printer.model}
      or (throw "No print or scan driver is declared for ${printer.model}");

  airscanDevice =
    printer:
    let
      model = modelFor printer;
    in
    ''"${printer.name}" = http://${printer.address}:${toString model.wsdPort}${model.wsdPath}, WSD'';

  hostPeople = lib.intersectLists (lib.attrNames fleet.people) (
    fleet.hostAdmins.${config.networking.hostName} or [ ]
  );

  printers = lib.mapAttrsToList (name: printer: printer // { inherit name; }) (
    lib.filterAttrs (_: printer: lib.intersectLists hostPeople printer.users != [ ]) (
      fleet.printers or { }
    )
  );
in
{
  # Multicast discovery cannot cross a container's NAT, so SANE gets only the declared fixed-address WSD endpoints.
  environment.etc."sane.d/airscan.conf".text = ''
    [options]
    discovery = disable

    [devices]
    ${lib.concatMapStringsSep "\n" airscanDevice printers}
  '';

  hardware = {
    printers = {
      # With several queues, the default remains the user's choice rather than depending on list order.
      ensureDefaultPrinter =
        if builtins.length printers == 1 then (builtins.head printers).name else null;

      ensurePrinters = map (printer: {
        description = printer.model;
        deviceUri = "ipp://${printer.address}${(modelFor printer).printPath}";
        model = (modelFor printer).ppd;
        inherit (printer) name;
      }) printers;
    };

    sane = {
      enable = true;
      extraBackends = [ pkgs.sane-airscan ];
    };
  };

  services.printing.drivers = lib.unique (map (printer: (modelFor printer).driver) printers);
}
