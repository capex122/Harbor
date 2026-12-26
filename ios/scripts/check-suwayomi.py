"""Sends every GraphQL query from Manga.swift to a server and fails if one does not fit its schema."""
import json, pathlib, re, sys, time, urllib.request

base = "http://127.0.0.1:4567"
text = (pathlib.Path(__file__).parent.parent / "Harbor/Core/Manga.swift").read_text(encoding="utf-8")
block = text[text.index("enum Query {") : text.index("private func gql")]
queries = {m[1]: m[2] or m[3] for m in re.finditer(r'static let (\w+) = (?:"""\n(.*?)\n\s*"""|"(.*?)"\n)', block, re.S)}
variables = {
    "browse": {"source": "0", "type": "POPULAR", "page": 1},
    "details": {"id": 1},
    "chapters": {"id": 1},
    "fetchChapters": {"id": 1},
    "pages": {"id": 1},
    "progress": {"id": 1, "page": 0, "read": False},
}
assert len(queries) == 8, sorted(queries)


def send(name):
    body = json.dumps({"query": queries[name], "variables": variables.get(name, {})}).encode()
    r = urllib.request.Request(base + "/api/graphql", body, {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=30))


for _ in range(90):
    try:
        send("sources")
        break
    except OSError:
        time.sleep(1)
else:
    sys.exit("server did not start")

bad = 0
for name in queries:
    errors = [e.get("message", "").split("\n")[0].strip() for e in send(name).get("errors") or []]
    # There is no manga with id 1, so data errors are expected; schema errors are not.
    wrong = [e for e in errors if re.search(r"validation|syntax|undefined|unknown|coerc|invalid", e, re.I)]
    print("FAIL" if wrong else "ok  ", name, errors[:1])
    bad += bool(wrong)
sys.exit(bad > 0)
