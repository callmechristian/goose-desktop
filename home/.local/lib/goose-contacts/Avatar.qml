import QtQuick
import "GooseStyle.js" as Style
import "Titles.js" as Titles

// Circular portrait: the contact's PHOTO cache file when present, otherwise
// initials on a deterministic color hashed from the display name.
Item {
    id: avatar
    property string name: ""
    property string photo: ""
    property real size: GooseMetrics.controlSize
    // The Rings look: a neutral monogram on the raised surface. `tinted` brings back the hashed colours.
    property bool tinted: false
    property bool dim: false
    property real fontScale: 0.4
    implicitWidth: size
    implicitHeight: size

    // Muted tones derived from the house palette (GooseStyle.js).
    readonly property var palette: ["#D98B5F", "#A8B99A", "#9AADB8", "#E39087",
                                    "#C9A86A", "#8FA8A0", "#B08BB0", "#E8A477"]
    function colorFor(text) {
        let hash = 0;
        for (let i = 0; i < text.length; i++) hash = (hash * 31 + text.charCodeAt(i)) >>> 0;
        return palette[hash % palette.length];
    }
    function initials(text) {
        // "Prof. Dr. Dar Moța" is DM: titles and post-nominals are not part of the initials.
        const parts = Titles.stripHonorifics(text).trim().split(/\s+/).filter(part => /^[A-Za-zÀ-ɏ]/.test(part));
        if (!parts.length) return "?";
        const first = parts[0].charAt(0);
        const last = parts.length > 1 ? parts[parts.length - 1].charAt(0) : "";
        return (first + last).toUpperCase();
    }

    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: avatar.tinted ? avatar.colorFor(avatar.name) : "#171A1D"
        Text {
            anchors.centerIn: parent
            text: avatar.initials(avatar.name)
            color: avatar.tinted ? Style.background : avatar.dim ? Style.subtle : Style.text
            font.family: Style.font
            font.pixelSize: Math.round(avatar.size * avatar.fontScale)
            font.weight: avatar.tinted ? Font.Medium : Font.DemiBold
            font.letterSpacing: -0.2
        }
    }
    Image {
        id: source
        visible: false
        source: avatar.photo.length ? "file://" + avatar.photo : ""
        onStatusChanged: if (status === Image.Ready) portrait.requestPaint()
    }
    Canvas {
        id: portrait
        anchors.fill: parent
        visible: source.status === Image.Ready
        onPaint: {
            const ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            if (source.status !== Image.Ready) return;
            ctx.save();
            ctx.beginPath();
            ctx.arc(width / 2, height / 2, Math.min(width, height) / 2, 0, Math.PI * 2);
            ctx.clip();
            const iw = source.sourceSize.width;
            const ih = source.sourceSize.height;
            const scale = Math.max(width / iw, height / ih);
            const dw = iw * scale;
            const dh = ih * scale;
            ctx.drawImage(source, (width - dw) / 2, (height - dh) / 2, dw, dh);
            ctx.restore();
        }
    }
}
