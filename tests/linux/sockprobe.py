"""sockprobe.py <hook> <json>: run a hook with its input on a UNIX socket as fd 0.

Claude Code on Linux (WSL2 included) can hand a hook its input over a UNIX
socket rather than a pipe. A hook that opens /dev/stdin by path then fails
with ENXIO (#348); one that reads fd 0 works. The hook's stdout, stderr and
exit code are passed through unchanged.
"""

import socket
import subprocess
import sys

ours, theirs = socket.socketpair()
ours.sendall(sys.argv[2].encode())
ours.shutdown(socket.SHUT_WR)
result = subprocess.run([sys.argv[1]], stdin=theirs, capture_output=True, text=True)
sys.stdout.write(result.stdout)
sys.stderr.write(result.stderr)
sys.exit(result.returncode)
