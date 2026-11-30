import QtQuick
import Quickshell
import "BackgroundPolicy.js" as Policy
import "AsciiEngine.js" as Engine
import "GooseStyle.js" as Goose

ShellRoot {
    id: root
    property int passed: 0
    property int failed: 0
    property int step: 0
    property var frameSamples: []

    function check(value: bool, name: string): void {
        if (value) { passed++; console.log("PASS", name); }
        else { failed++; console.error("FAIL", name); }
    }
    function rejects(action, name) {
        try { action(); check(false, name); } catch (error) { check(true, name); }
    }
    function policyChecks() {
        var config = { version: 1, name: "Test", poster: "/tmp/a #?.svg", animation: "/tmp/test.gif", mode: "empty" };
        var runtime = Policy.parseRuntime('{"ac":true,"locked":false,"monitors":{"DP-1":true,"eDP-1":true}}');
        // Hyprland snapshots in `hyprctl -j` shape: DP-1 shows workspace 1, eDP-1 workspace 2.
        function hypr(clients, special, workspaces) {
            return { monitors: [
                {name: "DP-1", id: 0, focused: true, activeWorkspace: {id: 1, name: "1"},
                 specialWorkspace: special || {id: 0, name: ""}},
                {name: "eDP-1", id: 1, focused: false, activeWorkspace: {id: 2, name: "2"},
                 specialWorkspace: {id: 0, name: ""}}],
                workspaces: workspaces || [], clients: clients || [] };
        }
        function reasons(view, overrides) {
            return Policy.pauseReasons(Policy.outputReasons(Object.assign({config: config, descriptor: null,
                workspaceId: 1, view: view, runtime: runtime, globalMotion: true, output: "DP-1"},
                overrides || {})), null);
        }
        function windowOn(extra) {
            return Object.assign({address: "0x123", monitor: "DP-1", workspace: {id: 1, name: "1"},
                pinned: false, fullscreen: 0, mapped: true, hidden: false}, extra || {});
        }
        var empty = Policy.outputView("DP-1", hypr());
        check(empty.known && empty.workspaceId === 1 && reasons(empty).length === 0, "empty output animates");
        check(reasons(empty, {runtime: Policy.unknownRuntime()}).length === 0,
            "unknown lock and display state never pauses");
        check(reasons(empty, {runtime: Policy.parseRuntime(
            '{"ac":false,"locked":false,"monitors":{},"reason":"power-unknown"}')}).length === 0,
            "unknown power never pauses");
        check(reasons(empty, {runtime: Policy.parseRuntime(
            '{"ac":false,"locked":false,"monitors":{},"reason":"battery-discharging"}')}).includes("on-battery"),
            "battery power holds the output");
        check(reasons(empty, {idle: true}).includes("idle"), "ten minutes without input holds the output");
        runtime.locked = true;
        check(reasons(empty).includes("locked"), "locked session pauses");
        runtime.locked = false; runtime.monitors["DP-1"] = false;
        check(reasons(empty).includes("display-off"), "display off pauses its output");
        check(reasons(Policy.outputView("eDP-1", hypr()), {output: "eDP-1", workspaceId: 2}).length === 0,
            "display off on one output leaves the other animating");
        runtime.monitors["DP-1"] = true;
        var elsewhere = hypr();
        elsewhere.monitors[0].focused = false;
        elsewhere.monitors[1].focused = true;
        check(JSON.stringify(Policy.outputView("DP-1", elsewhere)) === JSON.stringify(empty)
            && reasons(Policy.outputView("DP-1", elsewhere)).length === 0,
            "an unfocused output keeps animating");
        var view = Policy.outputView("DP-1", hypr([windowOn()]));
        check(view.windows === 1 && reasons(view).includes("workspace-has-windows"), "a window holds empty mode");
        config.mode = "visible";
        check(reasons(view).length === 0, "visible mode permits an ordinary window");
        view = Policy.outputView("DP-1", hypr([windowOn(), windowOn({address: "0x124", fullscreen: 1})]));
        check(view.windows === 2 && view.obstruction === "maximized" && reasons(view).includes("maximized"),
            "a maximized window pauses its output");
        view = Policy.outputView("DP-1", hypr([windowOn({fullscreen: 2})]));
        check(view.obstruction === "fullscreen" && reasons(view).includes("fullscreen"),
            "a fullscreen window pauses its output");
        check(Policy.outputView("DP-1", hypr([windowOn({fullscreen: 3})])).obstruction === "fullscreen",
            "combined internal mode counts as fullscreen");
        check(Policy.outputView("DP-1", hypr([windowOn({waylandFullscreen: true})])).obstruction === "fullscreen",
            "live Wayland fullscreen pauses before the IPC snapshot");
        check(Policy.outputView("DP-1", hypr([windowOn({waylandMaximized: true})])).obstruction === "maximized",
            "live Wayland maximized pauses before the IPC snapshot");
        check(Policy.outputView("DP-1", hypr([windowOn()], null,
            [{id: 1, name: "1", monitor: "DP-1", hasfullscreen: true}])).obstruction === "fullscreen",
            "a workspace fullscreen flag pauses while the window list lags");
        view = Policy.outputView("DP-1", hypr([windowOn({workspace: {id: 3, name: "3"}, fullscreen: 1})]));
        check(view.windows === 0 && view.obstruction === "", "a maximized window on a hidden workspace is ignored");
        view = Policy.outputView("DP-1", hypr([windowOn({workspace: {id: 3, name: "3"}, fullscreen: 1, pinned: true})]));
        check(view.windows === 1 && view.obstruction === "maximized", "a pinned maximized window counts on its output");
        check(Policy.outputView("DP-1", hypr([windowOn({fullscreen: 2, hidden: true})])).obstruction === "",
            "a hidden window is ignored");
        var specialWindow = windowOn({workspace: {id: -99, name: "special:test"}, fullscreen: 2});
        view = Policy.outputView("DP-1", hypr([specialWindow], {id: -99, name: "special:test"}));
        check(view.specialId === -99 && view.obstruction === "fullscreen",
            "an open special workspace's fullscreen window pauses");
        view = Policy.outputView("DP-1", hypr([specialWindow]));
        check(view.windows === 0 && view.obstruction === "", "a closed special workspace is ignored");
        var elsewhereWindow = windowOn({monitor: "eDP-1", workspace: {id: 2, name: "2"}, fullscreen: 2});
        check(Policy.outputView("DP-1", hypr([elsewhereWindow])).obstruction === ""
            && Policy.outputView("eDP-1", hypr([elsewhereWindow])).obstruction === "fullscreen",
            "a fullscreen window pauses only its own output");
        view = Policy.outputView("DP-1", {monitors: [{name: "DP-1", id: 0, activeWorkspace: {id: -1, name: "1"}}],
            workspaces: [], clients: [windowOn({workspace: {id: -1, name: "1"}, fullscreen: 2})]});
        check(view.known && view.obstruction === "fullscreen", "placeholder workspace IDs match by name");
        view = Policy.outputView("DP-1", {monitors: []});
        check(!view.known && reasons(view).includes("workspace-unknown"), "an output Hyprland has not described waits");
        var covering = hypr([windowOn({at: [0, 0], size: [1920, 1080]})]);
        Object.assign(covering.monitors[0], {x: 0, y: 0, width: 1920, height: 1080, scale: 1, transform: 0});
        check(Policy.outputView("DP-1", covering).obstruction === "covered",
            "a window covering its whole output pauses it");
        covering.clients[0].size = [1900, 1060];
        check(Policy.outputView("DP-1", covering).obstruction === "",
            "a window that leaves an edge of the wallpaper in view does not");
        config.mode = "off";
        check(reasons(empty).includes("motion-off"), "off mode pauses");
        check(Policy.fileUrl(config.poster)==="file:///tmp/a%20%23%3F.svg","file URL escapes special characters");
        check(Policy.parseConfig(JSON.stringify(config)).mode==="off","version 1 configuration accepted");
        var migrated=Policy.parseConfig(JSON.stringify(config));
        check(migrated.version===3 && migrated.default.animation.kind==="gif","version 1 migrates in memory");
        var v2=Policy.fallbackConfig();
        v2.version=2;
        v2.workspaces["2"]={name:"Rain",poster:v2.default.poster,
            animation:{kind:"ascii-preset",id:"character-rain",options:{
                palette:"ember",speed:1,density:0.5,font_px:20,seed:42}},
            grade:Policy.defaultGrade(),interaction:Policy.defaultInteraction()};
        check(Policy.resolve(v2,2).descriptor.name==="Rain" && Policy.resolve(v2,1).descriptor.name===v2.default.name,
            "workspace source resolution");
        var pausedConfig=JSON.parse(JSON.stringify(v2));
        pausedConfig.mode="visible";
        pausedConfig.paused_workspaces=[2];
        var parsedPaused=Policy.parseConfig(JSON.stringify(pausedConfig));
        check(parsedPaused.paused_workspaces.length===1
            && Policy.outputReasons({config: parsedPaused, descriptor: parsedPaused.workspaces["2"],
                workspaceId: 2, view: empty, runtime: runtime, globalMotion: true, output: "DP-1"})
                .held.includes("workspace-animation-paused"),
            "workspace animation override pauses its selected workspace");
        check(!Policy.outputReasons({config: parsedPaused, descriptor: parsedPaused.workspaces["2"],
                workspaceId: 3, view: empty, runtime: runtime, globalMotion: true, output: "DP-1"})
            .held.includes("workspace-animation-paused"),
            "workspace animation override leaves other workspaces eligible");
        delete pausedConfig.paused_workspaces;
        check(Policy.parseConfig(JSON.stringify(pausedConfig)).paused_workspaces.length===0,
            "older version 2 config defaults to no paused workspaces");
        pausedConfig.paused_workspaces=[2,2];
        rejects(function(){Policy.parseConfig(JSON.stringify(pausedConfig))},
            "duplicate paused workspace rejected");
        pausedConfig.paused_workspaces=[0];
        rejects(function(){Policy.parseConfig(JSON.stringify(pausedConfig))},
            "invalid paused workspace ID rejected");
        v2.flows.orbit={workspace_ids:[2,3],output_slots:{"2":{connector:"DP-1"},"3":{connector:"eDP-1"}},
            wallpaper:v2.workspaces["2"]};
        check(Policy.resolve(v2,2).flowId==="orbit" && Policy.resolve(v2,3).flowId==="orbit",
            "Flow takes precedence over member source");
        var fixedPose={name:"Fixed 3D",poster:v2.default.poster,
            animation:{kind:"ascii-3d",model:{kind:"builtin",id:"torus"},options:{
                palette:"amber",font_px:20,spin_deg_s:0,zoom:1,ramp:" .:-=+*#%@"}},
            grade:Policy.defaultGrade(),interaction:Policy.defaultInteraction()};
        check(!Policy.isAnimated(fixedPose),"fixed 3D pose without interaction needs no clock");
        var reverseSpin=JSON.parse(JSON.stringify(fixedPose));
        reverseSpin.animation.options.spin_axis="xz";
        reverseSpin.animation.options.spin_deg_s=-12;
        var reverseConfig=JSON.parse(JSON.stringify(v2));
        reverseConfig.workspaces["2"]=reverseSpin;
        check(Policy.isAnimated(reverseSpin)
            && Policy.parseConfig(JSON.stringify(reverseConfig)).workspaces["2"].animation.options.spin_axis==="xz",
            "reverse 3D spin and chosen axis are accepted and keep the scene clock active");
        check(["x","y","z","xy","xz","yz","xyz"].every(function(axis) {
            reverseSpin.animation.options.spin_axis=axis;
            try { Policy.parseConfig(JSON.stringify(reverseConfig)); return true; }
            catch (error) { return false; }
        }),"all seven 3D spin axes are accepted");
        reverseSpin.animation.options.spin_axis="invalid";
        rejects(function(){Policy.parseConfig(JSON.stringify(reverseConfig))},"unsupported 3D spin axis rejected");
        reverseSpin.animation.options.spin_axis="xz";
        reverseSpin.animation.options.spin_deg_s=-31;
        rejects(function(){Policy.parseConfig(JSON.stringify(reverseConfig))},"3D spin below -30 rejected");
        reverseSpin.animation.options.spin_deg_s=31;
        rejects(function(){Policy.parseConfig(JSON.stringify(reverseConfig))},"3D spin above 30 rejected");
        var asciiGlow=Policy.defaultGrade(); asciiGlow.glow=0.8;
        check(!Policy.gradeNeedsProcessing(asciiGlow),"ASCII-only glow does not process raster poster");
        var goosePalette=Engine.paletteFor("mesh",{palette:"goose"},Policy.defaultGrade());
        check(Engine.colorString(goosePalette[0]).toUpperCase()===Goose.subtle
            && Engine.colorString(goosePalette[1]).toUpperCase()===Goose.accent
            && Engine.colorString(goosePalette[2]).toUpperCase()===Goose.text,
            "ASCII ink uses GoOSe theme colors");
        var neutralLut=Engine.shadeLut("mesh",{palette:"goose"},Policy.defaultGrade());
        var warmerGrade=Policy.defaultGrade(); warmerGrade.highlight="#F2889B";
        var warmerLut=Engine.shadeLut("mesh",{palette:"goose"},warmerGrade);
        check(neutralLut[31]!==warmerLut[31],"grade change refreshes cached ASCII palette");
        var plasmaOptions={palette:"goose",speed:1,density:0.5,font_px:20,seed:42,
                           scale:1,complexity:3,distortion:0.5,contrast:1,charset:"classic"};
        var plasmaSeed=Engine.seedParts(plasmaOptions),plasmaSignatures={};
        var plasmaFinite=true;
        for (var patternIndex=0;patternIndex<Engine.plasmaPatternNames.length;++patternIndex) {
            var pattern=Engine.plasmaPatternNames[patternIndex];
            var settings=Object.assign({},plasmaOptions,{pattern:pattern});
            var plasma=Engine.plasmaContext(64,32,1975,settings,plasmaSeed);
            var signature="";
            for (var sample=0;sample<16;++sample) {
                var tone=Engine.plasmaCell((sample*13)%64,(sample*7)%32,plasma);
                plasmaFinite=plasmaFinite && isFinite(tone) && tone>=0 && tone<=1;
                signature+=String(Math.floor(tone*1024))+",";
            }
            plasmaSignatures[signature]=true;
        }
        check(plasmaFinite && Object.keys(plasmaSignatures).length===15,
            "all 15 plasma patterns produce distinct bounded fields");
        function plasmaSampleSignature(options) {
            var context=Engine.plasmaContext(64,32,1975,options,Engine.seedParts(options));
            var samples=[];
            for (var sampleIndex=0;sampleIndex<40;++sampleIndex)
                samples.push(Math.floor(Engine.plasmaCell((sampleIndex*17)%64,
                                                         (sampleIndex*11)%32,context)*1024));
            return samples.join(",");
        }
        var baselinePlasma=plasmaSampleSignature(plasmaOptions);
        var tunedFields=[{speed:1.5},{density:0.8},{seed:43},{scale:1.6},
                         {complexity:6},{distortion:0.9},{contrast:1.7}];
        check(tunedFields.every(function(change) {
            return plasmaSampleSignature(Object.assign({},plasmaOptions,change))!==baselinePlasma;
        }),"plasma speed, density, seed, scale, complexity, distortion and contrast affect the field");
        check(Engine.glyphRamp("plasma",{charset:"dots"})!==Engine.glyphRamp("plasma",{charset:"dense"}),
            "plasma charset changes its glyph ramp");
        var plasmaState={animation:{kind:"ascii-preset",id:"plasma",options:plasmaOptions},
                         grade:Policy.defaultGrade(),interaction:Policy.defaultInteraction(),
                         timeMs:1975,canvasX:-2560,canvasY:0,canvasWidth:4480,canvasHeight:1440,
                         cursorX:-100000,cursorY:-100000,impulses:[]};
        var plasmaFrame=Engine.frameCells(2560,1440,plasmaState);
        var activePlasma=0;
        for (var plasmaIndex=0;plasmaIndex<plasmaFrame.metrics.cols*plasmaFrame.metrics.rows;++plasmaIndex)
            if (plasmaFrame.frame.charAt(plasmaIndex*2)!==" ") activePlasma++;
        check(plasmaFrame.loaded && plasmaFrame.metrics.cols*plasmaFrame.metrics.rows<=6600
              && activePlasma>plasmaFrame.metrics.cols*plasmaFrame.metrics.rows*0.9,
            "plasma uses a bounded full canvas grid with visible cells");
        var plasmaOtherOutput=Object.assign({},plasmaState,{outputX:0,outputY:0});
        check(Engine.frameCells(1920,1080,plasmaOtherOutput).frame===plasmaFrame.frame,
            "plasma Flow outputs share global cell coordinates");
        var reaction=Policy.defaultInteraction();
        reaction.level="playful"; reaction.cursor="repel"; reaction.strength=1; reaction.radius=100;
        var repel=Engine.interactionAt(20,0,0,0,[],0,reaction);
        check(repel[0]>0 && repel[2]>0,"cursor repels and lights nearby ASCII cells");
        reaction.level="subtle";
        var subtle=Engine.interactionAt(20,0,0,0,[],0,reaction);
        check(subtle[0]>0 && subtle[0]<repel[0],"subtle caps cursor displacement");
        reaction.level="playful"; reaction.cursor="none"; reaction.click="ripple";
        var ripple=Engine.interactionAt(10,0,-100000,-100000,
            [{kind:"click",x:0,y:0,timeMs:0}],100,reaction);
        check(ripple[2]>0,"click ripple reaches nearby ASCII cells");
        reaction.level="off";
        check(Engine.interactionAt(10,0,0,0,[],0,reaction).every(function(v){return v===0;}),
            "interaction off removes pointer displacement");
        var validV2=JSON.stringify(v2);
        check(Policy.parseConfig(validV2).version===3
            && Policy.parseConfig(validV2).workspaces["2"].animation.options.motion_rate===1
            && Policy.parseConfig(validV2).workspaces["2"].animation.options.grid===undefined,
            "version 2 configuration migrates without changing legacy grid sizing");
        var v3=Policy.parseConfig(validV2);
        v3.workspaces["2"].animation.options.grid={mode:"custom",cols:120,rows:60};
        v3.workspaces["2"].animation.options.font_px=48;
        v3.workspaces["2"].animation.options.motion_rate=0;
        v3.workspaces["2"].animation.options.density=0.001;
        v3.workspaces["2"].animation.frame_interval_ms=60000;
        check(Policy.parseConfig(JSON.stringify(v3)).workspaces["2"].animation.frame_interval_ms===60000,
            "slow frame interval, custom grid, wider font and density validate in version 3");
        v3.workspaces["2"].animation.options.grid={mode:"custom",cols:340,rows:130};
        rejects(function(){Policy.parseConfig(JSON.stringify(v3))},"over-budget grid rejected in live reload");
        v3.workspaces["2"].animation.options.grid={mode:"auto"};
        v3.workspaces["2"].animation.frame_interval_ms=60001;
        rejects(function(){Policy.parseConfig(JSON.stringify(v3))},"frame interval above one minute rejected");
        var posed=JSON.parse(validV2);
        posed.workspaces["2"]=JSON.parse(JSON.stringify(fixedPose));
        posed.workspaces["2"].animation.options.yaw_deg=30;
        posed.workspaces["2"].animation.options.tilt_deg=-15;
        posed.workspaces["2"].animation.options.roll_deg=20;
        posed.workspaces["2"].animation.options.light_x=0.4;
        posed.workspaces["2"].animation.options.light_y=0.2;
        posed.workspaces["2"].animation.options.light_z=0.8;
        check(Policy.parseConfig(JSON.stringify(posed)).workspaces["2"].animation.options.roll_deg===20,
            "saved 3D pose and light accepted by live reload");
        check(!Policy.isAnimated(posed.workspaces["2"]),"saved fixed pose has no scene clock");
        var mesh=Engine.builtinMesh("cube");
        var baseOptions={spin_deg_s:0,zoom:1,tilt_deg:16,yaw_deg:0,roll_deg:0,
            light_x:-0.38,light_y:0.55,light_z:0.74};
        var baseGrid=Engine.meshGrid(mesh,40,25,12,24,0,baseOptions,[],Policy.defaultInteraction(),{x:-100000,y:-100000});
        var changedOptions=Object.assign({},baseOptions,{yaw_deg:30,roll_deg:20,light_x:0.4,light_y:0.2,light_z:0.8});
        var changedGrid=Engine.meshGrid(mesh,40,25,12,24,0,changedOptions,[],Policy.defaultInteraction(),{x:-100000,y:-100000});
        check(baseGrid.some(function(value,index){return Math.abs(value-changedGrid[index])>0.01;}),
            "pose and light controls change rendered 3D cells");
        posed.workspaces["2"].animation.options.light_x=0;
        posed.workspaces["2"].animation.options.light_y=0;
        posed.workspaces["2"].animation.options.light_z=0;
        rejects(function(){Policy.parseConfig(JSON.stringify(posed))},"zero 3D light rejected by live reload");
        var staticClick=Policy.fallbackConfig();
        staticClick.default.interaction.level="playful";
        staticClick.default.interaction.input_mode="desktop";
        staticClick.default.interaction.click="burst";
        check(Policy.isAnimated(staticClick.default) && Policy.parseConfig(JSON.stringify(staticClick)).version===3,
            "interactive still source enters motion policy");
        staticClick.default.interaction.cursor="repel";
        rejects(function(){Policy.parseConfig(JSON.stringify(staticClick))},"unsupported raster cursor rejected");
        var malformed=JSON.parse(validV2);
        malformed.workspaces["2"].grade.exposure=9;
        rejects(function(){Policy.parseConfig(JSON.stringify(malformed))},"invalid grade rejected in live reload");
        malformed=JSON.parse(validV2);
        malformed.workspaces["2"].interaction.click="ripple";
        rejects(function(){Policy.parseConfig(JSON.stringify(malformed))},"passive click rejected in live reload");
        malformed=JSON.parse(validV2);
        malformed.flows.orbit.output_slots["3"].connector="DP-1";
        rejects(function(){Policy.parseConfig(JSON.stringify(malformed))},"duplicate Flow output rejected in live reload");
        malformed=JSON.parse(validV2);
        malformed.workspaces["2"].animation.options.font_px=900;
        rejects(function(){Policy.parseConfig(JSON.stringify(malformed))},"invalid ASCII options rejected in live reload");
        var flowRect=Policy.flowCanvas(v2,"orbit",[
            {name:"DP-1",activeWorkspace:{id:2},lastIpcObject:{x:-2560,y:0,width:2560,height:1440}},
            {name:"eDP-1",activeWorkspace:{id:3},lastIpcObject:{x:0,y:360,width:1920,height:1080}}]);
        check(flowRect && flowRect.x===-2560 && flowRect.y===0 && flowRect.width===4480
            && flowRect.height===1440,"Flow canvas uses global offset rectangles");
        rejects(function(){Policy.parseConfig('{"version":2}')},"bad config rejected");
        rejects(function(){Policy.parseRuntime('{"ac":true,"locked":false,"monitors":{"DP-1":"true"}}')},"nonboolean DPMS rejected");
        rejects(function(){Policy.parseRuntime('{"ac":null,"locked":false,"monitors":{}}')},"unknown AC JSON rejected");
        var hiddenMember = {hidden: ["fullscreen"], localHidden: ["fullscreen"], held: []};
        var shownMember = {hidden: [], localHidden: [], held: []};
        var heldMember = {hidden: [], localHidden: [], held: ["workspace-animation-paused"]};
        check(Policy.flowMotion([hiddenMember, shownMember], false).runs
            && Policy.pauseReasons(shownMember, Policy.flowMotion([hiddenMember, shownMember], false)).length === 0,
            "a Flow keeps its clock while one member is hidden");
        check(!Policy.flowMotion([heldMember, shownMember], false).runs
            && Policy.pauseReasons(shownMember, Policy.flowMotion([heldMember, shownMember], false))
                .includes("flow-member-paused"),
            "a held visible member holds its whole Flow");
    }

    FloatingWindow {
        visible: true
        implicitWidth: 480
        implicitHeight: 270
        WallpaperView {
            id: view
            anchors.fill: parent
            posterPath: Qt.resolvedUrl("poster.svg").toString().replace(/^file:\/\//, "")
            animationPath: Qt.resolvedUrl("motion.gif").toString().replace(/^file:\/\//, "")
            sceneKey: "flow:validation"
            motionAllowed: false
        }
        WallpaperView {
            id: secondView
            x: 240
            width: 240
            height: 270
            posterPath: view.posterPath
            animationPath: view.animationPath
            sceneKey: view.sceneKey
            sceneTimeMs: view.sceneTimeMs
            motionAllowed: view.motionAllowed
        }
    }

    Component.onCompleted: policyChecks()
    Timer {
        id: checks
        interval: 180
        repeat: true
        running: true
        onTriggered: {
            if (root.step === 0) {
                root.check(view.posterStatus===Image.Ready,"static poster loaded");
                root.check(view.animationLoaded && !view.animationPlaying,"paused GIF holds a frame");
                root.check(secondView.animationLoaded && view.animationItem.sharedViewers===2
                    && secondView.animationItem.sharedViewers===2
                    && view.animationItem.decodedFrames===1,"Flow GIF viewers share one paused decoder");
                root.check(!view.animationItem.decoderActive && !secondView.animationItem.decoderActive,
                    "paused GIF releases its decoder");
                view.motionAllowed=true;
            } else if (root.step === 1) {
                root.check(view.animationLoaded && view.animationPlaying,"eligible GIF uses shared clock");
                root.check(view.animationItem !== null && view.animationItem.frameCount >= 2,"GIF decoder reports at least two frames");
                root.check(secondView.animationItem.currentFrame===view.animationItem.currentFrame,
                    "Flow GIF viewers display one frame index");
                root.frameSamples = [view.animationItem ? view.animationItem.currentFrame : -1];
                view.sceneTimeMs += 100;
            } else if (root.step <= 4) {
                root.frameSamples = root.frameSamples.concat([view.animationItem ? view.animationItem.currentFrame : -1]);
                view.sceneTimeMs += 100;
                if (root.step === 4) {
                    console.log("FRAME SAMPLES:", JSON.stringify(root.frameSamples));
                    root.check(root.frameSamples.every(function(frame) { return frame >= 0; })
                        && root.frameSamples.some(function(frame) { return frame !== root.frameSamples[0]; }),
                        "GIF currentFrame follows scene time");
                    view.motionAllowed=false;
                }
            } else {
                var held=view.animationItem ? view.animationItem.currentFrame : -1;
                root.check(view.animationLoaded && !view.animationPlaying && held>=0,
                    "GIF frame remains visible after pause");
                root.check(secondView.animationItem.currentFrame===held
                    && !view.animationItem.decoderActive && !secondView.animationItem.decoderActive
                    && view.animationItem.retainedBytes>0,
                    "Flow GIF holds one frame and releases decoder on pause");
                console.log("RESULT", root.passed, "passed", root.failed, "failed");
                Qt.quit();
            }
            root.step++;
        }
    }
}
