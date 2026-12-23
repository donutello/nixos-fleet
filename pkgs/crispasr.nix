{
  autoAddDriverRunpath,
  cmake,
  cudaPackages,
  fetchFromGitHub,
  lib,
}:

cudaPackages.backendStdenv.mkDerivation {
  buildInputs = [
    cudaPackages.cuda_cudart
    cudaPackages.libcublas
  ];

  cmakeFlags = [
    # tuned: CMP 90HX, CUDA compute capability 8.6
    (lib.cmakeFeature "CMAKE_CUDA_ARCHITECTURES" "86")
    (lib.cmakeBool "CRISPASR_AMR" false)
    # The multi-backend binary and its OpenAI-compatible server are installed by the examples build.
    (lib.cmakeBool "CRISPASR_BUILD_EXAMPLES" true)
    # Configuring the tests would fetch Catch2, and their integration cases download models.
    (lib.cmakeBool "CRISPASR_BUILD_TESTS" false)
    (lib.cmakeBool "CRISPASR_CURL" false)
    (lib.cmakeBool "CRISPASR_OPUS" false)
    (lib.cmakeBool "CRISPASR_SDL2" false)
    (lib.cmakeBool "GGML_CCACHE" false)
    (lib.cmakeBool "GGML_CUDA" true)
    # Host-specific instruction selection would make the result depend on the builder.
    (lib.cmakeBool "GGML_NATIVE" false)
  ];

  meta = {
    description = "Speech recognition and speaker diarisation with an OpenAI-compatible server";
    homepage = "https://github.com/CrispStrobe/CrispASR";
    license = lib.licenses.mit;
    mainProgram = "crispasr";
  };

  nativeBuildInputs = [
    autoAddDriverRunpath
    cmake
    cudaPackages.cuda_nvcc
  ];

  pname = "crispasr";

  src = fetchFromGitHub {
    # The build requires the bundled ggml fork and c2pa-audio headers.
    fetchSubmodules = true;
    hash = "sha256-vuOuWQLsDSJkKPYHzWMAwAY0eVtOn9LJ/U2TPTDpD4E=";
    owner = "CrispStrobe";
    repo = "CrispASR";
    rev = "fdbbb53cabdc926a82f0f83cc5e6d60e96240890";
  };

  # pinned: https://github.com/CrispStrobe/CrispASR/releases
  version = "0.8.60";
}
