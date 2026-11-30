import QtQuick

ShaderEffect {
    property var source
    property var grade: ({})
    property color shadowColor: grade.shadow || "#000000"
    property color midColor: grade.midtone || "#808080"
    property color highColor: grade.highlight || "#FFFFFF"
    property real exposure: Number(grade.exposure || 0)
    property real contrast: Number(grade.contrast === undefined ? 1 : grade.contrast)
    property real saturation: Number(grade.saturation === undefined ? 1 : grade.saturation)
    property real temperature: Number(grade.temperature || 0)
    property real glow: 0
    property real paletteActive: String(grade.shadow || "#000000").toUpperCase() !== "#000000"
        || String(grade.midtone || "#808080").toUpperCase() !== "#808080"
        || String(grade.highlight || "#FFFFFF").toUpperCase() !== "#FFFFFF" ? 1 : 0
    fragmentShader: "shaders/grade.frag.qsb"
}
