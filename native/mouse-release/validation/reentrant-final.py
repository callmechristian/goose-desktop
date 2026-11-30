from integration_helpers import *
import hashlib,json,time

records=[]
def passed(name,**data):
    print('PASS',name,data,flush=True);records.append({'case':name,'passed':True,**data})
def auxiliary_state(s,address):
    raw=s.repl('(function() local c=hl.plugin.fixture_reentry.state("'+address+'"); return tostring(c.fired).."|"..tostring(c.loaded).."|"..c.error.."|"..tostring(c.held_buttons).."|"..tostring(c.no_focus) end)()')
    fired,loaded,error,held,no_focus=raw.split('|')
    return dict(fired=fired=='true',loaded=loaded=='true',error=error,held_buttons=held=='true',no_focus=no_focus=='true')
try:
    with Session('reentrant-final',plugin=True) as s:
        config=ROOT/(s.name+'-hyprland.lua')
        config.write_text(config.read_text()+'\nhl.plugin.load("/fixture/reentrant-aux.so")\n')
        s.ctl('reload')
        s.wait(lambda:s.repl('type(hl.plugin.fixture_reentry and hl.plugin.fixture_reentry.swap)')=='function',3,'auxiliary namespace')
        game=s.client('REENTRANT_SOURCE',lock=True);source=s.window('REENTRANT_SOURCE')
        s.move_window(source,320,260);source=s.window('REENTRANT_SOURCE')
        s.focus(source);s.abs(420,350);s.motion(2)
        s.wait(lambda:capture(s)['locked'],2,'positive capture before reentry')
        old_capture=capture(s)
        assert s.repl('''(function()
            fixture_fired=false
            fixture_hook=hl.on("window.active",function(window)
                if not hl.get_active_window() and not fixture_fired then
                    fixture_fired=true
                    hl.plugin.fixture_reentry.swap("SNAPSHOT_PATH")
                    fixture_hook:remove()
                end
            end)
            return true
        end)()'''.replace('SNAPSHOT_PATH',str(SNAPSHOT)))=='true'
        result=s.repl('hl.plugin.goose_mouse.begin("'+source['address']+'")')
        s.wait(lambda:auxiliary_state(s,source['address'])['loaded'],2,'synchronous unload/reload receipt')
        receipt=auxiliary_state(s,source['address']);state=native_state(s)
        types=s.repl('(function() local p=hl.plugin.goose_mouse; return type(p.state).."|"..type(p.capture).."|"..type(p.begin).."|"..type(p.acquire).."|"..type(p.resume) end)()')
        assert result=='false',result
        assert receipt['fired'] and receipt['loaded'] and not receipt['error'] and not receipt['no_focus'] and not receipt['held_buttons'],receipt
        assert not state['released'] and not state['source'] and not state['controller'],state
        assert types=='function|function|function|function|function',types
        assert s.hypr.poll() is None and s.repl('1+1')=='2'
        passed('synchronous-window-active-unload-reload-aborts-old-begin',begin_result=result,auxiliary=receipt,new_state=state,api_types=types,baseline=old_capture)
        s.focus(source);s.abs(420,350);s.motion(2);s.wait(lambda:capture(s)['locked'],2,'fresh source capture')
        assert s.repl('hl.plugin.goose_mouse.begin("'+source['address']+'")')=='true'
        own=layer(s);s.wait(lambda:native_state(s)['controller_focused'],2,'fresh owned layer')
        assert s.repl('desktop_mouse_escape.acquire("'+source['address']+'")')=='true'
        assert s.repl('hl.plugin.goose_mouse.resume()')=='true'
        qipc(s,own,'close');s.wait(lambda:own.poll() is not None,2,'fresh layer unmap')
        s.wait(lambda:s.query('activewindow').get('address')==source['address'],2,'fresh source focus')
        s.motion(2);s.wait(lambda:capture(s)['locked'],2,'fresh source recapture')
        assert not auxiliary_state(s,source['address'])['no_focus']
        passed('fresh-plugin-full-lifecycle-after-reentry',capture=capture(s),auxiliary=auxiliary_state(s,source['address']))
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)});raise
finally:
    ROOT.joinpath('reentrant-final-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'auxiliary_sha256':hashlib.sha256((ROOT/'reentrant-aux.so').read_bytes()).hexdigest(),'cases':records},indent=2))
