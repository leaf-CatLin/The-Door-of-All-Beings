shader_type canvas_item;
// 圆形裁剪：像素在圆外直接 discard。
// 用途：将方形纹理（GradientTexture2D / SVG 图标）裁成圆形，
// 复刻 HTML `border-radius: 50%` 效果（Godot 的 TextureRect 无圆角裁剪）。
// UV 0..1，圆心 (0.5, 0.5)，半径 0.5。

void fragment() {
	vec2 uv = UV;
	if (length(uv - vec2(0.5)) > 0.5) {
		discard;
	}
}