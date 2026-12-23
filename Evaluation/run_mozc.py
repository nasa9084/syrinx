"""Convert readings (stdin, one per line) with the installed Mozc through mozc_emacs_helper. Same output as syrinx-convert."""
import re, subprocess, sys

p = subprocess.Popen(["mozc_emacs_helper"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
p.stdout.readline()
n = 0
def send(command):
    global n
    p.stdin.write(f"({n} {command})\n"); p.stdin.flush(); n += 1
    return p.stdout.readline()
for reading in sys.stdin:
    session = re.search(r"emacs-session-id \. (\d+)", send("CreateSession")).group(1)
    for c in reading.rstrip("\n"):
        c = c.replace("\\", "\\\\").replace('"', '\\"')
        send(f'SendKey {session} "{c}"')
    out = send(f"SendKey {session} space")
    preedit = re.search(r"\(preedit \. (.*?\))\)\)\)", out)
    values = re.findall(r'\(value \. "((?:[^"\\]|\\.)*)"\)', out.split("(candidates")[0].split("(candidate-window")[0])
    print("".join(values).replace("\\\\", "\\").replace('\\"', '"'))
    send(f"DeleteSession {session}")
