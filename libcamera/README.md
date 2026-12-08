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
| `v0.7.2/` | 0.7.2 | ciscobugger's 0001 (sensor helper) and 0002 (Adjust reads the tuning file), plus 0003 (installs `ov02c10.yaml`) |
| `v0.8.0/` | 0.8.0 | the same three, ported: 0.8.0 renamed the soft ISP IPA from `simple` to `softisp` |

- **0001** adds the OV02C10 sensor helper. Without it auto-exposure never raises the gain and the
  picture stays black.
- **0002** lets the tuning file set gamma/contrast/saturation (PipeWire never sets them).
- **0003** installs the tuning file `ov02c10.yaml` (also in this folder). It has no colour matrix:
  ciscobugger's matrix roughly doubled the blue noise in dim light on the 16".

Use the folder that matches your libcamera version; the patches do not apply across versions.
They are `git format-patch` files except ciscobugger's v0.7.2 0001, which needs `--recount`:

```
git clone https://gitlab.freedesktop.org/camera/libcamera.git && cd libcamera
git checkout v0.8.0
git am /path/to/libcamera/v0.8.0/*.patch
# v0.7.2: git apply --recount v0.7.2/0001-*.patch && git apply v0.7.2/0002-*.patch v0.7.2/0003-*.patch
meson setup build -Dpipelines=simple && ninja -C build
```

## Settings

- `configuration.yaml`: forces the soft ISP onto the CPU. In GPU mode auto-exposure gets no
  statistics and the picture stays black (seen with 0.7.2). Put it in
  `~/.config/libcamera/configuration.yaml` (or `/etc/libcamera/`), or set
  `LIBCAMERA_SOFTISP_MODE=cpu`. A libcamera built without EGL always uses the CPU.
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

- Grainy in dim light: the soft ISP has no noise reduction (Windows uses the Qualcomm ISP with
  multi-frame noise reduction).
- Dark corners: no lens shading correction.
