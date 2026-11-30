#version 440

layout(location = 0) in vec2 position;
layout(location = 1) in vec2 texCoord;
layout(location = 2) in vec4 cellColor;
layout(location = 3) in float cellGlow;

layout(location = 0) out vec2 vTexCoord;
layout(location = 1) out vec4 vColor;
layout(location = 2) out float vGlow;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
} ubuf;

void main()
{
    gl_Position = ubuf.qt_Matrix * vec4(position, 0.0, 1.0);
    vTexCoord = texCoord;
    vColor = vec4(cellColor.rgb, cellColor.a * ubuf.qt_Opacity);
    vGlow = cellGlow;
}
