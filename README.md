# Blood Intro: learn to build a 3D game opening

This is a 25-second game opening with music, written in [Blood](https://github.com/anomalyco/blood)
and one shader. There are no 3D models, pictures or sound files in it: code works everything out
while it plays, at up to full resolution on your graphics card.

![The title screen: large dripping letters in front of a red moon](docs/title.jpg)

![Four moments: the sea, the stone gates, the beating core, and the burst](docs/film.jpg)

This page is a tutorial. You will run the film, draw your first 3D ball with a shader, learn how the
film works, and then change it: your own title, your own timing, your own 3D object, your own tune.

**You need** some programming experience in any language. You do not need to know Blood, shaders or
3D math.

1. [Install and run it](#1-install-and-run-it)
2. [Your first 3D ball](#2-your-first-3d-ball)
3. [How the film is organised](#3-how-the-film-is-organised)
4. [How the picture is made](#4-how-the-picture-is-made)
5. [Make it yours](#5-make-it-yours)
6. [Test it](#6-test-it)
7. [Ideas to try next](#7-ideas-to-try-next)

> Blood is an early pre-alpha and changes between releases. This code was written and tested with
> **Blood 0.0.28** on 64-bit Windows with a GTX 1080 Ti. It uses Direct3D 11, so it runs on Windows
> only. The film has bright flashes and lightning; press `L` for fewer and
> weaker ones (it is still not free of flashes).

## 1. Install and run it

You need three things:

- [LLVM](https://github.com/llvm/llvm-project/releases) (tested with Clang 23)
- [Visual Studio Build Tools](https://visualstudio.microsoft.com/downloads/) with the C++ desktop
  workload and a Windows SDK
- Blood. In PowerShell:

```powershell
curl.exe -fsSLO https://raw.githubusercontent.com/anomalyco/blood/HEAD/tools/install/install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1 -Version 0.0.28
```

Open a new PowerShell window, so that it finds `blood`. Then:

```powershell
git clone https://github.com/distorx/blood-intro.git
cd blood-intro
blood build blood_intro.main --release -o blood-intro.exe
.\blood-intro.exe
```

The first start can take 10 seconds or more, because your graphics driver has to translate the shader.
After that it is quick.

| Key | Does |
|---|---|
| `Enter` | Play again from the start |
| `F` | Full screen or window |
| `L` | Fewer and weaker flashes, or all of them again. The film remembers your choice |
| `Esc` | Quit |

To install it with Start menu and desktop shortcuts, run
`powershell -ExecutionPolicy Bypass -File scripts\install.ps1`. Add `-Uninstall` to remove it.

## 2. Your first 3D ball

A *shader* is a small program that the graphics card runs once for every pixel. It gets the pixel's
position and answers with a colour. Before reading the big one, write a tiny one.

![A red ball lit from the upper left](docs/tiny.jpg)

Save this as `tiny.hlsl` in the `blood-intro` folder:

```hlsl
cbuffer P : register(b0) { float4 A; float4 rest[11]; };   // A = width, height, time, scale
Texture2D src : register(t2);

float4 vs(uint id : SV_VertexID) : SV_Position { return float4(id == 2 ? 3 : -1, id == 1 ? 3 : -1, 0, 1); }

// How far is p from the nearest thing? Here: one ball that bounces.
float map(float3 p) { return length(p - float3(0, sin(A.z * 2) * 0.4, 4)) - 1; }

float4 scene_ps(float4 at : SV_Position) : SV_Target {
    float2 res = A.xy * A.w, u = (at.xy - 0.5 * res) / res.y;
    float3 rd = normalize(float3(u.x, -u.y, 1));           // the ray through this pixel
    float t = 0;
    for (int i = 0; i < 80; i++) t += map(rd * t);         // walk until something is near
    if (t > 20) return float4(0.02, 0, 0.01, 1);           // nothing there: background
    float3 p = rd * t, e = float3(0.001, 0, 0);
    float3 n = normalize(float3(map(p + e.xyy), map(p + e.yxy), map(p + e.yyx)) - map(p));
    float light = saturate(dot(n, normalize(float3(-1, 1, -1))));
    return float4(float3(0.8, 0.02, 0.03) * (0.1 + light), 1);
}

float4 down_ps(float4 at : SV_Position) : SV_Target { return 0; }
float4 up_ps(float4 at : SV_Position) : SV_Target { return 0; }
float4 final_ps(float4 at : SV_Position) : SV_Target { return pow(src.Load(int3(at.xy * A.w, 0)), 1 / 2.2); }
```

`INTRO_HLSL` tells the program to use your file instead of the shader built into it. You do not have
to build anything:

```powershell
$env:INTRO_HLSL = "tiny.hlsl"
.\blood-intro.exe
```

You get a bouncing ball, with the film's music. The whole idea is in `map` and the loop:

- `map(p)` answers one question: *how far is it from here to the nearest thing?* For a ball, that is
  the distance to its middle minus its radius.
- The loop starts at the camera and walks along the ray. It can always go `map` far without bumping
  into anything. When the distance gets close to 0, it has arrived at a surface.

This is called *ray marching*. The whole film is drawn this way, with a longer `map`.

**Try it:** replace `map` with this one, which has two balls. The nearest thing is the smaller distance:

```hlsl
float map(float3 p) { return min(length(p - float3(-0.8, 0, 4)) - 1, length(p - float3(0.9, 0, 4)) - 0.6); }
```

When you are done, go back to the film's own shader:

```powershell
Remove-Item Env:INTRO_HLSL
```

## 3. How the film is organised

| File | Read it for |
|---|---|
| [`film.blood`](film.blood) | The timeline: camera, heartbeat, lightning, the burst. **Start here.** |
| [`main.blood`](main.blood) | Start-up, the title and captions, and the main loop |
| [`score.blood`](score.blood) | The music, made from sine waves and noise |
| [`letters.blood`](letters.blood) | Preparing the title so that the shader can make it 3D |
| [`win/scene.hlsl`](win/scene.hlsl) | The shader that draws every pixel |
| [`win/host.c`](win/host.c) | The window, Direct3D 11 and sound output |

### Everything is a function of time

The film remembers nothing from one frame to the next. Each function in `film.blood` takes the time
`t` in seconds and answers with a number. This one says how strongly the core glows:

```blood
pub fn charge(t: f32) -> f32 {
    if t < CORE || t >= BURST { return 0.0 }
    0.25 + 0.75 * smooth(CORE, HUSH, t) + 0.5 * smooth(HUSH, BURST, t)
}
```

`smooth(a, b, t)` is 0 before `a`, 1 after `b`, and glides from one to the other in between. Most of
the movement in the film is made with it.

This has two advantages. You can look at any moment at once, without playing up to it. And the music
uses the same times as the picture, so the boom and the flash always fall together.

### One frame

The main loop in `main.blood` does this about 60 times a second:

1. Work out `t`, the time since the start.
2. `film.params(t, ...)` puts everything the shader needs into 48 numbers: camera, flash, heartbeat.
3. `Host.frame` hands them to the graphics card, which draws the picture.
4. `next_scale` looks at how long that took. If the card is too slow, the next frame gets fewer
   pixels, so the film stays smooth.

### Blood, C and the shader

Blood calls the C code in `win/host.c` through a list of functions, declared in `main.blood`:

```blood
extern service Host {
    fn open(w: u32, h: u32, show: u32) -> i32 = "intro_open"
    ...
}
```

A function that uses it must say so with `needs { Host }`. You can see from its first line whether a
function touches the outside world. Nothing in `film.blood` does, which makes it easy to test.

## 4. How the picture is made

All of this is in `win/scene.hlsl`.

### Step 1: describe the world

`map` returns the distance to the nearest solid thing, and a number that says what it is: 1 rock,
2 gate, 3 core, 4 title. Each has its own function, and the smallest distance wins.

The core is eight balls, and six streams that wind up to it from the sea. `smin` is a *soft* minimum: where two balls come close, their surfaces melt
together. That is what makes it look like liquid.

### Step 2: turn flat letters into 3D

Windows draws the word as a flat picture. `letters.blood` then works out, for every pixel, how far it
is to the edge of the nearest letter. With that number the shader can give the letters depth, and
make them thicker toward the middle, as if cut with a chisel.

### Step 3: walk the ray

`march` is the loop from your tiny shader, with a limit on the number of steps.

### Step 4: colour the surface

`shade` gives each thing its look. Blood is a dark red that mirrors its surroundings, most of all
where you see it at a flat angle. The glowing cracks are places where a noise function is close to one
chosen value.

### Step 5: the sea

The sea is flat, so no walking is needed: one division tells where the ray meets it. `sea_normal`
tilts the surface with six waves. Then a second ray bounces off and marches again, which gives real
reflections.

### Step 6: make it look like film

`down_ps` and `up_ps` shrink the bright parts and spread them out again, which makes the glow.
`final_ps` adds that glow, light rays, the flash, darker corners, the captions and some film grain.

## 5. Make it yours

You do not have to watch the whole film after every change. This saves still pictures of 3.0 and 25.0
seconds as `shot30.bmp` and `shot250.bmp`, without opening a window:

```powershell
$env:INTRO_SHOT = "30,250"
.\blood-intro.exe
Remove-Item Env:INTRO_SHOT
```

![The title changed to VENOM, with a stone ring behind it](docs/ring.jpg)

### Record a video

With [ffmpeg](https://ffmpeg.org) installed, this draws 32 seconds frame by frame, so the video is smooth even
on a slow computer. It has to go through `cmd`, because PowerShell can damage pictures sent from one
program to another:

```powershell
$env:INTRO_RECORD = "32"
cmd /c "blood-intro.exe | ffmpeg -y -f image2pipe -framerate 60 -c:v bmp -i - -pix_fmt yuv420p picture.mp4"
Remove-Item Env:INTRO_RECORD
ffmpeg -i picture.mp4 -f f32le -ar 44100 -ac 2 -i music.f32 -c:v copy -shortest film.mp4
```

### Your own title

In `write_letters` in `main.blood`, change `"BLOOD"` to your word, and `345u32`, the size of the
letters:

```blood
    let _ = Host.text(std.bytes.of_str("VENOM").view_of(), std.bytes.of_str("Georgia").view_of(), 300u32, 6u32, 300u32, w.to_u32(), h.to_u32(), mut ink)
```

A wider word needs a smaller size. If its ends are cut off, make the size smaller. Capitals work best,
because the picture has little room below the line.

The captions are in `CAPTIONS`, at the top of the same file:

```blood
const CAPTIONS: [str; 5] = ["YOUR NAME PRESENTS", "A WORLD DRAWN IN BLOOD", "PRESS ENTER", "FULL FLASHES", "FEWER FLASHES"]
```

Keep all five. The last two are the answers to the `L` key.

Build again to see it:

```powershell
blood build blood_intro.main --release -o blood-intro.exe
.\blood-intro.exe
```

### Your own timing

The times are at the top of `film.blood`. Lightning strikes at four of them. Make the second strike
come earlier:

```blood
pub const STRIKES: [f32; 4] = [3.6, 6.5, 9.9, 13.4]
```

Build and run. The thunder has moved too, because `score.blood` reads the same list.

### Your own 3D object

Add a stone ring behind the title. In `win/scene.hlsl`, put this just above the comment
`// Returns the distance to the nearest solid`:

```hlsl
// A stone ring that sways behind the title.
float halo(float3 p) {
    if (G.x < 0) return 1e3;                        // only after the burst
    float3 q = p - float3(0, 5, 27);
    q.xz = rot(q.xz, sin(TIME * 0.5) * 0.6);
    float2 r = float2(length(q.xy) - 8, q.z);       // distance to a circle of radius 8
    return (length(r) - 0.5) * 0.9;                 // give that circle a thickness of 0.5
}
```

Then let `map` know about it, just before its `return r;`:

```hlsl
    float y = halo(p); if (y < r.x) r = float2(y, 2);
```

The `2` makes it the same stone as the gates. Try `3` for the core's liquid. Build and run.

You did not touch the light, the sea or the camera. The ring still gets glowing cracks, and the sea
mirrors it, because both work on anything in `map`.

### Your own tune

The bells over the title play the eight notes of `MELODY` in `score.blood`, given in hertz. Play them
backwards:

```blood
const MELODY: [f32; 8] = [220.0, 293.6667, 329.6667, 349.25, 392.0, 440.0, 349.25, 293.6667]
```

## 6. Test it

The timeline, the letters and the music are ordinary functions, so you can test them without a window.
Add this at the end of `film_tests.blood`:

```blood
test "lightning is bright when it strikes and gone a second and a half later" {
    for i in 0..4u64 {
        assert lightning(STRIKES[i] + 0.01) > 0.5
        assert lightning(STRIKES[i] + 1.5) == 0.0
    }
}
```

```powershell
blood test
```

The tests already there check things that are easy to break and hard to notice, such as the camera
never touching a stone gate, and the music looping without a click.

## 7. Ideas to try next

From easiest to hardest:

1. Make the moon bigger: change `R` in `sky`.
2. Make the sea rougher: change the first `a` in `sea_normal`.
3. Add a second ring, smaller and turning the other way.
4. Move the camera differently in the first shot, in `camera` in `film.blood`.
5. Add a fifth shot of your own between two others.
6. Start your own game when `Enter` is pressed.

### If something goes wrong

| Problem | Likely reason |
|---|---|
| `blood` is not found | Open a new PowerShell window after installing it. |
| `The intro could not start (step 7)` | The shader has a mistake. The lines above the message say where. |
| Your object has holes or torn edges | Its distance is too large somewhere. Multiply it by a number below 1, such as `0.7`. |
| It looks blocky | Your graphics card is too slow for full resolution. Press `F` for a smaller window. |
| It does not compile on a newer Blood | The language is still changing. Install 0.0.28 with `-Version 0.0.28`. |

`blood guide` prints the language guide, and `blood guide std` lists the standard library.

## Sharing and licence

Questions, fixes and pictures of your own openings are welcome as issues and pull requests.

If you liked this one, [Nebula](https://github.com/distorx/nebula) teaches Blood's own `ui` library by
building a 3D dashboard.

Blood Intro is an independent community project, not an official part of Blood. It is free to use,
change and share under the [MIT licence](LICENSE).
