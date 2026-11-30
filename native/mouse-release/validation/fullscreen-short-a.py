from integration_helpers import *
from types import SimpleNamespace
from pathlib import Path
import fcntl,hashlib,json,os,shutil,time
records=[]
def passed(name,**data):
    print('PASS',name,data,flush=True);records.append({'case':name,'passed':True,**data})
def layers(s):
    return [layer for monitor in s.query('layers').values() for level in monitor['levels'].values() for layer in level]
def controller(s):
    address=native_state(s)['controller']
    return next((layer for layer in layers(s) if layer['address']==address),None)
def runtime_lock_free(s):
    fd=os.open(s.runtime/'desktop-mouse-release.lock',os.O_RDWR)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        fcntl.flock(fd,fcntl.LOCK_UN)
        return True
    except BlockingIOError:return False
    finally:os.close(fd)
def launch_release(s,source):
    inputs_before=len(s.inputs)
    assert s.repl('desktop_mouse_escape.release()')=='true'
    s.wait(lambda:controller(s),2,'Lua-native owned controller attachment')
    layer=controller(s);p=SimpleNamespace(pid=layer['pid'])
    s.wait(lambda:qipc(s,p,target='mouseRelease')['handedOff'],2,'controller handoff')
    assert len(s.inputs)==inputs_before,'Physical input injected during native acquisition'
    state=qipc(s,p,target='mouseRelease')
    assert len(state['eventSocketPath'].encode())<107,state
    assert state['acquired'] and state['releaseVerified'] and state['focusMode']==2,state
    environment=Path('/proc')/str(p.pid)/'environ'
    fields=dict(field.split('=',1) for field in environment.read_bytes().decode().split('\0') if '=' in field)
    assert fields['MOUSE_RELEASE_SOURCE']==source['address'] and fields['MOUSE_RELEASE_OUTPUT']=='fixture-headless',fields
    assert fields['HYPRLAND_INSTANCE_SIGNATURE']==s.env['HYPRLAND_INSTANCE_SIGNATURE']
    return p,layer,state
try:
    # /home is a private tmpfs created by the guarded bwrap launcher.
    fixed_qml=Path('/home/xhr1s/.config/xhr1s-mouse-release/shell.qml');fixed_qml.parent.mkdir(parents=True)
    qml=ROOT.joinpath('controller.qml').read_text()
    qml=qml.replace('function onRawEvent(event) {', 'function onRawEvent(event) {\n            console.info("TEST_WIRE " + JSON.stringify({name:event.name,data:event.data}));')
    qml=qml.replace('return JSON.stringify({output: root.outputName, acquired: root.acquired,', 'return JSON.stringify({eventSocketPath: Hyprland.eventSocketPath, requestSocketPath: Hyprland.requestSocketPath, output: root.outputName, acquired: root.acquired,')
    fixed_qml.write_text(qml);shutil.copytree(ROOT/'ctl-sib',fixed_qml.parent,dirs_exist_ok=True)
    fixed_wrapper=Path('/home/xhr1s/.local/bin/desktop-mouse-release');fixed_wrapper.parent.mkdir(parents=True)
    shutil.copyfile(ROOT/'desktop-mouse-release',fixed_wrapper);fixed_wrapper.chmod(0o755)
    session=Session('fullscreen-short-a',plugin=True);session.env['PATH']='/fixture/wrapper-bin:/usr/bin'
    with session as s:
        ordinary=s.client('FLOATING_APP');ow=s.window('FLOATING_APP');s.move_window(ow,620,80)
        game=s.client('FLOATING_FULLSCREEN_SOURCE',lock=True);source=s.window('FLOATING_FULLSCREEN_SOURCE')
        s.move_window(source,80,80);s.focus(source)
        result=s.repl('(function() local w=hl.get_window("address:'+source['address']+'"); return hl.dispatch(hl.dsp.window.fullscreen({window=w,mode="fullscreen",action="set"})) end)()')
        s.wait(lambda:s.window('FLOATING_FULLSCREEN_SOURCE')['fullscreen']==2,2,'real floating fullscreen source')
        s.focus(ow);s.focus(s.window('FLOATING_FULLSCREEN_SOURCE'))
        s.repl('(function() local w=hl.get_window("address:'+ow['address']+'"); return hl.dispatch(hl.dsp.window.alter_zorder({window=w,mode="top"})) end)()')
        above=s.window('FLOATING_APP');assert above['visible'] and above['acceptsInput'] and above['allowedOverFullscreen'],above
        source=s.window('FLOATING_FULLSCREEN_SOURCE');assert source['floating'] and source['fullscreen']==2,source
        geometry={key:source[key] for key in ('at','size','workspace','monitor','fullscreen','floating')}
        s.abs(120,120);s.motion(3);s.wait(lambda:capture(s)['locked'],2,'fullscreen locked source')
        p,layer,state=launch_release(s,source)
        assert {key:s.window('FLOATING_FULLSCREEN_SOURCE')[key] for key in geometry}==geometry
        passed('lua-wrapper-fullscreen-handoff-without-physical-input',controller=layer,qml=state,geometry=geometry)
        before=s.stats(game);s.abs(120,120);s.motion(6);blocked=s.stats(game);assert blocked['motion']==before['motion'],(before,blocked)
        app_before=s.stats(ordinary);s.abs(710,160);s.motion(3);s.click()
        print('FULLSCREEN CLICK DIAG',s.query('clients'),s.query('workspaces'),native_state(s),s.query('cursorpos'),s.stats(ordinary),flush=True)
        s.wait(lambda:s.query('activewindow').get('address')==ow['address'],2,'ordinary app focus above fullscreen source')
        s.wait(lambda:not qipc(s,p,target='mouseRelease')['showControls'],2,'fullscreen controller hides')
        app_after=s.stats(ordinary);assert app_after['buttons']>app_before['buttons'] and app_after['motion']>app_before['motion'],(app_before,app_after)
        assert native_state(s)['released'] and s.repl('desktop_mouse_escape.release()')=='false'
        passed('fullscreen-source-blocked-and-floating-app-interacts',source_before=before,source_blocked=blocked,app_before=app_before,app_after=app_after)
        s.abs(120,120);s.motion(2);s.click();s.motion(1)
        s.wait(lambda:not native_state(s)['released'] and capture(s)['locked'],2,'fullscreen source click recapture')
        s.wait(lambda:not any(l['namespace']=='desktop-mouse-release' for l in layers(s)),2,'first controller unmap')
        s.wait(lambda:runtime_lock_free(s),2,'first wrapper lock released after child exit')
        assert {key:s.window('FLOATING_FULLSCREEN_SOURCE')[key] for key in geometry}==geometry
        passed('fullscreen-source-click-resume-preserves-state',capture=capture(s),geometry=geometry)
        p2,layer2,state2=launch_release(s,source)
        print('REPEAT IDENTITY',p.pid,p2.pid,layer['address'],layer2['address'],flush=True);assert p2.pid!=p.pid
        passed('rapid-repeat-through-singleton-wrapper-without-physical-motion',first_controller=layer,next_controller=layer2,qml=state2)
        s.input_command('esc')
        s.wait(lambda:not native_state(s)['released'],2,'repeat QML Escape return')
        s.wait(lambda:not any(l['namespace']=='desktop-mouse-release' for l in layers(s)),2,'repeat controller unmap')
        s.wait(lambda:runtime_lock_free(s),2,'repeat wrapper lock released')
        assert s.query('activewindow').get('address')==source['address']
        s.motion(1);s.wait(lambda:capture(s)['locked'],2,'repeat Esc fullscreen capture')
        passed('actual-qml-escape-fullscreen-source-focus-and-capture',capture=capture(s))
        logs=[]
        for path in s.runtime.glob('quickshell/by-id/*/log.qslog'):
            result=subprocess.run(['quickshell','log','--no-color',str(path)],env=s.env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=3)
            logs.append({'path':str(path),'exit':result.returncode,'output':result.stdout})
        ROOT.joinpath(s.name+'-qml-wire-logs.json').write_text(json.dumps(logs,indent=2))
        assert any('TEST_WIRE' in log['output'] and 'goose-mouse-release-resumed' in log['output'] for log in logs),logs
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)});raise
finally:
    ROOT.joinpath('fullscreen-short-a-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'cases':records},indent=2))
