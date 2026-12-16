import Foundation
import VoiceHostCore

// Entry point for MacHUD's voice host (Contents/Helpers/MacHUDVoice).
// `--train-wake` runs in a short-lived low-priority worker mode so Kokoro + MLX memory is
// reclaimed on exit and cancellation never disturbs live dictation or the orb.
if WakeTrainerCLI.isTrainerInvocation(CommandLine.arguments) {
    WakeTrainerCLI.run(arguments: CommandLine.arguments)
}

// MACHUD_VOICE_HEADLESS=1 runs without the orb, for isolated test runs that must not put
// windows on screen.
MainActor.assumeIsolated {
    if ProcessInfo.processInfo.environment["MACHUD_VOICE_HEADLESS"] == "1" {
        VoiceHostMain.run(makePresenter: { _ in HeadlessVoicePresenter() })
    } else {
        VoiceHostMain.run(makePresenter: { actions in VoiceOrbPresenter(actions: actions) })
    }
}
