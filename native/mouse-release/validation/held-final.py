from integration_helpers import *
import hashlib,json
records=[]
try:
    with Session('held-final',plugin=True) as s:
        p=s.spawn(['/fixture/wayland-raw-client','HELD_BUTTON_SOURCE'],s.name+'-source');assert s.readline(p).startswith('READY ')
        s.wait(lambda:s.window('HELD_BUTTON_SOURCE'),2,'held source map');source=s.window('HELD_BUTTON_SOURCE');s.move_window(source,80,80);source=s.window('HELD_BUTTON_SOURCE')
        s.focus(source);s.abs(180,180);s.motion(1);s.wait(lambda:capture(s)['locked'],2,'held source real capture')
        assert s.repl('hl.plugin.goose_mouse.acquire("'+source['address']+'")')=='false'
        s.input_command('press 272');pressed=s.stats(p);assert pressed['buttons']==1 and pressed['button_ups']==0,pressed
        assert s.repl('hl.plugin.goose_mouse.begin("'+source['address']+'")')=='true'
        s.wait(lambda:s.stats(p)['button_ups']==1,2,'native sends genuine source button release')
        released=s.stats(p);assert released['button_ups']==1 and released['leave']>pressed['leave'],(pressed,released)
        assert s.repl('hl.plugin.goose_mouse.acquire("'+source['address']+'")')=='false'
        env=s.env.copy();env.update(MOUSE_RELEASE_OUTPUT='fixture-headless',MOUSE_RELEASE_SOURCE=source['address'])
        controller=s.spawn(['quickshell','--no-color','--path','/fixture/controller.qml'],s.name+'-controller',env=env,pipe=False)
        before=len(s.inputs)
        s.wait(lambda:qipc(s,controller,target='mouseRelease')['handedOff'],2,'held pointer native acquisition and real Qt hover')
        handoff=qipc(s,controller,target='mouseRelease')
        assert len(s.inputs)==before and s.virtual_button_balance==1
        assert handoff['focusMode']==2 and not capture(s)['constrained']
        records.append({'case':'held-source-gets-button-release-before-leave-and-native-handoff','passed':True,'pressed':pressed,'released':released,'qml':handoff,'physical_button_still_held':True})
        print('PASS genuine source release before leave; handoff while physical button still held',records[-1],flush=True)
        s.input_command('release 272');assert s.virtual_button_balance==0
        assert native_state(s)['released'] and not capture(s)['constrained']
        assert s.stats(p)['button_ups']==1,'physical release leaked back to source'
        qipc(s,controller,'close',target='mouseRelease');s.wait(lambda:controller.poll() is not None,2,'held release controller returns')
        assert not native_state(s)['released'] and s.query('activewindow').get('address')==source['address']
        s.abs(180,180);s.motion(1);s.wait(lambda:capture(s)['locked'],2,'held source capture restored')
        records.append({'case':'balanced-physical-release-and-source-return','passed':True,'capture':capture(s)})
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)});raise
finally:
    ROOT.joinpath('held-final-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'cases':records},indent=2))
