#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 shadowColor;
    vec4 midColor;
    vec4 highColor;
    float exposure;
    float contrast;
    float saturation;
    float temperature;
    float glow;
    float paletteActive;
};
layout(binding = 1) uniform sampler2D source;

vec3 toLinear(vec3 value) {
    value = clamp(value, 0.0, 1.0);
    return mix(value / 12.92, pow((value + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), value));
}
vec3 toSrgb(vec3 value) {
    value = clamp(value, 0.0, 1.0);
    return mix(value * 12.92, 1.055 * pow(value, vec3(1.0 / 2.4)) - 0.055,
               step(vec3(0.0031308), value));
}
void main() {
    vec4 sampled = texture(source, qt_TexCoord0);
    if (sampled.a <= 0.0001) {
        fragColor = vec4(0.0);
        return;
    }
    vec3 rgb = toLinear(sampled.rgb / sampled.a) * exp2(exposure);
    rgb = (rgb - vec3(0.18)) * contrast + vec3(0.18);
    float luminance = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
    if (paletteActive > 0.5) {
        float t = clamp(luminance, 0.0, 1.0);
        vec3 lo = toLinear(shadowColor.rgb);
        vec3 mi = toLinear(midColor.rgb);
        vec3 hi = toLinear(highColor.rgb);
        vec3 mapped = t < 0.5 ? mix(lo, mi, t * 2.0) : mix(mi, hi, (t - 0.5) * 2.0);
        rgb = mapped + (rgb - vec3(luminance)) * 0.45;
    }
    float grey = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
    rgb = mix(vec3(grey), rgb, saturation);
    rgb.r += temperature * 0.035;
    rgb.b -= temperature * 0.035;
    rgb += rgb * max(0.0, grey - 0.65) * glow * 0.35;
    fragColor = vec4(toSrgb(rgb) * sampled.a, sampled.a) * qt_Opacity;
}
