"""Runs the MLX model server for Tappy and exits when Tappy does.

Tappy holds the other end of stdin. When the app quits or crashes, the pipe
closes and this process ends, so a model is never left holding memory.
"""
import os
import sys
import threading


def watch():
    while sys.stdin.buffer.read(1):
        pass
    os._exit(0)


if __name__ == "__main__":
    threading.Thread(target=watch, daemon=True).start()
    from mlx_vlm.server.cli import main

    sys.argv[0] = "tappy-engine"
    main()
