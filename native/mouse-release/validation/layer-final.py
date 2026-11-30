from integration_helpers import *
import hashlib,json,time
records=[]
def passed(name,**data):
    print('PASS',name,data,flush=True); records.append({'case':name,'passed':True,**data})
try:
    with Session('layer-final',plugin=True) as s:
        game=s.client('SOURCE_LOCK',lock=True); source=s.window('SOURCE_LOCK'); s.move_window(source,320,260); source=s.window('SOURCE_LOCK')
        begin(s,source)
        cursor_before=s.query('cursorpos')
        assert s.repl('desktop_mouse_escape.acquire("'+source['address']+'")')=='false'
        assert s.repl('desktop_mouse_escape.acquire("0xdeadbeef")')=='false'
        assert s.query('cursorpos')==cursor_before
        passed('acquire-requires-owned-keyboard-controller-and-exact-source')
        own=layer(s)
        s.wait(lambda:native_state(s)['controller_focused'],2,'owned keyboard focus')
        assert not s.query('activewindow')
        assert s.repl('desktop_mouse_escape.acquire("'+source['address']+'")')=='true'
        assert s.repl('desktop_mouse_escape.release()')=='true' 
        assert not native_state(s)['released']
        assert s.repl('hl.plugin.goose_mouse.begin("'+source['address']+'")')=='false'
        qipc(s,own,'close')
        s.wait(lambda:own.poll() is not None,2,'owned close')
        s.wait(lambda:s.query('activewindow').get('address')==source['address'],2,'deferred source focus')
        s.motion(2); s.wait(lambda:capture(s)['constrained'],2,'deferred source capture')
        passed('owned-layer-shortcut-and-exclusive-deferred-resume',capture=capture(s))
        begin(s,source); own=layer(s); s.wait(lambda:native_state(s)['controller_focused'],2,'owned keyboard focus')
        qipc(s,own,'none')
        foreign=layer(s,'foreign-exclusive')
        s.wait(lambda:qipc(s,foreign)['active'],2,'foreign layer activation')
        assert not s.query('activewindow')
        st=native_state(s)
        assert st['released'] and not st['controller_focused'],st
        cursor_before=s.query('cursorpos')
        assert s.repl('desktop_mouse_escape.acquire("'+source['address']+'")')=='false'
        assert s.query('cursorpos')==cursor_before
        assert s.repl('desktop_mouse_escape.release()')=='false'
        assert native_state(s)['released']
        passed('foreign-layer-shortcut-noop',state=st)
        qipc(s,foreign,'close'); s.wait(lambda:foreign.poll() is not None,2,'foreign close')
        qipc(s,own,'exclusive'); s.wait(lambda:native_state(s)['controller_focused'],2,'owned focus restored')
        assert s.repl('hl.plugin.goose_mouse.resume()')=='true'
        assert s.repl('hl.plugin.goose_mouse.cancel()')=='true'
        assert s.repl('hl.plugin.goose_mouse.cancel()')=='false'
        qipc(s,own,'close'); s.wait(lambda:own.poll() is not None,2,'cancelled pending layer close')
        assert s.repl('1+1')=='2'
        passed('pending-exclusive-resume-cancelled-safely')
        s.focus(source); s.abs(420,350); s.motion(2); s.wait(lambda:capture(s)['constrained'],2,'recapture for third run')
        begin(s,source); own=layer(s)
        s.wait(lambda:native_state(s)['controller_focused'],2,'controller third focus')
        assert s.repl('hl.plugin.goose_mouse.resume()')=='true'
        config=ROOT/(s.name+'-hyprland.lua')
        config.write_text('\n'.join(line for line in config.read_text().splitlines() if not line.startswith('hl.plugin.load'))+'\n')
        s.ctl('reload')
        s.wait(lambda:not s.query('plugin list'),3,'unloaded plugin')
        assert s.repl('type(hl.plugin.goose_mouse and hl.plugin.goose_mouse.state)')!='function'
        assert s.repl('desktop_mouse_escape.release()')=='false'
        qipc(s,own,'close'); s.wait(lambda:own.poll() is not None,2,'unloaded pending controller close')
        assert s.repl('1+1')=='2'
        passed('pending-exclusive-resume-unload-safe-and-gate-fails-closed')
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)}); raise
finally:
    ROOT.joinpath('layer-final-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'cases':records},indent=2))
