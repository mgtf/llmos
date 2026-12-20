#!/usr/bin/env python3
"""Relay TCP connections on 127.0.0.1:<port> to a Unix socket, so that HTTP clients
that only take a URL can reach the llmos API. With a third argument, "GET /" is answered
with that HTML file (the chat page) instead of being relayed.
Usage: relay.py <port> <socket path> [page.html]"""
import socket, sys, threading

def pump(src, dst):
    try:
        while data := src.recv(65536):
            dst.sendall(data)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass

def serve_page(client):
    with open(page, "rb") as f:
        body = f.read()
    head = f"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {len(body)}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
    client.sendall(head.encode() + body)
    client.close()

def handle(client, path):
    try:
        if page and client.recv(16, socket.MSG_PEEK).startswith(b"GET / "):
            return serve_page(client)
    except OSError:
        client.close()
        return
    upstream = socket.socket(socket.AF_UNIX)
    try:
        upstream.connect(path)
    except OSError:
        client.close()
        return
    threading.Thread(target=pump, args=(client, upstream), daemon=True).start()
    pump(upstream, client)
    client.close()
    upstream.close()

port, path = int(sys.argv[1]), sys.argv[2]
page = sys.argv[3] if len(sys.argv) > 3 else None
server = socket.create_server(("127.0.0.1", port))
while True:
    conn, _ = server.accept()
    threading.Thread(target=handle, args=(conn, path), daemon=True).start()
