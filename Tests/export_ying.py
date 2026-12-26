"""Export the exact GiantAILab/YingMusic-SVC separator used in listening tests.

python Tests/export_ying.py /path/to/bs_roformer.ckpt [--fp32]
Requires NumPy. No PyTorch or arbitrary checkpoint code is loaded.
"""
import argparse
import collections
import hashlib
import io
import json
import pickle
import struct
import tempfile
from pathlib import Path
from zipfile import ZipFile

import numpy as np

DIGEST = "364964794b0c82c843c53099d80b6ecfee852cf2bf42f098515276c779623bb6"
BANDS = [2]*24 + [4]*12 + [12]*8 + [24]*8 + [48]*8 + [128, 129]


def tensor(storage, offset, shape, strides, *_):
    return storage[2], offset, shape, strides


class TensorIndex(pickle.Unpickler):
    def find_class(self, module, name):
        return {("collections", "OrderedDict"): collections.OrderedDict,
                ("torch._utils", "_rebuild_tensor_v2"): tensor,
                ("torch", "FloatStorage"): "float32"}[module, name]

    def persistent_load(self, pid):
        return pid


def write_shard(out, name, tensors):
    header, offset = {}, 0
    for k, a in tensors.items():
        end = offset + a.nbytes
        header[k] = dict(dtype="F16" if a.itemsize == 2 else "F32",
                         shape=list(a.shape), data_offsets=[offset, end])
        offset = end
    data = json.dumps(header, separators=(",", ":")).encode()
    data += b" " * (-len(data) % 8)
    path = out / ("ying_v1_" + name + ".safetensors")
    with path.open("wb") as f:
        f.write(struct.pack("<Q", len(data)))
        f.write(data)
        for a in tensors.values():
            f.write(a.tobytes())
    with path.open("rb") as f:
        length, = struct.unpack("<Q", f.read(8))
        actual = json.loads(f.read(length))
        for k, entry in actual.items():
            start, end = entry["data_offsets"]
            f.seek(8 + length + start)
            if f.read(end-start) != tensors[k].tobytes():
                raise ValueError(f"Bad tensor in {path}: {k}")


def convert(z, out, fp32):
    prefix = next(p[:-8] for p in z.namelist() if p.endswith("/data.pkl"))
    index = TensorIndex(io.BytesIO(z.read(prefix+"data.pkl"))).load()
    used = set()

    def get(key, shape, keep_float=False):
        storage, offset, dims, strides = index[key]
        a = np.frombuffer(z.read(prefix+"data/"+storage), dtype="<f4",
                          offset=offset*4, count=int(np.prod(dims))).reshape(dims)
        if dims != shape or a.strides != tuple(4*k for k in strides):
            raise ValueError(key)
        used.add(key)
        # MLX multiplies row vectors on the right. Only the rotary table stays FP32.
        result = np.ascontiguousarray(a.T, dtype="<f4" if fp32 or keep_float else "<f2")
        if not np.isfinite(result).all():
            raise ValueError(key)
        return result

    rotary = get("layers.0.0.layers.0.0.rotary_embed.freqs", (32,), True)
    inputs = {"rotary": rotary, "final": get("final_norm.gamma", (512,))}
    for i, width in enumerate(BANDS):
        p = f"band_split.to_features.{i}."
        inputs[f"bs{i}_g"] = get(p+"0.gamma", (4*width,))
        inputs[f"bs{i}_w"] = get(p+"1.weight", (512, 4*width))
        inputs[f"bs{i}_b"] = get(p+"1.bias", (512,))
    write_shard(out, "input", inputs)
    for layer in range(12):
        weights = {}
        for axis in range(2):
            p = f"layers.{layer}.{axis}.layers.0."
            if not np.array_equal(get(p+"0.rotary_embed.freqs", (32,), True), rotary):
                raise ValueError("Unexpected rotary table")
            for suffix, key, shape in [
                ("ng","0.norm.gamma",(512,)), ("qkv","0.to_qkv.weight",(1536,512)),
                ("gw","0.to_gates.weight",(8,512)), ("gb","0.to_gates.bias",(8,)),
                ("out","0.to_out.0.weight",(512,512)), ("fg","1.net.0.gamma",(512,)),
                ("f1","1.net.1.weight",(2048,512)), ("f1b","1.net.1.bias",(2048,)),
                ("f2","1.net.4.weight",(512,2048)), ("f2b","1.net.4.bias",(512,))]:
                weights[f"L{layer}_{axis}_{suffix}"] = get(p+key, shape)
        write_shard(out, f"layer{layer}", weights)
    # Independent complex masks. Omit instrumental (head 2).
    for head in (0, 1):
        for start in range(0, len(BANDS), 8):
            weights = {}
            for b in range(start, min(start+8, len(BANDS))):
                p = f"mask_estimators.{head}.to_freqs.{b}.0."
                width = BANDS[b]*8
                weights[f"me{b}_w0"] = get(p+"0.weight", (2048,512))
                weights[f"me{b}_b0"] = get(p+"0.bias", (2048,))
                weights[f"me{b}_w1"] = get(p+"2.weight", (width,2048))
                weights[f"me{b}_b1"] = get(p+"2.bias", (width,))
            write_shard(out, f"head{head}_{start}", weights)
    if used != {k for k in index if not k.startswith("mask_estimators.2.")}:
        raise ValueError("Unexpected checkpoint layout")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("--fp32", action="store_true")
    parser.add_argument("--out", type=Path, default=Path(__file__).resolve().parents[1]/"MusicApp"/"Resources")
    args = parser.parse_args()
    digest = hashlib.sha256()
    with args.checkpoint.open("rb") as f:
        for buf in iter(lambda: f.read(1024*1024), b""):
            digest.update(buf)
    if digest.hexdigest() != DIGEST:
        raise ValueError("Expected GiantAILab/YingMusic-SVC bs_roformer.ckpt")
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out.parent) as tmp:
        with ZipFile(args.checkpoint) as z:
            convert(z, Path(tmp), args.fp32)
        files = list(Path(tmp).glob("*.safetensors"))
        if len(files) != 29:
            raise ValueError("Missing shards")
        for f in files:
            f.replace(args.out/f.name)
        print("Verified and exported", len(files), "shards to", args.out)
