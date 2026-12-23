# `gpu-temps`: a line per NVIDIA GPU, "<index> <core °C> <memory °C>", N/A where a sensor can't be read. Memory is NVML's
# reading where the card has one (the CMP 170HX's HBM); GA102's GDDR6X, which NVML leaves N/A, is read from BAR0's
# register 0xE2A8 as (raw & 0xfff) / 32 °C (github.com/olealgoritme/gddr6). That read takes root and iomem=relaxed, which
# gpu-drivers-and-unlock sets for that card; without either it stays N/A. nvidia-smi comes from the caller's PATH, the host's driver.
{
  busybox,
  writeShellApplication,
}:

writeShellApplication {
  name = "gpu-temps";
  text = ''
    # GA102 with GDDR6X, by PCI device ID: RTX 3090 Ti, 3090, 3080 Ti, 3080, 3080 LHR and CMP 90HX. No other card's
    # register is read.
    gddr6x=" 2203 2204 2208 2206 2216 220d "
    nvidia-smi --query-gpu=index,pci.bus_id,pci.device_id,temperature.gpu,temperature.memory --format=csv,noheader,nounits |
      while IFS=', ' read -r i bus id core mem; do
        if ! [[ $mem =~ ^[0-9]+$ ]]; then
          mem=N/A
          # nvidia-smi's 0x220D10DE and 00000000:05:00.0 against sysfs's 220d and 0000:05:00.0.
          id=''${id,,}
          bus=''${bus,,}
          if [[ $gddr6x == *" ''${id:2:4} "* ]] && read -r bar0 _ < "/sys/bus/pci/devices/''${bus:4}/resource" \
            && raw=$(${busybox}/bin/busybox devmem $((bar0 + 0xE2A8)) 32 2>/dev/null); then
            mem=$(((raw & 0xfff) / 32))
          fi
        fi
        echo "$i $core $mem"
      done
  '';
}
