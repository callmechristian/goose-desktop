import QtQuick
import "BackgroundPolicy.js" as Policy

ShaderEffect {
    id: root
    property var source
    property var grade: Policy.defaultGrade()
    property color shadowColor: grade.shadow || "#000000"
    property color midColor: grade.midtone || "#808080"
    property color highColor: grade.highlight || "#FFFFFF"
    property real exposure: Number(grade.exposure || 0)
    property real contrast: Number(grade.contrast === undefined ? 1 : grade.contrast)
    property real saturation: Number(grade.saturation === undefined ? 1 : grade.saturation)
    property real temperature: Number(grade.temperature || 0)
    // Glow belongs to ASCII ink; raster sources receive tonal color controls only.
    property real glow: 0
    property real paletteActive: Policy.gradePaletteActive(grade) ? 1 : 0
    fragmentShader: "shaders/grade.frag.qsb"
}
