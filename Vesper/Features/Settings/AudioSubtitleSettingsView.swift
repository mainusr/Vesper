import SwiftUI

/// The languages to watch in, and where subtitles missing from a video are looked for.
struct AudioSubtitleSettingsView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PlaybackLanguagePreferences.audioKey) private var audio = ""
    @AppStorage(PlaybackLanguagePreferences.subtitlesKey) private var subtitles = ""
    @AppStorage(SubtitleStylePreferences.styledSubtitlesKey) private var styledSubtitles = true
    @AppStorage(SubtitleStylePreferences.styledSubtitlesInPiPKey) private var styledSubtitlesInPiP = true

    var body: some View {
        Form {
            Section {
                LanguagePicker("Audio", selection: $audio, none: "Video’s default")
                LanguagePicker("Subtitles", selection: $subtitles, none: "Off")
            } header: {
                Text("Preferred Languages")
            } footer: {
                Text("Used whenever a video includes them.")
            }
            Section {
                SettingsToggle(
                    "Subtitle Styling",
                    detail: "Show custom fonts, colors, and positioning from ASS/SSA and styled subtitles",
                    isOn: $styledSubtitles)
                if styledSubtitles {
                    SettingsToggle(
                        "Keep Styling in Picture in Picture",
                        detail: "Show styled subtitles inside the floating PiP window",
                        isOn: $styledSubtitlesInPiP)
                }
            } header: {
                Text("Subtitle Appearance")
            } footer: {
                Text("Uses embedded fonts and script styling without a background box. Turn off for plain white text on a dark background.")
            }
            Section {
                NavigationLink {
                    SubDLSettingsView()
                } label: {
                    SettingsRow(
                        title: "SubDL", symbol: "captions.bubble",
                        value: store.subdlConfigured ? "On" : "Off")
                }
            } header: {
                Text("Find Subtitles Online")
            } footer: {
                Text("Finds subtitles when a video has none.")
            }
        }
        .appScrollEdges().navigationTitle("Audio & Subtitles").navigationBarTitleDisplayMode(.inline)
    }
}
