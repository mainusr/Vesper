import AetherEngine
import SwiftUI

/// The languages to watch in, subtitle appearance, and where subtitles missing from a video are looked for.
struct AudioSubtitleSettingsView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PlaybackLanguagePreferences.audioKey) private var audio = ""
    @AppStorage(PlaybackLanguagePreferences.subtitlesKey) private var subtitles = ""
    @State private var captions = CaptionStyleObserver()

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
                subtitlePreview
                Picker(
                    "Style",
                    selection: Binding(
                        get: { captions.selectedStyleID },
                        set: { selection in
                            Haptics.play(.selection)
                            if selection == CaptionStyleObserver.sourceStyleID {
                                captions.selectSourceStyle()
                            } else {
                                captions.selectProfile(selection)
                            }
                        })
                ) {
                    Text("Original (ASS & Source)").tag(CaptionStyleObserver.sourceStyleID)
                    ForEach(captions.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
            } header: {
                Text("Subtitle Style")
            } footer: {
                if captions.usesSourceStyle {
                    Text(
                        "Preserves ASS, SRT, WebVTT, and embedded source styling, including MKV fonts. Picture in Picture uses your iOS caption style."
                    )
                } else {
                    Text(
                        "Synced with iOS and Picture in Picture. Create custom styles in Settings › Accessibility › Subtitles & Captioning."
                    )
                }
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
        .onAppear { captions.refresh() }
        .appScrollEdges().navigationTitle("Audio & Subtitles").navigationBarTitleDisplayMode(.inline)
    }

    private var subtitlePreview: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            if captions.usesSourceStyle {
                SourceSubtitlePreviewBlock()
                    .padding(.horizontal, 12).padding(.vertical, 16)
            } else {
                let sample = captions.style.attributedText(
                    for: [SubtitleCue(id: 0, startTime: 0, endTime: 1, body: .text("Subtitles look like this."))],
                    baseFontSize: 18)
                StyledCaptionBlock(text: sample, style: captions.style)
                    .padding(.horizontal, 12).padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 84)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle style preview")
    }
}
