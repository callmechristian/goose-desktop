import "."
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"

// Settings > Displays: drag screens on a stage to arrange them, align their
// heights, then apply; a preview reverts by itself unless you keep it.
// Marks in the gaps between screens show where the pointer crosses (Ember
// while you drag).
ColumnLayout {
 id: root
 property bool active: false
 property bool testing: false
 property bool busy: false
 property var displays: []
 property var pending: null
 property var draft: []
 property int selected: 0
 property bool dirty: false
 property string error: ""
 property int secondsLeft: 0
 property int pendingTotal: 0
 property real dragStartY: 0
 property real dragStartX: 0
 property real dragStartPointerY: 0
 property real dragStartPointerX: 0
 property real dragZoom: 1
 property int draggingIndex: -1
 property real previewX: 0
 property real previewY: 0
 // Layout, from Settings: the shared width of trailing controls, and narrow rows.
 property real controlWidth: GooseMetrics.px(300)
 property bool compact: false
 readonly property real stagePad: Theme.s6
 readonly property bool canEdit: !busy && !pending && draft.length > 1
 readonly property real minX: draft.length ? Math.min(...draft.map(d=>d.x)) : 0
 readonly property real minY: draft.length ? Math.min(...draft.map(d=>d.y)) : 0
 readonly property real maxX: draft.length ? Math.max(...draft.map(d=>d.x+d.logicalWidth)) : 1
 readonly property real maxY: draft.length ? Math.max(...draft.map(d=>d.y+d.logicalHeight)) : 1
 readonly property real zoom: Math.max(0.01,Math.min((stage.width-2*stagePad)/Math.max(1,maxX-minX),(stage.height-2*stagePad)/Math.max(1,maxY-minY)))
 readonly property var chosen: selected >= 0 && selected < draft.length ? draft[selected] : null
 // The arrangement is centred on the stage (drags work in pointer deltas, so the origin is free).
 readonly property real originX: Math.round((stage.width - (maxX - minX) * zoom) / 2)
 readonly property real originY: Math.round((stage.height - (maxY - minY) * zoom) / 2)
 readonly property var reference: draft.length ? draft[leftmostIndex(draft)] : null
 readonly property bool referenceSelected: draft.length > 0 && selected === leftmostIndex(draft)
 // Which preset the selected screen matches now ("" for a custom height).
 readonly property string alignment: {
  if (!chosen || !reference || referenceSelected) return ""
  if (chosen.y === reference.y) return "top"
  if (chosen.y === reference.y + Math.round((reference.logicalHeight - chosen.logicalHeight) / 2)) return "center"
  if (chosen.y === reference.y + reference.logicalHeight - chosen.logicalHeight) return "bottom"
  return ""
 }
 // Shared edges, as shown (including a drag in progress): where the pointer crosses.
 readonly property var crossings: {
  const out = []
  for (let i = 0; i < draft.length; i++) {
   for (let j = 0; j < draft.length; j++) {
    if (i === j) continue
    const a = shownRect(i), b = shownRect(j)
    if (Math.abs(a.x + a.w - b.x) < 1) {
     const top = Math.max(a.y, b.y), bottom = Math.min(a.y + a.h, b.y + b.h)
     if (bottom > top) out.push({vertical: true, at: b.x, from: top, to: bottom})
    }
    if (Math.abs(a.y + a.h - b.y) < 1) {
     const left = Math.max(a.x, b.x), right = Math.min(a.x + a.w, b.x + b.w)
     if (right > left) out.push({vertical: false, at: b.y, from: left, to: right})
    }
   }
  }
  return out
 }
 signal request(var args)
 signal refreshNeeded()
 spacing: Theme.s6

 function normalized(items) {
  if (!Array.isArray(items)) return [];
  return items.map(d=>({name:String(d.name),description:String(d.description||d.name),width:Number(d.width)||1,height:Number(d.height)||1,x:Math.round(Number(d.x)||0),y:Math.round(Number(d.y)||0),scale:Number(d.scale)||1,mode:String(d.mode||""),transform:Number(d.transform)||0,logicalWidth:Number(d.width)||1,logicalHeight:Number(d.height)||1}));
 }
 function sameDisplays(a,b) {return a.length===b.length&&a.every((d,i)=>d.name===b[i].name);}
 function leftmostIndex(items) {return items.reduce((best,d,i)=>d.x<items[best].x?i:best,0);}
 function rightmostIndex(items) {return items.reduce((best,d,i)=>d.x>items[best].x?i:best,0);}
 function accept(value,operation) {
  if (value.ok===false) return;
  if (!Object.prototype.hasOwnProperty.call(value,"displays")) return;
  const next=normalized(value.displays);
  if (!dirty || operation==="display-apply" || operation==="display-confirm" || operation==="display-revert" || !sameDisplays(draft,next)) {
   const first=draft.length===0 || !sameDisplays(draft,next);
   draft=next;dirty=false;selected=first&&next.length?rightmostIndex(next):Math.max(0,Math.min(selected,draft.length-1));error="";
  }
 }
 function setPosition(index,x,y) {
  if (!canEdit || index<0 || index>=draft.length || !Number.isFinite(x) || !Number.isFinite(y)) return;
  const order=displays.map((d,i)=>i).sort((a,b)=>displays[a].x-displays[b].x||a-b);
  const place=order.indexOf(index);
  let next=draft.slice();
  const rawX=Math.max(-16384,Math.min(16384,Math.round(x)));
  const rawY=Math.max(-16384,Math.min(16384,Math.round(y)));
  if(next.length===2 && displays[order[1]].x===displays[order[0]].x+displays[order[0]].width) {
   const leftIndex=order[0],rightIndex=order[1];
   const left=next[leftIndex],right=next[rightIndex];
   const leftX=index===leftIndex?rawX:rawX-left.logicalWidth;
   next[leftIndex]=Object.assign({},left,{x:leftX});
   next[rightIndex]=Object.assign({},right,{x:leftX+left.logicalWidth});
   const other=next[index===leftIndex?rightIndex:leftIndex];
   const moved=next[index];
   const low=other.y-moved.logicalHeight+1,high=other.y+other.logicalHeight-1;
   const fixedY=Math.max(low,Math.min(high,rawY));
   next[index]=Object.assign({},moved,{y:fixedY});
   error=fixedY===rawY?"":"Displays must share an edge; vertical movement was limited.";
  } else {
   let left=-16384,right=16384;
   if(place>0)left=next[order[place-1]].x+1;
   if(place<order.length-1)right=next[order[place+1]].x-1;
   next[index]=Object.assign({},next[index],{x:Math.max(left,Math.min(right,rawX)),y:rawY});
   if(!validLayout(next)){error="Displays must share an edge without overlapping. Move a neighboring screen first.";return;}
   error="";
  }
  if(!validLayout(next)){error="Displays must share an edge without overlapping.";return;}
  draft=next;dirty=next.some((d,i)=>d.x!==displays[i].x||d.y!==displays[i].y);
 }
 function validLayout(items) {
  if(!items.length)return false;
  const linked=items.map(()=>[]);
  for(let i=0;i<items.length;i++)for(let j=i+1;j<items.length;j++){
   const a=items[i],b=items[j];
   const overlapX=Math.min(a.x+a.logicalWidth,b.x+b.logicalWidth)-Math.max(a.x,b.x);
   const overlapY=Math.min(a.y+a.logicalHeight,b.y+b.logicalHeight)-Math.max(a.y,b.y);
   if(overlapX>0&&overlapY>0)return false;
   if((overlapX===0&&overlapY>0)||(overlapY===0&&overlapX>0)){linked[i].push(j);linked[j].push(i);}
  }
  const seen=[0];for(let k=0;k<seen.length;k++)for(const neighbor of linked[seen[k]])if(!seen.includes(neighbor))seen.push(neighbor);
  return seen.length===items.length;
 }
 function setY(index,value) {if(index>=0&&index<draft.length)setPosition(index,draft[index].x,value);}
 function updateDrag(pointerX,pointerY) {
  if (draggingIndex<0 || !canEdit) return;
  previewX=Math.max(-16384,Math.min(16384,Math.round(dragStartX+(pointerX-dragStartPointerX)/dragZoom)));
  let y=Math.max(-16384,Math.min(16384,Math.round(dragStartY+(pointerY-dragStartPointerY)/dragZoom)));
  if(draft.length===2){
   const other=draft[draggingIndex===0?1:0],moved=draft[draggingIndex];
   y=Math.max(other.y-moved.logicalHeight+1,Math.min(other.y+other.logicalHeight-1,y));
  }
  previewY=y;
 }
 function finishDrag(index,commit) {
  if(draggingIndex!==index)return;
  const x=previewX,y=previewY;
  draggingIndex=-1;
  if(commit)setPosition(index,x,y);
 }
 function align(kind) {
  if (!chosen || selected===leftmostIndex(draft)) return;
  const anchor=draft[leftmostIndex(draft)];
  if (kind==="top") setY(selected,anchor.y);
  else if (kind==="center") setY(selected,anchor.y+Math.round((anchor.logicalHeight-chosen.logicalHeight)/2));
  else setY(selected,anchor.y+anchor.logicalHeight-chosen.logicalHeight);
 }
 function apply() {
  if (!dirty || !canEdit) return;
  if (draft.some((d,i)=>d.name!==displays[i].name||!Number.isInteger(d.x)||!Number.isInteger(d.y)||d.x < -16384||d.x > 16384||d.y < -16384||d.y > 16384) || !validLayout(draft)) {error="Displays must share an edge without overlapping. Refresh and try again.";return;}
  request(["display-apply",JSON.stringify({positions:draft.map(d=>({name:d.name,x:d.x,y:d.y}))})]);
 }
 // A screen's rectangle in layout pixels as drawn, following a drag in progress.
 function shownRect(index) {
  const d = draft[index]
  let x = d.x, y = d.y
  if (draggingIndex >= 0 && (draft.length === 2 || draggingIndex === index)) x += previewX - dragStartX
  if (draggingIndex === index) y += previewY - dragStartY
  return {x: x, y: y, w: d.logicalWidth, h: d.logicalHeight}
 }
 function details(d) {
  if (!d) return ""
  const rate = d.mode.indexOf("@") >= 0 ? Number(d.mode.split("@")[1]) : 0
  return [d.name, d.width + " × " + d.height, rate > 0 ? (Math.round(rate * 100) / 100) + " Hz" : "", d.scale + "× scale"]
         .filter(part => part.length > 0).join(" · ")
 }
 onDisplaysChanged: {
  const next=normalized(displays);
  if (!dirty || !sameDisplays(draft,next)) {const first=draft.length===0||!sameDisplays(draft,next);draft=next;dirty=false;selected=first&&next.length?rightmostIndex(next):Math.max(0,Math.min(selected,draft.length-1));}
 }
 onPendingChanged: {
  secondsLeft=pending?Math.max(0,Math.ceil(Number(pending.seconds)||0)):0
  pendingTotal=pending?Math.max(pendingTotal,secondsLeft,1):0
 }
 onActiveChanged: if(active) refreshNeeded()
 Timer {interval:1000;repeat:true;running:root.pending!==null&&root.active;onTriggered:{if(root.secondsLeft>0)root.secondsLeft--;else if(!root.busy)root.refreshNeeded();}}

 GooseRowGroup {
  Layout.fillWidth: true
  title: "Arrangement"
  description: root.draft.length > 1 ? "Drag a display to move it. Left-to-right order stays fixed." : ""
  headerTrailing: GooseIconButton {
   size: "sm"
   iconName: "refresh-cw"
   hint: "Refresh displays"
   enabled: !root.busy
   onClicked: root.refreshNeeded()
  }

  // The stage: screens to scale on a sunken canvas, on the rows' text edge.
  Item {
   objectName: "setting-arrange"
   width: parent.width
   height: stage.height + 2 * Theme.s4

   Rectangle {
    id: stage
    x: Theme.s4
    y: Theme.s4
    width: parent.width - 2 * Theme.s4
    height: root.compact ? GooseMetrics.px(200) : GooseMetrics.px(260)
    radius: Theme.radiusMd
    color: Theme.sunken
    border.width: Theme.hairline
    border.color: Theme.line
    clip: true

    // A quiet dot grid, so the stage reads as a space you can move things in.
    Canvas {
     id: grid
     anchors.fill: parent
     anchors.margins: Theme.hairline
     readonly property real step: GooseMetrics.px(16)
     readonly property color ink: Theme.line
     onStepChanged: requestPaint()
     onWidthChanged: requestPaint()
     onHeightChanged: requestPaint()
     onPaint: {
      const ctx = getContext("2d")
      ctx.reset()
      ctx.fillStyle = ink
      const dot = Math.max(1, Math.round(GooseMetrics.px(2)))
      const ox = (width % step) / 2, oy = (height % step) / 2
      for (let x = ox; x < width; x += step)
       for (let y = oy; y < height; y += step)
        ctx.fillRect(Math.round(x), Math.round(y), dot, dot)
     }
    }

    Repeater {
     model: root.draft
     delegate: Item {
      id: screenRect
      required property var modelData
      required property int index
      // One screen has nothing to choose or move: no selection mark, a plain cursor.
      readonly property bool current: root.selected === index && root.draft.length > 1
      readonly property bool lifted: root.draggingIndex === index
      // Half the gap between screens: the crossing marks sit in its middle.
      readonly property int gutter: GooseMetrics.px(5)
      objectName: "displayRectangle-" + modelData.name
      x: root.originX + (modelData.x - root.minX) * root.zoom
         + (root.draggingIndex >= 0 && (root.draft.length === 2 || root.draggingIndex === index)
            ? (root.previewX - root.dragStartX) * root.zoom : 0)
      y: root.originY + (modelData.y - root.minY) * root.zoom
         + (root.draggingIndex === index ? (root.previewY - root.dragStartY) * root.zoom : 0)
      width: Math.max(GooseMetrics.px(40), modelData.logicalWidth * root.zoom)
      height: Math.max(GooseMetrics.px(34), modelData.logicalHeight * root.zoom)
      z: lifted ? 2 : current ? 1 : 0
      // Keyboard: Tab to a screen, Space or Return selects it for the controls below.
      activeFocusOnTab: true
      Accessible.role: Accessible.Button
      Accessible.name: modelData.description + ", " + modelData.name
      Accessible.selectable: true
      Accessible.selected: current
      Keys.onSpacePressed: root.selected = index
      Keys.onReturnPressed: root.selected = index
      Keys.onEnterPressed: root.selected = index

      GooseShadow {
       anchors.fill: face
       radius: face.radius
       level: 2
       visible: screenRect.lifted
      }
      Rectangle {
       id: face
       anchors.fill: parent
       anchors.margins: screenRect.gutter
       radius: Theme.radiusMd
       color: screenRect.current ? Theme.controlHover : tileMouse.containsMouse ? Theme.control : Theme.raised
       border.width: screenRect.current ? GooseMetrics.px(2) : Theme.hairline
       border.color: screenRect.current ? Theme.accentLine : Theme.lineStrong
       Behavior on color {
        enabled: Theme.motion
        ColorAnimation { duration: Theme.durFast }
       }

       Column {
        anchors.centerIn: parent
        width: parent.width - 2 * Theme.s2
        spacing: GooseMetrics.px(2)
        Text {
         width: parent.width
         text: screenRect.modelData.description
         textFormat: Text.PlainText
         color: Theme.text
         font.family: Theme.font
         font.pixelSize: Theme.fontSmall
         font.weight: Theme.weightMedium
         elide: Text.ElideRight
         horizontalAlignment: Text.AlignHCenter
        }
        Text {
         width: parent.width
         visible: face.height > GooseMetrics.px(52)
         text: screenRect.modelData.name + (face.width > GooseMetrics.px(160) ? " · " + screenRect.modelData.width + " × " + screenRect.modelData.height : "")
         textFormat: Text.PlainText
         color: Theme.textMuted
         font.family: Theme.font
         font.pixelSize: Theme.fontCaption
         font.features: { "tnum": 1 }
         elide: Text.ElideRight
         horizontalAlignment: Text.AlignHCenter
        }
       }
      }
      GooseFocusRing {
       target: face
       radius: face.radius
       shown: screenRect.activeFocus
      }
      MouseArea {
       id: tileMouse
       anchors.fill: parent
       hoverEnabled: true
       preventStealing: true
       cursorShape: root.canEdit ? Qt.SizeAllCursor : root.draft.length > 1 ? Qt.PointingHandCursor : Qt.ArrowCursor
       onPressed: mouse => {
        root.selected = screenRect.index;
        if (!root.canEdit) return;
        const p = mapToItem(stage, mouse.x, mouse.y);
        root.dragStartX = screenRect.modelData.x; root.dragStartY = screenRect.modelData.y;
        root.dragStartPointerX = p.x; root.dragStartPointerY = p.y; root.dragZoom = root.zoom;
        root.previewX = root.dragStartX; root.previewY = root.dragStartY; root.draggingIndex = screenRect.index;
       }
       onPositionChanged: mouse => {
        if (!pressed || root.draggingIndex !== screenRect.index) return;
        const p = mapToItem(stage, mouse.x, mouse.y);
        root.updateDrag(p.x, p.y);
       }
       onReleased: root.finishDrag(screenRect.index, true)
       onCanceled: root.finishDrag(screenRect.index, false)
      }
     }
    }

    // Where the pointer crosses: a quiet mark in the middle of each gap between
    // screens, Ember while a drag changes it. A fixed number of marks (one per
    // pair of screens at most), so a drag moves them instead of recreating them.
    Repeater {
     model: Math.max(0, root.draft.length * (root.draft.length - 1) / 2)
     delegate: Rectangle {
      required property int index
      readonly property var edge: root.crossings[index] || null
      readonly property bool vertical: !!edge && edge.vertical
      readonly property real mark: GooseMetrics.px(2)
      readonly property real a: !edge ? 0 : vertical ? root.originX + (edge.at - root.minX) * root.zoom : root.originY + (edge.at - root.minY) * root.zoom
      readonly property real from: !edge ? 0 : vertical ? root.originY + (edge.from - root.minY) * root.zoom : root.originX + (edge.from - root.minX) * root.zoom
      readonly property real to: !edge ? 0 : vertical ? root.originY + (edge.to - root.minY) * root.zoom : root.originX + (edge.to - root.minX) * root.zoom
      readonly property real inset: Theme.s3
      visible: !!edge && to - from > 2 * inset
      x: vertical ? Math.round(a - mark / 2) : from + inset
      y: vertical ? from + inset : Math.round(a - mark / 2)
      width: vertical ? mark : Math.max(0, to - from - 2 * inset)
      height: vertical ? Math.max(0, to - from - 2 * inset) : mark
      radius: mark / 2
      z: 3
      color: root.draggingIndex >= 0 ? Theme.accent : Theme.textSubtle
      Behavior on color {
       enabled: Theme.motion
       ColorAnimation { duration: Theme.durFast }
      }
     }
    }

    GooseEmptyState {
     anchors.fill: parent
     visible: root.draft.length === 0
     compact: true
     iconName: "monitor"
     title: "No displays reported"
     body: "The compositor did not list any screens."
     actionText: "Refresh"
     actionIconName: "refresh-cw"
     onActionTriggered: root.refreshNeeded()
    }
   }
  }

  GooseRow {
   visible: root.chosen !== null
   title: root.chosen ? root.chosen.description : ""
   subtitle: root.details(root.chosen)
   subtitleLines: 1
   trailing: GooseBadge {
    visible: root.referenceSelected && root.draft.length > 1
    text: "Reference"
    tone: "neutral"
   }
  }
  GooseRow {
   visible: root.draft.length > 1
   title: "Vertical position"
   subtitle: "In layout pixels from the top"
   // Follows the selected display; a step the layout refuses (or clamps) snaps back.
   trailing: GooseStepper {
    id: vertical
    objectName: "displayVerticalPosition"
    size: "sm"
    from: -16384
    to: 16384
    editable: true
    value: root.chosen ? root.chosen.y : 0
    enabled: root.canEdit
    Layout.preferredWidth: GooseMetrics.px(144)
    Accessible.name: "Vertical position in pixels"
    onValueModified: {
     root.setY(root.selected, value)
     value = Qt.binding(() => root.chosen ? root.chosen.y : 0)
    }
   }
  }
  GooseRow {
   objectName: "setting-align"
   visible: root.draft.length > 1
   title: "Alignment"
   subtitle: root.referenceSelected ? "The others line up with this display"
                                    : root.reference ? "Lines up with " + root.reference.description : ""
   trailing: DeviceChoice {
    Layout.preferredWidth: root.controlWidth
    segmented: !root.compact
    devices: [{id: "top", label: "Top"}, {id: "center", label: "Center"}, {id: "bottom", label: "Bottom"}]
    selectedId: root.alignment
    placeholder: "Custom"
    enabled: root.canEdit && !root.referenceSelected
    Accessible.name: "Align with the reference display"
    onChosen: id => root.align(id)
   }
  }
  GooseRow {
   visible: root.draft.length === 1
   title: "One display"
   subtitle: "Connect another display to arrange screens"
  }
  GooseRow {
   visible: root.dirty && root.pending === null
   title: "Unapplied changes"
   subtitle: "Apply to try this layout, then keep it or let it revert"
   trailing: [
    GooseButton {
     size: "sm"
     text: "Discard"
     variant: "ghost"
     enabled: root.dirty && !root.pending && !root.busy
     onClicked: { root.draft = root.normalized(root.displays); root.dirty = false; root.error = ""; }
    },
    GooseButton {
     size: "sm"
     text: "Apply"
     variant: "primary"
     enabled: root.dirty && root.canEdit
     onClicked: root.apply()
    }
   ]
  }
  GooseRow {
   visible: root.pending !== null
   title: "Keep this display layout?"
   subtitle: "It reverts by itself unless you keep it"
   trailing: [
    GooseRingMeter {
     Layout.rightMargin: Theme.s2
     size: Theme.controlSm
     tone: "warning"
     value: root.pendingTotal > 0 ? root.secondsLeft / root.pendingTotal : 0
     centerText: String(root.secondsLeft)
     label: "Seconds left to keep the layout"
    },
    GooseButton {
     size: "sm"
     text: "Revert"
     enabled: !root.busy && !!root.pending && root.secondsLeft > 0
     onClicked: root.request(["display-revert", root.pending.token])
    },
    GooseButton {
     size: "sm"
     text: "Keep"
     variant: "primary"
     enabled: !root.busy && !!root.pending && root.secondsLeft > 0
     onClicked: root.request(["display-confirm", root.pending.token])
    }
   ]
  }
 }

 // Why a move was limited or refused, under the arrangement.
 GooseNotice {
  objectName: "displayError"
  visible: root.error.length > 0
  Layout.topMargin: -Theme.s3
  style: "inline"
  tone: "danger"
  text: root.error
 }
}
