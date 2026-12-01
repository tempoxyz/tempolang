#!/usr/bin/env python3
# up.py URLS ETAGS PARTMIB: read stdin, PUT each PARTMIB chunk to the next presigned URL (4 in flight),
# write "partno etag" lines to ETAGS, print bytes, sha256 of the whole stream and seconds.
import sys, hashlib, time, urllib.request, concurrent.futures as cf
urls=open(sys.argv[1]).read().split('\n')[1:]; ef=open(sys.argv[2],'w'); ps=int(sys.argv[3])<<20
h=hashlib.sha256(); t0=time.time(); n=0; tot=0
def put(i, buf):
    for a in range(5):
        try:
            r=urllib.request.urlopen(urllib.request.Request(urls[i-1], data=buf, method='PUT'), timeout=600)
            return i, r.headers['ETag']
        except Exception as e:
            err=e; time.sleep(2+a*3)
    raise err
with cf.ThreadPoolExecutor(4) as ex:
    fs=[]
    while True:
        buf=sys.stdin.buffer.read(ps)
        if not buf: break
        n+=1; tot+=len(buf); h.update(buf)
        fs.append(ex.submit(put, n, buf))
        while len([f for f in fs if not f.done()])>=6: time.sleep(0.05)
    for f in fs:
        i,e=f.result(); ef.write('%d %s\n'%(i,e))
ef.close(); print(tot, h.hexdigest(), round(time.time()-t0,1), n)
