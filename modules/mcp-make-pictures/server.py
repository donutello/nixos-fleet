"""Project-local image generation and masked editing through the AI gateway."""

import base64
import binascii
import os
from pathlib import Path

import httpx
from mcp.server import MCPServer

MODEL = os.environ["IMAGE_MODEL"]
URL = os.environ["IMAGE_URL"]

mcp = MCPServer("make-pictures")
# A request can wait for the shared card, so use the gateway's full one-hour allowance.
API = httpx.Client(base_url=URL, timeout=3600)


def authorization() -> dict[str, str]:
    setting = os.environ.get("GATEWAY_TOKEN_FILE")
    if not setting:
        raise RuntimeError("GATEWAY_TOKEN_FILE must name the caller's token file")
    raw = Path(setting).read_bytes().rstrip(b"\r\n")
    if not raw or b"\r" in raw or b"\n" in raw:
        raise RuntimeError("The image token file must contain one non-empty line")
    try:
        token = raw.decode("ascii")
    except UnicodeDecodeError as error:
        raise RuntimeError("The image token must be ASCII") from error
    return {"Authorization": f"Bearer {token}"}


def project_output(path: str) -> Path:
    root = Path.cwd().resolve()
    candidate = Path(path).expanduser()
    if not candidate.is_absolute():
        candidate = root / candidate
    out = candidate.resolve()
    if not out.is_relative_to(root):
        raise ValueError(f"Output must stay inside the project: {root}")
    if os.path.lexists(out):
        raise FileExistsError(f"Refusing to overwrite {out}")
    out.parent.mkdir(parents=True, exist_ok=True)
    return out


def existing_file(path: str) -> Path:
    src = Path(path).expanduser().resolve()
    if not src.is_file():
        raise ValueError(f"No such file: {src}")
    return src


def response_image(response: httpx.Response) -> bytes:
    if not response.is_success:
        raise RuntimeError(
            f"Image request failed ({response.status_code}): {response.text}"
        )
    try:
        encoded = response.json()["data"][0]["b64_json"]
        return base64.b64decode(encoded, validate=True)
    except (binascii.Error, IndexError, KeyError, TypeError, ValueError) as error:
        raise RuntimeError("The image service returned no valid image") from error


def save_new(out: Path, response: httpx.Response) -> str:
    content = response_image(response)
    with out.open("xb") as stream:
        stream.write(content)
    return f"Saved to {out}"


@mcp.tool()
def generate(prompt: str, path: str, size: str) -> str:
    """Generate a picture from a description and save it as a new PNG.

    Describe the subject, style, composition, lighting and any text the picture
    should contain. Generation uses the backend's full configured step count and
    can wait for the shared GPU before starting.

    Args:
        prompt: What to draw.
        path: New output path inside the current project. An existing path is refused.
        size: Output dimensions as WIDTHxHEIGHT.
    """
    out = project_output(path)
    response = API.post(
        "/images/generations",
        headers=authorization(),
        json={
            "model": MODEL,
            "prompt": prompt,
            "size": size,
            "n": 1,
            "output_format": "png",
        },
    )
    return save_new(out, response)


@mcp.tool()
def edit(
    image: str,
    mask: str,
    prompt: str,
    path: str,
    size: str | None = None,
) -> str:
    """Edit the masked part of a picture and save the result as a new PNG.

    White mask pixels select the region to replace; black pixels select what to
    keep. The mask must have the image's dimensions. Neither input is modified.
    Editing uses the backend's full configured step count.

    Args:
        image: The source image, absolute or relative to the current directory.
        mask: A mask image whose white and black regions select replacement and retention.
        prompt: What the marked region should become.
        path: New output path inside the current project. An existing path is refused.
        size: Optional output dimensions as WIDTHxHEIGHT; by default the image's dimensions are used.
    """
    source = existing_file(image)
    mask_source = existing_file(mask)
    out = project_output(path)
    # The router uses the model field to select its image backend, although that backend ignores it.
    form = {
        "model": MODEL,
        "prompt": prompt,
        "n": "1",
        "output_format": "png",
    }
    if size is not None:
        form["size"] = size
    # The edits API reads a white mask as the region to replace; it needs no alpha conversion or inversion.
    response = API.post(
        "/images/edits",
        headers=authorization(),
        data=form,
        files={
            "image[]": (source.name, source.read_bytes()),
            "mask": (mask_source.name, mask_source.read_bytes()),
        },
    )
    return save_new(out, response)


if __name__ == "__main__":
    mcp.run()
