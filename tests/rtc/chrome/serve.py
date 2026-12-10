# serve.py PORT LOG: call.html and a mailbox for the two browsers' descriptions (POST /box/offer, /box/answer; GET answers 204 until posted); POST /log/WHO appends to LOG
import http.server,sys,os,threading,time
D=os.path.dirname(os.path.abspath(__file__)); port=int(sys.argv[1]); LOG=open(sys.argv[2],"a",buffering=1)
box={}; lk=threading.Lock()
class H(http.server.BaseHTTPRequestHandler):
    def log_message(s,*a): pass
    def send(s,code,b=b"",ct="text/plain"):
        s.send_response(code); s.send_header("Content-Type",ct); s.send_header("Content-Length",str(len(b))); s.send_header("Cache-Control","no-store"); s.end_headers(); s.wfile.write(b)
    def do_GET(s):
        p=s.path.split("?")[0]
        if p.startswith("/box/"):
            with lk: b=box.get(p[5:])
            return s.send(200,b) if b is not None else s.send(204)
        if p=="/call": return s.send(200,open(D+"/call.html","rb").read(),"text/html; charset=utf-8")
        s.send(404)
    def do_POST(s):
        p=s.path.split("?")[0]; b=s.rfile.read(int(s.headers.get("Content-Length","0")))
        if p.startswith("/box/"):
            with lk: box[p[5:]]=b
        elif p.startswith("/log/"):
            LOG.write("%.1f %s: %s\n"%(time.time()%1000,p[5:],b.decode("utf-8","replace")))
        s.send(200)
http.server.ThreadingHTTPServer(("127.0.0.1",port),H).serve_forever()
