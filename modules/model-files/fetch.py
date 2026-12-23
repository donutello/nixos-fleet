#!/usr/bin/env python3

import argparse
import fcntl
import fnmatch
import hashlib
import json
import os
import re
import shlex
import shutil
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

COMMIT_PATTERN = re.compile(r"[0-9a-f]{40}")
SHA256_PATTERN = re.compile(r"[0-9a-f]{64}")
REPO_TYPES = {"dataset", "kernel", "model", "space"}


class FetchError(Exception):
    pass


@dataclass(frozen=True)
class ExpectedFile:
    path: str
    size: int
    blob_id: str
    sha256: str | None
    git_tracked: bool


def parse_arguments():
    parser = argparse.ArgumentParser(
        description="Fetch immutable model artifacts and publish them atomically."
    )
    parser.add_argument("--registry", required=True, type=Path)
    parser.add_argument(
        "--token-file",
        default=os.environ.get("MODEL_FILES_TOKEN_FILE"),
        type=Path,
    )
    parser.add_argument(
        "names",
        nargs="*",
        help="Artifacts to fetch; all registered artifacts when omitted.",
    )
    return parser.parse_args()


def validate_relative_path(value):
    path = PurePosixPath(value)
    if (
        not value
        or value.startswith("/")
        or path.as_posix() != value
        or any(part in {"", ".", ".."} for part in path.parts)
    ):
        raise FetchError(f"invalid repository-relative path: {value!r}")


def validate_artifact(name, artifact):
    if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", name):
        raise FetchError(f"invalid artifact name: {name!r}")
    if not COMMIT_PATTERN.fullmatch(artifact["revision"]):
        raise FetchError(f"{name}: revision is not a full lowercase commit ID")
    if artifact["repoType"] not in REPO_TYPES:
        raise FetchError(f"{name}: unsupported repository type")
    files = artifact.get("files", [])
    patterns = artifact.get("allowPatterns", [])
    if files and patterns:
        raise FetchError(f"{name}: files and snapshot patterns are mutually exclusive")
    for path in files:
        validate_relative_path(path)
    for pattern in patterns:
        if not isinstance(pattern, str) or not pattern:
            raise FetchError(f"{name}: empty snapshot pattern")


def source_identity(artifact):
    return {
        "allowPatterns": sorted(artifact.get("allowPatterns", [])),
        "files": sorted(artifact.get("files", [])),
        "repo": artifact["repo"],
        "repoType": artifact["repoType"],
        "revision": artifact["revision"],
    }


def read_token(path):
    if path is None:
        raise FetchError("a gated artifact requires the configured token file")
    try:
        lines = [
            line.strip()
            for line in path.read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.lstrip().startswith("#")
        ]
    except OSError as error:
        raise FetchError(f"cannot read the fetch token file: {error}") from error

    if len(lines) == 1 and "=" not in lines[0]:
        token = lines[0]
    else:
        token = None
        for line in lines:
            if line.startswith("export "):
                line = line.removeprefix("export ").lstrip()
            key, separator, value = line.partition("=")
            if key != "HF_TOKEN" or not separator or token is not None:
                raise FetchError(
                    "the token file must contain a bare token or one HF_TOKEN assignment"
                )
            try:
                fields = shlex.split(value, comments=True)
            except ValueError as error:
                raise FetchError(f"cannot parse HF_TOKEN: {error}") from error
            if len(fields) != 1:
                raise FetchError("HF_TOKEN must contain exactly one value")
            token = fields[0]

    if not token:
        raise FetchError("the fetch token is empty")
    return token


def repo_type(artifact):
    value = artifact["repoType"]
    return None if value == "model" else value


def expected_file(entry):
    lfs = getattr(entry, "lfs", None)
    if isinstance(lfs, dict):
        sha256 = lfs.get("sha256")
    else:
        sha256 = getattr(lfs, "sha256", None)
    if sha256 is not None and not SHA256_PATTERN.fullmatch(sha256):
        raise FetchError(f"{entry.path}: invalid upstream SHA-256")

    size = getattr(entry, "size", None)
    if not isinstance(size, int) or size < 0:
        raise FetchError(f"{entry.path}: upstream did not provide a valid size")
    return ExpectedFile(
        path=entry.path,
        size=size,
        blob_id=entry.blob_id,
        sha256=sha256,
        git_tracked=lfs is None,
    )


def expected_files(api, artifact):
    entries = api.list_repo_tree(
        artifact["repo"],
        repo_type=repo_type(artifact),
        revision=artifact["revision"],
        recursive=True,
    )
    available = {
        entry.path: expected_file(entry)
        for entry in entries
        if hasattr(entry, "blob_id")
    }

    selected = artifact.get("files", [])
    if selected:
        missing = sorted(set(selected) - set(available))
        if missing:
            raise FetchError(
                f"{artifact['repo']}: requested files are absent: {', '.join(missing)}"
            )
        return [available[path] for path in sorted(selected)]

    patterns = artifact.get("allowPatterns", [])
    expected = [
        entry
        for path, entry in available.items()
        if not patterns
        or any(fnmatch.fnmatchcase(path, pattern) for pattern in patterns)
    ]
    if not expected:
        raise FetchError(f"{artifact['repo']}: the snapshot selection is empty")
    return sorted(expected, key=lambda entry: entry.path)


def download_files(api, artifact, payload, token):
    from huggingface_hub import hf_hub_download, snapshot_download

    expected = expected_files(api, artifact)
    auth_token = token if artifact["gated"] else False
    common = {
        "repo_id": artifact["repo"],
        "repo_type": repo_type(artifact),
        "revision": artifact["revision"],
        "local_dir": str(payload),
        "token": auth_token,
        "local_files_only": False,
        "endpoint": api.endpoint,
    }

    if artifact.get("files", []):
        for entry in expected:
            hf_hub_download(filename=entry.path, **common)
    else:
        snapshot_download(
            allow_patterns=artifact.get("allowPatterns", []) or None,
            **common,
        )
    return expected


def verify_file(payload, expected):
    path = payload.joinpath(*PurePosixPath(expected.path).parts)
    if path.is_symlink() or not path.is_file():
        raise FetchError(f"{expected.path}: download is not an ordinary file")

    sha256 = hashlib.sha256()
    git_blob = None
    if expected.sha256 is None:
        if not expected.git_tracked or not COMMIT_PATTERN.fullmatch(expected.blob_id):
            raise FetchError(f"{expected.path}: no upstream content identity")
        git_blob = hashlib.sha1(usedforsecurity=False)
        git_blob.update(f"blob {expected.size}\0".encode())

    actual_size = 0
    with path.open("rb") as stream:
        while chunk := stream.read(8 * 1024 * 1024):
            actual_size += len(chunk)
            sha256.update(chunk)
            if git_blob is not None:
                git_blob.update(chunk)
        os.fsync(stream.fileno())

    if actual_size != expected.size:
        raise FetchError(
            f"{expected.path}: expected {expected.size} bytes, got {actual_size}"
        )
    if expected.sha256 is not None:
        if sha256.hexdigest() != expected.sha256:
            raise FetchError(f"{expected.path}: SHA-256 does not match upstream")
    elif git_blob.hexdigest() != expected.blob_id:
        raise FetchError(f"{expected.path}: Git blob ID does not match upstream")


def write_manifest(payload, identity):
    destination = payload / ".cache" / "model-files" / "source.json"
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(".tmp")
    with temporary.open("w", encoding="utf-8") as stream:
        json.dump({"source": identity}, stream, indent=2, sort_keys=True)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, destination)


def check_manifest(final, identity):
    manifest = final / ".cache" / "model-files" / "source.json"
    try:
        recorded = json.loads(manifest.read_text(encoding="utf-8"))["source"]
    except (KeyError, OSError, json.JSONDecodeError) as error:
        raise FetchError(f"cannot establish the source of {final}: {error}") from error
    if recorded != identity:
        raise FetchError(f"the published directory {final} has a different source")


def make_read_only(payload):
    for directory, directories, files in os.walk(payload, topdown=False):
        for name in directories:
            path = Path(directory) / name
            if path.is_symlink():
                raise FetchError(f"unexpected symlink in downloaded artifact: {path}")
            path.chmod(0o555)
        for name in files:
            path = Path(directory) / name
            if path.is_symlink() or not path.is_file():
                raise FetchError(f"unexpected non-file in downloaded artifact: {path}")
            path.chmod(0o444)
        Path(directory).chmod(0o555)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def publish(artifact_root, final):
    current = artifact_root / "current"
    temporary = artifact_root / f".current-{os.getpid()}"
    try:
        temporary.unlink()
    except FileNotFoundError:
        pass
    temporary.symlink_to(Path("revisions") / final.name)
    os.replace(temporary, current)
    sync_directory(artifact_root)


def prefetch_artifact(name, artifact, root, work, endpoint, token):
    from huggingface_hub import HfApi

    identity = source_identity(artifact)
    identity_json = json.dumps(identity, sort_keys=True, separators=(",", ":"))
    identity_hash = hashlib.sha256(identity_json.encode()).hexdigest()[:16]
    directory_name = f"{artifact['revision']}-{identity_hash}"

    artifact_root = root / name
    revisions = artifact_root / "revisions"
    final = revisions / directory_name
    payload = work / name / "payload"

    artifact_root.mkdir(parents=True, exist_ok=True)
    revisions.mkdir(parents=True, exist_ok=True)
    if final.exists():
        if final.is_symlink() or not final.is_dir():
            raise FetchError(f"published artifact is not a directory: {final}")
        check_manifest(final, identity)
    else:
        payload.mkdir(parents=True)
        api = HfApi(
            endpoint=endpoint,
            token=token if artifact["gated"] else False,
        )
        expected = download_files(api, artifact, payload, token)
        for entry in expected:
            verify_file(payload, entry)
        write_manifest(payload, identity)
        make_read_only(payload)
        # Moving a folder rewrites its `..`, which needs write permission on the folder itself.
        payload.chmod(0o755)
        os.replace(payload, final)
        final.chmod(0o555)
        sync_directory(revisions)

    publish(artifact_root, final)


def configure_hub_environment(work, endpoint):
    # Both Hub and Xet state belong to this staging run, never a user's home or a later revision.
    os.environ["HF_HOME"] = str(work / "home")
    os.environ["HF_HUB_CACHE"] = str(work / "home" / "hub")
    os.environ["HF_XET_CACHE"] = str(work / "home" / "xet")
    os.environ["HF_ENDPOINT"] = endpoint
    os.environ["HF_HUB_DISABLE_IMPLICIT_TOKEN"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["HF_HUB_OFFLINE"] = "0"
    os.environ["TRANSFORMERS_OFFLINE"] = "0"
    os.environ.pop("HF_TOKEN", None)
    os.environ.pop("HUGGING_FACE_HUB_TOKEN", None)


def main():
    args = parse_arguments()
    work = None
    try:
        registry = json.loads(args.registry.read_text(encoding="utf-8"))
        root = Path(registry["directory"])
        endpoint = registry["endpoint"]
        artifacts = registry["artifacts"]
        names = sorted(set(args.names or artifacts))
        unknown = sorted(set(names) - set(artifacts))
        if unknown:
            raise FetchError(f"unknown artifacts: {', '.join(unknown)}")
        for name in names:
            validate_artifact(name, artifacts[name])
        if not names:
            return 0

        token = None
        if any(artifacts[name]["gated"] for name in names):
            token = read_token(args.token_file)

        root.mkdir(parents=True, exist_ok=True)
        locks = root / ".locks"
        locks.mkdir(mode=0o700, exist_ok=True)
        work_root = root / ".work"
        work_root.mkdir(mode=0o700, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="run-", dir=work_root))
        configure_hub_environment(work, endpoint)

        for name in names:
            lock_path = locks / f"{name}.lock"
            with lock_path.open("a+") as lock:
                lock_path.chmod(0o600)
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
                prefetch_artifact(
                    name,
                    artifacts[name],
                    root,
                    work,
                    endpoint,
                    token,
                )
        return 0
    except Exception as error:
        print(f"prefetch-model-files: {error}", file=sys.stderr)
        return 1
    finally:
        if work is not None:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
