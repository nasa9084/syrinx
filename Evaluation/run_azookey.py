"""Convert the readings of a set with azooKey's CliTool. Same output as syrinx-convert. python3 run_azookey.py CliTool set.tsv"""
import json, subprocess, sys, tempfile

items = [(line.rstrip("\n").split("\t") + [""])[:3] for line in open(sys.argv[2], encoding="utf-8") if not line.startswith("#")]
with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
    json.dump([{"query": r, "answer": [], "tag": [], "left_context": c} for r, _, c in items], f); f.flush()
    result = json.loads(subprocess.run([sys.argv[1], "evaluate", f.name] + sys.argv[3:], capture_output=True, text=True, check=True).stdout)
for item in result["items"]:
    print("\t".join(o["text"] for o in item["outputs"]))
print(f"{result['execution_time']:.1f} s", file=sys.stderr)
