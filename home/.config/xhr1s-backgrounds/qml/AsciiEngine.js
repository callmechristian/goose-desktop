.pragma library
.import "GooseStyle.js" as Goose

// Stateless ASCII scene renderer. Every visual decision is a function of global
// canvas coordinates and the caller's time, so separate output crops agree.

function number(value, fallback, low, high) {
    var n = Number(value);
    if (!isFinite(n)) return fallback;
    return Math.max(low, Math.min(high, n));
}

function hash(a, b, c) {
    var n = Math.sin(a * 127.1 + b * 311.7 + c * 74.7) * 43758.5453123;
    return n - Math.floor(n);
}

function seedParts(options) {
    var seed=Math.floor(number(options.seed,0,0,4294967295));
    return [seed%4093,Math.floor(seed/4093)%4099,Math.floor(seed/(4093*4099))];
}

function seededHash(a,b,c,seed) { return hash(a+seed[0],b+seed[1],c+seed[2]); }

function fract(n) { return n - Math.floor(n); }
function clamp(n, a, b) { return Math.max(a, Math.min(b, n)); }
function mix(a, b, t) { return a + (b - a) * t; }

function parseColor(s, fallback) {
    if (typeof s !== "string") return fallback;
    var m = /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/.exec(s);
    if (!m) return fallback;
    var h = m[1];
    if (h.length === 3)
        return [parseInt(h[0] + h[0], 16), parseInt(h[1] + h[1], 16), parseInt(h[2] + h[2], 16)];
    return [parseInt(h.substr(0, 2), 16), parseInt(h.substr(2, 2), 16), parseInt(h.substr(4, 2), 16)];
}

function colorString(c) {
    function channel(value) { return ("0"+Math.round(clamp(value,0,255)).toString(16)).slice(-2); }
    return "#"+channel(c[0])+channel(c[1])+channel(c[2]);
}

function toLinear(c) {
    var v=clamp(c/255,0,1);
    return v<=0.04045 ? v/12.92 : Math.pow((v+0.055)/1.055,2.4);
}

function fromLinear(v) {
    var c=clamp(v,0,1);
    return 255*(c<=0.0031308 ? c*12.92 : 1.055*Math.pow(c,1/2.4)-0.055);
}

function paletteFor(scene, options, grade) {
    var defaults = [Goose.subtle,Goose.accent,Goose.text];
    var p = options.palette;
    if (typeof p === "string") {
        var named = {
            goose:[Goose.subtle,Goose.accent,Goose.text],
            ember:["#402019","#C26136","#FFE1A0"],
            amber:["#3E2A12","#B88635","#FFF0B4"],
            aurora:["#302044","#5CB4AA","#E1FFD6"],
            cyan:["#183849","#40A6C4","#DBF8FF"],
            mono:["#343B42","#A4ADB5","#FFFFFF"]
        };
        p = named[p] || null;
    }
    var shadows = (p && (p.shadow || p.shadows || p[0])) || defaults[0];
    var midtones = (p && (p.midtone || p.midtones || p[1])) || defaults[1];
    var highlights = (p && (p.highlight || p.highlights || p[2])) || defaults[2];
    return [parseColor(shadows, parseColor(defaults[0], [30, 50, 70])),
            parseColor(midtones, parseColor(defaults[1], [90, 150, 180])),
            parseColor(highlights, parseColor(defaults[2], [235, 245, 255]))];
}

function gradeColor(base, intensity, grade) {
    var shadow=parseColor(grade.shadow || grade.shadows, [0,0,0]);
    var midtone=parseColor(grade.midtone || grade.midtones, [128,128,128]);
    var highlight=parseColor(grade.highlight || grade.highlights, [255,255,255]);
    var exposure=number(grade.exposure,0,-2,2), contrast=number(grade.contrast,1,0,2);
    var saturation=number(grade.saturation,1,0,2), temperature=number(grade.temperature,0,-1,1);
    if (shadow[0]===0 && shadow[1]===0 && shadow[2]===0
            && midtone[0]===128 && midtone[1]===128 && midtone[2]===128
            && highlight[0]===255 && highlight[1]===255 && highlight[2]===255
            && exposure===0 && contrast===1 && saturation===1 && temperature===0)
        return base;
    var t=clamp(intensity,0,1), mapped=clamp((t-0.5)*contrast+0.5+exposure*0.13,0,1);
    var stops=mapped<0.5 ? [shadow,midtone] : [midtone,highlight];
    var k=mapped<0.5 ? mapped*2 : (mapped-0.5)*2;
    var neutralFrom=mapped<0.5 ? 0 : toLinear(128);
    var neutralTo=mapped<0.5 ? toLinear(128) : 1;
    var neutral=mix(neutralFrom,neutralTo,k);
    var originalNeutral=t<0.5 ? mix(0,toLinear(128),t*2)
                                : mix(toLinear(128),1,(t-0.5)*2);
    var scale=(neutral+0.02)/(originalNeutral+0.02);
    var color=[];
    for (var i=0;i<3;++i)
        color.push(clamp(toLinear(base[i])*scale+
                         mix(toLinear(stops[0][i]),toLinear(stops[1][i]),k)-neutral,0,1));
    var grey=color[0]*0.2126+color[1]*0.7152+color[2]*0.0722;
    return [fromLinear(mix(grey,color[0],saturation)+temperature*0.08),
            fromLinear(mix(grey,color[1],saturation)),
            fromLinear(mix(grey,color[2],saturation)-temperature*0.08)];
}

var shadeCache={};
var shadeCacheOrder=[];
function retainShade(key, value) {
    shadeCache[key]=value;
    shadeCacheOrder.push(key);
    if (shadeCacheOrder.length>16) delete shadeCache[shadeCacheOrder.shift()];
    return value;
}

function shadeLut(scene, options, grade) {
    var cacheKey=JSON.stringify(["scene",scene,options.palette,grade]);
    if (Object.prototype.hasOwnProperty.call(shadeCache,cacheKey)) return shadeCache[cacheKey];
    var p = paletteFor(scene, options, grade);
    var lut = [];
    for (var i = 0; i < 32; ++i) {
        var t = i / 31;
        var lo = t < 0.5 ? p[0] : p[1], hi = t < 0.5 ? p[1] : p[2];
        var k = t < 0.5 ? t * 2 : (t - 0.5) * 2;
        var r = fromLinear(mix(toLinear(lo[0]),toLinear(hi[0]),k));
        var g = fromLinear(mix(toLinear(lo[1]),toLinear(hi[1]),k));
        var b = fromLinear(mix(toLinear(lo[2]),toLinear(hi[2]),k));
        lut.push(colorString(gradeColor([r,g,b],t,grade)));
    }
    return retainShade(cacheKey,lut);
}

function loopShadeLut(colors,grade) {
    var cacheKey=JSON.stringify(["loop",colors,grade]);
    if (Object.prototype.hasOwnProperty.call(shadeCache,cacheKey)) return shadeCache[cacheKey];
    var lut=[];
    for (var pi=0;pi<colors.length;++pi) {
        var base=parseColor(colors[pi],[255,255,255]);
        for (var ti=0;ti<32;++ti) lut.push(colorString(gradeColor(base,ti/31,grade)));
    }
    return retainShade(cacheKey,lut);
}

var paletteCodeCache={};
function paletteCodeUnits(length) {
    if (paletteCodeCache[length]) return paletteCodeCache[length];
    var codes=new Array(length);
    for (var i=0;i<length;++i) codes[i]=String.fromCharCode(0xE000+i);
    paletteCodeCache[length]=codes;
    return codes;
}

var plasmaInkCache={};
function plasmaInkCodes(ramp, paletteCodes) {
    var key=ramp+":"+paletteCodes.length;
    if (Object.prototype.hasOwnProperty.call(plasmaInkCache,key)) return plasmaInkCache[key];
    var codes=new Array(ramp.length*32);
    for (var glyph=1;glyph<ramp.length;++glyph)
        for (var tone=0;tone<32;++tone)
            codes[glyph*32+tone]=ramp[glyph]+paletteCodes[tone];
    plasmaInkCache[key]=codes;
    return codes;
}

function sceneName(animation) {
    var a = animation || {};
    if (a.kind === "ascii-3d" || a.kind === "3d") return "mesh";
    if (a.kind === "ascii-file") return "file";
    var value = String(a.id || a.preset || a.name || a.scene || "starfield").toLowerCase();
    if (value.indexOf("plasma") !== -1) return "plasma";
    if (value.indexOf("rain") !== -1) return "rain";
    if (value.indexOf("ember") !== -1) return "ember";
    if (value.indexOf("flow") !== -1) return "flow";
    return "starfield";
}

// Sparse scenes light few cells, so they draw over a built-in still (a file in
// backgroundctl's assets) instead of a flat backdrop: Ember Drift over the
// GoOSe Ember landscape, Starfield over the dark aurora. "" for every other
// scene, and for one given its own background colour.
var backdropStills={"ember-drift":"goose-ember.svg",starfield:"dark-aurora.svg"};
function backdropStill(animation, grade) {
    if (!animation || animation.kind !== "ascii-preset") return "";
    if (grade && grade.background || animation.options && animation.options.background) return "";
    return Object.prototype.hasOwnProperty.call(backdropStills,animation.id) ? backdropStills[animation.id] : "";
}

function validateLoop(loop) {
    if (!loop || loop.format !== "goose-ascii-loop" || loop.version !== 1
            || !Number.isInteger(loop.cols) || !Number.isInteger(loop.rows)
            || loop.cols < 1 || loop.cols > 160 || loop.rows < 1 || loop.rows > 60
            || !Array.isArray(loop.palette) || loop.palette.length < 1 || loop.palette.length > 8
            || !Array.isArray(loop.frames) || loop.frames.length < 2 || loop.frames.length > 238)
        return null;
    var p=[], frames=[], total=0;
    for (var pi=0; pi<loop.palette.length; ++pi) {
        if (typeof loop.palette[pi] !== "string" || !/^#[0-9a-fA-F]{6}$/.test(loop.palette[pi])) return null;
        p.push(loop.palette[pi]);
    }
    for (var fi=0;fi<loop.frames.length;++fi) {
        var f=loop.frames[fi];
        if (!f || !Number.isInteger(f.duration_ms) || f.duration_ms<84 || f.duration_ms>1000
                || !Array.isArray(f.glyphs) || f.glyphs.length!==loop.rows
                || f.ink !== undefined && (!Array.isArray(f.ink) || f.ink.length!==loop.rows)) return null;
        for (var row=0;row<loop.rows;++row) {
            var chars=f.glyphs[row];
            if (typeof chars !== "string" || chars.length!==loop.cols || !/^[\x20-\x7e]*$/.test(chars)) return null;
            if (f.ink !== undefined) {
                var inks=f.ink[row];
                if (typeof inks !== "string" || inks.length!==loop.cols) return null;
                for (var col=0;col<inks.length;++col)
                    if (inks.charCodeAt(col)<48 || inks.charCodeAt(col)>=48+p.length) return null;
            }
        }
        total+=f.duration_ms;
        if (total>20000) return null;
        frames.push({duration_ms:f.duration_ms,glyphs:f.glyphs,ink:f.ink || null,end:total});
    }
    return {cols:loop.cols,rows:loop.rows,palette:p,frames:frames,totalMs:total};
}

function loopFrame(loop, time) {
    var offset=time%loop.totalMs;
    for (var i=0;i<loop.frames.length;++i)
        if (offset<loop.frames[i].end) return loop.frames[i];
    return loop.frames[loop.frames.length-1];
}

function glyphTone(glyph) {
    if (glyph === " ") return 0;
    var ramp=" .,:;irsXA253hMHGS#9B&@";
    var index=ramp.indexOf(glyph);
    return index<0 ? 0.68 : clamp(0.18+0.82*index/(ramp.length-1),0.18,1);
}

function motionRate(options) {
    // Old descriptors have speed but no motion_rate. Keep their phase unchanged.
    return number(options.motion_rate,number(options.speed,1,0,4),0,4);
}

function gridMetrics(width, height, animation, canvasWidth, canvasHeight, loop) {
    var a=animation || {}, options=a.options || {};
    var cw=Math.max(1,number(canvasWidth,width,1,16384));
    var ch=Math.max(1,number(canvasHeight,height,1,16384));
    if (a.kind === "ascii-file" && loop) {
        var fileFont=Math.max(12,Math.min(28,Math.floor(Math.min(0.9*cw/(loop.cols*0.64),
                                                             0.9*ch/(loop.rows*1.18)))));
        return {cols:loop.cols,rows:loop.rows,fontPx:fileFont,cellWidth:fileFont*0.64,
                cellHeight:fileFont*1.18,kind:"file"};
    }
    var heavy=a.kind === "ascii-3d" || a.id === "flow-field" || sceneName(a) === "plasma";
    var autoBudget=heavy ? 6000 : 10000;
    var grid=options.grid;
    if (grid === undefined) {
        // Version 2's font-derived lattice remains visually identical until
        // an editor writes an explicit version 3 grid into this descriptor.
        var legacyFont=number(options.font_px,20,8,36);
        var legacyCellWidth=legacyFont*0.64,legacyCellHeight=legacyFont*1.18;
        var legacyFactor=Math.max(1,Math.sqrt((cw*ch)/(autoBudget*legacyCellWidth*legacyCellHeight)));
        legacyCellWidth*=legacyFactor;legacyCellHeight*=legacyFactor;legacyFont*=legacyFactor;
        var legacyCols=Math.min(340,Math.ceil(cw/legacyCellWidth));
        var legacyRows=Math.min(130,Math.ceil(ch/legacyCellHeight));
        legacyCellWidth=cw/legacyCols;legacyCellHeight=ch/legacyRows;
        legacyFont=Math.min(legacyFont,legacyCellHeight*0.84,legacyCellWidth*1.45);
        return {cols:legacyCols,rows:legacyRows,fontPx:legacyFont,
                cellWidth:legacyCellWidth,cellHeight:legacyCellHeight,kind:sceneName(a),
                legacyGrid:true};
    }
    // The new lattice uses a fixed 20 px reference size. Glyph size is only
    // passed to the atlas; it cannot change the number or position of cells.
    var mode=grid && grid.mode;
    var budget=mode === "low" ? Math.floor(autoBudget/2)
              : mode === "high" ? autoBudget*2 : autoBudget;
    var cols,rows,error="";
    if (mode === "custom" && grid
            && Number.isInteger(grid.cols) && Number.isInteger(grid.rows)
            && grid.cols >= 1 && grid.cols <= 340
            && grid.rows >= 1 && grid.rows <= 130
            && grid.cols*grid.rows <= autoBudget*2) {
        cols=grid.cols;rows=grid.rows;
    } else {
        if (mode !== "auto" && mode !== "low" && mode !== "high")
            error="invalid-grid";
        var refWidth=20*0.64,refHeight=20*1.18;
        var factor=Math.max(1,Math.sqrt((cw*ch)/(budget*refWidth*refHeight)));
        cols=Math.min(340,Math.ceil(cw/(refWidth*factor)));
        rows=Math.min(130,Math.ceil(ch/(refHeight*factor)));
        // Ceil can put a grid just above its promised cell budget.
        while (cols*rows > budget && (cols > 1 || rows > 1)) {
            if (cols/rows > cw/ch * (refHeight/refWidth) && cols > 1) --cols;
            else if (rows > 1) --rows;
            else --cols;
        }
    }
    return {cols:cols,rows:rows,fontPx:number(options.font_px,20,8,48),
            cellWidth:cw/cols,cellHeight:ch/rows,kind:sceneName(a),
            legacyGrid:false,gridError:error};
}

function makeCube() {
    return {vertices:[[-1,-1,-1],[1,-1,-1],[1,1,-1],[-1,1,-1],
                      [-1,-1,1],[1,-1,1],[1,1,1],[-1,1,1]],
            faces:[[0,1,2],[0,2,3],[4,6,5],[4,7,6],[0,4,5],[0,5,1],
                   [1,5,6],[1,6,2],[2,6,7],[2,7,3],[3,7,4],[3,4,0]]};
}

function makeParametric(kind) {
    var segments = 30, rings = 16, vertices = [], faces = [];
    for (var j = 0; j <= rings; ++j) {
        var v = j / rings * Math.PI * 2;
        for (var i = 0; i <= segments; ++i) {
            var u = i / segments * Math.PI * 2;
            if (kind === "sphere") {
                var theta = j / rings * Math.PI;
                vertices.push([Math.sin(theta) * Math.cos(u), Math.cos(theta), Math.sin(theta) * Math.sin(u)]);
            } else {
                var radius = 0.72 + 0.28 * Math.cos(v);
                vertices.push([radius * Math.cos(u), 0.28 * Math.sin(v), radius * Math.sin(u)]);
            }
        }
    }
    for (var y = 0; y < rings; ++y)
        for (var x = 0; x < segments; ++x) {
            var a = y * (segments + 1) + x, b = a + segments + 1;
            faces.push([a,b,a+1], [a+1,b,b+1]);
        }
    return {vertices:vertices,faces:faces};
}

function makeGoose() {
    var vertices=[],faces=[];
    function appendShape(shape,center,scale) {
        var offset=vertices.length;
        for (var i=0;i<shape.vertices.length;++i) {
            var v=shape.vertices[i];
            vertices.push([center[0]+v[0]*scale[0],center[1]+v[1]*scale[1],center[2]+v[2]*scale[2]]);
        }
        for (var j=0;j<shape.faces.length;++j) {
            var f=shape.faces[j]; faces.push([offset+f[0],offset+f[1],offset+f[2]]);
        }
    }
    var sphere=makeParametric("sphere"),cube=makeCube();
    appendShape(sphere,[-0.22,-0.24,0],[0.84,0.48,0.43]); // body
    appendShape(sphere,[0.38,0.40,0],[0.19,0.68,0.20]);  // neck
    appendShape(sphere,[0.40,1.00,0],[0.26,0.22,0.23]);  // head
    appendShape(cube,[-0.42,-0.81,-0.17],[0.05,0.32,0.06]);
    appendShape(cube,[-0.15,-0.81,0.17],[0.05,0.32,0.06]);
    var base=vertices.length;
    vertices.push([0.61,0.94,-0.14],[0.61,0.94,0.14],[1.02,0.86,0],
                  [-0.91,-0.14,-0.25],[-0.91,-0.14,0.25],[-1.25,0.15,0]);
    faces.push([base,base+1,base+2],[base+3,base+4,base+5]);
    return {vertices:vertices,faces:faces};
}

var builtinCache={};
function builtinMesh(id) {
    var key=id === "cube" || id === "sphere" || id === "goose" ? id : "torus";
    if (!builtinCache[key])
        builtinCache[key]=key === "cube" ? makeCube()
            : key === "sphere" ? makeParametric("sphere")
            : key === "goose" ? makeGoose() : makeParametric("torus");
    return builtinCache[key];
}

function validateMesh(mesh) {
    if (!mesh || !Array.isArray(mesh.vertices) || !Array.isArray(mesh.faces) ||
        mesh.vertices.length < 3 || mesh.vertices.length > 4000 ||
        mesh.faces.length < 1 || mesh.faces.length > 8000) return null;
    var v = [], f = [];
    for (var i = 0; i < mesh.vertices.length; ++i) {
        var point = mesh.vertices[i];
        if (!Array.isArray(point) || point.length !== 3) return null;
        var p = [Number(point[0]), Number(point[1]), Number(point[2])];
        if (!isFinite(p[0]) || !isFinite(p[1]) || !isFinite(p[2]) ||
            Math.abs(p[0]) > 1e6 || Math.abs(p[1]) > 1e6 || Math.abs(p[2]) > 1e6) return null;
        v.push(p);
    }
    for (var j = 0; j < mesh.faces.length; ++j) {
        var face = mesh.faces[j];
        if (!Array.isArray(face) || face.length !== 3) return null;
        var a = face[0], b = face[1], c = face[2];
        if (!Number.isInteger(a) || !Number.isInteger(b) || !Number.isInteger(c) ||
            a < 0 || b < 0 || c < 0 || a >= v.length || b >= v.length || c >= v.length) return null;
        f.push([a,b,c]);
    }
    return {vertices:v,faces:f};
}

function normalizedMeshVertices(mesh) {
    if (mesh._gooseNormalizedVertices) return mesh._gooseNormalizedVertices;
    var min = [Infinity,Infinity,Infinity], max = [-Infinity,-Infinity,-Infinity];
    for (var i = 0; i < mesh.vertices.length; ++i)
        for (var k = 0; k < 3; ++k) {
            min[k] = Math.min(min[k], mesh.vertices[i][k]);
            max[k] = Math.max(max[k], mesh.vertices[i][k]);
        }
    var center = [(min[0]+max[0])/2,(min[1]+max[1])/2,(min[2]+max[2])/2];
    var radius = Math.max((max[0]-min[0])/2,(max[1]-min[1])/2,(max[2]-min[2])/2,0.0001);
    mesh._gooseNormalizedVertices=mesh.vertices.map(function(point) {
        return [(point[0]-center[0])/radius,(point[1]-center[1])/radius,(point[2]-center[2])/radius];
    });
    return mesh._gooseNormalizedVertices;
}

function meshGrid(mesh, cols, rows, cw, ch, time, options, impulses, interaction, pointer, effectTime) {
    effectTime=number(effectTime,time,0,1e12);
    var count = cols * rows, lit = new Float32Array(count), depth = new Float32Array(count);
    var vertices = normalizedMeshVertices(mesh);
    var spinAxis = options.spin_axis || "y";
    if (spinAxis !== "x" && spinAxis !== "y" && spinAxis !== "z"
            && spinAxis !== "xy" && spinAxis !== "xz" && spinAxis !== "yz"
            && spinAxis !== "xyz") spinAxis = "y";
    var spinRate = number(options.spin_deg_s, 18, -30, 30);
    // Preserve the original Y-spin arithmetic for existing wallpapers.
    var spin = (number(options.yaw_deg, 0, -180, 180)
        + (spinAxis === "y" ? spinRate * time / 1000 : 0)) * Math.PI / 180;
    var tilt = number(options.tilt_deg, 16, -89, 89) * Math.PI / 180;
    var roll = number(options.roll_deg, 0, -180, 180) * Math.PI / 180;
    if (interaction.level !== "off" && interaction.cursor === "tilt"
            && pointer.x >= pointer.canvasX && pointer.y >= pointer.canvasY
            && pointer.x < pointer.canvasX + cols*cw && pointer.y < pointer.canvasY + rows*ch) {
        var power = interaction.level === "subtle" ? Math.min(0.35,number(interaction.strength,0.35,0,1))
                    : number(interaction.strength,0.35,0,1);
        spin += ((pointer.x-pointer.canvasX)/(cols*cw)-0.5)*0.8*power;
        tilt += ((pointer.y-pointer.canvasY)/(rows*ch)-0.5)*0.6*power;
    }
    if (interaction.level !== "off" && interaction.level !== "none" && interaction.drag === "spin") {
        var decay = number(interaction.decay_ms,700,100,5000);
        for (var di = 0; di < impulses.length; ++di) {
            var impulse = impulses[di], age = effectTime - Number(impulse.timeMs);
            if (impulse.kind === "drag" && age >= 0 && age < decay)
                spin += number(impulse.dx, 0, -300, 300) * 0.003 * (1 - age / decay);
        }
    }
    var cy = Math.cos(spin), sy = Math.sin(spin), cx = Math.cos(tilt), sx = Math.sin(tilt);
    var cr = Math.cos(roll), sr = Math.sin(roll);
    var axisMotion = spinAxis !== "y" && spinRate !== 0 && time !== 0;
    var rotation = null;
    if (axisMotion) {
        var diagonal2 = 1 / Math.sqrt(2), diagonal3 = 1 / Math.sqrt(3);
        var axisX = spinAxis === "x" ? 1
                    : spinAxis === "xy" || spinAxis === "xz" ? diagonal2
                    : spinAxis === "xyz" ? diagonal3 : 0;
        var axisY = spinAxis === "xy" || spinAxis === "yz" ? diagonal2
                    : spinAxis === "xyz" ? diagonal3 : 0;
        var axisZ = spinAxis === "z" ? 1
                    : spinAxis === "xz" || spinAxis === "yz" ? diagonal2
                    : spinAxis === "xyz" ? diagonal3 : 0;
        var angle = spinRate * time / 1000 * Math.PI / 180;
        var sine = Math.sin(angle), cosine = Math.cos(angle), oneMinusCosine = 1 - cosine;
        var axisRotation = [
            [cosine + axisX*axisX*oneMinusCosine,
             axisX*axisY*oneMinusCosine - axisZ*sine,
             axisX*axisZ*oneMinusCosine + axisY*sine],
            [axisY*axisX*oneMinusCosine + axisZ*sine,
             cosine + axisY*axisY*oneMinusCosine,
             axisY*axisZ*oneMinusCosine - axisX*sine],
            [axisZ*axisX*oneMinusCosine - axisY*sine,
             axisZ*axisY*oneMinusCosine + axisX*sine,
             cosine + axisZ*axisZ*oneMinusCosine]
        ];
        // Compose object-space spin with the saved yaw, tilt, and roll once per frame.
        var baseRotation = [
            [cr*cy - sr*sx*sy, -sr*cx, cr*sy + sr*sx*cy],
            [sr*cy + cr*sx*sy, cr*cx, sr*sy - cr*sx*cy],
            [-cx*sy, sx, cx*cy]
        ];
        rotation = [];
        for (var ri = 0; ri < 3; ++ri) {
            rotation[ri] = [];
            for (var rj = 0; rj < 3; ++rj)
                rotation[ri][rj] = baseRotation[ri][0]*axisRotation[0][rj]
                                 + baseRotation[ri][1]*axisRotation[1][rj]
                                 + baseRotation[ri][2]*axisRotation[2][rj];
        }
    }
    var zoom = number(options.zoom, 1, 0.2, 4);
    var cellRadius = Math.min(cols * cw, rows * ch) * 0.40 * zoom;
    var projected = [], rotated = [];
    var centerX = number(options.center_x, 0.5, -0.5, 1.5) * cols * cw;
    var centerY = number(options.center_y, 0.5, -0.5, 1.5) * rows * ch;
    for (var vi = 0; vi < vertices.length; ++vi) {
        var src = vertices[vi], x=src[0], y=src[1], z=src[2];
        var rx, ry, bz;
        if (rotation) {
            rx = rotation[0][0]*x + rotation[0][1]*y + rotation[0][2]*z;
            ry = rotation[1][0]*x + rotation[1][1]*y + rotation[1][2]*z;
            bz = rotation[2][0]*x + rotation[2][1]*y + rotation[2][2]*z;
        } else {
            var ax = x*cy + z*sy, az = -x*sy + z*cy;
            var ay = y*cx - az*sx;
            bz = y*sx + az*cx;
            rx = ax*cr - ay*sr;
            ry = ax*sr + ay*cr;
        }
        var perspective = 2.8 / (3.5 - bz);
        rotated.push([rx,ry,bz]);
        projected.push([(centerX + rx*cellRadius*perspective)/cw,
                        (centerY - ry*cellRadius*perspective)/ch,bz]);
    }
    var light = [number(options.light_x, -0.38, -1, 1),
                 number(options.light_y, 0.55, -1, 1),
                 number(options.light_z, 0.74, -1, 1)];
    var lightSize = Math.sqrt(light[0]*light[0] + light[1]*light[1] + light[2]*light[2]);
    if (lightSize < 0.001) { light = [-0.38, 0.55, 0.74]; lightSize = Math.sqrt(0.38*0.38 + 0.55*0.55 + 0.74*0.74); }
    light = light.map(function(component) { return component / lightSize; });
    for (var fi = 0; fi < mesh.faces.length; ++fi) {
        var f=mesh.faces[fi], a=projected[f[0]],b=projected[f[1]],c=projected[f[2]];
        var v0=rotated[f[0]],v1=rotated[f[1]],v2=rotated[f[2]];
        var ux=v1[0]-v0[0], uy=v1[1]-v0[1], uz=v1[2]-v0[2];
        var vx=v2[0]-v0[0], vy=v2[1]-v0[1], vz=v2[2]-v0[2];
        var nx=uy*vz-uz*vy, ny=uz*vx-ux*vz, nz=ux*vy-uy*vx;
        var nl=Math.sqrt(nx*nx+ny*ny+nz*nz);
        if (nl < 1e-8) continue;
        nx/=nl; ny/=nl; nz/=nl;
        var brightness=0.27+0.70*Math.max(0,nx*light[0]+ny*light[1]+nz*light[2]);
        brightness += 0.08 * (1 - Math.abs(nz));
        var area=(b[1]-c[1])*(a[0]-c[0])+(c[0]-b[0])*(a[1]-c[1]);
        if (Math.abs(area)<1e-5) continue;
        var x0=Math.max(0,Math.floor(Math.min(a[0],b[0],c[0]))), x1=Math.min(cols-1,Math.ceil(Math.max(a[0],b[0],c[0])));
        var y0=Math.max(0,Math.floor(Math.min(a[1],b[1],c[1]))), y1=Math.min(rows-1,Math.ceil(Math.max(a[1],b[1],c[1])));
        for (var yy=y0; yy<=y1; ++yy) for (var xx=x0; xx<=x1; ++xx) {
            var px=xx+0.5, py=yy+0.5;
            var wa=((b[1]-c[1])*(px-c[0])+(c[0]-b[0])*(py-c[1]))/area;
            var wb=((c[1]-a[1])*(px-c[0])+(a[0]-c[0])*(py-c[1]))/area;
            var wc=1-wa-wb;
            if (wa < -0.001 || wb < -0.001 || wc < -0.001) continue;
            var z=wa*a[2]+wb*b[2]+wc*c[2], index=yy*cols+xx;
            if (lit[index] > 0 && z <= depth[index]) continue;
            depth[index]=z;
            lit[index]=clamp(brightness + 0.06*hash(xx,yy,7),0.12,1);
        }
    }
    return lit;
}

var recentMeshKey="", recentMeshGrid=null;
function sharedMeshGrid(mesh, id, cols, rows, cw, ch, time, options, impulses, interaction, pointer, effectTime) {
    effectTime=number(effectTime,time,0,1e12);
    var pointerKey=interaction.cursor === "tilt" ? [pointer.x,pointer.y,pointer.canvasX,pointer.canvasY] : [];
    var dragKey=interaction.drag === "spin" ? impulses.filter(function(i) {return i.kind === "drag";}) : [];
    var key=JSON.stringify([id,cols,rows,cw,ch,time,options.spin_deg_s,options.spin_axis,options.yaw_deg,
                            options.tilt_deg,options.roll_deg,options.light_x,options.light_y,options.light_z,
                            options.zoom,options.center_x,options.center_y,interaction.level,
                            interaction.strength,interaction.decay_ms,pointerKey,dragKey,
                            dragKey.length ? effectTime : 0]);
    if (key !== recentMeshKey) {
        recentMeshGrid=meshGrid(mesh,cols,rows,cw,ch,time,options,impulses,interaction,pointer,effectTime);
        recentMeshKey=key;
    }
    return recentMeshGrid;
}

var plasmaPatternNames=["classic","waves","ripple","spiral","vortex","interference",
                        "checkerboard","diamond","kaleidoscope","matrix","metaballs",
                        "moire","pulse","tunnel","warp"];
var plasmaRamps={classic:" .:-=+*#%@",dense:" .,:;irsXA253hMHGS#9B&@",
                 minimal:" .+*#@",dots:" .:oO0@"};

function glyphRamp(scene, options) {
    if (scene === "plasma") {
        var charset=typeof options.charset === "string" ? options.charset : "classic";
        return plasmaRamps[charset] || plasmaRamps.classic;
    }
    var ramp=String(options.ramp || " .:-=+*#%@");
    return ramp.length>=2 && ramp.length<=32 ? ramp : " .:-=+*#%@";
}

// The field is calculated in the full canvas grid, never in output-local
// coordinates. Every output therefore sees the same phase and crop in Flow.
function plasmaContext(cols, rows, time, options, seed) {
    options=options || {};
    seed=seed || [0,0,0];
    var pattern=String(options.pattern || "classic").toLowerCase();
    if (plasmaPatternNames.indexOf(pattern)<0) pattern="classic";
    var scale=number(options.scale,1,0.25,3);
    var complexity=Math.round(number(options.complexity,3,1,8));
    var distortion=number(options.distortion,0.5,0,1);
    var phase=time/1000*motionRate(options)*1.25
              +seed[0]*0.0031+seed[1]*0.0017+seed[2]*0.011;
    var unit=2/(Math.max(1,Math.min(cols,rows))*scale);
    var x=new Float32Array(cols),y=new Float32Array(rows);
    var warpY=new Float32Array(cols),warpX=new Float32Array(rows);
    for (var col=0;col<cols;++col) {
        x[col]=(col+0.5-cols*0.5)*unit;
        warpY[col]=distortion*0.34*Math.cos(x[col]*1.43-phase*0.41);
    }
    for (var row=0;row<rows;++row) {
        y[row]=(row+0.5-rows*0.5)*unit;
        warpX[row]=distortion*0.34*Math.sin(y[row]*1.71+phase*0.37);
    }
    return {pattern:pattern,x:x,y:y,warpX:warpX,warpY:warpY,
            phase:phase,frequency:2.4+complexity*1.05,complexity:complexity,
            density:number(options.density,0.5,0,1),contrast:number(options.contrast,1,0.5,2),
            modern:options.grid !== undefined,
            anchorCol:seed[0]%cols,anchorRow:seed[1]%rows,
            seed:seed,
            ball1x:0.58*Math.sin(phase*0.57),ball1y:0.45*Math.cos(phase*0.41),
            ball2x:0.71*Math.cos(phase*0.39+1.7),ball2y:0.57*Math.sin(phase*0.63+1.3),
            ball3x:0.52*Math.sin(phase*0.47+3.1),ball3y:0.68*Math.cos(phase*0.53+2.2)};
}

// Return a scalar so the native glyph path does not allocate a [glyph,tone]
// array for each of roughly 6,000 cells on every frame.
function plasmaCell(col, row, p) {
    var x=p.x[col]+p.warpX[row],y=p.y[row]+p.warpY[col];
    var f=p.frequency,t=p.phase,v=0,r,a,dx,dy;
    switch (p.pattern) {
    case "waves":
        v=0.66*Math.sin(f*(y+0.27*Math.sin(x*1.6+t*0.67))-t)
          +0.34*Math.sin(f*x*0.55+t*0.47);
        break;
    case "ripple":
        dx=x-0.22*Math.sin(t*0.53); dy=y+0.16*Math.cos(t*0.37);
        v=Math.sin(f*Math.sqrt(dx*dx+dy*dy)*1.5-t*1.7);
        break;
    case "spiral":
        r=Math.sqrt(x*x+y*y); a=Math.atan2(y,x);
        v=Math.sin(f*r*1.4+3*a-t*1.6);
        break;
    case "vortex":
        r=Math.sqrt(x*x+y*y); a=Math.atan2(y,x);
        v=Math.sin((3+Math.floor(p.complexity*0.7))*a-f*r*0.75+t*1.5)
          *Math.cos(r*1.1-t*0.32);
        break;
    case "interference":
        dx=x-0.75; dy=y+0.25;
        var r1=Math.sqrt(dx*dx+dy*dy);
        dx=x+0.75; dy=y-0.25;
        var r2=Math.sqrt(dx*dx+dy*dy);
        v=0.5*Math.sin(f*r1-t)+0.5*Math.sin(f*r2+t*0.93);
        break;
    case "checkerboard":
        v=Math.sin(f*x+t)*Math.sin(f*y-t*0.8);
        break;
    case "diamond":
        v=Math.sin(f*(Math.abs(x)+Math.abs(y))*1.1-t*1.5);
        break;
    case "kaleidoscope":
        r=Math.sqrt(x*x+y*y); a=Math.atan2(y,x);
        v=Math.sin(f*r+0.7*p.complexity*Math.abs(Math.sin(3*a+t*0.15))-t);
        break;
    case "matrix":
        var lane=Math.floor((x+10)*f*0.25);
        var step=Math.floor((y+t*0.45+10)*f*0.55);
        var tail=1-fract(y*0.28+t*0.13+seededHash(lane,0,3,p.seed));
        v=2*(seededHash(lane,step,17,p.seed)*0.75+tail*0.25)-1;
        break;
    case "metaballs":
        dx=x-p.ball1x;dy=y-p.ball1y;
        var field=1/(0.22+dx*dx+dy*dy);
        dx=x-p.ball2x;dy=y-p.ball2y;
        field+=1/(0.22+dx*dx+dy*dy);
        dx=x-p.ball3x;dy=y-p.ball3y;
        field+=1/(0.22+dx*dx+dy*dy);
        v=Math.sin(field*1.1-t*0.8);
        break;
    case "moire":
        v=Math.sin(f*x+t)*Math.sin(f*(x*0.94+y*0.34)+t*0.61);
        break;
    case "pulse":
        r=Math.sqrt(x*x+y*y);
        v=Math.sin(f*r-t*2.3)*(0.6+0.4*Math.cos(t*0.9));
        break;
    case "tunnel":
        r=Math.sqrt(x*x+y*y);a=Math.atan2(y,x);
        v=Math.sin(f*2.4/(r+0.22)+2*a-t*2);
        break;
    case "warp":
        v=Math.sin(f*(x+0.42*Math.sin(y*2.2+t))+t*0.6)
          *Math.cos(f*(y+0.42*Math.cos(x*2-t))-t*0.45);
        break;
    default:
        v=(Math.sin(f*x+t)+Math.sin(f*y-t*0.83)
           +Math.sin(f*(x+y)*0.72+t*0.43))/3;
    }
    var brightness=clamp((v*0.5)*p.contrast+0.5,0,1);
    if (p.modern) {
        if (p.density <= 0) return 0;
        var cutoff=1-p.density;
        if (brightness < cutoff && (col !== p.anchorCol || row !== p.anchorRow)) return 0;
        // A small floor keeps cells just above the cutoff visible in the
        // native atlas while preserving the brightness variation in the ink.
        return 0.10+0.90*clamp((brightness-cutoff)/Math.max(0.001,p.density),0,1);
    }
    // Keep the original v2 heat map until a descriptor gets an explicit grid.
    var floor=clamp(0.02+0.10*(0.5-p.density),0,0.07);
    return brightness<=floor ? 0 : 0.08+0.92*(brightness-floor)/(1-floor);
}

function flowCell(band, wave, threshold, modern, anchor) {
    if (modern) {
        if (threshold >= 1) return ["",0];
        if (band < threshold && !anchor) return ["",0];
        var intensity=clamp(0.10+Math.max(0,band-threshold)/Math.max(0.001,1-threshold)*0.60
                            +Math.max(0,wave-0.5)*0.24,0.10,1);
        return [intensity>0.72 ? "=" : intensity>0.43 ? "~" : ".",intensity];
    }
    if (band < threshold && wave < 1.18) return ["",0];
    var oldIntensity=clamp((band-threshold)/(1-threshold)*0.60
                           +Math.max(0,wave-0.5)*0.24,0,1);
    return [oldIntensity>0.72 ? "=" : oldIntensity>0.43 ? "~" : ".",oldIntensity];
}

// Ember Drift: each emitter owns a five-row bucket of a column that scrolls
// upward and wraps after its last row. Its ember is one glyph on the row
// nearest its position and a dimmer tail on the row below. Positions stay
// 0.5-3.5 rows into the bucket (in the last, partial bucket, at least 1.5 rows
// before the wrap), so head and tail never cross into a neighbouring bucket
// (which would hide or split the ember) and two heads are always two or more
// rows apart. A bucket too short for an ember has none.
var emberTail="'";
var emberTailDim=0.35;
function emberTarget(hash, bucket, rows) {
    var high=Math.min(3.5,rows-bucket*5-1.5);
    return high>0.5 ? 0.5+hash*(high-0.5) : -1e9;
}

function presetCell(scene, col, row, cols, rows, time, options, seed, plasma) {
    seed=seed || [0,0,0];
    var sec=time/1000;
    var modern=options.grid !== undefined,rate=motionRate(options);
    if (scene === "plasma")
        return ["",plasmaCell(col,row,plasma || plasmaContext(cols,rows,time,options,seed))];
    if (scene === "rain") {
        var densityRain=number(options.density,0.5,0,1);
        if (modern && (densityRain <= 0 ||
                (seededHash(col,0,15,seed) >= densityRain && col !== seed[0]%cols)))
            return ["",0];
        var fall=3 + seededHash(col,0,1,seed)*8;
        var head=modern
            ? fract(seededHash(col,0,2,seed)+(sec*rate*fall)/Math.max(1,rows))*rows
            : fract(seededHash(col,0,2,seed)+(sec*rate*fall)/Math.max(1,rows+14))*(rows+14)-7;
        var distance=head-row;
        if (distance < 0 || distance > 13) return ["",0];
        var tick=Math.floor(sec*(modern ? rate : 1)*12);
        var chars="0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ#$%&*+";
        var charIndex=Math.floor(seededHash(col,row,tick,seed)*chars.length);
        return [chars[charIndex], clamp(1-distance/14,0.12,1) * (distance<1 ? 1 : 0.77)];
    }
    if (scene === "ember") {
        if (modern) {
            var coverage=number(options.density,0.23,0,1);
            if (coverage <= 0) return ["",0];
            var shift=fract((sec*rate*(0.35+seededHash(col,0,4,seed)*0.7))/rows)*rows;
            var shifted=row+shift;
            if (shifted >= rows) shifted-=rows;
            var sourceBucket=Math.floor(shifted/5);
            var sourceChance=seededHash(col,sourceBucket,3,seed);
            if (sourceChance >= coverage
                    && (col !== seed[0]%cols || sourceBucket !== 0)) return ["",0];
            var emberOffset=shifted-sourceBucket*5-emberTarget(seededHash(col,sourceBucket,4,seed),sourceBucket,rows);
            if (emberOffset < -0.5 || emberOffset >= 1.5) return ["",0];
            var emberTone=0.25+seededHash(col,sourceBucket,6,seed)*0.65;
            if (emberOffset < 0.5)
                return [seededHash(col,sourceBucket,5,seed)>0.72 ? "*" : ".",emberTone];
            return [emberTail,emberTone-emberTailDim];
        }
        var density=number(options.density,0.23,0.02,0.9);
        var bucket=Math.floor(row/5);
        var n=seededHash(col,bucket,3,seed);
        if (n > density) return ["",0];
        var drift=sec*rate*(0.35+n*0.7);
        var phase=fract(seededHash(col,bucket,4,seed)+drift/Math.max(1,rows));
        var target=Math.floor((1-phase)*rows);
        var dist=Math.abs(row-target);
        if (dist > 1) return ["",0];
        return [seededHash(col,bucket,5,seed)>0.72 ? "*" : ".", clamp(0.25+seededHash(col,bucket,6,seed)*0.65-dist*0.2,0,1)];
    }
    if (scene === "flow") {
        var u=col/Math.max(1,cols), v=row/Math.max(1,rows);
        var phaseSeed=seed[0]*0.013+seed[1]*0.007;
        var otherSec=modern ? sec*rate : sec;
        var wave=Math.sin(u*20+v*8-sec*rate*1.3+phaseSeed)
                +Math.sin(v*19-u*7+otherSec*0.8+phaseSeed*0.6);
        var band=Math.abs(Math.sin((v+0.10*Math.sin(u*9+otherSec*0.3+phaseSeed))*22-u*7-otherSec*0.9));
        var threshold=modern ? 1-number(options.density,0.25,0,1)
                      : 0.83-number(options.density,0.25,0.02,0.9)*0.75;
        return flowCell(band,wave,threshold,modern,
                        col===seed[0]%cols && row===seed[1]%rows);
    }
    // Sparse starfield with fixed identities and subtly changing brightness.
    var densityStar=modern ? number(options.density,0.07,0,1)
                    : number(options.density,0.07,0.005,0.5);
    if (modern && densityStar <= 0) return ["",0];
    var chance=seededHash(col,row,11,seed);
    if (chance > densityStar && (!modern || col !== seed[0]%cols || row !== seed[1]%rows))
        return ["",0];
    var twinkle=0.72+0.28*Math.sin(sec*(modern ? rate : 1)
                                  *(0.6+seededHash(col,row,12,seed)*1.8)
                                  +seededHash(col,row,13,seed)*6.283);
    var bright=(0.35+0.65*seededHash(col,row,14,seed))*twinkle;
    return [bright>0.75 ? "*" : bright>0.5 ? "+" : ".",bright];
}

// The Flow Field's phases separate into row and column terms. Precomputing
// their sine/cosine pairs keeps the full wave shape without four trig calls
// for every cell on every frame.
function flowTables(cols, rows, time, options, seed) {
    var sec=time/1000, speed=motionRate(options),modern=options.grid !== undefined;
    var otherSec=modern ? sec*speed : sec;
    var phaseSeed=seed[0]*0.013+seed[1]*0.007;
    var columns=new Array(cols), lines=new Array(rows);
    for (var col=0;col<cols;++col) {
        var u=col/Math.max(1,cols);
        var a=u*20-sec*speed*1.3+phaseSeed;
        var b=-u*7+otherSec*0.8+phaseSeed*0.6;
        var c=0.10*Math.sin(u*9+otherSec*0.3+phaseSeed)*22-u*7-otherSec*0.9;
        columns[col]=[Math.sin(a),Math.cos(a),Math.sin(b),Math.cos(b),
                      Math.sin(c),Math.cos(c)];
    }
    for (var row=0;row<rows;++row) {
        var v=row/Math.max(1,rows), x=v*8, y=v*19, z=v*22;
        lines[row]=[Math.sin(x),Math.cos(x),Math.sin(y),Math.cos(y),
                    Math.sin(z),Math.cos(z)];
    }
    return {columns:columns,lines:lines,modern:modern,
            anchorCol:seed[0]%cols,anchorRow:seed[1]%rows,
            threshold:modern ? 1-number(options.density,0.25,0,1)
                      : 0.83-number(options.density,0.25,0.02,0.9)*0.75};
}

var staticSceneCache={},staticSceneOrder=[];
function staticSceneTables(scene, cols, rows, seed) {
    var key=JSON.stringify([scene,cols,rows,seed]);
    if (Object.prototype.hasOwnProperty.call(staticSceneCache,key)) return staticSceneCache[key];
    var table={};
    if (scene === "rain") {
        table.chance=new Float64Array(cols);
        table.headSeed=new Float64Array(cols);
        table.fall=new Float64Array(cols);
        for (var rainCol=0;rainCol<cols;++rainCol) {
            table.chance[rainCol]=seededHash(rainCol,0,15,seed);
            table.headSeed[rainCol]=seededHash(rainCol,0,2,seed);
            table.fall[rainCol]=3+seededHash(rainCol,0,1,seed)*8;
        }
    } else if (scene === "ember") {
        table.bucketCount=Math.ceil(rows/5);
        table.drift=new Float64Array(cols);
        table.chance=new Float64Array(cols*table.bucketCount);
        table.target=new Float64Array(cols*table.bucketCount);
        table.tone=new Float64Array(cols*table.bucketCount);
        table.glyph=new Uint8Array(cols*table.bucketCount);
        for (var emberCol=0;emberCol<cols;++emberCol) {
            table.drift[emberCol]=0.35+seededHash(emberCol,0,4,seed)*0.7;
            for (var bucket=0;bucket<table.bucketCount;++bucket) {
                var emitter=emberCol*table.bucketCount+bucket;
                table.chance[emitter]=seededHash(emberCol,bucket,3,seed);
                table.target[emitter]=emberTarget(seededHash(emberCol,bucket,4,seed),bucket,rows);
                table.tone[emitter]=seededHash(emberCol,bucket,6,seed);
                table.glyph[emitter]=seededHash(emberCol,bucket,5,seed)>0.72 ? 1 : 0;
            }
        }
    } else if (scene === "starfield") {
        var count=cols*rows;
        table.chance=new Float64Array(count);
        table.frequency=new Float64Array(count);
        table.phase=new Float64Array(count);
        table.base=new Float64Array(count);
        for (var starRow=0;starRow<rows;++starRow)
            for (var starCol=0;starCol<cols;++starCol) {
                var index=starRow*cols+starCol;
                table.chance[index]=seededHash(starCol,starRow,11,seed);
                table.frequency[index]=0.6+seededHash(starCol,starRow,12,seed)*1.8;
                table.phase[index]=seededHash(starCol,starRow,13,seed)*6.283;
                table.base[index]=0.35+0.65*seededHash(starCol,starRow,14,seed);
            }
    }
    staticSceneCache[key]=table;
    staticSceneOrder.push(key);
    if (staticSceneOrder.length>4) delete staticSceneCache[staticSceneOrder.shift()];
    return table;
}

function interactionAt(x, y, cursorX, cursorY, impulses, time, settings) {
    var dx=0,dy=0,boost=0;
    var level=settings.level || (settings.enabled === false ? "off" : "subtle");
    if (level === "off" || level === "none") return [0,0,0];
    var strength=number(settings.strength,0.35,0,1);
    if (level === "subtle") strength=Math.min(strength,0.35);
    var radius=number(settings.radius,110,16,800);
    var decay=number(settings.decay_ms,700,100,5000);
    var cursorMode=settings.cursor || "repel", clickMode=settings.click || "ripple", dragMode=settings.drag || "trail";
    var mx=x-cursorX,my=y-cursorY,d=Math.sqrt(mx*mx+my*my);
    if (cursorMode !== "none" && cursorMode !== "trail" && d < radius && d > 0.001) {
        var influence=(1-d/radius)*(1-d/radius)*strength;
        if (cursorMode === "repel" || cursorMode === "attract") {
            var direction=cursorMode === "attract" ? -1 : 1;
            dx += mx/d*influence*18*direction;
            dy += my/d*influence*18*direction;
        }
        boost += influence*(cursorMode === "light" ? 0.8 : 0.35);
    }
    for (var i=0;i<impulses.length && i<72;++i) {
        var imp=impulses[i], age=time-Number(imp.timeMs);
        if (!isFinite(age) || age<0 || age>decay) continue;
        var ix=x-Number(imp.x),iy=y-Number(imp.y);
        if (Math.abs(ix)>radius+35 || Math.abs(iy)>radius+35) continue;
        var dist=Math.sqrt(ix*ix+iy*iy);
        if (!isFinite(dist)) continue;
        if (imp.kind === "drag" && dragMode === "trail"
                || imp.kind === "cursor" && cursorMode === "trail") {
            var trail=Math.max(0,1-dist/Math.min(radius,90))*(1-age/decay)*strength;
            boost+=trail*0.55;
            if (dist>0.001) {dx+=ix/dist*trail*5;dy+=iy/dist*trail*5;}
        } else if (imp.kind === "click" && clickMode !== "none") {
            var wave=clickMode === "burst"
                ? Math.max(0,1-dist/radius)*(1-age/decay)
                : Math.max(0,1-Math.abs(dist-age*(radius/decay))/Math.max(12,radius*0.17))*(1-age/decay);
            var ripple=wave*strength;
            boost+=ripple*0.9;
            if (dist>0.001) {dx+=ix/dist*ripple*14;dy+=iy/dist*ripple*14;}
        }
    }
    return [clamp(dx,-24,24),clamp(dy,-24,24),clamp(boost,0,1)];
}

function paint(ctx, width, height, state) {
    if (width <= 0 || height <= 0) return;
    var animation=state.animation || {}, options=animation.options || {}, grade=state.grade || {};
    var scene=sceneName(animation);
    ctx.clearRect(0,0,width,height);
    // A missing prepared source leaves the caller's poster visible.
    if (scene === "file" && !state.loop) return;
    if (scene === "mesh" && animation.model && animation.model.kind === "prepared" && !state.mesh) return;
    var bg=grade.background || options.background || Goose.background;
    ctx.fillStyle=bg;
    ctx.fillRect(0,0,width,height);
    var canvasWidth=Math.max(1,number(state.canvasWidth,width,1,16384));
    var canvasHeight=Math.max(1,number(state.canvasHeight,height,1,16384));
    var metrics=gridMetrics(width,height,animation,canvasWidth,canvasHeight,state.loop);
    var fontPx=metrics.fontPx,cellW=metrics.cellWidth,cellH=metrics.cellHeight;
    var cols=metrics.cols,rows=metrics.rows;
    var ox=number(state.outputX,0,-16384,16384),oy=number(state.outputY,0,-16384,16384);
    var cx=number(state.canvasX,ox,-16384,16384),cy=number(state.canvasY,oy,-16384,16384);
    var gridX=scene === "file" ? cx+(canvasWidth-cols*cellW)/2 : cx;
    var gridY=scene === "file" ? cy+(canvasHeight-rows*cellH)/2 : cy;
    var col0=clamp(Math.floor((ox-gridX)/cellW)-3,0,cols-1);
    var col1=clamp(Math.ceil((ox+width-gridX)/cellW)+3,0,cols-1);
    var row0=clamp(Math.floor((oy-gridY)/cellH)-3,0,rows-1);
    var row1=clamp(Math.ceil((oy+height-gridY)/cellH)+3,0,rows-1);
    var time=number(state.timeMs,0,0,1e12);
    var effectTime=number(state.effectTimeMs,time,0,1e12);
    var seed=seedParts(options);
    var lut=shadeLut(scene,options,grade);
    var glow=number(grade.glow,0,0,1);
    var frame=scene === "file" ? loopFrame(state.loop,time) : null;
    var fileLuts=[];
    if (frame) for (var pi=0;pi<state.loop.palette.length;++pi) {
        var base=parseColor(state.loop.palette[pi],[255,255,255]), colors=[];
        for (var ti=0;ti<32;++ti) colors.push(colorString(gradeColor(base,ti/31,grade)));
        fileLuts.push(colors);
    }
    var ramp=glyphRamp(scene,options);
    var mesh=null, grid=null, plasma=scene === "plasma"
        ? plasmaContext(cols,rows,time,options,seed) : null;
    if (scene === "mesh") {
        mesh=state.mesh || builtinMesh((animation.model && animation.model.id) || animation.id || "torus");
        var meshId=animation.model && animation.model.kind === "prepared"
            ? animation.model.path : (animation.model && animation.model.id) || animation.id || "torus";
        grid=sharedMeshGrid(mesh,meshId,cols,rows,cellW,cellH,time,options,state.impulses || [],
                            state.interaction || {},
                            {x:state.cursorX,y:state.cursorY,canvasX:cx,canvasY:cy},effectTime);
    }
    ctx.textBaseline="middle";
    ctx.textAlign="center";
    ctx.font=Math.max(8,Math.floor(fontPx))+"px monospace";
    ctx.shadowBlur=0;
    var cursorX=number(state.cursorX,-1e9,-1e9,1e9),cursorY=number(state.cursorY,-1e9,-1e9,1e9);
    var impulses=Array.isArray(state.impulses) ? state.impulses : [];
    var settings=state.interaction || {};
    for (var row=row0;row<=row1;++row) for (var col=col0;col<=col1;++col) {
        var gx=gridX+(col+0.5)*cellW,gy=gridY+(row+0.5)*cellH;
        var cell=scene === "mesh" ? ["",grid[row*cols+col]]
                : frame ? [frame.glyphs[row].charAt(col),glyphTone(frame.glyphs[row].charAt(col))]
                : presetCell(scene,col,row,cols,rows,time,options,seed,plasma);
        var intensity=cell[1];
        var effect=interactionAt(gx,gy,cursorX,cursorY,impulses,effectTime,settings);
        if (intensity <= 0 && effect[2] <= 0.07) continue;
        intensity=clamp(intensity+effect[2],0,1);
        var glyph=cell[0];
        if (scene === "mesh" || glyph === "")
            glyph=ramp[Math.max(1,Math.min(ramp.length-1,Math.floor(intensity*(ramp.length-1))))];
        if (glyph === " ") continue;
        var shadeIndex=Math.min(31,Math.floor(intensity*31));
        var inkIndex=frame && frame.ink ? Number(frame.ink[row].charAt(col)) : 0;
        ctx.fillStyle=frame ? fileLuts[inkIndex][shadeIndex] : lut[shadeIndex];
        ctx.shadowBlur=intensity>0.7 ? glow*fontPx*0.7 : 0;
        ctx.shadowColor=ctx.fillStyle;
        ctx.fillText(glyph,gx-ox+effect[0],gy-oy+effect[1]);
    }
}

// Prototype data path for Qt Quick's native glyph atlas: one Text item per row.
// It intentionally uses one ink color per row; per-cell ink and displacement
// require a dedicated scene-graph geometry item before this can replace Canvas.
function textRows(width, height, state) {
    var animation=state.animation || {},options=animation.options || {},grade=state.grade || {};
    var scene=sceneName(animation),metrics=gridMetrics(width,height,animation,state.canvasWidth,state.canvasHeight,state.loop);
    if (scene === "file" && !state.loop) return {metrics:metrics,lines:[]};
    if (scene === "mesh" && animation.model && animation.model.kind === "prepared" && !state.mesh)
        return {metrics:metrics,lines:[]};
    var cols=metrics.cols,rows=metrics.rows,cellW=metrics.cellWidth,cellH=metrics.cellHeight;
    var cx=number(state.canvasX,0,-16384,16384),cy=number(state.canvasY,0,-16384,16384);
    var gx=scene === "file" ? cx+(state.canvasWidth-cols*cellW)/2 : cx;
    var gy=scene === "file" ? cy+(state.canvasHeight-rows*cellH)/2 : cy;
    var time=number(state.timeMs,0,0,1e12),effectTime=number(state.effectTimeMs,time,0,1e12);
    var grid=null,frame=null,seed=seedParts(options);
    if (scene === "mesh") {
        var mesh=state.mesh || builtinMesh((animation.model && animation.model.id) || animation.id || "torus");
        var meshId=animation.model && animation.model.kind === "prepared" ? animation.model.path
                   : (animation.model && animation.model.id) || animation.id || "torus";
        grid=sharedMeshGrid(mesh,meshId,cols,rows,cellW,cellH,time,options,state.impulses || [],
                            state.interaction || {},{x:state.cursorX,y:state.cursorY,canvasX:cx,canvasY:cy},effectTime);
    } else if (scene === "file") frame=loopFrame(state.loop,time);
    var lut=shadeLut(scene,options,grade),ramp=glyphRamp(scene,options);
    var plasma=scene === "plasma" ? plasmaContext(cols,rows,time,options,seed) : null;
    var lines=[],impulses=Array.isArray(state.impulses) ? state.impulses : [];
    for (var row=0;row<rows;++row) {
        var chars="",sum=0,count=0;
        for (var col=0;col<cols;++col) {
            var cell=scene === "mesh" ? ["",grid[row*cols+col]]
                    : frame ? [frame.glyphs[row].charAt(col),glyphTone(frame.glyphs[row].charAt(col))]
                    : presetCell(scene,col,row,cols,rows,time,options,seed,plasma);
            var px=gx+(col+0.5)*cellW,py=gy+(row+0.5)*cellH;
            var effect=interactionAt(px,py,state.cursorX,state.cursorY,impulses,effectTime,state.interaction || {});
            var intensity=clamp(cell[1]+effect[2],0,1),glyph=cell[0];
            if (intensity<=0.07) glyph=" ";
            else if (scene === "mesh" || glyph === "")
                glyph=ramp[Math.max(1,Math.min(ramp.length-1,Math.floor(intensity*(ramp.length-1))))];
            if (glyph !== " ") {sum+=intensity;count++;}
            chars+=glyph;
        }
        lines.push({text:chars,color:lut[Math.floor(clamp(count ? sum/count : 0.5,0,1)*31)]});
    }
    return {metrics:metrics,originX:gx,originY:gy,lines:lines};
}

var recentCellFrameKey="", recentCellFrame=null;
function frameCells(width, height, state) {
    var animation=state.animation || {},options=animation.options || {},grade=state.grade || {};
    var scene=sceneName(animation),metrics=gridMetrics(width,height,animation,state.canvasWidth,state.canvasHeight,state.loop);
    if (scene === "file" && !state.loop
            || scene === "mesh" && animation.model && animation.model.kind === "prepared" && !state.mesh)
        return {loaded:false,metrics:metrics,frame:"",offsets:"",palette:[],originX:state.canvasX,originY:state.canvasY};
    var time=number(state.timeMs,0,0,1e12),effectTime=number(state.effectTimeMs,time,0,1e12);
    var impulses=Array.isArray(state.impulses)?state.impulses:[];
    var timedEffects=impulses.length && (state.interaction || {}).level !== "off";
    var key=JSON.stringify([animation,grade,state.interaction,time,timedEffects ? effectTime : 0,
                            state.canvasX,state.canvasY,
                            state.canvasWidth,state.canvasHeight,state.cursorX,state.cursorY,impulses]);
    if (key === recentCellFrameKey && recentCellFrame) return recentCellFrame;
    var cols=metrics.cols,rows=metrics.rows,cellW=metrics.cellWidth,cellH=metrics.cellHeight,seed=seedParts(options);
    var cx=number(state.canvasX,0,-16384,16384),cy=number(state.canvasY,0,-16384,16384);
    var originX=scene === "file" ? cx+(state.canvasWidth-cols*cellW)/2 : cx;
    var originY=scene === "file" ? cy+(state.canvasHeight-rows*cellH)/2 : cy;
    var palette=shadeLut(scene,options,grade),grid=null,frame=null;
    if (scene === "mesh") {
        var mesh=state.mesh || builtinMesh((animation.model && animation.model.id) || animation.id || "torus");
        var meshId=animation.model && animation.model.kind === "prepared" ? animation.model.path
                   : (animation.model && animation.model.id) || animation.id || "torus";
        grid=sharedMeshGrid(mesh,meshId,cols,rows,cellW,cellH,time,options,impulses,
                            state.interaction || {},{x:state.cursorX,y:state.cursorY,canvasX:cx,canvasY:cy},effectTime);
    } else if (scene === "file") {
        frame=loopFrame(state.loop,time);
        palette=loopShadeLut(state.loop.palette,grade);
    }
    var flow=scene === "flow" ? flowTables(cols,rows,time,options,seed) : null;
    var plasma=scene === "plasma" ? plasmaContext(cols,rows,time,options,seed) : null;
    var modern=options.grid !== undefined;
    var fast=(modern && (scene === "rain" || scene === "ember" || scene === "starfield"))
        ? staticSceneTables(scene,cols,rows,seed) : null;
    var fallbackCoverage=scene === "ember" ? 0.23 : scene === "starfield" ? 0.07 : 0.5;
    var sec=time/1000,rate=motionRate(options);
    var coverage=number(options.density,fallbackCoverage,0,1);
    var rainHeads=null,rainTick=0,emberShifts=null;
    if (fast && scene === "rain") {
        rainHeads=new Float64Array(cols);
        rainTick=Math.floor(sec*rate*12);
        for (var rainCol=0;rainCol<cols;++rainCol)
            rainHeads[rainCol]=fract(fast.headSeed[rainCol]
                +(sec*rate*fast.fall[rainCol])/Math.max(1,rows))*rows;
    } else if (fast && scene === "ember") {
        emberShifts=new Float64Array(cols);
        for (var emberCol=0;emberCol<cols;++emberCol)
            emberShifts[emberCol]=fract((sec*rate*fast.drift[emberCol])/rows)*rows;
    }
    var ramp=glyphRamp(scene,options);
    var count=cols*rows, inkParts=new Array(count),offsetParts=null,hasOffset=false;
    var interaction=state.interaction || {},interactionActive=interaction.level !== "off";
    if (interactionActive) offsetParts=new Array(count);
    var paletteCodes=paletteCodeUnits(palette.length);
    if (plasma && !interactionActive) {
        // The common passive Plasma case needs only its scalar field and a
        // glyph/tone lookup. Avoid per-cell interaction and source dispatch.
        var encoded=plasmaInkCodes(ramp,paletteCodes);
        var blank=" "+paletteCodes[0];
        var classic=plasma.pattern === "classic";
        var legacyFloor=plasma.modern ? 0 : clamp(0.02+0.10*(0.5-plasma.density),0,0.07);
        var modernCutoff=plasma.modern ? 1-plasma.density : 0;
        for (var plasmaRow=0;plasmaRow<rows;++plasmaRow)
            for (var plasmaCol=0;plasmaCol<cols;++plasmaCol) {
                var plasmaTone;
                if (classic) {
                    var px=plasma.x[plasmaCol]+plasma.warpX[plasmaRow];
                    var py=plasma.y[plasmaRow]+plasma.warpY[plasmaCol];
                    var phase=plasma.phase,frequency=plasma.frequency;
                    var wave=(Math.sin(frequency*px+phase)
                             +Math.sin(frequency*py-phase*0.83)
                             +Math.sin(frequency*(px+py)*0.72+phase*0.43))/3;
                    var brightness=(wave*0.5)*plasma.contrast+0.5;
                    if (plasma.contrast>1) brightness=clamp(brightness,0,1);
                    if (plasma.modern) {
                        if (plasma.density<=0 || brightness<modernCutoff
                                && (plasmaCol!==plasma.anchorCol || plasmaRow!==plasma.anchorRow))
                            plasmaTone=0;
                        else plasmaTone=0.10+0.90*clamp((brightness-modernCutoff)
                                              /Math.max(0.001,plasma.density),0,1);
                    } else {
                        plasmaTone=brightness<=legacyFloor ? 0
                            : 0.08+0.92*(brightness-legacyFloor)/(1-legacyFloor);
                    }
                } else plasmaTone=plasmaCell(plasmaCol,plasmaRow,plasma);
                if (plasmaTone<=0.07) inkParts[plasmaRow*cols+plasmaCol]=blank;
                else {
                    var shade=Math.min(31,Math.floor(plasmaTone*31));
                    var rampIndex=Math.max(1,Math.min(ramp.length-1,
                                          Math.floor(plasmaTone*(ramp.length-1))));
                    inkParts[plasmaRow*cols+plasmaCol]=encoded[rampIndex*32+shade];
                }
            }
        recentCellFrame={loaded:true,metrics:metrics,frame:inkParts.join(""),offsets:"",
                         palette:palette,originX:originX,originY:originY};
        recentCellFrameKey=key;
        return recentCellFrame;
    }
    for (var row=0;row<rows;++row) for (var col=0;col<cols;++col) {
        var index=row*cols+col;
        var glyph="",intensity=0;
        if (scene === "mesh") intensity=grid[index];
        else if (plasma) intensity=plasmaCell(col,row,plasma);
        else if (frame) {
            glyph=frame.glyphs[row].charAt(col);
            intensity=glyphTone(glyph);
        } else if (fast && scene === "rain") {
            if (coverage > 0 && (fast.chance[col] < coverage || col === seed[0]%cols)) {
                var distance=rainHeads[col]-row;
                if (distance >= 0 && distance <= 13) {
                    var chars="0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ#$%&*+";
                    glyph=chars[Math.floor(seededHash(col,row,rainTick,seed)*chars.length)];
                    intensity=clamp(1-distance/14,0.12,1)*(distance<1 ? 1 : 0.77);
                }
            }
        } else if (fast && scene === "ember") {
            if (coverage > 0) {
                var shifted=row+emberShifts[col];
                if (shifted >= rows) shifted-=rows;
                var bucket=Math.floor(shifted/5);
                var emitter=col*fast.bucketCount+bucket;
                if (fast.chance[emitter] < coverage || col === seed[0]%cols && bucket === 0) {
                    var emberOffset=shifted-bucket*5-fast.target[emitter];
                    if (emberOffset >= -0.5 && emberOffset < 1.5) {
                        var emberTone=0.25+fast.tone[emitter]*0.65;
                        if (emberOffset < 0.5) {
                            intensity=emberTone;
                            glyph=fast.glyph[emitter] ? "*" : ".";
                        } else {
                            intensity=emberTone-emberTailDim;
                            glyph=emberTail;
                        }
                    }
                }
            }
        } else if (fast && scene === "starfield") {
            if (coverage > 0 && (fast.chance[index] <= coverage
                    || col === seed[0]%cols && row === seed[1]%rows)) {
                var twinkle=0.72+0.28*Math.sin(sec*rate*fast.frequency[index]+fast.phase[index]);
                intensity=fast.base[index]*twinkle;
                glyph=intensity>0.75 ? "*" : intensity>0.5 ? "+" : ".";
            }
        } else if (flow) {
            var fc=flow.columns[col],fr=flow.lines[row];
            var wave=fc[0]*fr[1]+fc[1]*fr[0]+fc[2]*fr[3]+fc[3]*fr[2];
            var band=Math.abs(fc[4]*fr[5]+fc[5]*fr[4]);
            var flowValue=flowCell(band,wave,flow.threshold,flow.modern,
                                   col===flow.anchorCol && row===flow.anchorRow);
            glyph=flowValue[0]; intensity=flowValue[1];
        } else {
            var cell=presetCell(scene,col,row,cols,rows,time,options,seed);
            glyph=cell[0]; intensity=cell[1];
        }
        var effect=interactionActive
            ? interactionAt(originX+(col+0.5)*cellW,originY+(row+0.5)*cellH,
                            state.cursorX,state.cursorY,impulses,effectTime,interaction)
            : null;
        intensity=clamp(intensity+(effect ? effect[2] : 0),0,1);
        if (intensity<=0.07) glyph=" ";
        else if (scene === "mesh" || glyph === "")
            glyph=ramp[Math.max(1,Math.min(ramp.length-1,Math.floor(intensity*(ramp.length-1))))];
        // Native atlas cell encoding: glyph + U+E000..E0FF palette index.
        var tone=Math.min(31,Math.floor(intensity*31));
        var inkIndex=frame && frame.ink ? Number(frame.ink[row].charAt(col)) : 0;
        inkParts[index]=glyph+paletteCodes[inkIndex*32+tone];
        if (effect) {
            var dx=clamp(Math.round(effect[0]),-128,127),dy=clamp(Math.round(effect[1]),-128,127);
            if (dx!==0 || dy!==0) {
                hasOffset=true;
                offsetParts[index]=String.fromCharCode(0xE000+128+dx,0xE000+128+dy);
            }
        }
    }
    var offsets="";
    if (hasOffset) {
        var zeroPair=String.fromCharCode(0xE000+128,0xE000+128);
        for (var oi=0;oi<count;++oi) if (!offsetParts[oi]) offsetParts[oi]=zeroPair;
        offsets=offsetParts.join("");
    }
    recentCellFrame={loaded:true,metrics:metrics,frame:inkParts.join(""),offsets:offsets,
                     palette:palette,originX:originX,originY:originY};
    recentCellFrameKey=key;
    return recentCellFrame;
}
