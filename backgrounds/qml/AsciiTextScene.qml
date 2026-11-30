pragma ComponentBehavior: Bound
import QtQuick
import "AsciiEngine.js" as Engine

// Performance experiment: one native Qt Quick Text node per ASCII row.
// Cell colors and pixel displacement are intentionally omitted here.
Item {
    id: root
    clip: true
    property var animation: ({kind: "ascii-preset", id: "starfield", options: {}})
    property var grade: ({})
    property var interaction: ({level: "off"})
    property real timeMs: 0
    property real outputX: 0
    property real outputY: 0
    property real canvasX: 0
    property real canvasY: 0
    property real canvasWidth: width
    property real canvasHeight: height
    property real cursorX: -1e9
    property real cursorY: -1e9
    property var impulses: []
    property var rows: []
    property var metrics: ({cols:1,rows:1,fontPx:20,cellWidth:12,cellHeight:24})
    property real originX: canvasX
    property real originY: canvasY
    property int renderedFrames: 0
    property double firstRenderWall: 0
    property double latestRenderWall: 0
    property var frameWorkSamples: []
    readonly property var gridStatus: ({cols:metrics.cols,rows:metrics.rows,fontPx:Math.round(metrics.fontPx),
                                      kind:metrics.kind,sourceLoaded:true,error:""})

    function renderRows() {
        if (!visible || width<=0 || height<=0) return;
        const started=Date.now();
        const frame=Engine.textRows(width,height,{
            animation:animation,grade:grade,interaction:interaction,timeMs:timeMs,
            outputX:outputX,outputY:outputY,canvasX:canvasX,canvasY:canvasY,
            canvasWidth:canvasWidth,canvasHeight:canvasHeight,cursorX:cursorX,cursorY:cursorY,
            impulses:impulses
        });
        metrics=frame.metrics;
        originX=frame.originX;
        originY=frame.originY;
        rows=frame.lines;
        renderedFrames+=1;
        if (firstRenderWall===0) firstRenderWall=started;
        latestRenderWall=Date.now();
        if (frameWorkSamples.length<256) frameWorkSamples.push(latestRenderWall-started);
    }

    onTimeMsChanged: renderRows()
    onAnimationChanged: renderRows()
    onGradeChanged: renderRows()
    onInteractionChanged: renderRows()
    onCanvasXChanged: renderRows()
    onCanvasYChanged: renderRows()
    onCanvasWidthChanged: renderRows()
    onCanvasHeightChanged: renderRows()
    onWidthChanged: renderRows()
    onHeightChanged: renderRows()
    onVisibleChanged: renderRows()
    Component.onCompleted: renderRows()

    Rectangle {
        anchors.fill: parent
        color: root.grade.background || (root.animation.options && root.animation.options.background) || "#10151f"
    }
    Repeater {
        model: root.rows.length
        delegate: Text {
            required property int index
            x: root.originX-root.outputX
            y: root.originY-root.outputY+index*root.metrics.cellHeight
            width: root.metrics.cols*root.metrics.cellWidth
            height: root.metrics.cellHeight
            text: root.rows[index] ? root.rows[index].text : ""
            color: root.rows[index] ? root.rows[index].color : "white"
            textFormat: Text.PlainText
            renderType: Text.QtRendering
            font.family: "monospace"
            font.pixelSize: Math.round(root.metrics.fontPx)
            font.kerning: false
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.NoWrap
        }
    }
}
