# Chip 3D: reference pack

Everything the 3D chip view should be built from. Read this before writing code.

## 1. Apple's official chip images

Open these and study them. **Use them for layout reference only.** Don't put Apple's images or the Apple logo into the app or this repo. The 3D model has to be our own original design.

### Block schematics (the useful ones)

- **M5 schematic**, the chip in this Mac:
  https://www.apple.com/newsroom/images/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/article/Apple-M5-chip-251015_inline.jpg.large_2x.jpg
  - **Top-left:** the "M5" nameplate, about 45% of the width.
  - **Under it:** 4 tall, narrow Super cores side by side.
  - **Below those:** 6 efficiency cores as small, wide blocks, 2 across and 3 down, each with a small inner square.
  - **Bottom-left:** the Neural Engine, 2 rows of 8 small cells.
  - **Right, upper two-thirds:** the GPU, 2 rows of 5 tall cells with nested rectangles.
  - **Bottom-middle:** mixed small blocks (media and display).
  - **Bottom-right:** one large block of vertical stripes (system cache).
- **M4 Pro schematic**, with the CPU text on its left:
  https://www.apple.com/newsroom/images/2024/10/apple-introduces-m4-pro-and-m4-max/article/Apple-M4-Pro-chip-CPU-performance_big.jpg.large_2x.jpg
  - **Left column:** 10 performance cores as two rows of 5 tall blocks, one row per cluster.
  - **Bottom-left:** 4 efficiency cores as a 2×2 group of small blocks.
  - **Right:** the GPU, about 10 columns × 2 rows of tall cells.
  - **Bottom-right:** mixed blocks.
- **M4 Max schematic:**
  https://www.apple.com/newsroom/images/2024/10/apple-introduces-m4-pro-and-m4-max/article/Apple-M4-Max-chip-CPU-performance_big.jpg.large_2x.jpg
  - **Narrow left column:** 12 performance cores as 3 rows of 4 tall blocks.
  - **Bottom-left:** a 2×2 group of efficiency cores.
  - **Upper-right two-thirds:** the GPU, about 10 columns × 4 rows.
  - **Bottom:** mixed blocks along the edge.
- More from the same articles. Change the file name in the links above:
  - `Apple-M4-Pro-chip-GPU-performance_big.jpg.large_2x.jpg`
  - `Apple-M4-Max-chip-GPU-performance_big.jpg.large_2x.jpg`
  - `Apple-M4-chip-CPU-performance_big.jpg.large_2x.jpg`
  - `Apple-M4-chip-GPU-performance_big.jpg.large_2x.jpg`

### Logo tiles (overall look only, no layout)

- M4, M4 Pro, M4 Max:
  https://www.apple.com/newsroom/images/2024/10/apple-introduces-m4-pro-and-m4-max/article/Apple-M4-chip-series-hero_big.jpg.large_2x.jpg
- M5 Pro, M5 Max:
  https://www.apple.com/newsroom/images/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/article/Apple-M5-Pro-M5-Max-chips-260303_big.jpg.large_2x.jpg
  Apple has not published a block layout for M5 Pro, Max, Ultra or M6.

### Newsroom articles (specs and other images)

- M1 Pro and Max (2021): https://www.apple.com/newsroom/2021/10/introducing-m1-pro-and-m1-max-the-most-powerful-chips-apple-has-ever-built/
- M1 Ultra (2022): https://www.apple.com/newsroom/2022/03/apple-unveils-m1-ultra-the-worlds-most-powerful-chip-for-a-personal-computer/
- M2 (2022): https://www.apple.com/newsroom/2022/06/apple-unveils-m2-with-breakthrough-performance-and-capabilities/
- M2 Ultra (2023): https://www.apple.com/newsroom/2023/06/apple-introduces-m2-ultra/
- M3 family (2023): https://www.apple.com/newsroom/2023/10/apple-unveils-m3-m3-pro-and-m3-max-the-most-advanced-chips-for-a-personal-computer/
- M3 Ultra (2025): https://www.apple.com/newsroom/2025/03/apple-reveals-m3-ultra-taking-apple-silicon-to-a-new-extreme/
- M4 (2024): https://www.apple.com/newsroom/2024/05/apple-introduces-m4-chip/
- M4 Pro and Max (2024): https://www.apple.com/newsroom/2024/10/apple-introduces-m4-pro-and-m4-max/
- M5 (2025): https://www.apple.com/newsroom/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/
- M5 Pro and Max (2026): https://www.apple.com/newsroom/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/
- M6 and M5 Ultra (2026): https://www.apple.com/newsroom/2026/08/apple-introduces-m6-and-m5-ultra-for-a-big-leap-in-performance-and-ai-compute/

## 2. What to model, per chip (researched December 2026)

`swift/Sources/CoreMonitor/ChipCatalog.swift` is the source of truth. Read the data from it rather than copying numbers. For this Mac, core counts and names come from macOS through `ChipInfo.levels`.

**M1 to M4 families** (two core types, "Performance" and "Efficiency")
- Base, Pro and Max chips are each one die. Pro and Max grow the GPU and the memory interfaces. The CPU stays in a left column or corner, and on Max chips the GPU is the largest block.
- M1, M2 and M3 Ultra are two Max dies joined edge to edge by UltraFusion. Everything doubles, and the Neural Engine goes to 32 cores.
- There is no M4 Ultra.

**M5** (this Mac): one die, 4 Super cores and 6 Efficiency cores, a 10-core GPU with a Neural Accelerator in every GPU core, and a 16-core Neural Engine.

**M5 Pro and Max**: two dies side by side, a CPU die and a GPU die.
- They have no efficiency cores: 6 Super cores plus 12 "Performance" cores in 2 clusters of 6.
- The GPU die has the memory controllers around its edge, plus the media and display engines.
- The M5 Max GPU die is twice the Pro's: 40 cores instead of 20.

**M5 Ultra**: two M5 Max packages joined by UltraFusion, so four dies.
- 12 Super + 24 Performance cores, 80 GPU cores, a 32-core Neural Engine.

**M6**: one die with **three** core types.
- 2 Super, 4 Performance and 6 Efficiency cores.
- 12 GPU cores and a 32-core Neural Engine built as two 16-core units.

**M7**: rumored only, so leave it out.

## 3. How core types must look

This is the most important visual rule. It follows Apple's schematics:

| Core type | Shape | Color |
| --- | --- | --- |
| Fastest tier (index 0: Super, or Performance on M1–M4) | Tall, narrow blocks with pipeline detail | Orange #FF7A1A |
| Middle tier (Performance on M5 Pro, Max and M6) | Medium squares with a 2×2 inner pattern | Amber #F2C14E |
| Efficiency | Small, wide, low blocks, 2 across | Blue #3D7BFF |

- Each cluster is grouped, with its own L2 slab beside it.
- In 3D, also show core type by **height**: the fastest tier is the tallest block, efficiency the lowest.
- Load drives glow, and a small extra height.
- GPU cores are a grid of tall cells (#C9CED8), each with lanes inside. On M5 and M6, each GPU core also has a Neural Accelerator strip (teal #12A594).
- Neural Engine: teal, one or two 16-core units.
- Memory controllers and LPDDR packages: purple #9B5DE5.
- System cache: a striped gray block.

## 4. Our current 2D renders (match these layouts in 3D)

`renders/`, all from the app:

| File | What it shows |
| --- | --- |
| `this-mac.png` | Apple M5, live |
| `Apple-M4-Pro.png`, `Apple-M4-Max.png`, `Apple-M3-Max.png` | One die, two tiers |
| `Apple-M5-Pro.png` | CPU die beside GPU die |
| `Apple-M6.png` | Three tiers |
| `Apple-M3-Ultra.png`, `Apple-M5-Ultra.png` | Two packages joined by UltraFusion |
| `window-dark.png` | The main app window, for overall style |

## 5. Web design concepts (made on the design canvas)

`designs/`, HTML and CSS design components:

- `Chip3D.dc.html`: **the main reference for this task.** An exploded CSS-3D chip, drag to rotate, an explode slider, glow on busy cores, and click a block for an info card. It covers M5, M5 Pro, M5 Max and M5 Ultra. Make the native version real 3D and better than this.
- `ChipPlan.dc.html`: the live floor plan with memory traffic. Its block arrangement matches the app's 2D view.
- `ChipFamily.dc.html`: the chips as isometric slabs at their relative sizes.
