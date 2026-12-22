# SERENE — Design

World: **Tiệm ảnh tô màu**. A 1990s Vietnamese photo studio with hand-tinted portraits: photo-paper cream, darkroom brown, and soft tint washes. Mode: Operate. The world contributes type, palette, density and one signature move. Layout, navigation and controls stay standard.

## Signature move

Each AI tool owns one hand-tint hue. The tool's chip and the area the AI found on the photo (skin, person, object) show in that hue, drawn as a soft wash with a dashed edge. You can tell what the AI touched, and which tool did it, at a glance. Tools are peers, not a sequence: no numbers, no "next step".

| Tool | Hue (light / dark) |
|---|---|
| Chuẩn hóa ảnh gốc | Nghệ `#9a6c1c` / `#d9a94e` |
| Match màu | Lam phấn `#46698f` / `#8fb0d6` |
| Màu da & làm mịn | Hồng đào `#a84f5a` / `#e5939a` |
| Nắn dáng | Ngọc `#3f7f6c` / `#7cc3ad` |
| Xóa vật thể | Tím cà `#6e5a91` / `#b3a1d6` |
| Trang điểm | Son `#a3416f` / `#de7fa6` |

## Theme tokens

| Token | Light "Giấy kem" | Dark "Buồng tối" |
|---|---|---|
| bg | `#f4eee3` | `#1d1814` |
| panel | `#fbf7ef` | `#26201b` |
| sunk (photo surround) | `#e6e0d6` (near-neutral) | `#141210` |
| border | `#e0d5c2` | `#3a3029` |
| text | `#2b231c` | `#f1e8dc` |
| muted | `#6b5e4f` | `#b7a996` |
| accent (action) | preset hue, default Hồng đào `#a6444f` | `#e5939a` |
| danger | `#b3261e` | `#f28b82` |

Theme presets in Settings swap only the accent: Hồng đào, Ngọc, Lam phấn, Nghệ. The mode is Sáng / Tối / Theo hệ thống. The photo surround stays near-neutral in every theme so colour judgement is not biased.

## Type

- Display and headings: **Lora** 600, in screen titles and panel titles only.
- UI and body: **Be Vietnam Pro** 400/500/600, base 13px on desktop and 14px on mobile. Numbers use tabular figures.

## Components and UX rules

- **Tool accordion (desktop):** each tool row shows the hue dot, name, status (Đã tự động · Đang xử lý · Chưa bật · Đã chỉnh tay), shortcut and a chevron. Clicking a row expands its controls directly under it; clicking again collapses it; one tool open at a time; "Thu gọn" closes all. Free access in any order.
- **Mobile home (first screen):** the logo + SERENE wordmark on the left, a small settings gear on the top right. A "Chọn ảnh để bắt đầu" card (photo library as the primary action, plus camera and RAW file), then "Đang chỉnh sửa": album chips and a 3-column grid with tool-hue dots. "Chọn" turns on multi-select with Đồng bộ / Dán / Xuất / Bỏ.
- **Mobile editor (layout A, grouped panels like Lightroom mobile, chosen 2026-12-14):** the header shows the logo + SERENE (tap → home) with the file name under it, then Undo and Xuất. The bottom bar has 5 tool groups: Chỉnh ảnh · Trang điểm · Nắn dáng · Xóa vật · Preset. Above it sits one panel: a light second tier of underlined text tabs (Chỉnh ảnh: Chuẩn hóa · Match · Màu da · Cơ bản; Trang điểm: Tự động · Tự chỉnh; Nắn dáng: Dáng người · Khuôn mặt; Xóa vật: Chấm chọn · Tô tay · Tẩy), then the tool name + status + switch, then every slider in a scrolling list (max ~196px). No pill boxes for navigation and no "+N" toggles. The grabber collapses the panel to give the photo more room. Option pickers (makeup looks, parts, swatches) stay as chips. Preset has "Lưu look này" to add and "Sửa" to show × on the user's own presets; built-in presets cannot be deleted.
- **Settings (mobile):** opened from the home gear, with a back button and no tab bar. Holds theme, preset import (.xmp / .cube) and export defaults.
- **AI tools that are on by default open already applied.** The panel offers strength, an on/off switch, and "Chạy lại AI" (re-run). "Tự động tất cả" is optional, never required.
- **Sliders:** the value sits in a small tappable box (tap to type). A reset icon appears once the value changes. Values use tabular figures. A changed slider shows a small hue tick at its default position. Double-click (or double-tap) the label to reset.
- **Before/after:** hold `\` on desktop, or long-press the photo on mobile. On desktop there is also a split toggle.
- **Batch strip (desktop):** a horizontal strip under the photo with its action row (Thêm ảnh, Chọn tất cả, Sao chép thông số, Dán, Đồng bộ cho ảnh đã chọn, Bỏ khỏi danh sách). Sync opens a dialog where you pick which tools to copy.
- **Keyboard (desktop):** 1–6 open a tool, `[` and `]` move between photos, Ctrl+Z / Ctrl+Shift+Z undo and redo, Ctrl+E exports. Shortcuts appear in tooltips and next to menu items.
- **Touch targets:** at least 44px on mobile. The mobile bottom sheet has two heights: compact (one slider) and expanded (all controls).
- **Radii:** buttons 8px, chips 18px, cards 12px, sheet 20px. Depth comes from soft shadows with an offset; no hard shadows.
- **No emoji. Icons:** 1.7px stroke, line SVG.

## Tool actions (decided 2026-12-14)

- No on/off switch and no "Đã bật / Chưa bật" status on tools. Each open tool shows two action buttons side by side, directly under its name. The left button is filled with the accent colour and has a sparkle icon: "Tự động" (for Xóa vật: "Tự tìm vật thừa"). The right button is outlined and does that tool's main manual action:
  - Chuẩn hóa: Chấm điểm xám
  - Match: Chọn ảnh mẫu
  - Màu da: Chọn vùng da
  - Trang điểm: Gỡ trang điểm
  - Nắn dáng / Cơ bản: Đặt lại
  - Xóa vật: Xóa vật đã chọn
- Controls are never dimmed or disabled; dragging a slider is enough to apply the tool.
- Desktop adds a quiet "Đặt lại <tool>" link at the bottom of the panel, except where the right button is already "Đặt lại".
- Add a switch only where a setting is genuinely on/off (e.g. "Tự chuẩn hóa khi mở RAW" in Settings).

## Full tool set (decided 2026-12-14)

**Desktop panel groups** (accordion, one tool open at a time):

- **AI tự động** — round hue dot, keys 1–7:
  - Chuẩn hóa ảnh gốc: a light-reading card, a grey-reference checkbox, the RAW checkbox, and 10 sliders.
  - Match màu
  - Màu da & làm mịn
  - Xóa khuyết điểm (hue đất nung `#8a5a3c` / `#c08a63`): kind chips for Mụn, Vết thâm, Đốm đỏ, Quầng mắt, Nếp nhăn.
  - Trang điểm
  - Nắn dáng
  - Xóa vật thể
- **Khung & look** — square dot:
  - Cắt & xoay (R): ratio chips, 90° rotate, flip, straighten, and a rule-of-thirds grid on the photo.
  - Preset / LUT (P): preset grid, import .xmp/.cube, save as .cube.
- **Chỉnh tay** — neutral square dot, each shows its Lightroom name as well:
  - Cơ bản
  - Đường cong: RGB/R/G/B channels and a curve.
  - Trộn màu: 8 colour dots.
  - Chỉnh màu theo vùng: 3 colour wheels.
  - Chi tiết: AI noise reduction.
  - Hiệu chỉnh ống kính
  - Biến đổi
  - Hiệu ứng
  - Hiệu chỉnh màu gốc

The action-button row appears only for tools that have an automatic action. Đường cong, Trộn màu, Màu theo vùng, Hiệu ứng and Màu gốc have none.

**Mobile:** the Chỉnh ảnh tab's underlined second tier scrolls sideways through the same tools, from Chuẩn hóa to Màu gốc. Trang điểm, Nắn dáng, Xóa vật and Preset keep their own bottom tabs.

## Tab structure v3 (decided 2026-12-14, supersedes the tab lists above)

**Mobile bottom bar:** 6 tabs, each with second-tier underlined tabs.

| Tab | Tools |
|---|---|
| Chỉnh ảnh | Chuẩn hóa · Match · Cắt |
| Trang điểm | Màu da · Khuyết điểm · Trang điểm · Nắn dáng |
| Màu | Cơ bản · Đường cong · Trộn màu · Màu theo vùng · Màu gốc |
| Hiệu chỉnh | Chi tiết · Ống kính · Biến đổi · Hiệu ứng |
| Xóa vật | Chấm chọn · Tô tay · Tẩy |
| Preset | — |

- **Trang điểm** has a mode switch in the tool head row (Tự động / Tự chỉnh).
- **Nắn dáng** has a mode switch in the tool head row (Dáng người / Khuôn mặt).

**Desktop:** the accordion uses the same groups in the same order.
- The groups are Chỉnh ảnh (+ Preset / LUT), Trang điểm, Xóa vật, Màu and Hiệu chỉnh.
- Keys: 1 Chuẩn hóa, 2 Match, R Cắt, P Preset, 3 Màu da, 4 Khuyết điểm, 5 Trang điểm, 6 Nắn dáng, 7 Xóa vật.
