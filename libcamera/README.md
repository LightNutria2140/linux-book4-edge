# libcamera for the Galaxy Book4 Edge front camera (OV02C10)

The kernel side needs the `ov02c10` driver from this tree loaded with `alt_pll=1`
(see the main README). This folder has what libcamera needs on top of that.
Upstream libcamera (checked up to v0.8.0, November 2026) has no OV02C10 support,
so the patches are needed for both versions below.

Based on [ciscobugger/book4-edge-linux](https://github.com/ciscobugger/book4-edge-linux)
(15.6" X1 Plus), which got this camera working first.

## Patches

| folder | libcamera | patches |
|---|---|---|
| `v0.7.2/` | 0.7.2 | ciscobugger's 0001 (sensor helper) and 0002 (Adjust reads the tuning file), 0003 (installs `ov02c10.yaml`), 0004 (low light, white balance limits, black level per colour) and 0005 (GPU noise reduction, corners, highlights, shadows) |
| `v0.8.0/` | 0.8.0 | 0001-0003 only, ported: 0.8.0 renamed the soft ISP IPA from `simple` to `softisp`. 0004 and 0005 aren't ported yet, so its tuning file is the older, simpler one |

- **0001** adds the OV02C10 sensor helper. Without it auto-exposure never raises the gain and the
  picture stays black.
- **0002** lets the tuning file set gamma/contrast/saturation (PipeWire never sets them).
- **0003** installs the tuning file `ov02c10.yaml` (also in this folder; 0005 updates it).
- **0004** adds optional tuning file keys for the IPA:
  - `Agc`: `minFps` lowers the frame rate in the dark for a longer exposure, then
    `maxDigitalGain` uses the sensor's digital gain. Without them, a dim room stays dark: exposure
    and analogue gain were both at their maximum.
  - `Awb`: `redGain` / `blueGain` limits keep the white balance near the room light's own, so a
    mostly red scene can't tint the picture.
  - `BlackLevel`: `blackLevelRGB` sets one black level per colour. With one level for all three,
    the shadows turned green (64) or blue (48).
- **0005** adds a second GPU pass with edge-preserving noise reduction (`denoise`), and
  `lensShading` (darker corners), `highlightRolloff` (cyan highlights) and `shadowChroma` (colour
  noise in shadows). These work on the GPU path only.

The tuning file was picked on the 16" from side-by-side photos in a dim room: ciscobugger's colour
matrix at half strength (the full one doubled the blue noise; without a matrix libcamera ignores
the saturation setting and the picture looks washed out), saturation 1.6, down to 15 fps and 2x
digital gain in the dark, and the white balance limits measured on white paper under warm room
light. Other light may need wider `redGain`/`blueGain` limits.

## Which libcamera, exactly

The tested setup is **libcamera v0.7.2** (tag `v0.7.2`, commit
`191e202178f02430b5942397c70d215cdd2056fa`, 10 July 2026) with all five patches in `v0.7.2/`.
That is what the Galaxy Book4 Edge 16" runs, and the only version with 0004 and 0005 (low light,
noise reduction, GPU fixes). `v0.8.0/` (tag `v0.8.0`, commit
`df8e348d64b4932a0676256ed24f0da3ee9438bc`) only has 0001-0003. The patches don't apply across
versions. They are `git format-patch` files except ciscobugger's v0.7.2 0001, which needs
`--recount`.

Build tools on Fedora (tested):

```
sudo dnf install git meson ninja-build gcc-c++ python3-jinja2 python3-pyyaml python3-ply \
    libyaml-devel gnutls-devel libdrm-devel systemd-devel mesa-libEGL-devel mesa-libGLES-devel \
    gstreamer1-devel gstreamer1-plugins-base-devel
```

Get, patch and build it:

```
git clone https://gitlab.freedesktop.org/camera/libcamera.git && cd libcamera
git checkout v0.7.2        # must be 191e2021
git apply --recount /path/to/libcamera/v0.7.2/0001-*.patch
git apply /path/to/libcamera/v0.7.2/000[2-5]-*.patch
meson setup build --buildtype=release --prefix=/usr -Dpipelines=simple -Dipas=simple \
    -Dsoftisp-gpu=enabled -Dgstreamer=enabled -Dv4l2=enabled -Dcam=enabled \
    -Dqcam=disabled -Dlc-compliance=disabled -Ddocumentation=disabled -Dtest=false
ninja -C build
```

`-Dsoftisp-gpu=enabled` makes the build stop if the EGL/GLES headers are missing, instead of
quietly leaving out the GPU path. (On Fedora `--libdir` is `lib64` by default; other
distributions pick their own.)

Install it with `sudo meson install -C build`, copy `configuration.yaml` (below) to
`/etc/libcamera/`, and restart: `systemctl --user restart wireplumber pipewire xdg-desktop-portal`.
This replaces the files of any libcamera already in `/usr`, so keep the package manager away
from it. On Fedora (as on the test laptop): remove the package without its dependents, so
PipeWire's camera plugin stays, and exclude it from updates:

```
sudo rpm -e --nodeps $(rpm -qa 'libcamera*')    # libcamera, -ipa, -tools, ... whichever are installed
echo 'exclude=libcamera*' | sudo tee -a /etc/dnf/dnf.conf
```

Without the `exclude`, an update can bring the package back over this build. To check it:
`cam -l` should list "Internal front camera", and `journalctl --user -b | grep GL_RENDERER` shows
the GPU once an app has used the camera.

For 0.8.0 (0001-0003 only):

```
git checkout v0.8.0 && git am /path/to/libcamera/v0.8.0/*.patch
```

## Settings

- `configuration.yaml`: puts the soft ISP on the GPU, where 0005's noise reduction and fixes run
  (about 7 ms per frame on the Adreno X1-85). Put it in `~/.config/libcamera/configuration.yaml`
  (or `/etc/libcamera/`), or set `LIBCAMERA_SOFTISP_MODE=gpu`. Without patches 0004-0005 use
  `mode: cpu` instead: there the GPU path gave a black picture (no statistics for auto-exposure).
  A libcamera built without EGL always uses the CPU.
- `52-book4-hide-raw-camss.conf`: WirePlumber rule so apps see one "Built-in Front Camera"
  instead of the 16 raw CAMSS video nodes. Put it in `~/.config/wireplumber/wireplumber.conf.d/`.
- Browsers: Firefox needs `media.webrtc.camera.allow-pipewire = true`, Chromium the
  `WebRtcPipeWireCamera` flag.

## Testing without installing

From the build directory: `./build/src/apps/cam/cam -c1 --capture=60 --metadata`
(test through libcamera only; plain `v4l2-ctl` streaming never powers the CSI PHY).
Tested on the 16" (X1E80100): 0.7.2 and 0.8.0, 1928x1092 at 32.56 fps, auto-exposure working,
image upright and not mirrored (no flip patch needed on the 16").

## Known limitations

- Some grain remains in a dark room: 0005's noise reduction works on one frame at a time, while
  Windows uses the Qualcomm ISP with multi-frame noise reduction.
- The lens shading correction is a simple radial curve, not a calibrated map.
- The CPU path has the low-light and white balance changes (0004), but not 0005.
