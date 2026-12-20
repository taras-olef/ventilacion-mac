# Credits

Brisa is an original implementation written from scratch. Its code was not
copied from any project, and no closed-source application was decompiled or
disassembled. Features were designed from publicly advertised behaviour of
commercial fan utilities (fan curves, automatic boost rules, alerts,
diagnostics), the same way any competing product would.

The knowledge of how the Apple SMC behaves on Apple Silicon comes from public,
open-source community research. Thank you to:

| Project | License | What we learned from it |
|---|---|---|
| [exelban/stats](https://github.com/exelban/stats) | MIT | `Ftst` unlock sequence for M1–M4, lowercase `F%dmd` mode key on M5, HID temperature sensors on Apple Silicon |
| [2dubu/macfanctl](https://github.com/2dubu/macfanctl) | MIT | AppleSMC parameter block layout, `flt ` little-endian encoding, mode-key probing on M5 Max |
| [BeastOrange/CurveFan](https://github.com/BeastOrange/CurveFan) | MIT | Daemon + socket architecture, fail-safe restore ideas, SMC key tables |
| [agoodkind/macos-smc-fan](https://github.com/agoodkind/macos-smc-fan) | — | Original research on manual mode for Apple Silicon fans |
| [yujitach/MenuMeters](https://github.com/yujitach/MenuMeters) | GPL | Discovery of the HID temperature sensor interface on Apple Silicon (idea only, no code) |

The meanings of "previous shutdown cause" codes come from community-maintained
tables; Apple does not publish an official list.
