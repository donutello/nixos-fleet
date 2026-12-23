{
  cudaPackages,
  lib,
  python3,
  writeShellApplication,
}:

writeShellApplication {
  name = "cmp-check";
  runtimeInputs = [ python3 ];
  text = ''
    export CUDA_CACHE_DISABLE=1
    export LD_LIBRARY_PATH=${
      lib.makeLibraryPath [
        cudaPackages.cuda_cudart
        cudaPackages.libcublas
      ]
    }:/run/opengl-driver/lib
    exec python3 -I ${./cmp-check.py}
  '';
}
