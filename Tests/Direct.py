"""Drive the actual installed Codex client with a synthetic login and a local-only issuer."""
import base64, json, os, shutil, subprocess, tempfile, time, threading, http.server, urllib.parse, http.client, select
from pathlib import Path
root=Path(__file__).resolve().parents[1]
seen=[]
class Mock(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a):pass
    def respond(self,status,body=b'',kind='application/json'):
        self.send_response(status);self.send_header('Content-Type',kind)
        self.end_headers();self.wfile.write(body)
    def do_GET(self):
        if self.path.startswith('/codex/models'):return self.respond(200,b'{"models":[]}')
        self.respond(404)
    def do_POST(self):
        data=self.rfile.read(int(self.headers.get('Content-Length',0)))
        if self.path!='/codex/responses':return self.respond(404)
        key=self.headers['chatgpt-account-id']
        assert key in ('alpha','beta') and self.headers['authorization']=='Bearer '+claims[key]
        assert not self.headers.get('cookie')
        seen.append((key,data,self.headers.get('Content-Encoding')))
        if data==b'bad':return self.respond(429,b'{"error":{"code":"rate_limit_exceeded"}}')
        if data==b'denied':return self.respond(403,b'{"error":{"code":"denied"}}')
        if key=='alpha':return self.respond(429,b'{"error":{"type":"usage_limit_reached"}}')
        self.respond(200,b'data: {"type":"response.created","response":{"id":"resp_1"}}\n\ndata: {"type":"response.output_item.done","item":{"type":"message","id":"msg_1","role":"assistant","content":[{"type":"output_text","text":"TEST_OK"}]}}\n\ndata: {"type":"response.completed","response":{"id":"resp_1","usage":{"input_tokens":10,"output_tokens":5,"total_tokens":15}}}\n\n','text/event-stream')
def profile(name):
    fields={'email':'test@example.invalid','sub':'user-test','exp':int(time.time())+3600,'https://api.openai.com/auth':{'chatgpt_account_id':name,'chatgpt_user_id':'test-user','chatgpt_plan_type':'plus'}}
    token='e30.'+base64.urlsafe_b64encode(json.dumps(fields).encode()).decode().rstrip('=')+'.e30'
    claims[name]=token
    return json.dumps({'auth_mode':'chatgpt','tokens':dict(id_token=token,access_token=token,refresh_token='test',account_id=name),'last_refresh':time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())})
def check(path,data,auth=True):
    conn=http.client.HTTPConnection('127.0.0.1',base.port,timeout=5)
    headers={'Authorization':'Bearer localtest','Cookie':'discard=me'} if auth else {}
    conn.request('POST',path,data,headers)
    response=conn.getresponse();response.read();conn.close()
    return response.status
with tempfile.TemporaryDirectory() as tmp, http.server.ThreadingHTTPServer(('127.0.0.1',0),Mock) as stub:
    work=Path(tmp)
    claims={}
    threading.Thread(target=stub.serve_forever,daemon=True).start()
    upstream='http://127.0.0.1:'+str(stub.server_port)
    project=work/'helper'
    shutil.copytree(root/'CockpitAuth',project,ignore=shutil.ignore_patterns('target'))
    for fn in ['Cargo.toml','Cargo.lock']:
        path=project/fn
        path.write_text(path.read_text().replace('name = "cockpit-auth"','name = "direct-mock"'))
    src=project/'src/direct.rs'
    assert src.read_text().count('https://chatgpt.com/backend-api/codex')==1
    src.write_text(src.read_text().replace('https://chatgpt.com/backend-api/codex',upstream+'/codex'))
    target=root/'CockpitAuth/target'
    subprocess.run(['cargo','build','--quiet','--release','--locked','--target-dir',target],cwd=project,check=True)
    app=work/'Check.app/Contents'
    (app/'Helpers').mkdir(parents=True)
    (app/'MacOS').mkdir()
    shutil.copy(target/'release/direct-mock',app/'Helpers/cockpit-auth')
    (app/'Info.plist').write_text('<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Check</string><key>CFBundleIdentifier</key><string>test.altcodex.direct</string></dict></plist>')
    subprocess.run(['swiftc','-D','TEST',*[str(root/'Sources'/(name+'.swift')) for name in ['Server','Models','Direct','Controller','TurnWatch','FollowUp']],str(root/'Tests/Harness.swift'),'-o',app/'MacOS/Check'],check=True)
    for name in ['alpha','beta','client']:
        (work/(name+'.json' if name!='client' else 'auth.json')).write_text(profile(name))
    (work/'config.toml').write_text('# original\nopenai_base_url = "http://127.0.0.1:1/v1" # original route\nchatgpt_base_url = "'+upstream+'/chat"\ncli_auth_credentials_store = "file"\n[features]\nweb_search_request = false\n')
    env={k:v for k,v in os.environ.items() if not k.startswith(('CODEX_','OPENAI_','CHATGPT_'))}
    env.update(NO_PROXY='localhost,127.0.0.1',HTTPS_PROXY='http://127.0.0.1:1')
    p=subprocess.Popen([app/'MacOS/Check',work],env=env,stdout=-1,stdin=-1,text=True)
    try:
        assert select.select([p.stdout],[],[],8)[0]
        home=Path(p.stdout.readline().strip());assert home.is_absolute() and home.name=='test-codex'
        route=next(line for line in (home/'config.toml').read_text().splitlines() if line.startswith('openai_base_url'))
        base=urllib.parse.urlparse(route.split('"')[1])
        assert base.hostname=='127.0.0.1' and base.path.startswith('/altcodex-')
        assert check('/v1/responses',b'x')==404
        assert check(base.path+'/responses',b'x',False)==403
        assert check(base.path+'/responses',b'bad')==429 and len(seen)==1
        assert check(base.path+'/responses',b'denied')==403 and len(seen)==2
        seen.clear()
        cli=shutil.which('codex') or '/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'
        out=subprocess.run([cli,'exec','-m','gpt-5.4','--skip-git-repo-check','--ephemeral','--json','Return TEST_OK'],cwd=home,env=dict(env,CODEX_HOME=str(home)),capture_output=True,timeout=25)
        assert out.returncode==0 and b'TEST_OK' in out.stdout, (out.returncode,out.stdout[-500:])
        assert [x[0] for x in seen]==['alpha','beta'] and seen[0][1:]==seen[1][1:]
        text=p.communicate('verify\n',timeout=6)[0]
        assert 'RESTORED' in text and p.returncode==0
        print('OK · real Codex CLI → Swift → local mock 429 → second profile → streamed reply, original config restored')
    finally:
        if p.poll() is None:p.communicate('stop\n',timeout=6)
    stub.shutdown()
    # Test cleanup, concurrent edits and recovery using a disposable Codex home.
    config=work/'config.toml'
    helper=app/'Helpers/cockpit-auth'
    def launch():
        proc=subprocess.Popen([helper,'route',config],cwd=work,env=env,stdout=-1,stdin=-1,text=True)
        assert select.select([proc.stdout],[],[],5)[0]
        msg=json.loads(proc.stdout.readline())
        assert msg.get('event')=='listening',msg
        return proc
    original='model = "test"\n[features]\nexample = true\n'
    config.write_text(original)
    proc=launch()
    config.write_text(config.read_text().replace('example = true','example = false'))
    proc.communicate(timeout=6)
    assert 'openai_base_url' not in config.read_text() and 'example = false' in config.read_text()
    config.write_text(original)
    proc=launch()
    proc.kill();proc.wait()
    assert 'openai_base_url' in config.read_text()
    subprocess.run([helper,'repair',config],cwd=work,env=env,check=True,capture_output=True,timeout=6)
    assert config.read_text()==original
    proc=launch()
    changed='openai_base_url = "http://127.0.0.1:10000/v1"\n'+original
    config.write_text(changed)
    proc.communicate(timeout=6)
    assert config.read_text()==changed
    config.unlink()
    proc=launch()
    proc.communicate(timeout=6)
    assert not config.exists()
    print('OK · parent exit, independent edits, forced termination recovery, competing route, missing config')
