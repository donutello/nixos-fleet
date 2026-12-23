"""Ten seconds of true FP32 SGEMM per CMP card, with capability and result checks."""

import csv
import ctypes as c
import math
import os
import statistics
import struct
import subprocess
import time


def call(library, name, *args):
    status = getattr(library, name)(*args)
    if status:
        raise RuntimeError(f"{name}: error {status}")


def measure(bus):
    cuda, blas, nvml = map(c.CDLL, ("libcudart.so", "libcublas.so", "libnvidia-ml.so.1"))
    device, link = c.c_int(), c.c_uint()
    handle, gpu = c.c_void_p(), c.c_void_p()
    start, end = c.c_void_p(), c.c_void_p()
    buffers, rates, generation = [], [], 0
    n, size = 4096, c.c_size_t(4096 * 4096 * 4)
    call(cuda, "cudaDeviceGetByPCIBusId", c.byref(device), bus[-12:].encode())
    call(cuda, "cudaSetDevice", device)
    call(nvml, "nvmlInit_v2")
    try:
        call(nvml, "nvmlDeviceGetHandleByPciBusId_v2", bus.encode(), c.byref(gpu))
        call(blas, "cublasCreate_v2", c.byref(handle))
        call(blas, "cublasSetMathMode", handle, 2)  # CUBLAS_PEDANTIC_MATH disables TF32.
        for _ in range(3):
            pointer = c.c_void_p()
            call(cuda, "cudaMalloc", c.byref(pointer), size)
            buffers.append(pointer)
            call(cuda, "cudaMemset", pointer, 0x3F, size)
        call(cuda, "cudaEventCreate", c.byref(start))
        call(cuda, "cudaEventCreate", c.byref(end))
        alpha, beta, ms = c.c_float(1), c.c_float(0), c.c_float()
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            call(cuda, "cudaEventRecord", start, None)
            call(blas, "cublasSgemm_v2", handle, 0, 0, n, n, n, c.byref(alpha), buffers[0], n,
                 buffers[1], n, c.byref(beta), buffers[2], n)
            call(cuda, "cudaEventRecord", end, None)
            call(nvml, "nvmlDeviceGetCurrPcieLinkGeneration", gpu, c.byref(link))
            generation = max(generation, link.value)
            call(cuda, "cudaEventSynchronize", end)
            call(cuda, "cudaEventElapsedTime", c.byref(ms), start, end)
            rates.append(2 * n**3 / (ms.value * 1e6))
        samples = (c.c_float * 8)()
        call(cuda, "cudaMemcpy", samples, buffers[2], c.c_size_t(16), 2)
        call(cuda, "cudaMemcpy", c.byref(samples, 16), c.c_void_p(buffers[2].value + size.value - 16), c.c_size_t(16), 2)
        expected = n * struct.unpack("f", b"\x3f" * 4)[0] ** 2
        if not all(math.isfinite(x) and math.isclose(x, expected, rel_tol=0.002) for x in samples):
            raise RuntimeError("SGEMM returned incorrect results")
        return statistics.median(rates), generation
    finally:
        for pointer in buffers:
            call(cuda, "cudaFree", pointer)
        for event in (start, end):
            if event.value:
                call(cuda, "cudaEventDestroy", event)
        if handle.value:
            call(blas, "cublasDestroy_v2", handle)
        call(nvml, "nvmlShutdown")


def main():
    rows = subprocess.check_output([
        "nvidia-smi", "--query-gpu=pci.bus_id,name,memory.total,driver_version", "--format=csv,noheader,nounits",
    ], text=True)
    cards = [row for row in csv.reader(rows.splitlines(), skipinitialspace=True) if "CMP" in row[1]]
    failed = len(cards) != int(os.environ["CMP_EXPECTED_GPUS"])
    if failed:
        print(f"FAIL: found {len(cards)} CMP cards, expected {os.environ['CMP_EXPECTED_GPUS']}", flush=True)
    for bus, name, memory, driver in cards:
        try:
            if "CMP " + os.environ["CMP_MODEL"] not in name:
                raise RuntimeError(f"unexpected model {name}, expected CMP {os.environ['CMP_MODEL']}")
            if driver != os.environ["CMP_DRIVER"]:
                raise RuntimeError(f"driver {driver}, expected {os.environ['CMP_DRIVER']}; check booted generation")
            if "170HX" in name and float(memory) < 64512:
                raise RuntimeError(f"memory {memory} MiB, expected 64 GiB (allowing 1 GiB reserved)")
            rate, generation = measure(bus)
            detail = f"{memory} MiB, Gen{generation}, {rate:.0f} GFLOPS (need Gen2 and 2000 GFLOPS)"
            if generation < 2 or rate < 2000:
                raise RuntimeError(detail)
            print(f"PASS: {name} {bus}: {detail}", flush=True)
        except Exception as error:
            print(f"FAIL: {name} {bus}: {error}", flush=True)
            failed = True
    return failed


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL: {error}", flush=True)
        raise SystemExit(1)
