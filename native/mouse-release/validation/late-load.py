from integration_helpers import *
import hashlib,json,shutil
# What a running desktop does after a rebuild: the session starts with no plugin in its config, then the plugin is loaded with
# `hyprctl plugin load` from a path no config names (the module is NODELETE, so a reused path could map a stale copy).
records=[]
def passed(name,**data):
    print('PASS',name,data,flush=True);records.append({'case':name,'passed':True,**data})
try:
    with Session('late-load',plugin=False) as s:
        assert s.repl("type(hl.plugin.goose_mouse)")=='nil'
        late=ROOT/('late-copy-'+hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest()[:12]+'.so')
        shutil.copyfile(SNAPSHOT,late);late.chmod(0o755)
        assert late!=SNAPSHOT and str(late) not in (ROOT/(s.name+'-hyprland.lua')).read_text()
        s.ctl('plugin','load',str(late))
        s.wait(lambda:s.repl("type(hl.plugin.goose_mouse and hl.plugin.goose_mouse.capture)")=='function',5,'late plugin registration')
        listed=s.ctl('-j','plugin','list')
        assert 'goose-mouse-release' in listed,listed
        config=ROOT/(s.name+'-hyprland.lua')
        config.write_text(config.read_text()+'\nif desktop_mouse_escape and desktop_mouse_escape.stop then desktop_mouse_escape:stop() end\ndesktop_mouse_escape = dofile("/fixture/mouse-escape.lua").start()\n')
        s.ctl('reload')
        s.wait(lambda:s.repl("type(desktop_mouse_escape and desktop_mouse_escape.release)")=='function',5,'Lua helper after the load')
        s.wait(lambda:s.repl("type(hl.plugin.goose_mouse and hl.plugin.goose_mouse.capture)")=='function',3,'plugin survives the config reload')
        passed('late-load-from-an-unconfigured-path-registers',loaded_from=late.name)
        p,source=raw_client(s,'LATE_SOURCE',cooperative=True);s.move_window(source,80,80);source=s.window('LATE_SOURCE')
        s.focus(source);s.abs(180,180);assert s.command(p,'lock')=='ACK lock=0'
        s.wait(lambda:capture(s)['locked'] and capture(s)['window']==source['address'],2,'late plugin sees the X11 lock')
        locked=s.stats(p);focus_before=xfocus(s,p)
        begin(s,source)
        s.wait(lambda:xfocus(s,p)['window']!=focus_before['source'],2,'genuine X focus leaves source')
        own=layer(s);s.wait(lambda:native_state(s)['controller_focused'],2,'owned controller')
        assert s.repl('hl.plugin.goose_mouse.resume()')=='true'
        qipc(s,own,'close');s.wait(lambda:own.poll() is not None,2,'controller closed')
        s.wait(lambda:not native_state(s)['released'],2,'resumed')
        s.wait(lambda:xfocus(s,p)['window']==focus_before['source'],2,'exact source X focus restored')
        s.motion(1);s.wait(lambda:capture(s)['locked'] and capture(s)['window']==source['address'],3,'X11 lock restored after the late-loaded lifecycle')
        resumed=s.stats(p);assert resumed['raw']>locked['raw'],(locked,resumed)
        passed('late-loaded-capture-begin-resume-lifecycle',capture=capture(s),xfocus=xfocus(s,p),source=resumed)
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)});raise
finally:
    ROOT.joinpath('late-load-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'cases':records},indent=2))
