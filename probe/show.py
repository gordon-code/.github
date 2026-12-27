"""Prints the recorded connections with the names seen for them. Runs as the job's user."""
import json, pwd, sys, collections

prefix = sys.argv[1]
table = json.load(open("/run/builds-probe/nft.json"))["nftables"]
seen = json.load(open("/run/builds-probe/names.json"))


def who(uid):
    try:
        return pwd.getpwuid(int(uid)).pw_name
    except (KeyError, ValueError):
        return str(uid)


def out(key, value):
    print(f"RESULT|{prefix}|{key}|{value}")


for item in table:
    if "set" not in item or "elem" not in item["set"]:
        continue
    name = item["set"]["name"]
    for elem in item["set"]["elem"]:
        elem = elem.get("elem", {}).get("val", elem) if "elem" in elem else elem
        parts = elem["concat"]
        address = parts[1] if name in ("by_user", "local4", "refused") else parts[0]
        if name in ("by_user", "local4", "refused"):
            parts = [who(parts[0])] + parts[1:]
        label = ",".join(seen["names"].get(address, [])) or "NO NAME"
        out(name, " ".join(map(str, parts)) + f" = {label}")
servers = collections.defaultdict(list)
for key in seen["queries"]:
    name, server = key.split("|")
    servers[server].append(name)
for server, names in servers.items():
    out("queries_to_" + server, " ".join(sorted(names)))
out("sniffer_errors", seen["errors"])
