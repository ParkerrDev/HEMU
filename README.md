<p align="center">
  <img src="Doc/Brand.svg" alt="HEMU — TempleOS font, sword and scales" width="960">
</p>

# HEMU

**A TempleOS machine for the browser and Linux.** HolyC implements the x86 interpreter, JIT and device handlers. HolyC-wasm supplies the browser host. Resume the V5.03 desktop through a HolyC x86-64 emulator or a native KVM host.

**[Try it in TempleOS-Web →](https://templeosweb.netlify.app/)**

---

<details>
<summary><b>Run in a browser</b></summary>

<br>

With Node.js 22.19 or later, run from this checkout:

```sh
while read dir url sha; do git clone -q "$url" "$dir" && git -C "$dir" checkout -q "$sha"; done <Siblings.txt
npm install --prefix holyc-wasm/Apps/HEMU
sh Misc/Build.sh
sh Misc/Serve.sh
```

Open the local URL printed by the server. This standalone desktop uses the same engine as TempleOS-Web, with automatic C: storage in the browser.

[Browser runtime](https://github.com/ParkerrDev/HolyC-wasm/blob/master/Apps/HEMU/README.md)

</details>

---

<details>
<summary><b>Run on Linux</b></summary>

<br>

The native host needs x86-64 Linux, KVM, Wayland, a C compiler, Python 3 and ALSA development headers.

```sh
Linux/make_hemu
```

This **builds and installs** HEMU under `~/.local/share/HEMU`, adds a TempleOS launcher and, under Hyprland, installs **Super+Alt+T**. Disk writes in this Linux host are discarded when it exits.

[Installation, removal and native host details](Doc/Guide.md#linux)

</details>

---

<details>
<summary><b>Machine and limits</b></summary>

<br>

The captured desktop already contains the Take Tour question and native display corrections. HEMU restores matching RAM, registers and disk sectors; it does not run the DVD's 16-bit BIOS loader.

The browser engine executes TempleOS machine code with a HolyC CPU/device interpreter and an x86-to-WASM JIT. Web Optimization accelerates selected stock drawing routines by default. Disable it to execute their original guest instructions; both modes keep the instruction-level JIT. It implements the hardware and instructions used by the supported TempleOS workloads, not a general PC.

Run `sh Misc/Test.sh --lines` to check the 4,999-line machine-source budget. The check counts physical lines, including comments and blanks, in the HolyC interpreter, JIT, storage backend and native device model. Shared files count once across builds. Both stock register captures count. New HolyC files under `Kernel/` and `Linux/` count by default.

The report also gives the sizes of the TempleOS guest window app and the demo and self-test programs. The machine uses the HolyC-wasm runtime for memory and graphics primitives, including its shared span and triangle rasterizers. The budget measures the HEMU sources. Compiler and runtime sources, browser workers and the native KVM host are separate dependencies.

[Architecture and supported behavior](Doc/Guide.md) · [Capture recipe](Misc/Capture/README.md)

</details>

---

<details>
<summary><b>Development and credits</b></summary>

<br>

```sh
sh Misc/Test.sh
```

[Checks and coverage](https://github.com/ParkerrDev/HolyC-wasm/blob/master/Apps/HEMU/Kernel/Test/README.md) · [Host interface](Kernel/Host.HC) · [HolyC-wasm compiler](https://github.com/ParkerrDev/HolyC-wasm)

TempleOS, HolyC, the sword-and-scales artwork and the 8×8 system font were created by **Terry A. Davis**. TempleOS is public domain. The banner uses its font and artwork.

</details>
