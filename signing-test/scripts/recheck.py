"""Second check of every saved request, sharing no code with the driver, the SDKs or our policies.

Reads ..\\logs\\wire-*.txt, computes each account-key signature again from the request as it arrived, and compares the
outcome with ..\\logs\\results.csv. As a control, it does the same with a wrong key, where nothing may match.
"""
import base64
import csv
import hashlib
import hmac
import pathlib
import re
import sys
from collections import Counter
from urllib.parse import unquote

logs = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent / "logs"
STANDARD = ["content-encoding", "content-language", "content-length", "content-md5", "content-type", "date",
            "if-modified-since", "if-match", "if-none-match", "if-unmodified-since", "range"]


def signature(verb, target, headers, length, account, key):
    path, _, query = target.partition("?")
    values = {**headers, "content-length": length}
    if "ocp-date" in headers:
        values["date"] = ""
    text = verb + "\n" + "".join(values.get(name, "") + "\n" for name in STANDARD)
    text += "".join(f"{name}:{headers[name]}\n" for name in sorted(headers) if name.startswith("ocp-"))
    text += f"/{account}{path}"
    pairs = dict((unquote(n).lower(), unquote(v)) for n, _, v in (p.partition("=") for p in query.split("&") if p))
    text += "".join(f"\n{name}:{pairs[name]}" for name in sorted(pairs))
    return base64.b64encode(hmac.new(base64.b64decode(key), text.encode(), hashlib.sha256).digest()).decode()


with open(logs / "results.csv", encoding="utf-8-sig", newline="") as f:
    expected = list(csv.DictReader(f))
position = 0
totals = Counter()
wrong_key = base64.b64encode(bytes(64)).decode()
files = {(r["Sdk"], r["Edition"], r["Variant"]): None for r in expected}
for sdk, edition, variant in files:
    text = (logs / f"wire-{sdk}-ps{edition}-{variant}.txt").read_text(encoding="utf-8-sig").replace("\r\n", "\n")
    account, key = re.search(r"account (\S+), fake key (\S+)\)", text).groups()
    for block in re.split(r"^##### .*\n", text, flags=re.M)[1:]:
        head = block.partition("\n\n")[0].strip().split("\n")
        verb, target, _ = head[0].split(" ")
        headers = {n.strip().lower(): v.strip() for n, _, v in (line.partition(":") for line in head[1:])}
        row = expected[position]
        position += 1
        assert row["Request"] == f"{verb} {target}", (row["Request"], verb, target)
        if row["Kind"] == "token":
            assert headers["authorization"].startswith("Bearer not-a-real-token-") and "ocp-date" not in headers
            totals["token requests with an untouched token"] += 1
            continue
        sent = headers["authorization"].removeprefix(f"SharedKey {account}:")
        length = headers.get("content-length", "")
        right = signature(verb, target, headers, length, account, key) == sent
        signed = [name for name, value in (("blank", ""), ("0", "0"), (length, length)) if value == "" or value == length or value == "0"
                  if signature(verb, target, headers, value, account, key) == sent]
        assert str(right) == row["Right"] and (row["Signed"] in signed or (not signed and row["Signed"] == "nothing matches")), (row, right, signed)
        totals["key requests, same result as the driver"] += 1
        totals["  of these: right" if right else "  of these: wrong"] += 1
        totals["  matches with a wrong key (control)"] += signature(verb, target, headers, length, account, wrong_key) == sent
assert position == len(expected)
print(f"{len(files)} files, {position} requests, all compared with results.csv")
for name, count in totals.items():
    print(f"{name}: {count}")
