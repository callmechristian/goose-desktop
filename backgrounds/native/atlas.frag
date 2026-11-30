#version 440

layout(location = 0) in vec2 vTexCoord;
layout(location = 1) in vec4 vColor;
layout(location = 2) in float vGlow;
layout(location = 0) out vec4 fragColor;
layout(binding = 1) uniform sampler2D atlas;

void main()
{
    vec4 coverage = texture(atlas, vTexCoord);
    float halo = max(coverage.g - coverage.r, 0.0);
    float alpha = clamp(coverage.r + vGlow * halo, 0.0, 1.0) * vColor.a;
    fragColor = vec4(vColor.rgb * alpha, alpha);
}
