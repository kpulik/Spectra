import AppKit
import Foundation
import FoundationModels
import SwiftUI

/// Entry point. Branches to the data-layer harness before AppKit is touched, so
/// `Spectra --selftest` runs cleanly in a terminal or CI with no window server.
@main
enum SpectraMain {
    static func main() {
        let arguments = CommandLine.arguments

        if arguments.contains("--selftest") {
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                await SelfTest.run()
                semaphore.signal()
            }
            semaphore.wait()
            return
        }

        if arguments.contains("--assistant-selftest") {
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                guard #available(macOS 26.0, *) else {
                    print("SKIP: requires macOS 26 or later")
                    semaphore.signal()
                    return
                }
                let languageModel = SystemLanguageModel.default
                print("availability: \(String(describing: languageModel.availability))")
                guard languageModel.isAvailable else {
                    print("SKIP: on-device model unavailable")
                    semaphore.signal()
                    return
                }
                do {
                    // No tools here or in the app session. A successful String response
                    // proves the framework is linked and the local model can answer.
                    let session = LanguageModelSession(
                        tools: [], instructions: "Answer in one short sentence. Never take actions."
                    )
                    let response = try await session.respond(
                        to: "A Mac has elevated memory pressure. Name one safe first step."
                    )
                    let answer = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    print("response: \(answer)")
                    print(answer.isEmpty
                          ? "FAIL: empty response"
                          : "PASS: live on-device assistant response")
                } catch {
                    print("FAIL: \(error)")
                }
                semaphore.signal()
            }
            semaphore.wait()
            return
        }

        if arguments.contains("--help") || arguments.contains("-h") {
            print("""
                Spectra - native macOS system monitor

                Usage:
                  Spectra              Launch the application
                  Spectra --selftest   Validate the data layer against this machine and exit
                  Spectra --assistant-selftest
                                       Validate the on-device assistant and exit
                  Spectra --ui-smoke-test
                                       Render and validate critical app interaction surfaces
                  Spectra --benchmark-background
                                       Run a deterministic menu-bar-only measurement session
                  Spectra --help       Show this message
                """)
            return
        }

        SpectraApplication.main()
    }
}
