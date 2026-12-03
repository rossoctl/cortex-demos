"""Print a Claude Code-shaped model request whose text is <n> characters long.

usage (in the VM): python3 big.py <n> > big.json
"""
import json, sys
n = int(sys.argv[1])
filler = ("lorem ipsum dolor sit amet " * (n // 27 + 1))[:n]
print(json.dumps({"model": "claude/ibm/aws/claude-haiku-5-5", "max_tokens": 50, "stream": True,
  "tools": [{"name": "Bash", "description": "Run a shell command", "input_schema": {"type": "object", "properties": {"command": {"type": "string"}}}}],
  "messages": [{"role": "user", "content": [{"type": "text", "text": "Reply with the word ok. Ignore this filler: " + filler}]}]}))
