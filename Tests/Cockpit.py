"""Loopback-only OAuth integration test. Build a disposable copy with a stub issuer."""
import base64, hashlib, http.client, http.server, json, os, pathlib, select, shutil, socket, subprocess, tempfile, threading, time, urllib.parse
from pathlib import Path
root = Path(__file__).resolve().parents[1]
def b64(data):
    return base64.urlsafe_b64encode(data).decode().rstrip('=')
def token(exp):
    claims={'email':'test@example.invalid','sub':'user-test','exp':int(time.time())+exp,
        'https://api.openai.com/auth':{'chatgpt_account_id':'test-id','chatgpt_user_id':'test-user','chatgpt_plan_type':'plus'}}
    return 'e30.'+b64(json.dumps(claims).encode())+'.e30'
class Stub(http.server.BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):
        raw=self.rfile.read(int(self.headers['content-length'])).decode()
        if self.path.endswith('/usercode'):
            data={'user_code':'FICT-TEST','device_auth_id':'fake','interval':1}
        elif self.path.endswith('/deviceauth/token'):
            assert json.loads(raw)['user_code']=='FICT-TEST'
            data={'authorization_code':'device-test','code_verifier':'verifier','code_challenge':'challenge'}
        elif raw.startswith('{'):
            assert json.loads(raw)['refresh_token']=='sample-refresh'
            data={'access_token':token(3600),'refresh_token':'rotated'}
        else:
            params=urllib.parse.parse_qs(raw)
            if params['code']==['device-test']:
                assert params['redirect_uri']==['https://auth.openai.com/deviceauth/callback']
            else:
                assert params['code']==['sample']
                assert params['redirect_uri']==['http://localhost:1455/auth/callback']
                assert b64(hashlib.sha256(params['code_verifier'][0].encode()).digest())==challenge
            data={'id_token':token(7200),'access_token':token(20),'refresh_token':'sample-refresh'}
        self.send_response(200);self.end_headers();self.wfile.write(json.dumps(data).encode())
def start(mode):
    return subprocess.Popen([binary,mode],cwd=home,stdin=-1,stdout=-1,bufsize=0,env={**os.environ,'NO_PROXY':'localhost,127.0.0.1'})
def read(p,event):
    assert select.select([p.stdout],[],[],6)[0],event
    data=json.loads(p.stdout.readline())
    assert data.get('event')==event,(event,data.get('event'),data.get('code'))
    assert not any(k in data for k in ('tokens','access_token','refresh_token','id_token'))
    return data
def write(p,**msg):
    p.stdin.write(json.dumps(msg).encode()+b'\n')
def request(url):
    for _ in range(40):
        try:
            conn=http.client.HTTPConnection('127.0.0.1',1455,timeout=2)
            conn.request('GET',url)
            return conn.getresponse().status
        except ConnectionRefusedError:time.sleep(.03)
    raise RuntimeError('No callback listener')
def check_cli():
    # Read synthetic credentials using a clean CLI home, without making a model request.
    env={k:v for k,v in os.environ.items() if not k.startswith(('CODEX_','OPENAI_','CHATGPT_'))}
    env.update(CODEX_HOME=str(home),HTTPS_PROXY='http://127.0.0.1:1',HTTP_PROXY='http://127.0.0.1:1')
    cli=shutil.which("codex") or '/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'
    status=subprocess.run([cli,'login','status','-c','cli_auth_credentials_store="file"'],cwd=home,env=env,capture_output=True,timeout=10)
    assert status.returncode==0 and b'ChatGPT' in status.stderr+status.stdout
with tempfile.TemporaryDirectory() as tmp:
    home=Path(tmp)/'profile';home.mkdir()
    with http.server.ThreadingHTTPServer(('127.0.0.1',0),Stub) as httpd:
        threading.Thread(target=httpd.serve_forever,daemon=True).start()
        project=Path(tmp)/'auth'
        shutil.copytree(root/'CockpitAuth',project,ignore=shutil.ignore_patterns('target'))
        for fn in ['Cargo.toml','Cargo.lock']:
            path=project/fn
            path.write_text(path.read_text().replace('name = "cockpit-auth"','name = "alt-test-auth"'))
        source=project/'src/codex_oauth.rs'
        text=source.read_text()
        for endpoint in ['oauth/token','api/accounts/deviceauth/usercode','api/accounts/deviceauth/token']:
            url='https://auth.openai.com/'+endpoint
            assert text.count(url)==1
            text=text.replace(url,'http://127.0.0.1:%s/%s'%(httpd.server_port,endpoint))
        source.write_text(text)
        target=root/'CockpitAuth/target'
        subprocess.run(['cargo','build','--quiet','--locked','--release','--target-dir',target],cwd=project,check=True)
        binary=target/'release/alt-test-auth'
        with socket.socket() as sock:
            sock.bind(('127.0.0.1',1455))
            p=start('browser')
            assert read(p,'error')['code']=='port';p.wait()
        p=start('browser')
        first=read(p,'start')
        p.stdin.close();p.wait()
        p=start('restore')
        assert read(p,'start')['url']==first['url']
        write(p,cancel=True);assert read(p,'error')['code']=='cancel';p.wait()
        assert not (home/'oauth_pending/codex_oauth_pending.json').exists()
        for mode in ('browser','manual','device'):
            p=start('device' if mode=='device' else 'browser')
            item=read(p,'start')
            if mode!='device':
                params=urllib.parse.parse_qs(urllib.parse.urlparse(item['url']).query)
                assert params['code_challenge_method']==['S256']
                assert params['originator']==['Codex Desktop']
                challenge=params['code_challenge'][0]
                path='/auth/callback?code=sample&state='+params['state'][0]
                if mode=='manual':
                    write(p,callback='http://localhost:1455'+path+'invalid')
                    read(p,'invalid')
                    write(p,callback='http://localhost:1455'+path)
                else:
                    assert request(path+'invalid')==400
                    assert request(path)==200
            read(p,'exchange');assert read(p,'success')['account']=='test-id';p.wait()
            f=home/'auth.json'
            assert f.stat().st_mode & 0o777==0o600
            p=start('refresh');read(p,'success');p.wait()
            auth=json.loads(f.read_text())
            assert auth['tokens']['refresh_token']=='rotated' and auth['tokens']['id_token']
            if mode=='browser':check_cli()
            f.unlink()
        httpd.shutdown()
        print('OK · Cockpit browser PKCE, manual callback, device, state rejection, restore, cancel, busy port, refresh rotation, CLI handoff')
