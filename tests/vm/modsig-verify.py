#!/usr/bin/python3
"""modsig-verify.py MODULE[.xz] KEY.der: checks a module's appended signature against a key with
openssl (PKCS#7 over the module without its signature), as the kernel does."""
import lzma, struct, subprocess, sys, tempfile, os
data = open(sys.argv[1], "rb").read()
if sys.argv[1].endswith(".xz"):
    data = lzma.decompress(data)
magic = b"~Module signature appended~\n"
assert data.endswith(magic), "not signed"
info = data[-len(magic) - 12:-len(magic)]
siglen = struct.unpack(">I", info[8:12])[0]
body_end = len(data) - len(magic) - 12 - siglen
body, sig = data[:body_end], data[body_end:body_end + siglen]
assert magic not in body[-200:], "a second, older signature is inside the signed part"
with tempfile.TemporaryDirectory() as d:
    open(f"{d}/b", "wb").write(body); open(f"{d}/s", "wb").write(sig)
    subprocess.run(["openssl", "x509", "-inform", "DER", "-in", sys.argv[2], "-out", f"{d}/k.pem"], check=True)
    r = subprocess.run(["openssl", "cms", "-verify", "-binary", "-inform", "DER", "-in", f"{d}/s", "-content", f"{d}/b",
                        "-certfile", f"{d}/k.pem", "-nointern", "-noverify", "-out", os.devnull], capture_output=True, text=True)
print(os.path.basename(sys.argv[1]), "signature", "OK" if r.returncode == 0 else "BAD " + r.stderr.strip())
sys.exit(r.returncode)
