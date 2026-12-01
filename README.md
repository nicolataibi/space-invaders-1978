# SpaceInvadersVK

<p align="center">
  <img src="spaceinvaders1978.png" alt="Space Invaders 1978" width="750" />
</p>


**Version 1.0.0 — Retro Edition (development candidate)**

A retro arcade shooter inspired by the original 1978 Space Invaders, written in C17 and GLSL using Vulkan 1.4. The project explores GPU-driven rendering and GPU-resident gameplay while preserving the distinctive pixel-art aliens, discrete formation movement and increasing pace of the classic arcade game.

> **Release status:** source-level development candidate. Compilation, SPIR-V validation and execution on physical GPUs have not yet been verified. The version number is not a claim of production stability.

## Features

- Three alien silhouettes (Squid, Crab and Octopus), each with two animation poses.
- A formation of 55 invaders arranged in five rows and eleven columns.
- Discrete horizontal movement, edge reversal, vertical descent and progressive acceleration.
- Player movement, automatic repeated fire while the fire key is held, enemy projectiles and collision detection.
- Four destructible bunkers, explosion particles, three initial lives and successive waves.
- GPU-generated numeric score and wave HUD, life icons and game-over indication in the window title.
- Procedural sprites on a black background, without external textures or conventional vertex buffers.
- GPU-resident world state, parallel visibility compaction and one indirect instanced draw per frame.

## Requirements

| Component | Requirement |
|---|---|
| Language | C17 |
| Graphics API | Vulkan 1.4 |
| Shader language | GLSL 460, compiled to SPIR-V |
| Windowing | GLFW 3.3 or newer |
| Build system | CMake (3.20 declared; 3.24+ recommended for version-aware FindVulkan) |
| Shader compiler | `glslc` with Vulkan 1.4 target support |
| GPU | Vulkan 1.4 device with a queue family supporting graphics, compute and presentation |
| Device features | Dynamic rendering, synchronization2, maintenance4 and `VK_KHR_swapchain` |

Fedora Linux 45 is the intended development platform. Intel Arc A770 and Arc Pro B50 are proposed hardware validation targets, not certified devices. Other Vulkan 1.4 implementations may work but have not been tested.

## Build on Fedora Linux

Install development dependencies:

```bash
sudo dnf5 install gcc cmake ninja-build \
    vulkan-headers vulkan-loader-devel vulkan-tools \
    vulkan-validation-layers glfw-devel glslc
```

Inspect the installed toolchain and Vulkan devices:

```bash
cmake --version
glslc --version
vulkaninfo --summary
```

Extract the release archive and build:

```bash
unzip SpaceInvadersVK-1.0.0-retro.zip
cd SpaceInvadersVK
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
./build/spaceinvaders
```

CMake compiles all five shaders using `glslc --target-env=vulkan1.4`. The executable resolves shader files through the build-directory path embedded at compile time. Rebuild after moving the build directory; a relocatable installation target is not currently provided.

### Debug build and validation

```bash
cmake -S . -B build-debug -G Ninja -DCMAKE_BUILD_TYPE=Debug
cmake --build build-debug --parallel
set -o pipefail
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation \
    ./build-debug/spaceinvaders 2>&1 | tee validation.log
```

If SPIR-V Tools are installed, validate the generated modules independently:

```bash
for shader in build-debug/*.spv; do
    spirv-val --target-env vulkan1.4 "$shader" || break
done
```

The application selects the first suitable enumerated Vulkan 1.4 device and prints its name. Explicit device selection is not implemented.

## Controls

| Key | Action |
|---|---|
| Left arrow / A | Move left |
| Right arrow / D | Move right |
| Space | Fire |
| R | Restart |
| Escape | Exit |

## Retro gameplay

| Alien | Bitmap dimensions | Rows | Count | Points |
|---|---:|---:|---:|---:|
| Squid | 8 × 8 | 1 | 11 | 30 |
| Crab | 11 × 8 | 2 | 22 | 20 |
| Octopus | 12 × 8 | 2 | 22 | 10 |

The fragment shader stores each pose as eight integer row masks. It selects a mask according to the alien type, animation phase and fragment UV coordinates, discarding transparent pixels. The vertex shader generates six vertices per instance and selects the appropriate sprite dimensions. Alien silhouettes are white; player, bunkers, projectiles and particles use distinct colors.

### Formation movement

`game.comp` counts surviving aliens and accumulates elapsed simulation time. Each march step moves surviving aliens together by `2/112` normalized coordinate units horizontally. If the next step would exceed the horizontal boundary (`abs(x) > 0.91`), the formation reverses and descends by `8/128` normalized units instead. Each step toggles the animation bit (`m.z ^= 1u`).

The implemented march interval, in seconds, is:

```text
interval = max(1/60, alive / (60 * (1 + 0.08 * min(wave - 1, 20))))
```

| Surviving aliens | First-wave interval |
|---:|---:|
| 55 | 916.7 ms |
| 28 | 466.7 ms |
| 10 | 166.7 ms |
| 1 | 16.7 ms |

This approximates the original arcade cadence; it is not a cycle-accurate emulation. All surviving aliens move simultaneously rather than being updated individually. Simulation time is capped at 33 ms per rendered frame, so slow rendering can slow game time.

Player shots have a 0.19-second cooldown. Enemy firing cadence increases with wave number, down to a 0.15-second interval. Collision detection uses axis-aligned proximity tests. Bunker cells are removed on impact; destroyed aliens generate particles. Clearing a wave resets the formation and removes existing projectiles, while retaining the remaining bunkers. Restart resets the entire world.

## GPU-driven architecture

```mermaid
flowchart TD
    CPU[CPU: GLFW input and frame scheduling] --> INPUT[16-byte push constants]
    INPUT --> GAME[Game compute: serial gameplay and collision resolution]
    GAME --> WORLD[GPU-resident World SSBO]
    WORLD --> PART[Particle compute: parallel update]
    PART --> COMPACT[Parallel visibility compaction]
    COMPACT --> VISIBLE[Visible SSBO]
    COMPACT --> DRAW[Indirect command buffer]
    VISIBLE --> GRAPHICS[Procedural sprite graphics pipeline]
    DRAW --> GRAPHICS
    GRAPHICS --> PRESENT[Swapchain presentation]
    WORLD --> STATS[Periodic 16-byte statistics readback]
    STATS --> CPU
```

The CPU records and submits a fixed sequence of Vulkan commands. It does not iterate over gameplay entities or determine the draw instance count. The game simulation itself is GPU-resident but currently serial; only particle updates and compaction are parallel. This is GPU-driven rendering, not a fully parallel simulation engine.

### Frame execution

1. Wait for the previous frame fence and acquire a swapchain image.
2. Read keyboard input and prepare the `dt`, `axis`, `fire` and `reset` push constants.
3. Initialize the world buffer on the first frame and reset the indirect command to `{6, 0, 0, 0}` each frame.
4. Dispatch gameplay compute (`1 × 1 × 1`, local size 1).
5. Dispatch particle compute (`16 × 1 × 1`, local size 64).
6. Dispatch visibility compaction (`16 × 1 × 1`, local size 64).
7. Make compute writes visible to indirect drawing and vertex shader reads using synchronization2 barriers.
8. Begin dynamic rendering, issue one `vkCmdDrawIndirect`, end rendering and transition the image for presentation.
9. Submit with `vkQueueSubmit2` and present. Periodically copy 16 bytes of statistics for the window title (approximately every 250 ms).

### GPU memory layout

Each entity uses the following GLSL `std430` layout:

```glsl
struct Entity {
    vec4  p;  // position.xy, auxiliary data / particle velocity.zw
    uvec4 m;  // kind, active flag, animation phase / particle lifetime, reserved
};
```

Entity stride: 32 bytes. Capacity: 1024 slots.

| Buffer | Binding | Logical allocation | Memory |
|---|---:|---:|---|
| World SSBO | 0 | 32,816 bytes | Device local |
| Visible SSBO | 1 | 32,768 bytes | Device local |
| Indirect draw | 2 | 16 bytes | Device local |
| Statistics readback | — | 16 bytes | Host visible, host coherent |

World state follows the entity array: four uints (`score`, `lives`, `wave`, `ready`) and five floats (`direction`, `cooldown`, `enemyClock`, `invulnerable`, `marchClock`). The allocation reserves a 48-byte tail, of which 36 bytes are used by these fields.

| Slot range (inclusive) | Purpose |
|---|---|
| 0 | Player |
| 1–55 | Aliens |
| 56–119 | Player projectiles |
| 120–511 | Enemy projectiles |
| 512–691 | Bunker cells |
| 692–699 | Reserved |
| 700–959 | Explosion particles |
| 960–1023 | HUD entities |

### Visibility compaction and indirect rendering

`compact.comp` rejects inactive entities and entities whose centers lie outside the normalized visibility bounds of ±1.1. It uses an atomic increment to assign a unique destination index in the visible buffer:

```glsl
uint n = atomicAdd(d.instances, 1);
v.e[n] = w.e[i];
```

The indirect buffer follows the `VkDrawIndirectCommand` layout (four 32-bit unsigned integers). The CPU initializes the vertex count to six; the compute shader generates the instance count. The graphics pipeline reads the compacted buffer using `gl_InstanceIndex` and generates quad vertices with `gl_VertexIndex`.

```c
vkCmdDrawIndirect(cmd, draw.b, 0, 1, 16);
```

No CPU visibility list, vertex buffer or per-entity draw call is required. Atomic compaction does not guarantee stable instance ordering.

### Synchronization

The implementation uses a single graphics/compute/presentation queue, one frame in flight, a fence, binary semaphores and Vulkan synchronization2 memory/image barriers. Dynamic rendering avoids traditional render-pass and framebuffer objects. Swapchain recreation is handled on out-of-date or suboptimal results; its behavior still needs runtime testing.

## Source tree

```text
SpaceInvadersVK/
├── CMakeLists.txt
├── README.md
├── main.c
└── shaders/
    ├── game.comp       # Gameplay, collisions, formation, HUD
    ├── particles.comp  # Parallel particle update
    ├── compact.comp    # Visibility compaction and instance count
    ├── sprite.vert     # Procedural quad generation
    └── sprite.frag     # Bitmap masks and colors
```

## Known limitations and release validation

- Gameplay and collision resolution are serial within a compute invocation; no spatial grid or swept collision detection is implemented.
- Particle lifetime is measured in frames, not seconds.
- Formation timing is approximate; the game is not an emulator of the 1978 arcade hardware.
- Enemy firing does not reproduce the original arcade firing patterns exactly.
- HUD is numeric and icon-based; no persistent high-score table, graphical menu, sound, UFO bonus enemy, CRT effect, HDR or bloom is implemented.
- The viewport fills the swapchain extent; strict preservation of the original arcade aspect ratio is not implemented.
- No timeline semaphores, multi-frame overlap, GPU timestamp benchmark, million-entity stress test or RPM/COPR packaging is included.
- Compilation and Vulkan runtime behavior remain unverified. The following checklist must be completed before describing the project as a stable release.

### Release checklist

- [ ] Build C17 sources in Debug and Release configurations.
- [ ] Compile and validate all five SPIR-V modules.
- [ ] Run with Khronos validation and synchronization validation enabled.
- [ ] Test Intel Arc A770 and Intel Arc Pro B50.
- [ ] Verify input, restart, scoring, lives, bunker damage and wave transitions.
- [ ] Verify alien animation, formation reversal, descent and acceleration.
- [ ] Test window resize, minimize, restore and clean shutdown.
- [ ] Inspect GPU buffers and indirect draw arguments using graphics debugging tools.
- [ ] Measure frame times and document hardware and driver versions.

## License and attribution

This project is an independent, unofficial implementation inspired by Space Invaders (1978). It is not affiliated with or endorsed by the original rights holders. No license file is present in the supplied source archive; a distribution license must be selected by the project owner before public release. The original game's intellectual property is not licensed by this README.
