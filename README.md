# ![Podbay for Omarchy](docs/readme-banner.svg)

**AirPods controls in your [Omarchy](https://omarchy.org) bar.** Check battery
levels, switch listening modes, and connect when you open the case. Podbay’s
pixel-art AirPods follow your current theme.

[Install](#install) · [Bar controls](#usage) · [Settings](#settings) · [How it works](#how-it-works)

![Podbay panel](preview.png)

<img src="docs/max-anc.gif" width="260" alt="Pixel-art AirPods Max with noise cancellation rings">
<img src="docs/pro-music.gif" width="260" alt="Pixel-art AirPods Pro dancing to music">

## Features

- **AirPods Max and AirPods Pro:** animated pixel art in your Omarchy theme,
  redrawn when you switch themes.
- **Battery:** left, right and case (or the Max's single battery), read from
  the AirPods.
- **Noise control:** Off, Transparency, Adaptive, ANC. Set it here, or press
  the button on the AirPods and Podbay follows. On models that have them: the
  Adaptive noise slider, Conversation Awareness, and noise control with one
  AirPod in.
- **Ear detection:** take a bud out and what plays on the AirPods pauses; put
  it back and exactly those players resume. Pause on one bud out, only when
  both are out, or never.
- **Battery warnings:** a notification when a bud, the case or the Max falls
  to 10 % off charge, and when the AirPods drop while you wear them. The bar
  icon turns the urgent colour when a bud is at 20 % or less.
- **Asks to connect:** open the case or take the Max out and a notification
  says *AirPods Max 2 detected · Connect?* with **Connect** and **Ignore**.
  Connect, and sound and mic move to them; disconnect, and everything goes
  back. Ignore it or let it time out (15 s) and nothing connects until you put
  them away and take them out again; the panel still connects them by hand.
- **Pair with confirmation:** put AirPods in pairing mode, then click Pair
  beside the device you recognize.
- **Several pairs:** put them in order of preference; the higher pair wins and
  takes over. Or set a pair to connect only by hand.
- **Dances to the music:** sound waves off the Max's cups, an equalizer between
  the Pro buds, while the panel is open.

## Requirements

| Needs | Ships with Omarchy |
|---|---|
| Bluetooth adapter with BLE support | hardware |
| BlueZ (`bluez`) | yes |
| `python3`, `python-dbus`, `python-gobject` | yes |
| `pactl` and `parec` (`libpulse`) | yes |
| `omarchy-audio-output-set-default`, `omarchy-audio-input-set-default`, `omarchy-notification-send` | yes |

All of these ship with Omarchy, so there is nothing extra to install.

## Install

```bash
omarchy plugin add https://github.com/jvdp11/omarchy-podbay.git --enable
omarchy bar move jvdp.podbay --after omarchy.bluetooth   # optional: next to Bluetooth
```

## Usage

Screenshots of the panel and bar:

<img src="docs/panel-now.png" width="300" alt="Now tab"> <img src="docs/bar.png" width="300" alt="Podbay in the bar">


1. **Pair:** open the panel (click the icon), then
   - **AirPods Pro:** open the case and hold the button on the back,
   - **AirPods Max:** hold the noise control button,

   until the light flashes white. Click Pair beside the device you recognize; Podbay then pairs and connects it.
2. **From then on:** open the case or take the Max out, and press **Connect** in the notification.
   Sound and microphone follow; disconnect and they go back to what you had.

| In the bar | |
|---|---|
| Click | Open the panel |
| Right click | Next listening mode |
| Middle click | Connect / disconnect |

The icon turns your accent colour while noise cancelling and pulses when there
are AirPods around to pair. The panel has a **?** button with all of this.

### Commands

```bash
omarchy-shell jvdp.podbay status        # JSON: text, devices, nearby
omarchy-shell jvdp.podbay mode anc      # anc | transparency | adaptive | off
omarchy-shell jvdp.podbay cycle         # next listening mode
omarchy-shell jvdp.podbay toggle        # connect / disconnect
omarchy-shell jvdp.podbay accept <address>   # yes to a connect offer (what the Connect button runs)
omarchy-shell jvdp.podbay pair          # look for AirPods in pairing mode (90 s)
```

Bind one to a key in `~/.config/hypr/bindings.lua`, for example
`o.bind("SUPER + ALT + N", "AirPods mode", 'omarchy-shell jvdp.podbay cycle')`.

## Settings

In the panel's Settings tab, saved in `~/.config/omarchy/omarchy-podbay.json`:

| Key | Default | |
|---|---|---|
| `autoConnect` | `true` | Ask to connect when they appear (case open, Max out): a notification with **Connect** and **Ignore**. No answer is a no |
| `autoPair` | `false` | Legacy setting; automatic pairing is disabled even if an old file says true |
| `useOutput` / `useMic` | `true` | Move sound / microphone to the AirPods |
| `soundReactive` | `true` | Pixels dance to the music (panel open only) |
| `earPause` | `"one"` | Pause media when one bud comes out, `"both"` are out, or `"off"` |
| `barPercent` | `true` | Battery percentage beside the bar icon |
| `notify` | `true` | Notifications on connect, pairing mode, pair, low battery and a drop while worn. Unpaired AirPods merely nearby (often a colleague's) stay silent |
| `order`, `manualOnly` | | Order of preference, hand-only pairs (Devices tab) |

While the AirPods microphone is in use, Bluetooth drops to call quality. That
is Bluetooth headsets on any OS; turn off `useMic` to keep your own mic.

## How it works

```
 AirPods ──BLE adverts──▶ ┌──────────────────┐ ──JSON lines──▶ ┌─────────────┐
          (case open,      │  podbay-daemon   │                 │ Service.qml │──▶ bar + panel
           battery, lid)   │  Python · D-Bus  │ ◀──commands──── └─────────────┘
 AirPods ◀──AAP / L2CAP──▶ │  BlueZ agent     │
          (mode, battery,  └──────────────────┘
           ear detection)        │ pactl / omarchy-audio-*
                                 ▼
                          sound + mic routing
```

- **Here or not:** AirPods broadcast Apple *proximity pairing* messages over
  Bluetooth LE when the case opens or the Max wakes: model, battery (10 % steps),
  lid. Podbay scans for them briefly (6 s every 30 s) and only while no AirPods
  are connected, since scanning next to an audio stream can make it stutter.
- **Whose pair:** those messages say only the model, from a random address.
  While connected, your AirPods hand Podbay their identity key (IRK, kept in
  `~/.local/state/podbay/keys.json`, owner-only), and from then on only messages
  that key resolves count as yours; anyone else's show as "AirPods Pro 3 nearby".
  Before the first connection, a message of your model counts only from close by.
- **Pairing:** in pairing mode those messages carry the pair's classic address;
  Podbay searches classic Bluetooth; a device-specific Pair click authorizes
  pairing over it (AirPods do not pair audio over LE). The agent accepts only
  that pairing request and Bluetooth audio services.
- **Noise control, battery, ears:** AAP, Apple's accessory protocol, on L2CAP
  PSM `0x1001`. Protocol details thanks to
  [LibrePods](https://github.com/kavishdevar/librepods); the extra controls,
  per-model capabilities, ear-pause and low-battery rules follow
  [Pods](https://github.com/superultrainc/pods) (MIT).
- **Pausing media:** MPRIS over the session bus. Only players that were
  playing, and only while sound goes to the AirPods; resume touches only those
  players, and only if they are still paused.
- **Music:** `bin/podbay-levels` reads what is playing (`parec`), splits it into
  eight bands with Goertzel filters, about 20 times a second. It only runs while
  the panel is open.

### Models

| Model | Product id | Kind |
|---|---|---|
| AirPods Pro / Pro 2 / Pro 2 (USB-C) | `0x200E` `0x2014` `0x2024` | case + buds |
| AirPods Pro 3 | `0x2027` (unconfirmed) | case + buds |
| AirPods Max / Max (USB-C) | `0x200A` `0x201F` | over-ear |
| AirPods Max 2 | `0x202D` (confirmed) | over-ear |
| AirPods 1–4 | `0x2002` `0x200F` `0x2013` `0x2019` `0x201B` | case + buds |
| AirPods 5 | `0x2030` `0x2036` (unconfirmed) | case + buds |

Unknown `0x20xx` ids still work; the kind is guessed from the name or the
broadcast. Seen one that is wrong? Open an issue with the id from
`omarchy-shell jvdp.podbay status`.

## Troubleshooting

- **No notification when I open the case:** `autoConnect` or `notify` may be off
  (Settings tab). The pair is also skipped while it is set to connect by hand,
  and scanning only runs while no AirPods are connected.
- **Pair does nothing or the AirPods are not listed:** they must be in pairing
  mode (light flashing white). Unpaired AirPods merely nearby are not offered.
- **Sound stays on the old output:** check that `pactl` and the
  `omarchy-audio-*-set-default` commands work, and that `useOutput` is on.
- **Mic quality drops to call quality:** turn off `useMic` to keep your own mic.
- **Wrong model or kind:** open an issue with the id from
  `omarchy-shell jvdp.podbay status`.

## Remove

```bash
omarchy plugin remove jvdp.podbay
rm ~/.config/omarchy/omarchy-podbay.json
rm -r ~/.local/state/podbay
```

The first file holds your settings; the state directory holds
`audio-previous.json`, the sound and mic defaults Podbay restores on
disconnect. Paired AirPods stay in BlueZ; remove them in the Bluetooth settings
or with `bluetoothctl remove <address>`. Delete any key binding you added to
`~/.config/hypr/bindings.lua`.

## Develop

```
bin/podbay-daemon    BlueZ, proximity adverts, AAP, pairing agent, audio routing
bin/podbay-levels    music levels for the animation
Service.qml          runs the daemon, holds state, prefs, notifications, IPC
BarWidget.qml        bar icon and the panel (Now, Devices, Settings tabs and a ? help button)
PodStage.qml         the animated pixel scene
Sprites.js           generated by tools/sprites.py (edit that)
```

- Clone the repo anywhere; run the offline tests with
  `python3 -B -m unittest discover -s tests`.
- Run `node tests/display_text.test.cjs` for shared tooltip and notification text
  handling, and `omarchy plugin validate .` to check the manifest.
- `tools/sprites.py --preview` regenerates `Sprites.js` and writes a preview PNG.
- `tools/StagePreview.qml` renders the scene's states off-screen.

New Bluetooth devices always need a device-specific Pair click: nearby
advertisements and names never approve pairing, and service authorization is
limited to Bluetooth audio profiles. A connect offer can be accepted only once,
for 15 seconds, and only while the pair is still eligible.

## License

MIT, see [LICENSE](LICENSE). Not affiliated with Apple. AirPods is a trademark
of Apple Inc. Protocol details thanks to
[LibrePods](https://github.com/kavishdevar/librepods).
