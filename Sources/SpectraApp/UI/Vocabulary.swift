import SwiftUI
import SpectraCore

/// Every user-facing term that changes between Technical and Plain English.
///
/// AGENTS.md section 43 asks for the *whole* interface to adapt, not one panel. Before this
/// existed the toggle only reached the process inspector and one Overview paragraph, so it
/// looked broken everywhere else. Routing labels through here means adding a term in one
/// place updates every view that uses it.
enum Term {
    case pid, parentPID, threads, cpuTime, state, user, executable, bundleIdentifier
    case memoryPressure, memoryUsed, appMemory, wired, compressed, cachedFiles, swap
    case residentSize, virtualSize, footprint
    case idleWakeups, contextSwitches, energyScore, daemon, loadAverage
    case gpuUtilisation, diskRead, diskWrite, networkIn, networkOut
    case thermalState, systemPower, fanSpeed
}

struct Vocabulary {
    let mode: LanguageMode

    var isPlain: Bool { mode == .plain }

    /// The short label used in table headers, card titles and fact rows.
    func label(_ term: Term) -> String {
        switch (term, isPlain) {
        case (.pid, false): "PID"
        case (.pid, true): "Process ID"
        case (.parentPID, false): "Parent PID"
        case (.parentPID, true): "Started by"
        case (.threads, false): "Threads"
        case (.threads, true): "Tasks running"
        case (.cpuTime, false): "CPU Time"
        case (.cpuTime, true): "Processor time used"
        case (.state, false): "State"
        case (.state, true): "Status"
        case (.user, false): "User"
        case (.user, true): "Account"
        case (.executable, false): "Executable"
        case (.executable, true): "Program file"
        case (.bundleIdentifier, false): "Bundle identifier"
        case (.bundleIdentifier, true): "App identifier"

        case (.memoryPressure, false): "Memory Pressure"
        case (.memoryPressure, true): "Memory strain"
        case (.memoryUsed, false): "Memory Used"
        case (.memoryUsed, true): "Memory in use"
        case (.appMemory, false): "App Memory"
        case (.appMemory, true): "Used by apps"
        case (.wired, false): "Wired"
        case (.wired, true): "Reserved by macOS"
        case (.compressed, false): "Compressed"
        case (.compressed, true): "Squeezed to save space"
        case (.cachedFiles, false): "Cached Files"
        case (.cachedFiles, true): "Kept handy for speed"
        case (.swap, false): "Swap"
        case (.swap, true): "Overflow to disk"

        case (.residentSize, false): "Resident size"
        case (.residentSize, true): "RAM in use now"
        case (.virtualSize, false): "Virtual size"
        case (.virtualSize, true): "Address space reserved"
        case (.footprint, false): "Memory footprint"
        case (.footprint, true): "Memory used"

        case (.idleWakeups, false): "Idle Wakeups"
        case (.idleWakeups, true): "Wake-ups per second"
        case (.contextSwitches, false): "Context switches"
        case (.contextSwitches, true): "Task switches"
        case (.energyScore, false): "Energy"
        case (.energyScore, true): "Battery cost"
        case (.daemon, false): "Daemon"
        case (.daemon, true): "Background service"
        case (.loadAverage, false): "Load average"
        case (.loadAverage, true): "Queue of waiting work"

        case (.gpuUtilisation, false): "GPU"
        case (.gpuUtilisation, true): "Graphics"
        case (.diskRead, false): "Disk read"
        case (.diskRead, true): "Reading from disk"
        case (.diskWrite, false): "Disk write"
        case (.diskWrite, true): "Writing to disk"
        case (.networkIn, false): "Received"
        case (.networkIn, true): "Downloaded"
        case (.networkOut, false): "Sent"
        case (.networkOut, true): "Uploaded"

        case (.thermalState, false): "Thermal state"
        case (.thermalState, true): "Running hot?"
        case (.systemPower, false): "System power"
        case (.systemPower, true): "Electricity used"
        case (.fanSpeed, false): "Fan speed"
        case (.fanSpeed, true): "Cooling fans"
        }
    }

    /// The longer help text. Technical wording states the mechanism; plain wording states
    /// what it means for the person reading it.
    func explanation(_ term: Term) -> String {
        switch (term, isPlain) {
        case (.pid, false):
            "Process identifier assigned by the kernel. Reused after a process exits."
        case (.pid, true):
            "A number macOS uses to tell running programs apart. It changes every time the program starts."
        case (.memoryPressure, false):
            MetricHelp.memoryPressure
        case (.memoryPressure, true):
            """
            How hard macOS is having to work to find memory for what you are doing.

            Normal means there is plenty. Elevated means macOS is shuffling things around \
            to cope. Critical means it is genuinely short, and that is usually when a Mac \
            starts feeling slow.

            This matters far more than how much memory is "in use". A healthy Mac uses \
            nearly all of its memory on purpose.
            """
        case (.memoryUsed, false): MetricHelp.memoryUsed
        case (.memoryUsed, true):
            """
            Memory currently holding your apps, plus what macOS has reserved and compressed.

            A high number is not a problem by itself. macOS deliberately fills memory it \
            would otherwise waste.
            """
        case (.wired, false): MetricHelp.wired
        case (.wired, true):
            "Memory macOS has locked down for itself and for hardware. It cannot be moved out of the way."
        case (.compressed, false): MetricHelp.compressed
        case (.compressed, true):
            "Memory macOS has squashed down to make room, rather than pushing it out to disk. Squashing is much faster than the disk."
        case (.swap, false): MetricHelp.swap
        case (.swap, true):
            "When memory runs out, macOS parks some on the disk. Disks are far slower than memory, so a lot of this alongside high strain is why a Mac feels sluggish."
        case (.energyScore, false): MetricHelp.energyImpact
        case (.energyScore, true):
            """
            A rough ranking of what is draining your battery hardest right now.

            It is worked out from how much processor and graphics time each program uses, \
            how often it wakes the machine up, and how much it reads and writes.

            Higher means more drain. The number itself has no unit, so use it to compare \
            programs, not as a measurement.
            """
        case (.idleWakeups, false):
            "Wakeups per second from idle, from ri_interrupt_wkups and ri_pkg_idle_wkups."
        case (.idleWakeups, true):
            "How often this program nudges the processor awake. Frequent nudges stop your Mac resting, which costs battery even when the program looks idle."
        case (.loadAverage, false): MetricHelp.loadAverage
        case (.loadAverage, true):
            "How much work is queued waiting for the processor, averaged over the last 1, 5 and 15 minutes. Compare it to your core count: below that, nothing is really waiting."
        case (.thermalState, false): MetricHelp.thermal
        case (.thermalState, true):
            "Whether macOS thinks your Mac is too hot. If it says Serious or Critical, it is slowing things down on purpose to cool off. That is normal under heavy work."
        case (.systemPower, false):
            "Total system power draw reported by the SMC, in watts. A direct measurement."
        case (.systemPower, true):
            "How much electricity your Mac is drawing right now. Measured by the hardware, not estimated."
        case (.gpuUtilisation, false): MetricHelp.gpu
        case (.gpuUtilisation, true):
            "How busy the graphics chip is. Video, games, animation and some AI work all use it."
        default:
            ""
        }
    }
}

extension AppModel {
    /// Convenience so views can write `model.vocabulary.label(.pid)`.
    var vocabulary: Vocabulary {
        Vocabulary(mode: preferences.values.languageMode)
    }
}
