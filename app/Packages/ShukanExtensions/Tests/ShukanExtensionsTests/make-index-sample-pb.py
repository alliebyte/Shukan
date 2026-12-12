#!/usr/bin/env python3
# Writes Resources/index-sample.pb from Resources/index-sample.json: the same made-up index in the
# gzip-packed protobuf form repositories publish (field numbers in RepoIndex.decodeProtobuf).
#   python3 -I make-index-sample-pb.py
import gzip, json, os

here = os.path.dirname(os.path.abspath(__file__))

def varint(n):
    out = bytearray()
    while True:
        byte = n & 0x7f
        n >>= 7
        out.append(byte | (0x80 if n else 0))
        if not n:
            return bytes(out)

def field(number, value):
    if isinstance(value, int):
        return varint(number << 3) + varint(value)
    data = value.encode() if isinstance(value, str) else value
    return varint(number << 3 | 2) + varint(len(data)) + data

warnings = {"CONTENT_WARNING_SAFE": 1, "CONTENT_WARNING_MIXED": 2, "CONTENT_WARNING_NSFW": 3}

def extension(e):
    r = e["resources"]
    resources = b"".join(field(n, r[k]) for n, k in ((1, "apkUrl"), (2, "iconUrl"), (501, "jarUrl")) if k in r)
    out = field(1, e["name"]) + field(2, e["packageName"]) + field(3, resources)
    out += field(4, e["extensionLib"]) + field(5, int(e["versionCode"])) + field(6, e["versionName"])
    out += field(7, warnings.get(e["contentWarning"], 9))
    for s in e["sources"]:
        source = field(1, int(s["id"])) + field(2, s["name"]) + field(3, s["language"]) + field(4, s["homeUrl"])
        source += b"".join(field(5, m) for m in s.get("mirrorUrls", []))
        out += field(8, source)
    return out

index = json.load(open(os.path.join(here, "Resources/index-sample.json")))
body = field(1, index["name"]) + field(2, index["badgeLabel"]) + field(3, index["signingKey"])
body += field(4, field(1, index["contact"]["website"]) + field(2, index["contact"]["discord"]))
body += field(101, b"".join(field(1, extension(e)) for e in index["extensionList"]["extensions"]))
with open(os.path.join(here, "Resources/index-sample.pb"), "wb") as out:
    out.write(gzip.compress(body, mtime=0))
