from session import Session,ROOT,SNAPSHOT
import json,subprocess,time

def capture(s):
    raw=s.repl('(function() local c=hl.plugin.goose_mouse.capture(); return tostring(c.constrained).."|"..tostring(c.locked).."|"..c.window end)()')
    constrained,locked,window=raw.split('|')
    return {'constrained':constrained=='true','locked':locked=='true','window':window}

def native_state(s):
    raw=s.repl('(function() local c=hl.plugin.goose_mouse.state(); return tostring(c.released).."|"..tostring(c.blocked).."|"..c.source.."|"..c.controller.."|"..tostring(c.controller_focused) end)()')
    released,blocked,source,controller,focused=raw.split('|')
    return {'released':released=='true','blocked':blocked=='true','source':source,'controller':controller,'controller_focused':focused=='true'}

def qipc(s,process,function='state',target='fixture'):
    result=subprocess.run(['quickshell','ipc','--pid',str(process.pid),'call',target,function],env=s.env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=2)
    if result.returncode: raise RuntimeError(result.stdout)
    return json.loads(result.stdout) if function=='state' else result.stdout

def layer(s,namespace='desktop-mouse-release',focus='exclusive',path=ROOT/'layer-fixture.qml'):
    s.wait(s.event_socket_ready,2,'connectable event socket')
    env=s.env.copy(); env.update(FIXTURE_NAMESPACE=namespace,FIXTURE_FOCUS=focus)
    p=s.spawn(['quickshell','--no-color','--path',str(path)],s.name+'-layer-'+str(len(s.processes)),env=env,pipe=False)
    s.wait(lambda:qipc(s,p),3,'layer fixture IPC')
    return p

def begin(s,source):
    s.focus(source)
    s.abs(source['at'][0]+100,source['at'][1]+100)
    s.motion(1)
    s.wait(lambda:capture(s)['constrained'],2,'source constrained')
    assert s.repl('hl.plugin.goose_mouse.begin("'+source['address']+'")')=='true'
    assert native_state(s)['released'] and not capture(s)['constrained']

def raw_client(s,title='X11_RAW_SOURCE',cooperative=False):
    p=s.spawn(['/fixture/x11-raw-client',title,'cooperative' if cooperative else 'uncooperative'],s.name+'-'+title)
    assert s.readline(p).startswith('READY ')
    s.wait(lambda:s.window(title),3,'X11 raw window')
    return p,s.window(title)

def xfocus(s,p):
    line=s.command(p,'focus'); assert line.startswith('FOCUS '),line
    return json.loads(line[6:])
