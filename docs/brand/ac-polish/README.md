# PersonOS · A5 和 C5

[打开对照页](index.html)　[原稿与精修](PersonOS.png)　[剪影](Silhouette.png)　[轮廓线](Geometry.png)

点开任一版，通过左右方向键切换。长按「按住对比原稿」可在同一位置查看上一版。图标下方的 16、24、32、48、64 是预览的像素尺寸。

| 方案 | 设计 | 文件 |
|---|---|---|
| A5-1 留缝 | 三层沿同一条外弧收笔，两道分缝的最窄处均约为 3.4 个绘图单位。 | [标志](A5-1/lockup.svg) · [应用](A5-1/app.png) · [Mac](A5-1/PersonOS-A5-1.icns) |
| A5-2 无缝 | 将分缝合拢，三层只靠颜色区分。 | [标志](A5-2/lockup.svg) · [应用](A5-2/app.png) · [Mac](A5-2/PersonOS-A5-2.icns) |
| C5-1 轻弧 | 保留纸张向外翻起的尖端走势。五处最短间距都约为 5.82 个绘图单位。 | [标志](C5-1/lockup.svg) · [应用](C5-1/app.png) · [Mac](C5-1/PersonOS-C5-1.icns) |
| C5-2 柔角 | 加宽四页并放大圆角，圆点稍向上移。五处最短间距约为 4.97 个绘图单位。 | [标志](C5-2/lockup.svg) · [应用](C5-2/app.png) · [Mac](C5-2/PersonOS-C5-2.icns) |

轮廓图用绿色线条标出 P 的外缘与内孔。橙色圆环是 C5 的外缘，短线连接相邻形状的最近点。表中间距在 SVG 图形缩放前测量，数值随显示尺寸等比变化。

## 文件选用

- 彩色组合标志为 lockup.svg，深底为 inverse.svg，单色为 mono.svg。图形与字标分别为 mark.svg、word.svg。
- A5-2 的 contour.svg 单独展示三层合拢后的完整剪影。纯黑会失去分层，因此单色印刷与菜单栏采用 A5-1 的留缝造型。A5-1 的 compact.svg 适用于 16 至 32 像素。
- app.png 是 1024 × 1024 不透明 RGB 文件，app.svg 为矢量母版。mac.png 与 mac.svg 含边距和圆角，ICNS 提供 16 至 1024 像素的多档图标。menu.svg 是单色菜单栏模板。
- 字标由 DM Sans 和 Fraunces 调整后转成矢量路径，字体许可见 [licenses](licenses/)。

客户端采用 C5-1 轻弧。其余方案保留供对照。
