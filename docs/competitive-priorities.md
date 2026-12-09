# How Spectra can stand out

Aim to be the quickest way to answer “What changed, and what can I safely do about it?” Do not lead with the number of metrics or promise visibility identical to Apple's privileged monitor.

| Priority | Direction | Acceptance criterion |
|---|---|---|
| 1 | Add an investigation entry point from an alert, spike, or timeline event. Prefill the time range; show changed processes, baseline deviations, and unavailable evidence together. | A tester can move from a recorded memory-pressure spike to the relevant process evidence without searching across tabs. A simultaneous process is labeled correlated, not causal. |
| 2 | Explain metric coverage at point of use. Offer a concise “Why unavailable?” next to restricted or hardware-dependent data, with instructions only when a remedy exists. | A tester can distinguish unsupported hardware, delayed opt-in network collection, and missing permission without reading source code or seeing false zeroes. |
| 3 | Measure trust and usability before expanding sensors. Run launch, permissions, overhead, menu bar, and overlay checks across representative hardware and display layouts; publish a compatibility matrix and a repeatable method before stronger launch claims. | Each supported combination records the exact build and OS, what is measured vs estimated, and known failures. Include safe process-control and assistant-confirmation regression checks. |

Apple's Activity Monitor already covers system and process views for CPU, memory, energy, disk, and network. iStat Menus has mature menu bar, history, sensor, and notification presentation. Stats offers a broad open-source menu bar monitor. Treat those strengths as the baseline rather than claiming competitors lack them. Spectra's opportunity is to connect a change, its evidence, and a safe next action in one workflow.

Primary references:
- Apple Activity Monitor guide: https://support.apple.com/guide/activity-monitor/welcome/mac
- iStat Menus product change history: https://bjango.com/mac/istatmenus/versionhistory/
- Stats official repository: https://github.com/exelban/stats
