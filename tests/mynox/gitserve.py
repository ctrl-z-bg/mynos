#!/usr/bin/env python3
# gitserve.py DIR PORT CERT KEY [PORT CERT KEY...]: a git repository of one
# commit (README: "mynox-https-42"), made in DIR without git (its objects
# written by hand), served by HTTPS on 127.0.0.1:PORT with each
# certificate, in git's "dumb" HTTP protocol (plain files: info/refs,
# HEAD, the loose objects), until killed. For the suite's sec_mynox
# (mynos-7wqy.17): MyNOX's git clones https://10.0.2.2:PORT/r.git, the
# certificates of tests/mynox (ca.pem's: server.pem for 10.0.2.2,
# wrong.pem for another name).
import hashlib, http.server, os, ssl, sys, threading, zlib

def put(repo, kind, body):
    data = kind.encode() + b' ' + str(len(body)).encode() + b'\0' + body
    sha = hashlib.sha1(data).hexdigest()
    d = os.path.join(repo, 'objects', sha[:2])
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, sha[2:]), 'wb') as f:
        f.write(zlib.compress(data))
    return sha

def make(repo):
    os.makedirs(os.path.join(repo, 'refs', 'heads'), exist_ok=True)
    os.makedirs(os.path.join(repo, 'objects', 'info'), exist_ok=True)
    os.makedirs(os.path.join(repo, 'info'), exist_ok=True)
    blob = put(repo, 'blob', b'mynox-https-42\n')
    tree = put(repo, 'tree', b'100644 README\0' + bytes.fromhex(blob))
    who = b'MyNOX test <test@mynox> 1766620800 +0000'
    commit = put(repo, 'commit', b'tree ' + tree.encode() + b'\nauthor ' + who +
                 b'\ncommitter ' + who + b'\n\nOne commit, served over HTTPS\n')
    open(os.path.join(repo, 'refs', 'heads', 'master'), 'w').write(commit + '\n')
    open(os.path.join(repo, 'HEAD'), 'w').write('ref: refs/heads/master\n')
    open(os.path.join(repo, 'info', 'refs'), 'w').write(commit + '\trefs/heads/master\n')
    open(os.path.join(repo, 'objects', 'info', 'packs'), 'w').write('\n')

class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

def serve(top, port, cert, key):
    handler = lambda *a, **k: Quiet(*a, directory=top, **k)
    httpd = http.server.ThreadingHTTPServer(('127.0.0.1', int(port)), handler)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
    # (a client that refuses the certificate breaks off: not news here)
    httpd.handle_error = lambda *a: None
    httpd.serve_forever()

top = sys.argv[1]
make(os.path.join(top, 'r.git'))
for i in range(2, len(sys.argv), 3):
    threading.Thread(target=serve, args=(top,) + tuple(sys.argv[i:i + 3]), daemon=True).start()
print('gitserve: ready', flush=True)
threading.Event().wait()
