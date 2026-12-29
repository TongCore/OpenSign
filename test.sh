#!/bin/bash
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
g++ -std=c++17 -IEngine -IEngine/common App/Bridge.cpp Engine/*.cpp Engine/common/*.cpp -shared -fPIC -lcrypto -lz -Wl,--no-undefined -o "$dir/core.so"
cd "$dir"
openssl req -new -x509 -nodes -newkey rsa:2048 -keyout ca.key -out ca -subj /CN=LocalTestCA >/dev/null 2>&1
openssl req -new -nodes -newkey rsa:2048 -keyout key -out csr -subj /CN=Test/OU=TEST >/dev/null 2>&1
openssl x509 -req -in csr -CA ca -CAkey ca.key -CAcreateserial -out cert
openssl pkcs12 -export -certfile ca -inkey key -in cert -out test.p12 -passout pass:test
openssl x509 -in cert -outform der -out cert.der
python3 - <<'PY'
import plistlib
plistlib.dump(dict(TeamIdentifier=['TEST'],DeveloperCertificates=[open('cert.der','rb').read()],Entitlements={'application-identifier':'TEST.example.*','keychain-access-groups':['TEST.*']}),open('in','wb'))
PY
openssl cms -sign -signer cert -inkey key -nodetach -binary -in in -outform der -out profile
python3 - <<'PY'
import ctypes
lib=ctypes.CDLL('./core.so')
assert lib.readProfile(b'profile',b'out')==1
assert open('in','rb').read()==open('out','rb').read()
assert lib.checkIdentity(b'test.p12',b'profile',b'test')==1
assert lib.checkIdentity(b'test.p12',b'profile',b'wrong')==0
assert lib.signPackage(b'missing',b'test.p12',b'profile',b'wrong')==1
assert lib.signPackage(b'missing',b'test.p12',b'profile',b'test')==2
import os, plistlib, shutil
if os.environ.get("SAMPLE"):
    os.mkdir("Demo.app")
    shutil.copy(os.environ["SAMPLE"],"Demo.app/Demo")
    plistlib.dump(dict(CFBundleIdentifier="example.app", CFBundleVersion="1", CFBundleExecutable="Demo",CFBundleName="Demo"),open("Demo.app/Info.plist","wb"))
    assert lib.signPackage(b'Demo.app',b'test.p12',b'profile',b'test')==0
    binary=open('Demo.app/Demo','rb').read()
    start=binary.index(b'<?xml')
    signed=plistlib.loads(binary[start:binary.index(b'</plist>',start)+8])
    print('Signed App ID:', signed.get('application-identifier'))
    assert signed['application-identifier']=='TEST.example.app'
    assert signed['keychain-access-groups']==['TEST.example.app']
    assert os.path.isfile("Demo.app/_CodeSignature/CodeResources")
    assert open("Demo.app/embedded.mobileprovision","rb").read()==open("profile","rb").read()
print('CMS and P12 checks passed')
PY
